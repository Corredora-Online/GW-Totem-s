import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gournet_kiosk/data/local/payment_audit_repository.dart';
import 'package:gournet_kiosk/domain/models/order.dart';
import 'package:gournet_kiosk/domain/models/bci_transaction.dart';
import 'package:gournet_kiosk/services/payment/payment_gateway.dart';
import 'package:gournet_kiosk/services/payment/bci_wired_payment_gateway.dart';

void main() {
  late Directory directory;
  late PaymentAuditRepository repository;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('payment-audit-test-');
    repository = PaymentAuditRepository(
      storageDirectory: () async => directory,
    );
  });

  tearDown(() async {
    if (await directory.exists()) await directory.delete(recursive: true);
  });

  test('bloquea un segundo cobro mientras el primero está activo', () async {
    final first = await repository.begin(
      transactionId: 'payment-1',
      orderNumber: 7,
      amount: 4500,
    );
    final duplicate = await repository.begin(
      transactionId: 'payment-1',
      orderNumber: 7,
      amount: 4500,
    );

    expect(first.allowed, isTrue);
    expect(duplicate.allowed, isFalse);
    expect(duplicate.message, contains('pendiente de conciliación'));
  });

  test('un 557 clasificado como rechazo en una candidata anterior bloquea hasta conciliación', () async {
    final first = await repository.begin(
      transactionId: 'old-bci',
      orderNumber: 19,
      amount: 5000,
      provider: 'bci',
    );
    await repository.complete(
      first.entryId!,
      PaymentResult(
        approved: false,
        authorizationCode: '',
        bciEvidence: BciResponseEvidence.fromResponse({
          'responseCode': 557,
        }, expectedMetadata: 'old-bci'),
      ),
    );
    final saved = (await repository.readAll()).single;
    expect(saved['status'], 'declined');
    expect(PaymentAuditRepository.isUnresolved(saved), isTrue);
    expect(
      (await repository.begin(
        transactionId: 'new-bci',
        orderNumber: 20,
        amount: 5999,
        provider: 'bci',
      )).allowed,
      isFalse,
    );
    await repository.resolveManually(first.entryId!, paymentConfirmed: false);
    expect(
      (await repository.begin(
        transactionId: 'new-bci',
        orderNumber: 20,
        amount: 5999,
        provider: 'bci',
      )).allowed,
      isTrue,
    );
  });

  test('revalidar evidencia guardada conserva el intento y bloquea un cobro duplicado', () async {
    const uuid = 'f38e4bc9-1bb9-438d-a284-894b642cb6ab';
    final first = await repository.begin(
      transactionId: uuid,
      orderNumber: 16,
      amount: 1000,
      provider: 'bci',
    );
    await repository.complete(
      first.entryId!,
      PaymentResult(
        approved: false,
        authorizationCode: '',
        outcomeCertain: false,
        bciEvidence: BciResponseEvidence.fromResponse(
          {
            'responseCode': -1,
            'ticketValue': '18536383871796242895',
            'serialNumber': '1853638387',
            'operationId': 1796242895,
            'authorizationCode': '111902',
            'saleAmount': 1000,
            'commerceCode': 1000829,
            'saleTip': 0,
            'sharesNumber': 1,
            'saleType': 'AFECTA',
            'metadata': uuid,
          },
          expectedMetadata: uuid,
          mismatches: ['ticket'],
        ),
      ),
    );
    final entry = (await repository.readAll()).single;
    final result = BciWiredPaymentGateway.revalidateRecordedSale(
      entry,
      merchantId: '1000829',
      saleType: 'AFECTA',
    );
    await repository.completeRevalidated(first.entryId!, result);
    final saved = (await repository.readAll()).single;
    expect(saved['status'], 'approved');
    expect(saved['bciRevalidatedAt'], isA<String>());
    expect(saved['manualResolution'], isNull);
    expect((saved['bci'] as Map)['ticket'], '16');
    expect((saved['bci'] as Map)['posTicket'], '18536383871796242895');
    expect(
      (await repository.begin(
        transactionId: 'another',
        orderNumber: 16,
        amount: 1000,
        provider: 'bci',
      )).allowed,
      isFalse,
    );
  });

  test(
    'persiste evidencia BCI incierta y mantiene el bloqueo financiero',
    () async {
      final entry = await repository.begin(
        transactionId: 'test-bci',
        orderNumber: 15,
        amount: 1000,
        provider: 'bci',
      );
      await repository.complete(
        entry.entryId!,
        PaymentResult(
          approved: false,
          authorizationCode: '',
          outcomeCertain: false,
          bciEvidence: BciResponseEvidence.fromResponse(
            {
              'responseCode': -1,
              'operationId': 123,
              'authorizationCode': 'ABC12',
              'saleAmount': 1000,
              'metadata': 'unexpected',
              'saleBIN': 'forbidden',
            },
            expectedMetadata: 'test-bci',
            mismatches: ['metadata'],
          ),
        ),
      );
      final saved = (await repository.readAll()).single;
      expect(saved['status'], 'uncertain');
      expect((saved['bciEvidence'] as Map)['operationId'], '123');
      expect((saved['bciEvidence'] as Map).containsKey('saleBIN'), isFalse);
      expect(
        (await repository.begin(
          transactionId: 'another',
          orderNumber: 16,
          amount: 1000,
          provider: 'bci',
        )).allowed,
        isFalse,
      );
    },
  );

  test('guarda respuesta aprobada y bloquea volver a cobrarla', () async {
    final first = await repository.begin(
      transactionId: 'payment-2',
      orderNumber: 8,
      amount: 2500,
    );
    await repository.complete(
      first.entryId!,
      const PaymentResult(
        approved: true,
        authorizationCode: '123456',
        getnetTransaction: GetnetTransactionData(
          responseCode: 0,
          responseMessage: 'Aprobado',
          commerceCode: 'COM-1',
          terminalId: 'POS-1',
          ticket: '8',
          authorizationCode: '123456',
          operationId: '42',
          amount: 2500,
          cardBrand: 'VI',
          cardType: 'DB',
          last4Digits: '6677',
          transactionDate: '2026-09-11T19:00:00',
        ),
      ),
    );

    final duplicate = await repository.begin(
      transactionId: 'different-id',
      orderNumber: 8,
      amount: 2500,
    );
    final saved = await repository.readAll();

    expect(duplicate.allowed, isFalse);
    expect(duplicate.message, contains('ya tiene un pago aprobado'));
    expect(saved.single['status'], PaymentAuditStatus.approved.name);
    expect(saved.single['paymentReference'], '123456');
    expect((saved.single['getnet'] as Map)['operationId'], '42');
    expect((saved.single['getnet'] as Map)['last4Digits'], '6677');
  });

  test('permite reintentar sólo después de un rechazo confirmado', () async {
    final first = await repository.begin(
      transactionId: 'payment-3',
      orderNumber: 9,
      amount: 3100,
    );
    await repository.complete(
      first.entryId!,
      const PaymentResult(
        approved: false,
        authorizationCode: '',
        message: 'Rechazado',
      ),
    );

    final retry = await repository.begin(
      transactionId: 'payment-3',
      orderNumber: 9,
      amount: 3100,
    );

    expect(retry.allowed, isTrue);
    expect(await repository.readAll(), hasLength(2));
  });

  test('un resultado incierto queda bloqueado para conciliación', () async {
    final first = await repository.begin(
      transactionId: 'payment-4',
      orderNumber: 10,
      amount: 6000,
    );
    await repository.complete(
      first.entryId!,
      const PaymentResult(
        approved: false,
        authorizationCode: '',
        message: 'Tiempo de espera agotado',
        outcomeCertain: false,
      ),
    );

    final retry = await repository.begin(
      transactionId: 'different-payment',
      orderNumber: 11,
      amount: 2000,
    );

    expect(retry.allowed, isFalse);
    expect((await repository.readAll()).single['status'], 'uncertain');

    await repository.resolveManually(first.entryId!, paymentConfirmed: false);
    final afterReconciliation = await repository.begin(
      transactionId: 'different-payment',
      orderNumber: 11,
      amount: 2000,
    );
    expect(afterReconciliation.allowed, isTrue);
  });
}
