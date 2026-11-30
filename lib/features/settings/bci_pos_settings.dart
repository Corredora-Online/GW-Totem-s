import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../services/payment/bci_wired_payment_gateway.dart';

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

  Future<void> _findPorts() async {
    setState(() => _busy = true);
    try {
      final ports = await BciWiredPaymentGateway.channel
          .invokeListMethod<String>('listPorts');
      if (mounted) {
        setState(() {
          _ports = ports ?? const [];
          _status = _ports.isEmpty
              ? 'No se detectaron puertos seriales BCI compatibles.'
              : 'Selecciona el puerto del POS BCI de la lista detectada.';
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
        decoration: const InputDecoration(
          labelText: 'Puerto serial del POS BCI',
          hintText: 'Vacío: puerto configurado por el SDK BCI',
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
      if (_status != null)
        Padding(padding: const EdgeInsets.only(top: 12), child: Text(_status!)),
      const SizedBox(height: 10),
      const Text(
        'La prueba no inicia una venta. Guarda después de configurar el POS.',
      ),
    ],
  );
}
