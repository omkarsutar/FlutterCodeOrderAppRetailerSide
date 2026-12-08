import 'package:flutter_supabase_order_app_mobile/core/models/app_config_model.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('reads guest activation WhatsApp number from app config', () {
    final config = AppConfig.fromMap({
      'guest_activation_whatsapp_number': ' 919421582162 ',
    });

    expect(config.guestActivationWhatsappNumber, '919421582162');
  });

  test('leaves guest activation WhatsApp number unset when not configured', () {
    final config = AppConfig.fromMap({});

    expect(config.guestActivationWhatsappNumber, isNull);
  });
}
