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
    this.posTicket = '',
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
  final String posTicket;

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
    if (posTicket.isNotEmpty) 'posTicket': posTicket,
  };
}

/// Whitelisted reconciliation evidence. It never certifies an approval and
/// excludes card data, accountingData, raw JSON and the returned metadata.
class BciResponseEvidence {
  BciResponseEvidence.fromResponse(
    Map<String, dynamic> response, {
    required String expectedMetadata,
    List<String> mismatches = const [],
  }) : _values = Map.unmodifiable({
         for (final key in [
           'responseCode',
           'saleAmount',
           'saleTip',
           'sharesNumber',
         ])
           if (_integer(response[key]) != null) key: _integer(response[key]),
         for (final key in [
           'ticketValue',
           'commerceCode',
           'operationId',
           'authorizationCode',
           'serialNumber',
           'tid',
           'saleType',
         ])
           if (_identifier(response[key]) != null)
             key: _identifier(response[key]),
         if (const {'0', '1', '2'}.contains(response['cardType']?.toString()))
           'cardType': response['cardType'].toString(),
         'metadataPresent':
             response['metadata'] is String &&
             (response['metadata'] as String).trim().isNotEmpty,
         'metadataMatches':
             response['metadata'] is String &&
             (response['metadata'] as String).trim() == expectedMetadata,
         'mismatches': List<String>.unmodifiable(mismatches),
       });

  final Map<String, Object?> _values;
  Map<String, Object?> toJson() => Map.of(_values);

  static int? _integer(Object? value) => value is int
      ? value
      : value is String
      ? int.tryParse(value.trim())
      : null;

  static String? _identifier(Object? value) {
    final text = value is String
        ? value.trim()
        : value is int
        ? value.toString()
        : '';
    return RegExp(r'^[A-Za-z0-9_.:/-]{1,64}$').hasMatch(text) ? text : null;
  }
}
