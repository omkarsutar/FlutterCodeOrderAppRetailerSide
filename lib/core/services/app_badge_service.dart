import 'package:flutter/services.dart';

class AppBadgeService {
  static const MethodChannel _channel = MethodChannel(
    'com.yourorder.retailer/app_badge',
  );

  static Future<void> update(int count) async {
    try {
      await _channel.invokeMethod<void>('updateBadge', {'count': count});
    } on MissingPluginException {
      // Badge updates are Android-launcher-specific and unavailable on other
      // platforms.
    }
  }

  static Future<void> cancelNotification(String tag) async {
    try {
      await _channel.invokeMethod<void>('cancelNotification', {'tag': tag});
    } on MissingPluginException {
      // Notification cancellation is Android-specific and unavailable elsewhere.
    }
  }
}
