/// Datos de conciliación del POS BCI. No conserva PAN, BIN ni respuesta cruda.
class BciTransactionData {
  const BciTransactionData({
    required this.responseCode,
    required this.responseMessage,
    required this.commerceCode,
    required this.terminalId,
    required this.serialNumber,
    required this.ticket,
    required this.authorizationCode,
    required this.operationId,
    required this.amount,
    required this.tip,
    required this.installments,
    required this.saleType,
    required this.cardType,
  });

  final int responseCode;
  final String responseMessage;
  final String commerceCode;
  final String terminalId;
  final String serialNumber;
  final String ticket;
  final String authorizationCode;
  final String operationId;
  final int amount;
  final int tip;
  final int installments;
  final String saleType;
  final String cardType;

  Map<String, dynamic> toJson() => {
    'responseCode': responseCode,
    'responseMessage': responseMessage,
    'commerceCode': commerceCode,
    'terminalId': terminalId,
    'serialNumber': serialNumber,
    'ticket': ticket,
    'authorizationCode': authorizationCode,
    'operationId': operationId,
    'amount': amount,
    'tip': tip,
    'installments': installments,
    'saleType': saleType,
    'cardType': cardType,
  };
}
