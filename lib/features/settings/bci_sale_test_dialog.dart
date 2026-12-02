import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/models/cart_item.dart';
import '../../domain/models/order.dart';
import '../../domain/models/product.dart';
import '../../core/formatting/money.dart';
import '../../services/payment/bci_integration_sale.dart';
import '../../services/payment/bci_wired_payment_gateway.dart';
import '../../services/printer/sunmi_printer_service.dart';
import '../../services/updates/release_updater.dart';
import '../../state/app_providers.dart';
import '../../state/device_config_controller.dart';

class BciSaleTestDialog extends ConsumerStatefulWidget {
  const BciSaleTestDialog({
    super.key,
    required this.gateway,
    this.initialResult,
    this.amount = 1000,
  });
  final BciWiredPaymentGateway gateway;
  final int amount;
  final BciIntegrationSaleResult? initialResult;

  @override
  ConsumerState<BciSaleTestDialog> createState() => _BciSaleTestDialogState();
}

class _BciSaleTestDialogState extends ConsumerState<BciSaleTestDialog> {
  late final BciIntegrationSale _sale;
  bool _busy = false;
  bool _started = false;
  bool _printing = false;
  bool _printed = false;
  BciIntegrationSaleResult? _result;
  String? _printMessage;

  @override
  void initState() {
    super.initState();
    _result = widget.initialResult;
    _started = widget.initialResult != null;
    _sale = BciIntegrationSale(
      gateway: widget.gateway,
      audit: ref.read(paymentAuditRepositoryProvider),
      reserveTicket: ref.read(deviceConfigProvider.notifier).reserveOrderNumber,
      amount: widget.amount,
    );
  }

  Future<void> _start() async {
    if (!AppRelease.isTestBuild || _started) return;
    setState(() {
      _started = true;
      _busy = true;
    });
    final result = await _sale.start();
    if (mounted) {
      setState(() {
        _result = result;
        _busy = false;
      });
    }
  }

  Future<void> _print() async {
    final result = _result;
    final transaction = result?.payment?.bciTransaction;
    if (transaction == null ||
        result?.ticket == null ||
        _printing ||
        _printed) {
      return;
    }
    setState(() => _printing = true);
    final order = Order(
      uuid: 'bci-integration-test-${result!.ticket}',
      number: result.ticket!,
      type: OrderType.takeAway,
      items: [
        CartItem(
          id: 'bci-integration-test',
          product: Product(
            id: 'bci-integration-test',
            sku: 'BCI-TEST',
            name: 'PRUEBA INTEGRACION BCI',
            description: '',
            price: transaction.amount,
            categoryId: 'test',
            image: '',
            available: true,
            tags: [],
            modifierGroups: [],
          ),
          quantity: 1,
          modifiers: [],
        ),
      ],
      paymentStatus: PaymentStatus.approved,
      dteStatus: DteStatus.pending,
      syncStatus: SyncStatus.pending,
      createdAt: DateTime.now(),
      paymentReference: transaction.operationId,
      bciTransaction: transaction,
    );
    final config = ref.read(deviceConfigProvider);
    final printed = await SunmiPrinterService(
      restaurantName: 'PRUEBA INTEGRACION BCI',
      windowsPrinterName: config.windowsPrinterName,
      windowsWideReceipts: config.windowsWideReceipts,
    ).print(order);
    if (mounted) {
      setState(() {
        _printing = false;
        _printed = printed.success;
        _printMessage = printed.success
            ? 'Comprobante enviado a la impresora del tótem.'
            : printed.message ?? 'No se pudo imprimir.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final result = _result;
    final payment = result?.payment;
    final transaction = payment?.bciTransaction;
    return PopScope(
      canPop: !_busy && !_printing,
      child: AlertDialog(
        title: Text('Prueba BCI · ${formatClp(widget.amount)}'),
        content: SizedBox(
          width: 560,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'MID: ${widget.gateway.merchantId} · ${widget.gateway.saleType}',
                ),
                Text(
                  'Venta en POS de integración, propina \$0 y '
                  '${widget.gateway.installments == 1 ? 'una cuota' : 'tres cuotas'}. '
                  'Registra el intento sin cambiar el catálogo ni enviar un pedido al restaurante.',
                ),
                const SizedBox(height: 16),
                if (!_started)
                  Text(
                    'Ten la tarjeta preparada. Al pulsar Enviar, '
                    'el tótem verificará la conexión y enviará una venta de ${formatClp(widget.amount)}.',
                  ),
                if (_busy) ...[
                  const LinearProgressIndicator(),
                  const Text(
                    'Esperando al POS BCI. Opera la tarjeta cuando el terminal lo indique. '
                    'Para cancelar, usa el POS y espera el resultado.',
                  ),
                ],
                if (result?.ticket != null) Text('Ticket: ${result!.ticket}'),
                if (payment != null)
                  Text(
                    payment.approved
                        ? 'VENTA APROBADA'
                        : payment.outcomeCertain
                        ? 'Venta no aprobada'
                        : 'RESULTADO INCIERTO: no repitas el cobro',
                  ),
                if (payment?.message != null) Text(payment!.message!),
                if (payment?.bciEvidence != null && !payment!.approved) ...[
                  const Text('Datos de respuesta del POS:'),
                  for (final field in payment.bciEvidence!.toJson().entries)
                    Text('${field.key}: ${field.value}'),
                ],
                if (transaction != null) ...[
                  Text('Monto: \$${transaction.amount}'),
                  Text('Cuotas: ${transaction.installments}'),
                  Text('Tipo de tarjeta: ${transaction.cardType}'),
                  Text('Operación: ${transaction.operationId}'),
                  Text('Autorización: ${transaction.authorizationCode}'),
                  Text('Comercio: ${transaction.commerceCode}'),
                  if (transaction.posTicket.isNotEmpty)
                    Text('Ticket POS: ${transaction.posTicket}'),
                ],
                if (result?.message != null) Text(result!.message!),
                if (_printMessage != null) Text(_printMessage!),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: _busy || _printing
                ? null
                : () => Navigator.of(context).pop(),
            child: const Text('Cerrar'),
          ),
          if (transaction != null)
            OutlinedButton(
              onPressed: _printing || _printed ? null : _print,
              child: const Text('Imprimir comprobante en tótem'),
            ),
          if (!_started && AppRelease.isTestBuild)
            FilledButton(
              onPressed: _start,
              child: Text('Enviar venta de ${formatClp(widget.amount)}'),
            ),
        ],
      ),
    );
  }
}
