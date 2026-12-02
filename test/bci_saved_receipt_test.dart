import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gournet_kiosk/domain/models/bci_transaction.dart';
import 'package:gournet_kiosk/features/settings/bci_sale_test_dialog.dart';
import 'package:gournet_kiosk/services/payment/bci_integration_sale.dart';
import 'package:gournet_kiosk/services/payment/bci_wired_payment_gateway.dart';
import 'package:gournet_kiosk/services/payment/payment_gateway.dart';

void main() {
  testWidgets(
    'el comprobante revalidado imprime operación y autorización sin otra venta',
    (tester) async {
      final financialCalls = <MethodCall>[];
      final printCalls = <MethodCall>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(BciWiredPaymentGateway.channel, (
        call,
      ) async {
        financialCalls.add(call);
        return null;
      });
      const printer = MethodChannel('cl.gournet.kiosk/printer');
      messenger.setMockMethodCallHandler(printer, (call) async {
        printCalls.add(call);
        return {'success': true};
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(
          BciWiredPaymentGateway.channel,
          null,
        );
        messenger.setMockMethodCallHandler(printer, null);
      });
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            home: BciSaleTestDialog(
              gateway: BciWiredPaymentGateway(merchantId: '1000829'),
              initialResult: BciIntegrationSaleResult(
                ticket: 16,
                payment: PaymentResult(
                  approved: true,
                  authorizationCode: '1796242895',
                  bciTransaction: BciTransactionData(
                    responseCode: -1,
                    responseMessage: '',
                    commerceCode: '1000829',
                    terminalId: '',
                    serialNumber: '1853638387',
                    ticket: '16',
                    posTicket: '18536383871796242895',
                    operationId: '1796242895',
                    authorizationCode: '111902',
                    amount: 1000,
                    tip: 0,
                    installments: 1,
                    saleType: 'AFECTA',
                    cardType: 'No informado',
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('VENTA APROBADA'), findsOneWidget);
      expect(find.text(r'Enviar venta de $1.000'), findsNothing);
      await tester.tap(find.text('Imprimir comprobante en tótem'));
      await tester.pumpAndSettle();
      expect(financialCalls, isEmpty);
      expect(printCalls, hasLength(1));
      final body = (printCalls.single.arguments as Map)['body'] as String;
      expect(body, matches(RegExp(r'Operacion\s+1796242895')));
      expect(body, matches(RegExp(r'Autorizacion\s+111902')));
      expect(body, contains('18536383871796242895'));
      expect(body, contains('PRUEBA INTEGRACION BCI'));
    },
  );
}
