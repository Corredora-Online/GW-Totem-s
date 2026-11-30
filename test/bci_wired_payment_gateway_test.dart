import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gournet_kiosk/services/payment/bci_wired_payment_gateway.dart';
import 'package:gournet_kiosk/services/payment/payment_gateway.dart';

Map<String, dynamic> approvedResponse() => {
  'responseCode': -1,
  'responseMessage': 'Transacción aprobada',
  'commerceCode': 1000829,
  'ticketValue': '42',
  'authorizationCode': 'Q4CI7Z',
  'operationId': 579597,
  'saleAmount': 8990,
  'sharesNumber': 1,
  'saleTip': 0,
  'serialNumber': 'BCI-123',
  'tid': 'TID123',
  'cardType': '1',
  'saleType': 'AFECTA',
  'metadata': 'test-transaction',
  'saleBIN': '540477',
  'accountingData': 'not-for-storage',
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = BciWiredPaymentGateway.channel;
  const gateway = BciWiredPaymentGateway(merchantId: '1000829', port: 'COM8');
  late List<MethodCall> calls;
  late Map<String, dynamic> transport;
  setUp(() {
    calls = [];
    transport = {
      'code': 0,
      'delivered': true,
      'response': jsonEncode(approvedResponse()),
    };
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return transport;
        });
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  Future<PaymentResult> pay() => gateway.pay(
    amount: 8990,
    transactionId: 'test-transaction',
    ticketNumber: 42,
  );

  test(
    'envía la venta por el canal BCI con monto, MID, ticket y sin propina',
    () async {
      final result = await pay();
      expect(result.approved, isTrue);
      expect(calls, hasLength(1));
      expect(calls.single.method, 'sale');
      final args = calls.single.arguments as Map;
      expect(args['port'], 'COM8');
      final request = jsonDecode(args['request'] as String) as Map;
      expect(request, {
        'transactionType': 'SALE',
        'mid': '1000829',
        'saleAmount': 8990,
        'ticketValue': '42',
        'printOnPos': true,
        'saleType': 'AFECTA',
        'saleTip': 0,
        'sharesNumber': 1,
        'metadata': 'test-transaction',
      });
      expect(result.getnetTransaction, isNull);
      expect(result.bciTransaction!.authorizationCode, 'Q4CI7Z');
      expect(result.bciTransaction!.operationId, '579597');
      final saved = result.bciTransaction!.toJson();
      expect(saved['cardType'], 'Débito');
      expect(saved.containsKey('saleBIN'), isFalse);
      expect(saved.containsKey('accountingData'), isFalse);
    },
  );

  for (final change in <String, dynamic>{
    'saleAmount': 1,
    'ticketValue': '43',
    'commerceCode': 123,
    'metadata': 'another-transaction',
    'authorizationCode': '',
    'operationId': '',
    'saleTip': 1000,
    'sharesNumber': 3,
    'saleType': 'EXENTA',
  }.entries) {
    test(
      'una aprobación con ${change.key} diferente exige conciliación',
      () async {
        final response = approvedResponse()..[change.key] = change.value;
        transport['response'] = jsonEncode(response);
        final result = await pay();
        expect(result.approved, isFalse);
        expect(result.outcomeCertain, isFalse);
        expect(calls, hasLength(1));
      },
    );
  }

  test('un rechazo correlacionado es definitivo y no se confunde con aprobación -1', () async {
    final response = approvedResponse()..['responseCode'] = 5;
    transport['response'] = jsonEncode(response);
    final result = await pay();
    expect(result.approved, isFalse);
    expect(result.outcomeCertain, isTrue);
  });

  test('la respuesta 0 de CONNTEST no aprueba una venta', () async {
    transport['response'] = jsonEncode({
      'responseCode': 0,
      'responseMessage': 'OK',
    });
    final result = await pay();
    expect(result.approved, isFalse);
    expect(result.outcomeCertain, isFalse);
  });

  test('JSON truncado o falta de código deja el cobro incierto', () async {
    for (final raw in ['{"responseCode":', '{}', '[]']) {
      transport['response'] = raw;
      final result = await pay();
      expect(result.approved, isFalse);
      expect(result.outcomeCertain, isFalse);
    }
  });

  test('sin envío confirmado permite corregir conexión; timeout enviado bloquea reintento', () async {
    transport = {'code': 2, 'delivered': false, 'message': 'Puerto no abierto'};
    expect((await pay()).outcomeCertain, isTrue);
    transport = {'code': 6, 'delivered': true, 'message': 'Timeout'};
    expect((await pay()).outcomeCertain, isFalse);
    expect(calls, hasLength(2));
  });

  test('sin MID no se llama al transporte', () async {
    final result = await const BciWiredPaymentGateway(merchantId: '')
        .pay(amount: 8990, transactionId: 'id', ticketNumber: 42);
    expect(result.approved, isFalse);
    expect(result.outcomeCertain, isTrue);
    expect(calls, isEmpty);
  });

  test('SDK ausente informa que no hubo cobro', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    final result = await pay();
    expect(result.approved, isFalse);
    expect(result.outcomeCertain, isTrue);
    expect(result.message, contains('No se envió ningún cobro'));
  });

  test('la prueba de conexión envía CONNTEST y nunca SALE', () async {
    transport['response'] = jsonEncode({'responseCode': 0});
    final result = await gateway.checkConnection();
    expect(result.connected, isTrue);
    expect(calls.single.method, 'probe');
    final request =
        jsonDecode((calls.single.arguments as Map)['request'] as String) as Map;
    expect(request['transactionType'], 'CONNTEST');
    expect(request.containsKey('saleAmount'), isFalse);
  });

  test('cancelar no envía CANCELLATION ni una anulación financiera', () async {
    final result = await gateway.cancelActivePayment();
    expect(result.accepted, isFalse);
    expect(calls, isEmpty);
  });

  test(
    'una respuesta nativa de tipo incorrecto deja el resultado incierto',
    () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            channel,
            (call) async => 'invalid transport',
          );
      final result = await pay();
      expect(result.approved, isFalse);
      expect(result.outcomeCertain, isFalse);
    },
  );

  testWidgets('el timeout no reenvía la venta y conserva resultado incierto', (
    tester,
  ) async {
    final pending = Completer<Object?>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) {
          calls.add(call);
          return pending.future;
        });
    final result = pay();
    await tester.pump();
    await tester.pump(const Duration(seconds: 91));
    expect((await result).outcomeCertain, isFalse);
    expect(calls, hasLength(1));
    pending.complete(transport);
    await tester.pump();
  });
}
