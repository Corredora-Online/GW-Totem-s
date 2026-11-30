import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';

import '../../domain/models/bci_transaction.dart';
import 'payment_gateway.dart';

class BciConnectionResult {
  const BciConnectionResult(this.connected, this.message);
  final bool connected;
  final String message;
}

/// POS Integrado por cable. El transporte nativo debe usar el SDK serial BCI;
/// no se reutiliza la firma ni el protocolo USB de Getnet.
class BciWiredPaymentGateway implements PaymentGateway {
  const BciWiredPaymentGateway({
    required this.merchantId,
    this.port = '',
    this.saleType = 'AFECTA',
    this.printOnPos = true,
  });

  final String merchantId;
  final String port;
  final String saleType;
  final bool printOnPos;
  static const channel = MethodChannel('cl.gournet.kiosk/bci');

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
      'sharesNumber': 1,
      'metadata': transactionId,
    };
    try {
      final transport = await channel
          .invokeMapMethod<String, dynamic>('sale', {
            'request': jsonEncode(request),
            'port': port.trim(),
          })
          .timeout(const Duration(seconds: 90));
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
    final code = _integer(decoded['responseCode']);
    if (code == null) return _uncertain('Falta el código de respuesta BCI.');
    final returnedTicket = _text(decoded['ticketValue']);
    final metadata = _text(decoded['metadata']);
    final commerce = _text(decoded['commerceCode']);
    if ((returnedTicket.isNotEmpty && returnedTicket != ticket) ||
        (metadata.isNotEmpty && metadata != transactionId) ||
        (commerce.isNotEmpty && !_sameMerchant(commerce, merchantId))) {
      return _uncertain(
        'La respuesta BCI corresponde a otro pedido o comercio.',
      );
    }
    // -1 es aprobación en la guía de cable. El 0 de CONNTEST no aprueba ventas.
    if (code != -1) {
      // Sin correlación no se puede atribuir un rechazo a la venta pendiente.
      if (returnedTicket.isEmpty && metadata.isEmpty) {
        return _uncertain('El POS BCI no identificó la venta que respondió.');
      }
      return PaymentResult(
        approved: false,
        authorizationCode: '',
        message: _text(decoded['responseMessage']).isEmpty
            ? 'BCI Pagos respondió con código $code.'
            : _text(decoded['responseMessage']),
      );
    }
    final authorization = _text(decoded['authorizationCode']);
    final operation = _text(decoded['operationId']);
    final operationNumber = BigInt.tryParse(operation);
    final returnedAmount = _integer(decoded['saleAmount']);
    final tip = _integer(decoded['saleTip']);
    final installments = _integer(decoded['sharesNumber']);
    if (returnedTicket != ticket ||
        commerce.isEmpty ||
        authorization.isEmpty ||
        operation.isEmpty ||
        operationNumber == null ||
        operationNumber.isNegative ||
        returnedAmount != amount ||
        tip != 0 ||
        installments != 1 ||
        _text(decoded['saleType']) != saleType) {
      return _uncertain(
        'La aprobación BCI no coincide con el monto, ticket '
        'o condiciones enviadas.',
      );
    }
    final transaction = BciTransactionData(
      responseCode: code,
      responseMessage: _text(decoded['responseMessage']),
      commerceCode: commerce,
      terminalId: _text(decoded['tid']),
      serialNumber: _text(decoded['serialNumber']),
      ticket: returnedTicket,
      authorizationCode: authorization,
      operationId: operation,
      amount: returnedAmount!,
      tip: tip!,
      installments: installments!,
      saleType: saleType,
      cardType: switch (_text(decoded['cardType'])) {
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

  Future<BciConnectionResult> checkConnection() async {
    try {
      final result = await channel
          .invokeMapMethod<String, dynamic>('probe', {
            'request': jsonEncode({
              'transactionType': 'CONNTEST',
              if (merchantId.trim().isNotEmpty) 'mid': merchantId.trim(),
            }),
            'port': port.trim(),
          })
          .timeout(const Duration(seconds: 15));
      if (result == null || _integer(result['code']) != 0) {
        return BciConnectionResult(
          false,
          result?['message']?.toString() ?? 'No se pudo comprobar el POS BCI.',
        );
      }
      final decoded = jsonDecode(result['response']?.toString() ?? '');
      final code = decoded is Map ? _integer(decoded['responseCode']) : null;
      // La guía JSON y el ejemplo de puertos documentan -1 y 0 respectivamente.
      return BciConnectionResult(
        code == 0 || code == -1,
        'Prueba de conexión BCI: código ${code ?? "inválido"}. No se envió una venta.',
      );
    } on MissingPluginException {
      return const BciConnectionResult(
        false,
        'Falta el SDK serial BCI para este sistema. La conexión aún no está verificada.',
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
