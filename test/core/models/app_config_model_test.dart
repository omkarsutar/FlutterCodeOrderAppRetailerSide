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

  test('enforces only builds below the configured minimum', () {
    final config = AppConfig.fromMap({
      'retailer_min_supported_build_number': '12',
    });

    expect(config.minimumSupportedBuildNumber, 12);
    expect(config.requiresUpdate(11), isTrue);
    expect(config.requiresUpdate(12), isFalse);
    expect(config.requiresUpdate(13), isFalse);
  });

  test('defaults the minimum supported build to the first build', () {
    final config = AppConfig.initial();

    expect(config.minimumSupportedBuildNumber, 1);
    expect(config.requiresUpdate(1), isFalse);
  });
}
