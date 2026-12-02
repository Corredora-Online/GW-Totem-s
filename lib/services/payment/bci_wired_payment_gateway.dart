import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';

import '../../domain/models/bci_transaction.dart';
import 'payment_gateway.dart';

class BciConnectionResult {
  const BciConnectionResult(this.connected, this.message, {this.port});
  final bool connected;
  final String message;
  final String? port;
}

/// POS Integrado por cable. Android y Windows usan el encuadre BCI;
/// no se reutiliza la firma ni el protocolo USB de Getnet.
class BciWiredPaymentGateway implements PaymentGateway {
  const BciWiredPaymentGateway({
    required this.merchantId,
    this.port = '',
    this.saleType = 'AFECTA',
    this.printOnPos = true,
    this.installments = 1,
  });

  final String merchantId;
  final String port;
  final String saleType;
  final bool printOnPos;
  final int installments;
  static const channel = MethodChannel('cl.gournet.kiosk/bci');

  Map<String, Object> _serialArguments(Map<String, Object> request) => {
    'request': jsonEncode(request),
    'fields': request,
    'port': port.trim(),
  };

  @override
  Future<PaymentResult> pay({
    required int amount,
    required String transactionId,
    required int ticketNumber,
  }) async {
    if (merchantId.trim().isEmpty ||
        !const {'AFECTA', 'EXENTA'}.contains(saleType) ||
        amount <= 0 ||
        ticketNumber < 0 ||
        transactionId.isEmpty) {
      return const PaymentResult(
        approved: false,
        authorizationCode: '',
        message: 'Revisa el MID BCI, tipo de venta y monto antes de cobrar.',
      );
    }
    final request = {
      'transactionType': 'SALE',
      'mid': merchantId.trim(),
      'saleAmount': amount,
      'ticketValue': ticketNumber.toString(),
      'printOnPos': printOnPos,
      'saleType': saleType,
      'saleTip': 0,
      'sharesNumber': installments,
      'metadata': transactionId,
    };
    try {
      final transport = await channel
          .invokeMapMethod<String, dynamic>('sale', _serialArguments(request))
          // USB grant (20 s), diagnostic port discovery (up to 8 ports)
          // and the financial response (60 s) share this outer deadline.
          .timeout(const Duration(seconds: 120));
      if (transport == null) {
        return _uncertain('El POS BCI no entregó respuesta.');
      }
      if (_integer(transport['code']) != 0) {
        return PaymentResult(
          approved: false,
          authorizationCode: '',
          message:
              transport['message']?.toString() ??
              'No se pudo completar la comunicación con BCI Pagos.',
          outcomeCertain: transport['delivered'] == false,
        );
      }
      return parseSaleResponse(
        transport['response']?.toString() ?? '',
        amount: amount,
        ticket: ticketNumber.toString(),
        merchantId: merchantId.trim(),
        transactionId: transactionId,
        saleType: saleType,
        expectedInstallments: installments,
      );
    } on MissingPluginException {
      return const PaymentResult(
        approved: false,
        authorizationCode: '',
        message:
            'El transporte serial BCI no está instalado en este equipo. '
            'No se envió ningún cobro.',
      );
    } on PlatformException catch (error) {
      return _uncertain(
        error.message ?? 'Falló la comunicación con BCI Pagos.',
      );
    } on FormatException {
      return _uncertain('La respuesta del POS BCI no es válida.');
    } on TypeError {
      return _uncertain('El transporte BCI devolvió una respuesta inválida.');
    } on TimeoutException {
      return _uncertain('Se agotó la espera de respuesta del POS BCI.');
    }
  }

  static PaymentResult parseSaleResponse(
    String raw, {
    required int amount,
    required String ticket,
    required String merchantId,
    required String transactionId,
    String saleType = 'AFECTA',
    int expectedInstallments = 1,
  }) {
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return _uncertain('La respuesta del POS BCI no es JSON válido.');
    }
    if (decoded is! Map<String, dynamic>) {
      return _uncertain(
        'La respuesta del POS BCI no tiene la estructura esperada.',
      );
    }
    final Map<String, dynamic> response = decoded;
    PaymentResult uncertain(
      String message, [
      List<String> mismatches = const [],
    ]) => PaymentResult(
      approved: false,
      authorizationCode: '',
      outcomeCertain: false,
      message: '$message No repitas el cobro antes de conciliar.',
      bciEvidence: BciResponseEvidence.fromResponse(
        response,
        expectedMetadata: transactionId,
        mismatches: mismatches,
      ),
    );
    final code = _integer(decoded['responseCode']);
    final cardType = _text(decoded['cardType']);
    final installments = _integer(decoded['sharesNumber']);
    // The integration POS emits 0 for debit without installments.
    final installmentsMatch =
        installments == expectedInstallments ||
        (expectedInstallments == 1 && cardType == '1' && installments == 0);
    if (code == null) return uncertain('Falta el código de respuesta BCI.');
    final returnedTicket = _text(decoded['ticketValue']);
    final metadata = _text(decoded['metadata']);
    final commerce = _text(decoded['commerceCode']);
    final serial = _text(decoded['serialNumber']);
    final operation = _text(decoded['operationId']);
    // Observed on A920Pro 2.4.0p2: ticketValue is terminal serial + operation.
    // Accept that exact shape only with the complete, unchanged request UUID.
    final generatedPosTicket =
        RegExp(r'^[0-9]+$').hasMatch(serial) &&
        RegExp(r'^[0-9]+$').hasMatch(operation) &&
        RegExp(
          r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
        ).hasMatch(transactionId) &&
        metadata == transactionId &&
        returnedTicket == '$serial$operation';
    final ticketMatches = returnedTicket == ticket || generatedPosTicket;
    final correlationMismatches = [
      if (returnedTicket.isNotEmpty && !ticketMatches) 'ticket',
      if (metadata.isNotEmpty && metadata != transactionId) 'metadata',
      if (commerce.isNotEmpty && !_sameMerchant(commerce, merchantId))
        'comercio',
    ];
    if (correlationMismatches.isNotEmpty) {
      return uncertain(
        'La respuesta BCI no coincide en: ${correlationMismatches.join(', ')}.',
        correlationMismatches,
      );
    }
    // -1 es aprobación en la guía de cable. El 0 de CONNTEST no aprueba ventas.
    if (code != -1) {
      // Only code 5 has been verified as a final decline on this integration
      // terminal. In particular, 557 is a host communication error: receipt
      // of JSON does not prove a reversal or absence of a charge.
      if (code != 5) {
        return uncertain(
          'BCI respondió código $code sin un resultado financiero definitivo.',
        );
      }
      final contradictoryConditions = [
        if (decoded.containsKey('saleAmount') &&
            _integer(decoded['saleAmount']) != amount)
          'monto',
        if (decoded.containsKey('saleTip') && _integer(decoded['saleTip']) != 0)
          'propina',
        if (decoded.containsKey('sharesNumber') && !installmentsMatch) 'cuotas',
        if (decoded.containsKey('saleType') &&
            _text(decoded['saleType']) != saleType)
          'tipo de venta',
      ];
      if (contradictoryConditions.isNotEmpty) {
        return uncertain(
          'El rechazo BCI contradice las condiciones enviadas.',
          contradictoryConditions,
        );
      }
      // Sin correlación no se puede atribuir un rechazo a la venta pendiente.
      if (returnedTicket.isEmpty && metadata.isEmpty) {
        return uncertain('El POS BCI no identificó la venta que respondió.');
      }
      return PaymentResult(
        approved: false,
        authorizationCode: '',
        message: _text(decoded['responseMessage']).isEmpty
            ? 'BCI Pagos respondió con código $code.'
            : _text(decoded['responseMessage']),
        bciEvidence: BciResponseEvidence.fromResponse(
          decoded,
          expectedMetadata: transactionId,
        ),
      );
    }
    final authorization = _text(decoded['authorizationCode']);
    final operationNumber = BigInt.tryParse(operation);
    final returnedAmount = _integer(decoded['saleAmount']);
    final tip = _integer(decoded['saleTip']);
    if (!ticketMatches ||
        commerce.isEmpty ||
        authorization.isEmpty ||
        operation.isEmpty ||
        operationNumber == null ||
        operationNumber.isNegative ||
        returnedAmount != amount ||
        tip != 0 ||
        !installmentsMatch ||
        _text(decoded['saleType']) != saleType) {
      return uncertain(
        'La aprobación BCI no coincide con el monto, ticket '
        'o condiciones enviadas.',
        [
          if (!ticketMatches) 'ticket',
          if (commerce.isEmpty) 'comercio',
          if (authorization.isEmpty) 'autorización',
          if (operationNumber == null || operationNumber.isNegative)
            'operación',
          if (returnedAmount != amount) 'monto',
          if (tip != 0) 'propina',
          if (!installmentsMatch) 'cuotas',
          if (_text(decoded['saleType']) != saleType) 'tipo de venta',
        ],
      );
    }
    final transaction = BciTransactionData(
      responseCode: code,
      responseMessage: _text(decoded['responseMessage']),
      commerceCode: commerce,
      terminalId: _text(decoded['tid']),
      serialNumber: serial,
      ticket: ticket,
      posTicket: returnedTicket == ticket ? '' : returnedTicket,
      authorizationCode: authorization,
      operationId: operation,
      amount: returnedAmount!,
      tip: tip!,
      installments: installments!,
      saleType: saleType,
      cardType: switch (cardType) {
        '0' => 'Crédito',
        '1' => 'Débito',
        '2' => 'Internacional',
        _ => 'No informado',
      },
    );
    return PaymentResult(
      approved: true,
      authorizationCode: operation,
      message: transaction.responseMessage,
      bciTransaction: transaction,
    );
  }

  /// Re-evaluate only a previously recorded approval with verified UUID echo.
  /// The audit stored the equality result at reception, without its raw text.
  /// This method does not invoke a platform channel or contact the POS.
  static PaymentResult revalidateRecordedSale(
    Map<String, dynamic> entry, {
    required String merchantId,
    required String saleType,
  }) {
    final evidence = entry['bciEvidence'];
    final uuid = _text(entry['transactionId']);
    final amount = _integer(entry['amount']);
    final ticket = _integer(entry['orderNumber']);
    if (entry['provider'] == 'bci' &&
        evidence is Map &&
        {'uncertain', 'declined'}.contains(entry['status'])) {
      final code = _integer(evidence['responseCode']);
      if (code != null && code != -1 && code != 5) {
        return _uncertain(
          'BCI respondió código $code sin un resultado financiero definitivo.',
        );
      }
    }
    if (entry['provider'] != 'bci' ||
        entry['status'] != 'uncertain' ||
        evidence is! Map ||
        evidence['metadataMatches'] != true ||
        evidence['metadataPresent'] != true ||
        _integer(evidence['responseCode']) != -1 ||
        uuid.isEmpty ||
        amount == null ||
        amount <= 0 ||
        ticket == null ||
        evidence['mismatches'] is! List ||
        (evidence['mismatches'] as List).length != 1 ||
        (evidence['mismatches'] as List).single != 'ticket') {
      return _uncertain(
        'No hay evidencia suficiente para revalidar este intento.',
      );
    }
    final response = <String, dynamic>{
      for (final key in [
        'responseCode',
        'ticketValue',
        'commerceCode',
        'authorizationCode',
        'operationId',
        'saleAmount',
        'saleTip',
        'sharesNumber',
        'serialNumber',
        'tid',
        'saleType',
      ])
        if (evidence.containsKey(key)) key: evidence[key],
      // The stored true flag proves equality with this entry's request UUID.
      'metadata': uuid,
    };
    return parseSaleResponse(
      jsonEncode(response),
      amount: amount,
      ticket: ticket.toString(),
      merchantId: merchantId,
      transactionId: uuid,
      saleType: saleType,
    );
  }

  Future<BciConnectionResult> checkConnection() async {
    try {
      final result = await channel
          .invokeMapMethod<String, dynamic>(
            'probe',
            _serialArguments({
              'transactionType': 'CONNTEST',
              if (merchantId.trim().isNotEmpty) 'mid': merchantId.trim(),
            }),
          )
          .timeout(const Duration(seconds: 50));
      if (result == null || _integer(result['code']) != 0) {
        return BciConnectionResult(
          false,
          result?['message']?.toString() ?? 'No se pudo comprobar el POS BCI.',
        );
      }
      final decoded = jsonDecode(result['response']?.toString() ?? '');
      final code = decoded is Map ? _integer(decoded['responseCode']) : null;
      final hasSale =
          decoded is Map &&
          (const [
                'saleAmount',
                'authorizationCode',
                'operationId',
                'ticketValue',
                'saleBIN',
              ].any(decoded.containsKey) ||
              (decoded.containsKey('transactionType') &&
                  decoded['transactionType'] != 'CONNTEST'));
      final connected = !hasSale && (code == 0 || code == -1);
      // La guía JSON y el ejemplo de puertos documentan -1 y 0 respectivamente.
      return BciConnectionResult(
        connected,
        connected
            ? 'Conexión BCI verificada: código $code. No se envió una venta.'
            : 'El POS no confirmó CONNTEST. No se envió una venta.',
        port: connected ? result['port']?.toString() : null,
      );
    } on MissingPluginException {
      return const BciConnectionResult(
        false,
        'El transporte BCI por cable no está disponible en este equipo.',
      );
    } on PlatformException catch (error) {
      return BciConnectionResult(
        false,
        error.message ?? 'Falló la prueba BCI.',
      );
    } on FormatException {
      return const BciConnectionResult(
        false,
        'El POS BCI no respondió JSON válido.',
      );
    } on TypeError {
      return const BciConnectionResult(
        false,
        'El transporte BCI respondió con formato inválido.',
      );
    } on TimeoutException {
      return const BciConnectionResult(
        false,
        'El POS BCI no respondió a tiempo a la prueba.',
      );
    }
  }

  @override
  Future<PaymentCancellationResult> cancelActivePayment() async =>
      const PaymentCancellationResult(
        accepted: false,
        message:
            'Cancela desde el POS BCI y espera su respuesta. '
            'No se enviará una anulación de una operación ya aprobada.',
      );

  static int? _integer(Object? value) => value is int
      ? value
      : value is String
      ? int.tryParse(value.trim())
      : null;
  static String _text(Object? value) => switch (value) {
    String text => text.trim(),
    int number => number.toString(),
    _ => '',
  };
  static bool _sameMerchant(String a, String b) {
    final first = BigInt.tryParse(a);
    final second = BigInt.tryParse(b);
    return first != null && second != null ? first == second : a == b;
  }

  static PaymentResult _uncertain(String message) => PaymentResult(
    approved: false,
    authorizationCode: '',
    outcomeCertain: false,
    message: '$message No repitas el cobro antes de conciliar.',
  );
}
