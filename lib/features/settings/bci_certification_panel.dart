import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/formatting/money.dart';
import '../../services/payment/bci_certification.dart';
import '../../state/app_providers.dart';
import '../../state/device_config_controller.dart';

class BciCertificationPanel extends ConsumerStatefulWidget {
  const BciCertificationPanel({
    super.key,
    required this.merchantId,
    required this.port,
  });

  final TextEditingController merchantId;
  final TextEditingController port;

  @override
  ConsumerState<BciCertificationPanel> createState() =>
      _BciCertificationPanelState();
}

class _BciCertificationPanelState extends ConsumerState<BciCertificationPanel> {
  bool _busy = false;
  String? _status;

  Future<void> _run(BciCertificationAction action) async {
    if (_busy) return;
    if (widget.merchantId.text.trim() != BciCertification.merchantId) {
      setState(() => _status = 'Usa el MID del ambiente de certificación.');
      return;
    }
    setState(() {
      _busy = true;
      _status = null;
    });
    try {
      final service = BciCertification(
        port: widget.port.text.trim(),
        audit: ref.read(paymentAuditRepositoryProvider),
        reserveTicket: ref
            .read(deviceConfigProvider.notifier)
            .reserveOrderNumber,
      );
      BciCertificationSale? sale;
      if (action.adjustsSale) {
        final sales = (await service.availableSales())
            .where(
              (sale) =>
                  action != BciCertificationAction.cancellation || sale.isToday,
            )
            .toList();
        if (!mounted) return;
        if (sales.isEmpty) {
          setState(
            () => _status =
                'No hay ventas de integración aptas para ${action.label.toLowerCase()}.',
          );
          return;
        }
        sale = await showDialog<BciCertificationSale>(
          context: context,
          builder: (context) => SimpleDialog(
            title: Text(action.label),
            children: [
              for (final candidate in sales)
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(context, candidate),
                  child: Text(
                    'Ticket ${candidate.ticket} · ${formatClp(candidate.amount)} · ${candidate.operation}',
                  ),
                ),
            ],
          ),
        );
        if (!mounted || sale == null) return;
      }
      final target = sale == null
          ? ''
          : '\nOperación ${sale.operation} · ticket ${sale.ticket} · '
                '${formatClp(action == BciCertificationAction.partialReturn ? sale.amount ~/ 2 : sale.amount)}';
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(action.label),
          content: Text('Terminal BCI de certificación.$target'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Volver'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Enviar una vez'),
            ),
          ],
        ),
      );
      if (!mounted || confirmed != true) return;
      final result = await service.run(action, sale: sale);
      if (mounted) setState(() => _status = result.message);
    } catch (_) {
      if (mounted) {
        setState(
          () => _status = 'No se pudo cerrar el registro. Revisa la auditoría y el POS antes de repetir.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const Text('Operaciones de certificación BCI'),
      Wrap(
        spacing: 8,
        children: [
          for (final action in BciCertificationAction.values)
            OutlinedButton(
              onPressed: _busy ? null : () => _run(action),
              child: Text(action.label),
            ),
        ],
      ),
      if (_busy) const LinearProgressIndicator(),
      if (_status != null) Text(_status!),
    ],
  );
}
