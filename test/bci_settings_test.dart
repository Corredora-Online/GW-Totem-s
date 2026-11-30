import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gournet_kiosk/features/settings/bci_pos_settings.dart';
import 'package:gournet_kiosk/services/payment/bci_wired_payment_gateway.dart';

void main() {
  testWidgets(
    'configuración BCI exige MID y la prueba de conexión no envía venta',
    (tester) async {
      final merchant = TextEditingController();
      final port = TextEditingController(text: 'COM8');
      addTearDown(merchant.dispose);
      addTearDown(port.dispose);
      final form = GlobalKey<FormState>();
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(BciWiredPaymentGateway.channel, (
            call,
          ) async {
            calls.add(call);
            return {
              'code': 0,
              'response': jsonEncode({'responseCode': 0}),
            };
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(BciWiredPaymentGateway.channel, null),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Form(
              key: form,
              child: SingleChildScrollView(
                child: BciPosSettings(
                  merchantId: merchant,
                  port: port,
                  saleType: 'AFECTA',
                  printOnPos: true,
                  onSaleTypeChanged: (_) {},
                  onPrintOnPosChanged: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      expect(form.currentState!.validate(), isFalse);
      await tester.enterText(
        find.byKey(const Key('bci-merchant-id')),
        '1000829',
      );
      expect(form.currentState!.validate(), isTrue);
      await tester.ensureVisible(find.byKey(const Key('bci-probe')));
      await tester.tap(find.byKey(const Key('bci-probe')));
      await tester.pumpAndSettle();
      expect(calls, hasLength(1));
      expect(calls.single.method, 'probe');
      final request = jsonDecode(
        (calls.single.arguments as Map)['request'] as String,
      ) as Map;
      expect(request['transactionType'], 'CONNTEST');
      expect(request.containsKey('saleAmount'), isFalse);
      expect(find.textContaining('No se envió una venta'), findsOneWidget);
    },
  );
}
