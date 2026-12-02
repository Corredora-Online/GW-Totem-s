import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gournet_kiosk/data/local/payment_audit_repository.dart';
import 'package:gournet_kiosk/data/mock/mock_config_repository.dart';
import 'package:gournet_kiosk/data/mock/mock_order_repository.dart';
import 'package:gournet_kiosk/data/remote/gournet_order_repository.dart';
import 'package:gournet_kiosk/domain/models/cart_item.dart';
import 'package:gournet_kiosk/domain/models/device_config.dart';
import 'package:gournet_kiosk/domain/models/product.dart';
import 'package:gournet_kiosk/services/payment/bci_wired_payment_gateway.dart';
import 'package:gournet_kiosk/services/printer/sunmi_printer_service.dart';
import 'package:gournet_kiosk/state/app_providers.dart';
import 'package:gournet_kiosk/state/cart/cart_controller.dart';
import 'package:gournet_kiosk/state/checkout/checkout_controller.dart';
import 'package:gournet_kiosk/state/device_config_controller.dart';

const _product = Product(
  id: '106',
  sku: 'BCI-TEST',
  name: 'Producto de prueba',
  description: '',
  price: 8990,
  categoryId: 'pruebas',
  image: '',
  available: true,
  tags: [],
  modifierGroups: [],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late PaymentAuditRepository audit;
  late ProviderContainer container;
  late MockOrderRepository orders;
  var nativeSales = 0;
  var mismatch = false;
  const printerChannel = MethodChannel('cl.gournet.kiosk/printer');

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('bci-order-test-');
    audit = PaymentAuditRepository(storageDirectory: () async => directory);
    orders = MockOrderRepository();
    nativeSales = 0;
    mismatch = false;
    const config = DeviceConfig(
      paymentProvider: 'bci_wired',
      bciMerchantId: '1000829',
    );
    container = ProviderContainer(
      overrides: [
        initialDeviceConfigProvider.overrideWithValue(config),
        configRepositoryProvider.overrideWithValue(MockConfigRepository()),
        orderRepositoryProvider.overrideWithValue(orders),
        paymentAuditRepositoryProvider.overrideWithValue(audit),
      ],
    );
    container
        .read(cartProvider.notifier)
        .add(
          const CartItem(
            id: 'line-1',
            product: _product,
            quantity: 1,
            modifiers: [],
          ),
        );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(BciWiredPaymentGateway.channel, (call) async {
          expect(call.method, 'sale');
          nativeSales++;
          final request =
              jsonDecode((call.arguments as Map)['request'] as String) as Map;
          return {
            'code': 0,
            'delivered': true,
            'response': jsonEncode({
              'responseCode': -1,
              'responseMessage': 'Aprobado',
              'commerceCode': 1000829,
              'ticketValue': request['ticketValue'],
              'saleAmount': mismatch ? 1 : request['saleAmount'],
              'saleTip': 0,
              'sharesNumber': 1,
              'saleType': 'AFECTA',
              'authorizationCode': 'Q4CI7Z',
              'operationId': 579597,
              'serialNumber': 'BCI-123',
              'tid': 'TID123',
              'cardType': '1',
              'metadata': request['metadata'],
              'saleBIN': '540477',
            }),
          };
        });
  });

  tearDown(() async {
    container.dispose();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(BciWiredPaymentGateway.channel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(printerChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('cl.gournet.kiosk/getnet'),
          null,
        );
    await directory.delete(recursive: true);
  });

  test('el pedido conserva BCI en auditoría, API y comprobante sin etiquetarlo Getnet', () async {
    await container.read(checkoutProvider.notifier).start();
    expect(container.read(checkoutProvider).stage, CheckoutStage.approved);
    expect(orders.orders, hasLength(1));
    final order = orders.orders.single;
    expect(order.bciTransaction!.operationId, '579597');
    expect(order.copyWith().bciTransaction!.authorizationCode, 'Q4CI7Z');
    expect(order.getnetTransaction, isNull);
    final entries = await audit.readAll();
    expect(entries.single['provider'], 'bci');
    expect(entries.single['status'], 'approved');
    expect((entries.single['bci'] as Map)['operationId'], '579597');
    expect(entries.single.containsKey('getnet'), isFalse);
    expect(jsonEncode(entries), isNot(contains('540477')));

    final api = GournetOrderRepository();
    addTearDown(api.dispose);
    final payload = api.buildPayload(order);
    expect(payload['pago_referencia'], '579597');
    expect(payload['nota_interna'], contains('BCI Pagos'));
    expect(payload['nota_interna'], isNot(contains('Getnet')));

    Map? printed;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(printerChannel, (call) async {
          printed = call.arguments as Map;
          return {'success': true};
        });
    expect((await const SunmiPrinterService().print(order)).success, isTrue);
    expect(printed!['body'], contains('PAGO BCI PAGOS APROBADO'));
    expect(printed!['body'], contains('Q4CI7Z'));
    expect(printed!['body'], matches(RegExp(r'Operacion\s+579597')));
    expect(printed!['body'], matches(RegExp(r'Autorizacion\s+Q4CI7Z')));
    expect(printed!['body'], isNot(contains('GETNET')));

    await container.read(checkoutProvider.notifier).start();
    expect(nativeSales, 1);
    final duplicate = await audit.begin(
      transactionId: 'duplicate',
      orderNumber: order.number,
      amount: order.total,
      provider: 'bci',
    );
    expect(duplicate.allowed, isFalse);
  });

  test('una aprobación con monto diferente bloquea reintento y creación del pedido', () async {
    mismatch = true;
    await container.read(checkoutProvider.notifier).start();
    expect(container.read(checkoutProvider).stage, CheckoutStage.uncertain);
    expect(orders.orders, isEmpty);
    expect((await audit.readAll()).single['status'], 'uncertain');
    await container.read(checkoutProvider.notifier).start();
    expect(nativeSales, 1);
  });

  test('cambiar proveedor no desvía la cancelación ni la auditoría de una venta activa', () async {
    final started = Completer<Map>();
    final response = Completer<Map<String, dynamic>>();
    var getnetCalls = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(BciWiredPaymentGateway.channel, (call) async {
          final request =
              jsonDecode((call.arguments as Map)['request'] as String) as Map;
          started.complete(request);
          return response.future;
        });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('cl.gournet.kiosk/getnet'),
          (call) async {
            getnetCalls++;
            return {'accepted': true};
          },
        );
    final sale = container.read(checkoutProvider.notifier).start();
    final request = await started.future;
    await container
        .read(deviceConfigProvider.notifier)
        .replace(
          container
              .read(deviceConfigProvider)
              .copyWith(paymentProvider: 'getnet_usb'),
        );
    expect(
      await container.read(checkoutProvider.notifier).cancelPayment(),
      isFalse,
    );
    expect(getnetCalls, 0);
    response.complete({
      'code': 0,
      'delivered': true,
      'response': jsonEncode({
        'responseCode': -1,
        'commerceCode': 1000829,
        'ticketValue': request['ticketValue'],
        'metadata': request['metadata'],
        'saleAmount': request['saleAmount'],
        'saleTip': 0,
        'sharesNumber': 1,
        'saleType': 'AFECTA',
        'authorizationCode': 'AUTH',
        'operationId': 123,
      }),
    });
    await sale;
    expect(orders.orders.single.bciTransaction, isNotNull);
    expect((await audit.readAll()).single['provider'], 'bci');
  });

  test('un pedido gratuito con BCI seleccionado omite el POS y la auditoría de cobro', () async {
    container.read(cartProvider.notifier).clear();
    container
        .read(cartProvider.notifier)
        .add(
          const CartItem(
            id: 'free',
            quantity: 1,
            modifiers: [],
            product: Product(
              id: 'free',
              sku: 'FREE',
              name: 'Gratis',
              description: '',
              price: 0,
              categoryId: 'test',
              image: '',
              available: true,
              tags: [],
              modifierGroups: [],
            ),
          ),
        );
    await container.read(checkoutProvider.notifier).start();
    expect(orders.orders.single.total, 0);
    expect(nativeSales, 0);
    expect(await audit.readAll(), isEmpty);
  });
}
