class AppConfig {
  final bool vacationMode;
  final String vacationMessage;
  final DateTime? vacationUntil;
  final String? guestActivationWhatsappNumber;
  final int minimumSupportedBuildNumber;

  AppConfig({
    required this.vacationMode,
    required this.vacationMessage,
    this.vacationUntil,
    this.guestActivationWhatsappNumber,
    this.minimumSupportedBuildNumber = 1,
  });

  factory AppConfig.fromMap(Map<String, dynamic> map) {
    return AppConfig(
      vacationMode: map['vacation_mode'] ?? false,
      vacationMessage:
          map['vacation_message'] ??
          'Orders will resume soon. We are currently performing scheduled maintenance to upgrade our systems and improve your experience. ',
      vacationUntil: map['vacation_until'] != null
          ? DateTime.parse(map['vacation_until'])
          : null,
      guestActivationWhatsappNumber:
          (map['guest_activation_whatsapp_number'] as String?)?.trim(),
      minimumSupportedBuildNumber:
          int.tryParse(
            map['retailer_min_supported_build_number']?.toString() ?? '',
          ) ??
          1,
    );
  }

  factory AppConfig.initial() {
    return AppConfig(vacationMode: false, vacationMessage: 'Initial State');
  }

  bool requiresUpdate(int currentBuildNumber) =>
      currentBuildNumber < minimumSupportedBuildNumber;
}
