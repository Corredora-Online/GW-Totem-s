import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gournet_kiosk/data/local/payment_audit_repository.dart';
import 'package:gournet_kiosk/services/payment/bci_integration_sale.dart';
import 'package:gournet_kiosk/services/payment/payment_gateway.dart';

class _Gateway implements PaymentGateway {
  final result = Completer<PaymentResult>();
  int calls = 0;
  int? amount;
  int? ticket;
  String? uuid;
  @override
  Future<PaymentResult> pay({
    required int amount,
    required String transactionId,
    required int ticketNumber,
  }) {
    calls++;
    this.amount = amount;
    ticket = ticketNumber;
    uuid = transactionId;
    return result.future;
  }

  @override
  Future<PaymentCancellationResult> cancelActivePayment() async =>
      const PaymentCancellationResult(accepted: false);
}

void main() {
  late Directory directory;
  late PaymentAuditRepository audit;
  late _Gateway gateway;
  var nextTicket = 50;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('bci-integration-sale-');
    audit = PaymentAuditRepository(storageDirectory: () async => directory);
    gateway = _Gateway();
    nextTicket = 50;
  });
  tearDown(() async => directory.delete(recursive: true));

  BciIntegrationSale sale() => BciIntegrationSale(
    gateway: gateway,
    audit: audit,
    reserveTicket: () async => nextTicket++,
  );

  test(
    'concurrent starts send one \$1.000 sale with reserved ticket and UUID',
    () async {
      final attempt = sale();
      final first = attempt.start();
      final second = attempt.start();
      gateway.result.complete(
        const PaymentResult(approved: true, authorizationCode: 'operation'),
      );
      final results = await Future.wait([first, second]);
      expect(gateway.calls, 1);
      expect(gateway.amount, 1000);
      expect(gateway.ticket, 50);
      expect(gateway.uuid, matches(RegExp(r'^[0-9a-f-]{36}$')));
      expect(results.first.payment!.approved, isTrue);
      final entries = await audit.readAll();
      expect(entries.single['amount'], 1000);
      expect(entries.single['provider'], 'bci');
      expect(entries.single['status'], 'approved');
      await attempt.start();
      expect(gateway.calls, 1);
    },
  );

  test('uncertain test blocks a new dialog and is never resent', () async {
    gateway.result.complete(
      const PaymentResult(
        approved: false,
        authorizationCode: '',
        outcomeCertain: false,
      ),
    );
    await sale().start();
    final second = await sale().start();
    expect(second.payment, isNull);
    expect(second.message, contains('conciliación'));
    expect(gateway.calls, 1);
    expect((await audit.readAll()).single['status'], 'uncertain');
  });

  test('failed ticket reservation prevents the financial request', () async {
    final attempt = BciIntegrationSale(
      gateway: gateway,
      audit: audit,
      reserveTicket: () async => throw const FileSystemException('disk full'),
    );
    expect((await attempt.start()).payment, isNull);
    expect(gateway.calls, 0);
    expect(await audit.readAll(), isEmpty);
  });

  for (final (amount, message) in [
    (1500, 'Tarjeta bloqueada'),
    (100000, 'Rechazo genérico'),
  ]) {
    test(
      'el escenario de $amount llega intacto al POS y a la auditoría',
      () async {
        final attempt = BciIntegrationSale(
          gateway: gateway,
          audit: audit,
          reserveTicket: () async => nextTicket++,
          amount: amount,
        );
        gateway.result.complete(
          PaymentResult(
            approved: false,
            authorizationCode: '',
            message: message,
          ),
        );
        final result = await attempt.start();
        expect(gateway.amount, amount);
        expect(gateway.calls, 1);
        expect(result.payment!.approved, isFalse);
        final entry = (await audit.readAll()).single;
        expect(entry['amount'], amount);
        expect(entry['status'], 'declined');
      },
    );
  }

  test(
    'un monto fuera de los escenarios definidos no reserva ticket ni cobra',
    () async {
      for (final amount in [0, 2000]) {
        final result = await BciIntegrationSale(
          gateway: gateway,
          audit: audit,
          reserveTicket: () async => nextTicket++,
          amount: amount,
        ).start();
        expect(result.payment, isNull);
      }
      expect(nextTicket, 50);
      expect(gateway.calls, 0);
      expect(await audit.readAll(), isEmpty);
    },
  );

  test(
    'unexpected gateway exception leaves a durable uncertain record',
    () async {
      gateway.result.completeError(StateError('transport interrupted'));
      // Attach before executing the async audit work.
      final guarded = gateway.result.future.catchError(
        (Object _) =>
            const PaymentResult(approved: false, authorizationCode: ''),
      );
      final result = await sale().start();
      await guarded;
      expect(result.payment!.outcomeCertain, isFalse);
      expect(gateway.calls, 1);
      expect((await audit.readAll()).single['status'], 'uncertain');
    },
  );
}
