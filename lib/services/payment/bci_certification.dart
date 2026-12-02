import 'dart:convert';

import 'package:uuid/uuid.dart';

import '../../data/local/payment_audit_repository.dart';
import '../../domain/models/bci_transaction.dart';
import 'bci_wired_payment_gateway.dart';
import 'payment_gateway.dart';

const bciCertificationBuild = bool.fromEnvironment('BCI_CERTIFICATION_BUILD');

enum BciCertificationAction {
  cancellation('Cancelación del día'),
  fullReturn('Anulación total'),
  partialReturn('Anulación parcial'),
  detailReport('Reporte de detalle del último día'),
  renewKeys('Carga de llaves');

  const BciCertificationAction(this.label);
  final String label;
  bool get adjustsSale => this != detailReport && this != renewKeys;
}

class BciCertificationSale {
  const BciCertificationSale({
    required this.ticket,
    required this.amount,
    required this.operation,
    required this.authorization,
    required this.serial,
    required this.date,
  });

  final int ticket;
  final int amount;
  final String operation;
  final String authorization;
  final String serial;
  final DateTime date;

  bool get isToday {
    final now = DateTime.now();
    final local = date.toLocal();
    return local.year == now.year &&
        local.month == now.month &&
        local.day == now.day;
  }
}

class BciCertification {
  const BciCertification({
    required this.port,
    required this.audit,
    required this.reserveTicket,
  });

  static const merchantId = '1000829';
  final String port;
  final PaymentAuditRepository audit;
  final Future<int> Function() reserveTicket;

  Future<List<BciCertificationSale>> availableSales() async {
    final entries = await audit.readAll();
    final previous = const String.fromEnvironment(
      'BCI_CERTIFICATION_PREVIOUS_SALES',
    ).split(',');
    return [
      for (final entry in entries) ?_eligibleSale(entry, entries, previous),
    ];
  }

  BciCertificationSale? _eligibleSale(
    Map<String, dynamic> entry,
    List<Map<String, dynamic>> entries,
    List<String> previous,
  ) {
    final payment = entry['bci'];
    final date = DateTime.tryParse(entry['startedAt']?.toString() ?? '');
    final ticket = entry['orderNumber'];
    final amount = entry['amount'];
    if (entry['status'] != 'approved' ||
        payment is! Map ||
        date == null ||
        ticket is! int ||
        amount is! int ||
        amount <= 0 ||
        payment['commerceCode']?.toString() != merchantId) {
      return null;
    }
    final operation = payment['operationId']?.toString() ?? '';
    final serial = payment['serialNumber']?.toString() ?? '';
    final authorization = payment['authorizationCode']?.toString() ?? '';
    if ((entry['bciIntegrationTest'] != true &&
            !previous.contains(operation)) ||
        !RegExp(r'^\d{10}$').hasMatch(operation) ||
        !RegExp(r'^\d{10}$').hasMatch(serial) ||
        !RegExp(r'^[A-Za-z0-9]{1,32}$').hasMatch(authorization) ||
        entries.any(
          (other) =>
              other['bciOriginalOperation'] == operation &&
              (other['status'] == 'approved' ||
                  PaymentAuditRepository.isUnresolved(other)),
        )) {
      return null;
    }
    return BciCertificationSale(
      ticket: ticket,
      amount: amount,
      operation: operation,
      authorization: authorization,
      serial: serial,
      date: date,
    );
  }

  Future<PaymentResult> run(
    BciCertificationAction action, {
    BciCertificationSale? sale,
  }) async {
    if (!bciCertificationBuild) {
      return _failure(
        'Esta compilación no permite operaciones de certificación.',
      );
    }
    final uuid = const Uuid().v4();
    String? auditId;
    var amount = 0;
    if (action.adjustsSale) {
      if (sale == null ||
          (action == BciCertificationAction.cancellation && !sale.isToday)) {
        return _failure(
          'Selecciona una venta de integración apta para esta operación.',
        );
      }
      if (!(await availableSales()).any(
        (candidate) => candidate.operation == sale.operation,
      )) {
        return _failure(
          'La venta seleccionada ya no está disponible para ajuste.',
        );
      }
      amount = action == BciCertificationAction.partialReturn
          ? sale.amount ~/ 2
          : sale.amount;
      if (amount <= 0) {
        return _failure('El monto no admite una anulación parcial.');
      }
      final entry = await audit.begin(
        transactionId: uuid,
        orderNumber: await reserveTicket(),
        amount: amount,
        provider: 'bci',
        bciAdjustment: (type: action.label, originalOperation: sale.operation),
      );
      if (!entry.allowed || entry.entryId == null) {
        return _failure(entry.message ?? 'No se pudo registrar el ajuste.');
      }
      auditId = entry.entryId;
    } else if (action == BciCertificationAction.renewKeys &&
        (await audit.readAll()).any(PaymentAuditRepository.isUnresolved)) {
      return _failure(
        'Concilia las operaciones pendientes antes de cargar llaves.',
      );
    }

    final request = <String, Object>{
      'mid': merchantId,
      ...switch (action) {
        BciCertificationAction.cancellation => {
          'transactionType': 'CANCELLATION',
          'operationId': sale!.operation,
          'authorizationCode': sale.authorization,
          'metadata': uuid,
          'printOnPos': false,
        },
        BciCertificationAction.fullReturn ||
        BciCertificationAction.partialReturn => {
          'transactionType': 'RETURN',
          'inputNumOperacion': sale!.operation,
          'inputSerie': sale.serial,
          'returnAmount': amount,
          'printOnPos': false,
        },
        BciCertificationAction.detailReport => {
          'transactionType': 'REPORTE',
          'reportType': 'DETALLE',
          'reportDay': 'ULTIMO',
          'metadata': uuid,
          'printOnPos': false,
        },
        BciCertificationAction.renewKeys => {'transactionType': 'KEYSRENEWAL'},
      },
    };
    PaymentResult result;
    try {
      final transport = await BciWiredPaymentGateway.channel
          .invokeMapMethod<String, dynamic>('certification', {
            'request': jsonEncode(request),
            'port': port,
          })
          .timeout(const Duration(seconds: 120));
      result = transport?['code'] == 0
          ? _readResponse(action, transport!['response'], uuid, sale)
          : _failure(
              transport?['message']?.toString() ?? 'Sin respuesta del POS.',
              certain: transport?['delivered'] == false,
            );
    } catch (_) {
      result = _failure(
        'No se pudo verificar la respuesta del POS.',
        certain: false,
      );
    }
    if (auditId != null) await audit.complete(auditId, result);
    return result;
  }

  PaymentResult _readResponse(
    BciCertificationAction action,
    Object? raw,
    String uuid,
    BciCertificationSale? sale,
  ) {
    final response = jsonDecode(raw as String);
    if (response is! Map<String, dynamic>) {
      return _failure('El POS devolvió un JSON inesperado.', certain: false);
    }
    final rawCode = response['responseCode'] ?? response['ResponseCode'];
    final code = int.tryParse(rawCode?.toString() ?? '');
    final commerce = (response['commerceCode'] ?? response['CommerceCode'])
        ?.toString();
    final metadata = response['metadata'] ?? response['Metadata'];
    final operation = response['operationId']?.toString() ?? '';
    final auth = response['authorizationCode']?.toString() ?? '';
    final report = response['ResponseReportDetail'];
    final serial = response['serialNumber']?.toString();
    final message = response['responseMessage']?.toString() ?? '';
    final validOperation = RegExp(r'^\d{1,24}$').hasMatch(operation);
    final validAuth = RegExp(r'^[A-Za-z0-9]{1,32}$').hasMatch(auth);
    final confirmed = switch (action) {
      BciCertificationAction.cancellation =>
        code == -1 &&
            commerce == merchantId &&
            metadata == uuid &&
            validOperation &&
            (operation == sale!.operation || auth == sale.authorization),
      BciCertificationAction.fullReturn ||
      BciCertificationAction.partialReturn =>
        code == -1 &&
            commerce == merchantId &&
            serial == sale!.serial &&
            validOperation &&
            validAuth,
      BciCertificationAction.detailReport =>
        (code == -1 || code == 0) &&
            commerce == merchantId &&
            metadata == uuid &&
            report is Map &&
            report['Transacciones'] is List,
      BciCertificationAction.renewKeys =>
        code == -1 && message.toLowerCase().contains('llave'),
    };
    final evidence = action.adjustsSale
        ? BciResponseEvidence.fromResponse(response, expectedMetadata: uuid)
        : null;
    if (!confirmed) {
      final details = switch (action) {
        BciCertificationAction.cancellation => [
          if (commerce != merchantId) 'comercio',
          if (metadata != uuid) 'identificador de solicitud',
          if (operation != sale!.operation) 'operación original',
        ],
        BciCertificationAction.fullReturn ||
        BciCertificationAction.partialReturn => [
          if (commerce != merchantId) 'comercio',
          if (serial != sale!.serial) 'serie',
          if (!validOperation) 'operación',
          if (!validAuth) 'autorización',
        ],
        BciCertificationAction.detailReport => [
          if (commerce != merchantId) 'comercio',
          if (metadata != uuid) 'identificador de solicitud',
          if (report is! Map || report['Transacciones'] is! List)
            'detalle JSON',
        ],
        BciCertificationAction.renewKeys => ['confirmación de llaves'],
      };
      return PaymentResult(
        approved: false,
        authorizationCode: '',
        outcomeCertain: false,
        bciEvidence: evidence,
        message:
            'Código POS ${code ?? 'desconocido'}. '
            '${details.isEmpty ? '' : 'Campos sin confirmar: ${details.join(', ')}. '}'
            'Consulta el POS antes de repetir.',
      );
    }
    return PaymentResult(
      approved: true,
      authorizationCode: action.adjustsSale ? operation : '',
      message:
          '${action.label}: éxito, código $code.'
          '${action.adjustsSale && validOperation ? ' Operación $operation.' : ''}'
          '${action.adjustsSale && validAuth ? ' Autorización $auth.' : ''}'
          '${report is Map ? ' JSON de detalle recibido.' : ''}',
      bciEvidence: evidence,
    );
  }

  PaymentResult _failure(String message, {bool certain = true}) =>
      PaymentResult(
        approved: false,
        authorizationCode: '',
        message: certain
            ? message
            : '$message Consulta el POS antes de repetir.',
        outcomeCertain: certain,
      );
}
