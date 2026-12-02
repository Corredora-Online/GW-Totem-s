import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gournet_kiosk/data/local/payment_audit_repository.dart';
import 'package:gournet_kiosk/domain/models/bci_transaction.dart';
import 'package:gournet_kiosk/services/payment/bci_certification.dart';
import 'package:gournet_kiosk/services/payment/bci_wired_payment_gateway.dart';
import 'package:gournet_kiosk/services/payment/payment_gateway.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = BciWiredPaymentGateway.channel;
  late Directory directory;
  late PaymentAuditRepository audit;
  late BciCertification certification;
  late List<Map<String, dynamic>> requests;
  late int nextTicket;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('bci-certification-');
    audit = PaymentAuditRepository(storageDirectory: () async => directory);
    requests = [];
    nextTicket = 30;
    certification = BciCertification(
      port: '',
      audit: audit,
      reserveTicket: () async => nextTicket++,
    );
  });
  tearDown(() async {
    messenger.setMockMethodCallHandler(channel, null);
    await directory.delete(recursive: true);
  });

  Future<void> seedSale(int ticket, {required bool integrationTest}) async {
    final original = await audit.begin(
      transactionId: 'test-$ticket',
      orderNumber: ticket,
      amount: 1000,
      provider: 'bci',
      bciIntegrationTest: integrationTest,
    );
    await audit.complete(
      original.entryId!,
      PaymentResult(
        approved: true,
        authorizationCode: '1796250700',
        bciTransaction: BciTransactionData(
          responseCode: -1,
          responseMessage: '',
          commerceCode: '1000829',
          terminalId: 'T1',
          serialNumber: '1853638387',
          ticket: '$ticket',
          authorizationCode: '020031',
          operationId: '17962507$ticket',
          amount: 1000,
          tip: 0,
          installments: 1,
          saleType: 'AFECTA',
          cardType: 'Crédito',
        ),
      ),
    );
  }

  test('la anulación parcial usa una venta de prueba y no se repite', () async {
    await seedSale(24, integrationTest: false);
    await seedSale(26, integrationTest: true);
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'certification');
      requests.add(
        jsonDecode((call.arguments as Map)['request']) as Map<String, dynamic>,
      );
      return {
        'code': 0,
        'delivered': true,
        'response': jsonEncode({
          'responseCode': -1,
          'commerceCode': 1000829,
          'serialNumber': '1853638387',
          'operationId': 1796250800,
          'authorizationCode': '123456',
        }),
      };
    });
    final sale = (await certification.availableSales()).single;
    expect(sale.ticket, 26);
    final result = await certification.run(
      BciCertificationAction.partialReturn,
      sale: sale,
    );
    expect(result.approved, isTrue);
    expect(requests.single['returnAmount'], 500);
    expect(requests.single['inputNumOperacion'], sale.operation);
    expect(requests.single['inputSerie'], sale.serial);
    expect(
      (await audit.readAll()).first['bciOriginalOperation'],
      sale.operation,
    );
    final duplicate = await certification.run(
      BciCertificationAction.partialReturn,
      sale: sale,
    );
    expect(duplicate.approved, isFalse);
    expect(requests, hasLength(1));
  }, skip: !bciCertificationBuild);

  test(
    'si el transporte entrega el ajuste sin respuesta, queda por conciliar',
    () async {
      await seedSale(26, integrationTest: true);
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => {'code': 7, 'delivered': true},
      );
      final sale = (await certification.availableSales()).single;
      final result = await certification.run(
        BciCertificationAction.cancellation,
        sale: sale,
      );
      expect(result.outcomeCertain, isFalse);
      expect((await audit.readAll()).first['status'], 'uncertain');
      expect(await certification.availableSales(), isEmpty);
    },
    skip: !bciCertificationBuild,
  );
}
