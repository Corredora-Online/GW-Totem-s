import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../services/payment/bci_certification.dart';
import '../../services/payment/bci_wired_payment_gateway.dart';
import 'bci_certification_panel.dart';
import '../../services/updates/release_updater.dart';
import 'bci_sale_test_dialog.dart';
import '../../core/formatting/money.dart';

class BciPosSettings extends StatefulWidget {
  const BciPosSettings({
    super.key,
    required this.merchantId,
    required this.port,
    required this.saleType,
    required this.printOnPos,
    required this.onSaleTypeChanged,
    required this.onPrintOnPosChanged,
  });
  final TextEditingController merchantId;
  final TextEditingController port;
  final String saleType;
  final bool printOnPos;
  final ValueChanged<String> onSaleTypeChanged;
  final ValueChanged<bool> onPrintOnPosChanged;

  @override
  State<BciPosSettings> createState() => _BciPosSettingsState();
}

class _BciPosSettingsState extends State<BciPosSettings> {
  bool _busy = false;
  String? _status;
  List<String> _ports = const [];
  int _testAmount = 1000;

  Future<void> _findPorts() async {
    setState(() => _busy = true);
    try {
      final ports = await BciWiredPaymentGateway.channel
          .invokeListMethod<String>('listPorts')
          .timeout(const Duration(seconds: 10));
      if (mounted) {
        setState(() {
          _ports = ports ?? const [];
          _status = _ports.isEmpty
              ? 'No se detectaron puertos seriales. Revisa la conexión del POS.'
              : 'Selecciona el puerto de tu POS o deja el campo vacío para detección automática.';
        });
      }
    } on MissingPluginException {
      if (mounted) {
        setState(
          () => _status = 'El transporte serial BCI aún no está instalado.',
        );
      }
    } on PlatformException catch (error) {
      if (mounted) {
        setState(
          () =>
              _status = error.message ?? 'No se pudieron enumerar los puertos.',
        );
      }
    } catch (_) {
      if (mounted) {
        setState(() => _status = 'No se pudieron leer los puertos seriales.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _probe() async {
    setState(() => _busy = true);
    final result = await BciWiredPaymentGateway(
      merchantId: widget.merchantId.text.trim(),
      port: widget.port.text.trim(),
      saleType: widget.saleType,
      printOnPos: widget.printOnPos,
    ).checkConnection();
    if (mounted) {
      setState(() {
        _busy = false;
        _status = result.message;
        final detectedPort = result.port;
        if (result.connected &&
            detectedPort != null &&
            detectedPort.isNotEmpty) {
          if (Platform.isWindows) {
            _status = '${result.message} Puerto $detectedPort.';
          } else {
            widget.port.text = detectedPort;
          }
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      TextFormField(
        key: const Key('bci-merchant-id'),
        controller: widget.merchantId,
        enabled: !_busy,
        decoration: const InputDecoration(
          labelText: 'MID / código de comercio BCI',
        ),
        validator: (value) => value == null || value.trim().isEmpty
            ? 'Ingresa el MID entregado por BCI Pagos.'
            : null,
      ),
      const SizedBox(height: 14),
      TextFormField(
        key: const Key('bci-port'),
        controller: widget.port,
        enabled: !_busy,
        decoration: InputDecoration(
          labelText: Platform.isWindows
              ? 'Puerto COM del POS BCI'
              : 'Puerto serial del POS BCI',
          hintText: Platform.isWindows
              ? 'COM del POS, o vacío para detección automática'
              : 'Vacío para buscar con CONNTEST',
        ),
      ),
      const SizedBox(height: 10),
      if (_ports.isNotEmpty) ...[
        DropdownButtonFormField<String>(
          key: ValueKey(_ports.join('|')),
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Puertos detectados'),
          items: _ports
              .map((port) => DropdownMenuItem(value: port, child: Text(port)))
              .toList(),
          onChanged: _busy ? null : (port) => widget.port.text = port ?? '',
        ),
        const SizedBox(height: 14),
      ],
      DropdownButtonFormField<String>(
        initialValue: widget.saleType,
        decoration: const InputDecoration(labelText: 'Tipo de venta BCI'),
        items: const [
          DropdownMenuItem(value: 'AFECTA', child: Text('Afecta')),
          DropdownMenuItem(value: 'EXENTA', child: Text('Exenta')),
        ],
        onChanged: (value) {
          if (value != null) widget.onSaleTypeChanged(value);
        },
      ),
      SwitchListTile.adaptive(
        title: const Text('Imprimir voucher en el POS BCI'),
        value: widget.printOnPos,
        onChanged: widget.onPrintOnPosChanged,
      ),
      Wrap(
        spacing: 12,
        runSpacing: 10,
        children: [
          OutlinedButton.icon(
            onPressed: _busy ? null : _findPorts,
            icon: const Icon(Icons.usb_rounded),
            label: const Text('Buscar puertos'),
          ),
          OutlinedButton.icon(
            key: const Key('bci-probe'),
            onPressed: _busy ? null : _probe,
            icon: const Icon(Icons.cable_rounded),
            label: const Text('Probar conexión sin cobro'),
          ),
        ],
      ),
      if (_busy) const LinearProgressIndicator(),
      if (AppRelease.isTestBuild)
        DropdownButtonFormField<int>(
          initialValue: _testAmount,
          decoration: const InputDecoration(
            labelText: 'Escenario de integración BCI',
          ),
          items: [
            const DropdownMenuItem(
              value: 1000,
              child: Text(r'$1.000 · aprobación / cancelación manual'),
            ),
            const DropdownMenuItem(
              value: 1500,
              child: Text(r'$1.500 · rechazo por tarjeta bloqueada'),
            ),
            const DropdownMenuItem(
              value: 1888,
              child: Text(r'$1.888 · rechazo por tarjeta bloqueada'),
            ),
            const DropdownMenuItem(
              value: 5000,
              child: Text(r'$5.000 · rechazo con reversa forzada'),
            ),
            const DropdownMenuItem(
              value: 5999,
              child: Text(r'$5.999 · timeout forzado'),
            ),
            if (bciCertificationBuild && Platform.isAndroid)
              const DropdownMenuItem(
                value: 21000,
                child: Text(r'$21.000 · crédito en 3 cuotas (caso 5)'),
              ),
            const DropdownMenuItem(
              value: 100000,
              child: Text(r'$100.000 · monto de prueba'),
            ),
          ],
          onChanged: _busy
              ? null
              : (value) {
                  if (value != null) setState(() => _testAmount = value);
                },
        ),
      if (AppRelease.isTestBuild)
        OutlinedButton.icon(
          key: const Key('bci-test-sale'),
          icon: const Icon(Icons.point_of_sale),
          label: Text('Venta de integración · ${formatClp(_testAmount)}'),
          onPressed: _busy
              ? null
              : () {
                  if (!RegExp(r'^[0-9]+$')
                      .hasMatch(widget.merchantId.text.trim())) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text(
                          'Ingresa el MID del POS de integración antes de probar una venta.',
                        ),
                      ),
                    );
                    return;
                  }
                  showDialog<void>(
                    context: context,
                    barrierDismissible: false,
                    builder: (_) => BciSaleTestDialog(
                      amount: _testAmount,
                      gateway: BciWiredPaymentGateway(
                        merchantId: widget.merchantId.text.trim(),
                        port: widget.port.text.trim(),
                        saleType: widget.saleType,
                        printOnPos: widget.printOnPos,
                        installments: _testAmount == 21000 ? 3 : 1,
                      ),
                    ),
                  );
                },
        ),
      if (AppRelease.isTestBuild && bciCertificationBuild && Platform.isAndroid)
        BciCertificationPanel(merchantId: widget.merchantId, port: widget.port),
      if (_status != null)
        Padding(padding: const EdgeInsets.only(top: 12), child: Text(_status!)),
      const SizedBox(height: 10),
      const Text(
        'La prueba no inicia una venta. Guarda después de configurar el POS.',
      ),
    ],
  );
}
