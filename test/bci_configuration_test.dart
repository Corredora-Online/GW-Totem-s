import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gournet_kiosk/domain/models/device_config.dart';
import 'package:gournet_kiosk/services/payment/bci_wired_payment_gateway.dart';
import 'package:gournet_kiosk/state/app_providers.dart';
import 'package:gournet_kiosk/state/device_config_controller.dart';

void main() {
  test('configuraciones existentes conservan Getnet y los datos BCI son independientes', () {
    final old = DeviceConfig.fromJson({}, apiKey: '', adminPinHash: '');
    expect(old.paymentProvider, 'getnet_usb');
    const config = DeviceConfig(
      paymentProvider: 'bci_wired',
      bciMerchantId: '1000829',
      bciPort: 'COM8',
      bciSaleType: 'EXENTA',
      bciPrintOnPos: false,
      windowsGetnetPort: 'COM4',
    );
    final restored = DeviceConfig.fromJson(
      config.toJson(),
      apiKey: '',
      adminPinHash: '',
    );
    expect(restored.paymentProvider, 'bci_wired');
    expect(restored.bciMerchantId, '1000829');
    expect(restored.bciPort, 'COM8');
    expect(restored.bciSaleType, 'EXENTA');
    expect(restored.bciPrintOnPos, isFalse);
    expect(restored.windowsGetnetPort, 'COM4');
    expect(restored.copyWith(restaurantName: 'Local').bciMerchantId, '1000829');
  });

  test(
    'seleccionar BCI dirige el cobro a su gateway, sin fallback a Getnet',
    () {
      final container = ProviderContainer(
        overrides: [
          initialDeviceConfigProvider.overrideWithValue(
            const DeviceConfig(
              paymentProvider: 'bci_wired',
              bciMerchantId: '1000829',
              bciPort: 'COM8',
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      final gateway = container.read(paymentGatewayProvider);
      expect(gateway, isA<BciWiredPaymentGateway>());
      expect((gateway as BciWiredPaymentGateway).merchantId, '1000829');
      expect(gateway.port, 'COM8');
    },
  );
}
