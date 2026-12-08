class AppConfig {
  final bool vacationMode;
  final String vacationMessage;
  final DateTime? vacationUntil;
  final String? guestActivationWhatsappNumber;

  AppConfig({
    required this.vacationMode,
    required this.vacationMessage,
    this.vacationUntil,
    this.guestActivationWhatsappNumber,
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
    );
  }

  factory AppConfig.initial() {
    return AppConfig(vacationMode: false, vacationMessage: 'Initial State');
  }
}
