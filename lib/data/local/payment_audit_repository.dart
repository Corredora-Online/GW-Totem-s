import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../../domain/models/order.dart';
import '../../services/payment/payment_gateway.dart';

typedef PaymentAuditDirectoryResolver = Future<Directory> Function();

enum PaymentAuditStatus {
  processing,
  cancellationRequested,
  approved,
  declined,
  cancelled,
  uncertain,
}

class PaymentAuditBeginResult {
  const PaymentAuditBeginResult._({
    required this.allowed,
    this.entryId,
    this.message,
  });

  const PaymentAuditBeginResult.allowed(String entryId)
    : this._(allowed: true, entryId: entryId);

  const PaymentAuditBeginResult.blocked(String message)
    : this._(allowed: false, message: message);

  final bool allowed;
  final String? entryId;
  final String? message;
}

/// Registro local duradero de cada intento de cobro del POS seleccionado.
///
/// No almacena PAN, fecha de vencimiento, PIN ni ningún dato sensible de la
/// tarjeta. Conserva sólo identificadores y los últimos cuatro dígitos que el
/// POS devuelve para conciliación.
class PaymentAuditRepository {
  PaymentAuditRepository({PaymentAuditDirectoryResolver? storageDirectory})
    : _storageDirectory = storageDirectory ?? getApplicationSupportDirectory;

  static const filename = 'gournet-payment-audit.json';
  static const _version = 1;

  final PaymentAuditDirectoryResolver _storageDirectory;
  Future<void> _operationTail = Future<void>.value();

  static bool isUnresolved(Map<String, dynamic> entry) {
    if (const {
      'processing',
      'cancellationRequested',
      'uncertain',
    }.contains(entry['status'])) {
      return true;
    }
    final evidence = entry['bciEvidence'];
    final value = evidence is Map ? evidence['responseCode'] : null;
    final code = value is int
        ? value
        : value is String
        ? int.tryParse(value)
        : null;
    // Retrospectively hold communication/unknown responses from older builds.
    return entry['provider'] == 'bci' &&
        entry['status'] == 'declined' &&
        entry['manualResolution'] == null &&
        code != null &&
        code != -1 &&
        code != 5;
  }

  Future<PaymentAuditBeginResult> begin({
    required String transactionId,
    required int orderNumber,
    required int amount,
    String provider = 'getnet',
    ({String type, String originalOperation})? bciAdjustment,
    bool bciIntegrationTest = false,
  }) => _exclusive(() async {
    final directory = await _directory();
    final entries = await _read(directory);
    final unresolved = entries.where(isUnresolved).firstOrNull;
    if (unresolved != null) {
      return const PaymentAuditBeginResult.blocked(
        'Existe un pago pendiente de conciliación. Solicita asistencia antes de reintentar.',
      );
    }
    if (bciAdjustment != null &&
        entries.any(
          (entry) =>
              entry['bciOriginalOperation'] ==
                  bciAdjustment.originalOperation &&
              (entry['status'] == 'approved' || isUnresolved(entry)),
        )) {
      return const PaymentAuditBeginResult.blocked(
        'Esta venta ya tiene una cancelación o anulación registrada.',
      );
    }
    final approvedDuplicate = entries.where((entry) {
      final samePayment = entry['transactionId'] == transactionId;
      final sameOrder = entry['orderNumber'] == orderNumber;
      if (!samePayment && !sameOrder) return false;
      return entry['status'] == PaymentAuditStatus.approved.name;
    }).firstOrNull;
    if (approvedDuplicate != null) {
      return const PaymentAuditBeginResult.blocked(
        'Este pedido ya tiene un pago aprobado. No se realizará otro cobro.',
      );
    }

    final now = DateTime.now().toUtc().toIso8601String();
    final entryId = const Uuid().v4();
    entries.add({
      'entryId': entryId,
      'transactionId': transactionId,
      'orderNumber': orderNumber,
      'amount': amount,
      'provider': provider,
      if (bciIntegrationTest) 'bciIntegrationTest': true,
      if (bciAdjustment != null) ...{
        'bciAdjustment': bciAdjustment.type,
        'bciOriginalOperation': bciAdjustment.originalOperation,
      },
      'status': PaymentAuditStatus.processing.name,
      'startedAt': now,
      'updatedAt': now,
      'outcomeCertain': false,
    });
    await _write(directory, entries);
    return PaymentAuditBeginResult.allowed(entryId);
  });

  Future<void> markCancellationRequested(String entryId) => _update(
    entryId,
    (entry) => {
      ...entry,
      'status': PaymentAuditStatus.cancellationRequested.name,
      'cancellationRequestedAt': DateTime.now().toUtc().toIso8601String(),
    },
  );

  Future<void> complete(String entryId, PaymentResult result) =>
      _complete(entryId, result);

  Future<void> completeRevalidated(String entryId, PaymentResult result) {
    if (!result.approved || result.bciTransaction == null) {
      throw ArgumentError('La evidencia BCI no fue validada como aprobación.');
    }
    return _complete(entryId, result, revalidated: true);
  }

  Future<void> _complete(
    String entryId,
    PaymentResult result, {
    bool revalidated = false,
  }) => _update(entryId, (entry) {
    final transaction = result.getnetTransaction;
    final status = result.approved
        ? PaymentAuditStatus.approved
        : !result.outcomeCertain
        ? PaymentAuditStatus.uncertain
        : result.cancelled
        ? PaymentAuditStatus.cancelled
        : PaymentAuditStatus.declined;
    return {
      ...entry,
      'status': status.name,
      'updatedAt': DateTime.now().toUtc().toIso8601String(),
      'outcomeCertain': result.outcomeCertain,
      'message': result.message ?? '',
      'paymentReference': result.authorizationCode,
      if (revalidated && result.approved && result.bciTransaction != null)
        'bciRevalidatedAt': DateTime.now().toUtc().toIso8601String(),
      if (result.bciTransaction != null) ...{
        'provider': 'bci',
        'bci': result.bciTransaction!.toJson(),
      },
      if (result.bciEvidence != null)
        'bciEvidence': result.bciEvidence!.toJson(),
      if (transaction != null) 'getnet': _getnetJson(transaction),
    };
  });

  Future<List<Map<String, dynamic>>> readAll() => _exclusive(() async {
    final entries = await _read(await _directory());
    return entries.reversed
        .map((entry) => Map<String, dynamic>.unmodifiable(entry))
        .toList(growable: false);
  });

  Future<void> resolveManually(
    String entryId, {
    required bool paymentConfirmed,
  }) => _update(
    entryId,
    (entry) => {
      ...entry,
      'status': paymentConfirmed
          ? PaymentAuditStatus.approved.name
          : PaymentAuditStatus.declined.name,
      'outcomeCertain': true,
      'manualResolution': switch ((
        entry['bciAdjustment'] != null,
        paymentConfirmed,
      )) {
        (true, true) => 'adjustmentConfirmed',
        (true, false) => 'noAdjustmentConfirmed',
        (false, true) => 'paymentConfirmed',
        (false, false) => 'noChargeConfirmed',
      },
      'manuallyResolvedAt': DateTime.now().toUtc().toIso8601String(),
      'updatedAt': DateTime.now().toUtc().toIso8601String(),
    },
  );

  Future<void> _update(
    String entryId,
    Map<String, dynamic> Function(Map<String, dynamic>) transform,
  ) => _exclusive(() async {
    final directory = await _directory();
    final entries = await _read(directory);
    final index = entries.indexWhere((entry) => entry['entryId'] == entryId);
    if (index < 0) return;
    entries[index] = transform(entries[index]);
    await _write(directory, entries);
  });

  Map<String, dynamic> _getnetJson(GetnetTransactionData data) => {
    'responseCode': data.responseCode,
    'responseMessage': data.responseMessage,
    'commerceCode': data.commerceCode,
    'terminalId': data.terminalId,
    'ticket': data.ticket,
    'authorizationCode': data.authorizationCode,
    'operationId': data.operationId,
    'amount': data.amount,
    'cardBrand': data.cardBrand,
    'cardType': data.cardType,
    'last4Digits': data.last4Digits,
    'transactionDate': data.transactionDate,
  };

  Future<T> _exclusive<T>(Future<T> Function() action) async {
    final previous = _operationTail;
    final gate = Completer<void>();
    _operationTail = gate.future;
    await previous;
    try {
      return await action();
    } finally {
      gate.complete();
    }
  }

  Future<Directory> _directory() async {
    final directory = await _storageDirectory();
    if (!await directory.exists()) await directory.create(recursive: true);
    return directory;
  }

  Future<List<Map<String, dynamic>>> _read(Directory directory) async {
    final file = File('${directory.path}/$filename');
    if (!await file.exists()) return [];
    final decoded = jsonDecode(await file.readAsString());
    if (decoded is! Map<String, dynamic> ||
        decoded['version'] != _version ||
        decoded['entries'] is! List<dynamic>) {
      throw const FormatException('El registro local de pagos no es válido.');
    }
    return (decoded['entries'] as List<dynamic>)
        .whereType<Map<dynamic, dynamic>>()
        .map(
          (entry) => entry.map((key, value) => MapEntry(key.toString(), value)),
        )
        .toList();
  }

  Future<void> _write(
    Directory directory,
    List<Map<String, dynamic>> entries,
  ) async {
    final target = File('${directory.path}/$filename');
    final temporary = File('${target.path}.tmp');
    await temporary.writeAsString(
      jsonEncode({'version': _version, 'entries': entries}),
      flush: true,
    );
    if (await target.exists()) await target.delete();
    await temporary.rename(target.path);
  }
}
