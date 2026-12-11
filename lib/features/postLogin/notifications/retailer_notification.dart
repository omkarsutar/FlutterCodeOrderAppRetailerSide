class RetailerNotification {
  final String deliveryId;
  final String campaignId;
  final String campaignType;
  final String title;
  final String body;
  final DateTime? deliveredAt;
  final DateTime? readAt;

  const RetailerNotification({
    required this.deliveryId,
    required this.campaignId,
    required this.campaignType,
    required this.title,
    required this.body,
    required this.deliveredAt,
    required this.readAt,
  });

  factory RetailerNotification.fromMap(Map<String, dynamic> map) {
    return RetailerNotification(
      deliveryId: map['delivery_id'].toString(),
      campaignId: map['campaign_id'].toString(),
      campaignType: map['campaign_type']?.toString() ?? '',
      title: map['title']?.toString() ?? 'Retailer update',
      body: map['body']?.toString() ?? '',
      deliveredAt: DateTime.tryParse(map['delivered_at']?.toString() ?? ''),
      readAt: DateTime.tryParse(map['read_at']?.toString() ?? ''),
    );
  }

  bool get isUnread => readAt == null;
}
