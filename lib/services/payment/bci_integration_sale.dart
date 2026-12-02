import 'package:uuid/uuid.dart';

import '../../data/local/payment_audit_repository.dart';
import 'payment_gateway.dart';

class BciIntegrationSaleResult {
  const BciIntegrationSaleResult({this.ticket, this.payment, this.message});
  final int? ticket;
  final PaymentResult? payment;
  final String? message;
}

/// One explicitly requested integration sale, recorded in the normal audit.
/// It does not alter the catalog or submit a fictitious restaurant order.
class BciIntegrationSale {
  BciIntegrationSale({
    required this.gateway,
    required this.audit,
    required this.reserveTicket,
    this.amount = 1000,
  });

  static const allowedAmounts = {1000, 1500, 1888, 5000, 5999, 21000, 100000};
  final int amount;
  final PaymentGateway gateway;
  final PaymentAuditRepository audit;
  final Future<int> Function() reserveTicket;
  Future<BciIntegrationSaleResult>? _attempt;

  Future<BciIntegrationSaleResult> start() => _attempt ??= _run();

  Future<BciIntegrationSaleResult> _run() async {
    if (!allowedAmounts.contains(amount)) {
      return const BciIntegrationSaleResult(
        message: 'El monto no corresponde a una prueba de integración habilitada. No se envió una venta.',
      );
    }
    final uuid = const Uuid().v4();
    final int ticket;
    final PaymentAuditBeginResult entry;
    try {
      ticket = await reserveTicket();
      entry = await audit.begin(
        transactionId: uuid,
        orderNumber: ticket,
        amount: amount,
        provider: 'bci',
        bciIntegrationTest: true,
      );
    } catch (_) {
      return const BciIntegrationSaleResult(
        message: 'No se pudo registrar la prueba. No se envió una venta.',
      );
    }
    if (!entry.allowed || entry.entryId == null) {
      return BciIntegrationSaleResult(ticket: ticket, message: entry.message);
    }
    final PaymentResult payment;
    try {
      payment = await gateway.pay(
        amount: amount,
        transactionId: uuid,
        ticketNumber: ticket,
      );
    } catch (_) {
      const uncertain = PaymentResult(
        approved: false,
        authorizationCode: '',
        outcomeCertain: false,
        message: 'Se interrumpió la prueba. Revisa el POS antes de reintentar.',
      );
      try {
        await audit.complete(entry.entryId!, uncertain);
      } catch (_) {
        // The original processing entry remains unresolved and blocks sales.
      }
      return BciIntegrationSaleResult(ticket: ticket, payment: uncertain);
    }
    String? warning;
    try {
      await audit.complete(entry.entryId!, payment);
    } catch (_) {
      warning =
          'No se pudo guardar el resultado. Conserva este comprobante '
          'y concilia el intento antes de otro cobro.';
    }
    return BciIntegrationSaleResult(
      ticket: ticket,
      payment: payment,
      message: warning,
    );
  }
}
