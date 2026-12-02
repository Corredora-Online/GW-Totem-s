import 'package:flutter/services.dart';

import '../../core/formatting/money.dart';
import '../../domain/models/order.dart';
import 'printer_service.dart';

class SunmiPrinterService implements PrinterService {
  const SunmiPrinterService({
    this.restaurantName = 'GOUR-NET',
    this.windowsPrinterName = '',
    this.windowsWideReceipts = false,
  });

  final String restaurantName;
  final String windowsPrinterName;
  final bool windowsWideReceipts;

  static const _channel = MethodChannel('cl.gournet.kiosk/printer');

  @override
  Future<PrintResult> print(Order order) async {
    try {
      final response = await _channel.invokeMapMethod<String, dynamic>(
        'printReceipt',
        {
          'header': restaurantName,
          'printerName': windowsPrinterName,
          'windowsWideReceipts': windowsWideReceipts,
          'orderNumber': order.number.toString(),
          'body': _buildBody(order, 42),
          'body48': _buildBody(order, 48),
          'footer':
              'NO VALIDO COMO DOCUMENTO TRIBUTARIO\nGracias por tu compra',
        },
      );
      return PrintResult(
        success: response?['success'] == true,
        message: response?['message'] as String?,
      );
    } on MissingPluginException {
      return const PrintResult(
        success: false,
        message: 'Servicio de impresión no disponible en esta plataforma',
      );
    } on PlatformException catch (error) {
      return PrintResult(success: false, message: error.message);
    }
  }

  String _buildBody(Order order, int lineWidth) {
    String row(String left, String right) {
      final safeLeft = left.length > lineWidth
          ? left.substring(0, lineWidth)
          : left;
      final available = (lineWidth - safeLeft.length - right.length).clamp(
        1,
        lineWidth,
      );
      return '$safeLeft${' ' * available}$right';
    }

    String center(String value) {
      final left = ((lineWidth - value.length) ~/ 2).clamp(0, lineWidth);
      return '${' ' * left}$value';
    }

    void writeIfPresent(StringBuffer buffer, String label, String value) {
      if (value.trim().isNotEmpty) buffer.writeln(row(label, value.trim()));
    }

    final buffer = StringBuffer()
      ..writeln('=' * lineWidth)
      ..writeln(center('COMPROBANTE DE PEDIDO'))
      ..writeln('=' * lineWidth)
      ..writeln(
        row(
          'Tipo',
          order.type == OrderType.takeAway ? 'Para llevar' : 'Comer aqui',
        ),
      )
      ..writeln(row('Fecha', _formatDate(order.createdAt)))
      ..writeln('-' * lineWidth);

    for (final item in order.items) {
      buffer.writeln('${item.quantity} x ${item.product.name}');
      if (item.modifiers.isNotEmpty) {
        buffer.writeln(
          '  ${item.modifiers.map((item) => item.optionName).join(', ')}',
        );
      }
      buffer.writeln(row('', formatClp(item.total)));
    }

    buffer
      ..writeln('-' * lineWidth)
      ..writeln(row('TOTAL', formatClp(order.total)))
      ..writeln('-' * lineWidth)
      ..writeln(
        center(
          order.total == 0
              ? 'PEDIDO SIN COBRO'
              : order.bciTransaction != null
              ? 'PAGO BCI PAGOS APROBADO'
              : 'PAGO GETNET APROBADO',
        ),
      );
    final getnet = order.getnetTransaction;
    final bci = order.bciTransaction;
    if (order.total != 0 && bci != null) {
      writeIfPresent(buffer, 'Comercio', bci.commerceCode);
      writeIfPresent(buffer, 'Terminal', bci.terminalId);
      writeIfPresent(buffer, 'Serie POS', bci.serialNumber);
      writeIfPresent(buffer, 'Operacion', bci.operationId);
      writeIfPresent(buffer, 'Autorizacion', bci.authorizationCode);
      writeIfPresent(buffer, 'Ticket', bci.ticket);
      writeIfPresent(buffer, 'Ticket POS', bci.posTicket);
      writeIfPresent(buffer, 'Tarjeta', bci.cardType);
      buffer.writeln(row('Monto POS', formatClp(bci.amount)));
    } else if (order.total != 0 && getnet != null) {
      writeIfPresent(
        buffer,
        'Respuesta',
        '${getnet.responseCode} ${getnet.responseMessage}',
      );
      writeIfPresent(buffer, 'Comercio', getnet.commerceCode);
      writeIfPresent(buffer, 'Terminal', getnet.terminalId);
      writeIfPresent(buffer, 'Operacion', getnet.operationId);
      writeIfPresent(buffer, 'Autorizacion', getnet.authorizationCode);
      writeIfPresent(buffer, 'Ticket', getnet.ticket);
      writeIfPresent(buffer, 'Tarjeta', _cardDescription(getnet));
      writeIfPresent(buffer, 'Fecha POS', getnet.transactionDate);
      if (getnet.amount > 0) {
        buffer.writeln(row('Monto POS', formatClp(getnet.amount)));
      }
    } else if (order.total != 0) {
      buffer.writeln(row('Referencia', order.paymentReference));
    }
    buffer
      ..writeln('-' * lineWidth)
      ..writeln(center('DOCUMENTO NO TRIBUTARIO'));
    return buffer.toString();
  }

  String _cardDescription(GetnetTransactionData data) {
    final parts = <String>[
      if (data.cardBrand.isNotEmpty) data.cardBrand,
      if (data.cardType.isNotEmpty) data.cardType,
      if (data.last4Digits.isNotEmpty) '**** ${data.last4Digits}',
    ];
    return parts.join(' ');
  }

  String _formatDate(DateTime date) {
    String two(int value) => value.toString().padLeft(2, '0');
    return '${two(date.day)}/${two(date.month)}/${date.year} ${two(date.hour)}:${two(date.minute)}';
  }
}
