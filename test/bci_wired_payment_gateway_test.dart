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

const recordedUuid = 'f38e4bc9-1bb9-438d-a284-894b642cb6ab';
Map<String, dynamic> terminalGeneratedTicketResponse() => {
  ...approvedResponse(),
  'ticketValue': '18536383871796242895',
  'serialNumber': '1853638387',
  'operationId': 1796242895,
  'authorizationCode': '111902',
  'saleAmount': 1000,
  'metadata': recordedUuid,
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

  PaymentResult parseTerminalResponse(Map<String, dynamic> response) =>
      BciWiredPaymentGateway.parseSaleResponse(
        jsonEncode(response),
        amount: 1000,
        ticket: '16',
        merchantId: '1000829',
        transactionId: recordedUuid,
      );

  test('débito sin cuotas se aprueba con 0; crédito con 0 queda incierto', () {
    final debit = {
      ...terminalGeneratedTicketResponse(),
      'cardType': 1,
      'sharesNumber': 0,
    };
    final approval = parseTerminalResponse(debit);
    expect(approval.approved, isTrue);
    expect(approval.bciTransaction!.installments, 0);
    expect(approval.bciTransaction!.cardType, 'Débito');

    final credit = parseTerminalResponse({...debit, 'cardType': 0});
    expect(credit.approved, isFalse);
    expect(credit.outcomeCertain, isFalse);
  });

  test('el caso 5 valida las tres cuotas solicitadas por la caja', () async {
    final response = {
      ...approvedResponse(),
      'saleAmount': 21000,
      'sharesNumber': 3,
    };
    transport['response'] = jsonEncode(response);
    const threeInstallments = BciWiredPaymentGateway(
      merchantId: '1000829',
      installments: 3,
    );
    final result = await threeInstallments.pay(
      amount: 21000,
      transactionId: 'test-transaction',
      ticketNumber: 42,
    );
    expect(result.approved, isTrue);
    expect(result.bciTransaction!.installments, 3);
    expect(
      jsonDecode((calls.single.arguments as Map)['request'])['sharesNumber'],
      3,
    );
    transport['response'] = jsonEncode({...response, 'sharesNumber': 1});
    final mismatch = await threeInstallments.pay(
      amount: 21000,
      transactionId: 'test-transaction',
      ticketNumber: 42,
    );
    expect(mismatch.approved, isFalse);
    expect(mismatch.outcomeCertain, isFalse);
  });

  test('valida el ticket serie + operación observado conservando el ticket local y UUID exacto', () {
    final result = parseTerminalResponse(terminalGeneratedTicketResponse());
    expect(result.approved, isTrue);
    expect(result.bciTransaction!.ticket, '16');
    expect(result.bciTransaction!.posTicket, '18536383871796242895');
    expect(result.bciTransaction!.operationId, '1796242895');
    expect(result.bciTransaction!.authorizationCode, '111902');
    expect(calls, isEmpty);
  });

  for (final change in <String, dynamic>{
    'metadata': 'other-uuid',
    'ticketValue': 'arbitrary-ticket',
    'serialNumber': '9999999999',
    'operationId': 1796242896,
    'saleAmount': 1001,
    'commerceCode': 123,
    'authorizationCode': '',
  }.entries) {
    test(
      'el ticket generado no permite ignorar ${change.key} inconsistente',
      () {
        final result = parseTerminalResponse(
          terminalGeneratedTicketResponse()..[change.key] = change.value,
        );
        expect(result.approved, isFalse);
        expect(result.outcomeCertain, isFalse);
      },
    );
  }

  Map<String, dynamic> recordedEntry() => {
    'provider': 'bci',
    'status': 'uncertain',
    'transactionId': recordedUuid,
    'amount': 1000,
    'orderNumber': 16,
    'bciEvidence': {
      ...terminalGeneratedTicketResponse()
        ..remove('metadata')
        ..remove('saleBIN')
        ..remove('accountingData'),
      'metadataMatches': true,
      'metadataPresent': true,
      'mismatches': ['ticket'],
    },
  };

  test('revalida la evidencia ya guardada sin comunicación ni nuevo cobro', () {
    final result = BciWiredPaymentGateway.revalidateRecordedSale(
      recordedEntry(),
      merchantId: '1000829',
      saleType: 'AFECTA',
    );
    expect(result.approved, isTrue);
    expect(result.bciTransaction!.ticket, '16');
    expect(calls, isEmpty);
  });

  test(
    'no revalida evidencia sin prueba de UUID ni condiciones verificables',
    () {
      for (final change in <String, dynamic>{
        'metadataMatches': false,
        'metadataPresent': false,
        'mismatches': ['ticket', 'metadata'],
        'saleAmount': 2,
        'commerceCode': 2,
        'authorizationCode': '',
        'responseCode': 0,
        'saleType': 'EXENTA',
      }.entries) {
        final entry = recordedEntry();
        (entry['bciEvidence'] as Map)[change.key] = change.value;
        final result = BciWiredPaymentGateway.revalidateRecordedSale(
          entry,
          merchantId: '1000829',
          saleType: 'AFECTA',
        );
        expect(result.approved, isFalse, reason: change.key);
        expect(result.outcomeCertain, isFalse);
      }
      expect(calls, isEmpty);
    },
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
      expect(args['fields'], request);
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

  test('557 y otros códigos no verificados conservan resultado incierto aunque llegue JSON correlacionado', () async {
    for (final code in [557, 6, 51, -2]) {
      transport['response'] = jsonEncode(
        approvedResponse()
          ..['responseCode'] = code
          ..['responseMessage'] = 'Error de comunicación',
      );
      final result = await pay();
      expect(result.approved, isFalse, reason: '$code');
      expect(result.outcomeCertain, isFalse, reason: '$code');
      expect(result.bciEvidence!.toJson()['responseCode'], code);
    }
  });

  test('un rechazo 5 con monto contradictorio no permite reintentar', () async {
    transport['response'] = jsonEncode(
      approvedResponse()
        ..['responseCode'] = 5
        ..['saleAmount'] = 1,
    );
    final result = await pay();
    expect(result.approved, isFalse);
    expect(result.outcomeCertain, isFalse);
  });

  test('una correlación fallida conserva evidencia limitada sin aprobar ni guardar metadata o tarjeta', () async {
    final response = approvedResponse()
      ..['metadata'] = 'unexpected-sensitive-text'
      ..['ticketValue'] = '00042'
      ..['commerceCode'] = 999
      ..['cardNumber'] = 'not-for-storage';
    transport['response'] = jsonEncode(response);
    final result = await pay();
    expect(result.approved, isFalse);
    expect(result.outcomeCertain, isFalse);
    expect(result.bciTransaction, isNull);
    final evidence = result.bciEvidence!.toJson();
    expect(evidence['mismatches'], ['ticket', 'metadata', 'comercio']);
    expect(evidence['ticketValue'], '00042');
    expect(evidence['operationId'], '579597');
    expect(evidence['authorizationCode'], 'Q4CI7Z');
    expect(evidence['metadataPresent'], isTrue);
    expect(evidence['metadataMatches'], isFalse);
    final saved = jsonEncode(evidence);
    expect(saved, isNot(contains('unexpected-sensitive-text')));
    expect(saved, isNot(contains('not-for-storage')));
    expect(evidence.containsKey('saleBIN'), isFalse);
    expect(evidence.containsKey('accountingData'), isFalse);
  });

  test('un monto inconsistente conserva el monto recibido sin certificar aprobación', () async {
    transport['response'] = jsonEncode(
      approvedResponse()..['saleAmount'] = 1000,
    );
    final result = await pay();
    expect(result.approved, isFalse);
    expect(result.outcomeCertain, isFalse);
    expect(result.bciEvidence!.toJson()['saleAmount'], 1000);
    expect(result.bciEvidence!.toJson()['mismatches'], ['monto']);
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

  test('CONNTEST devuelve el puerto descubierto para guardarlo', () async {
    transport['response'] = jsonEncode({'responseCode': 0});
    transport['port'] = 'usb:2fb8:224e:/dev/bus/usb/001/004#2';
    final result = await gateway.checkConnection();
    expect(result.connected, isTrue);
    expect(result.port, transport['port']);
  });

  test('una respuesta financiera no confirma una prueba de conexión', () async {
    transport['response'] = jsonEncode(approvedResponse());
    expect((await gateway.checkConnection()).connected, isFalse);
    expect(calls.single.method, 'probe');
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
    await tester.pump(const Duration(seconds: 121));
    expect((await result).outcomeCertain, isFalse);
    expect(calls, hasLength(1));
    pending.complete(transport);
    await tester.pump();
  });
}
