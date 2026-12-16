import 'dart:async';
import 'dart:convert';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'app_badge_service.dart';

class RetailerPushNotificationService {
  RetailerPushNotificationService(this._client);

  static const _channelId = 'retailer_announcements';
  static const _channelName = 'Retailer announcements';
  static const _channelDescription =
      'Delivery reminders and offers for your shop.';
  static const _purchaseOrderChannelId = 'purchase_orders';
  static const _purchaseOrderChannelName = 'Purchase orders';
  static const _purchaseOrderChannelDescription =
      'Purchase-order updates for authorized staff.';

  final SupabaseClient _client;
  final FlutterLocalNotificationsPlugin _localNotifications =
      FlutterLocalNotificationsPlugin();

  StreamSubscription<RemoteMessage>? _foregroundSubscription;
  StreamSubscription<RemoteMessage>? _openedSubscription;
  StreamSubscription<String>? _tokenRefreshSubscription;
  void Function(
    String? notificationType,
    String? campaignId,
    String? destinationType,
    String? destinationValue,
  )?
  _onCampaignTap;
  String? _activeUserId;
  String? _registeredToken;
  bool _allowTokenStorage = false;
  bool _initialized = false;

  bool get _isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  bool get _isAvailable => _isAndroid && Firebase.apps.isNotEmpty;

  Future<void> initialize({
    required void Function(
      String? notificationType,
      String? campaignId,
      String? destinationType,
      String? destinationValue,
    )
    onCampaignTap,
  }) async {
    if (!_isAvailable || _initialized) return;

    _onCampaignTap = onCampaignTap;
    await _localNotifications.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('@drawable/ic_notification'),
      ),
      onDidReceiveNotificationResponse: (response) {
        final payload = _notificationPayloadValues(response.payload);
        _openCampaign(payload.$1, payload.$2, payload.$3, payload.$4);
      },
    );

    const channel = AndroidNotificationChannel(
      _channelId,
      _channelName,
      description: _channelDescription,
      importance: Importance.high,
    );
    await _localNotifications
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >()
        ?.createNotificationChannel(channel);
    await _createPurchaseOrderChannel();

    final permissionSettings = await FirebaseMessaging.instance
        .requestPermission(alert: true, badge: true, sound: true);
    _allowTokenStorage =
        permissionSettings.authorizationStatus ==
            AuthorizationStatus.authorized ||
        permissionSettings.authorizationStatus ==
            AuthorizationStatus.provisional;

    _foregroundSubscription = FirebaseMessaging.onMessage.listen(
      (message) {
        if (!_isCampaignMessage(message.data)) return;
        unawaited(
          _showForegroundNotification(message).catchError((
            Object error,
            StackTrace stackTrace,
          ) {
            debugPrint('Could not display retailer notification: $error');
          }),
        );
      },
      onError: (Object error, StackTrace stackTrace) {
        debugPrint('Retailer foreground notification listener failed: $error');
      },
    );
    _openedSubscription = FirebaseMessaging.onMessageOpenedApp.listen(
      (message) {
        if (_isCampaignMessage(message.data)) {
          _openCampaign(
            message.data['notification_type']?.toString(),
            message.data['campaign_id']?.toString(),
            message.data['destination_type']?.toString(),
            message.data['destination_value']?.toString(),
          );
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        debugPrint('Retailer notification tap listener failed: $error');
      },
    );
    // The dispatcher requires FCM registration tokens, not Firebase
    // Installation IDs returned by the newer register/onRegistered API.
    // ignore: deprecated_member_use
    _tokenRefreshSubscription = FirebaseMessaging.instance.onTokenRefresh
        .listen(
          _handleTokenRefresh,
          onError: (Object error, StackTrace stackTrace) {
            debugPrint('Retailer FCM token refresh failed: $error');
          },
        );

    _initialized = true;
  }

  Future<void> handleInitialNotificationTap() async {
    if (!_isAvailable || !_initialized) return;

    final localLaunchDetails = await _localNotifications
        .getNotificationAppLaunchDetails();
    if (localLaunchDetails?.didNotificationLaunchApp == true) {
      final payload = _notificationPayloadValues(
        localLaunchDetails?.notificationResponse?.payload,
      );
      _openCampaign(payload.$1, payload.$2, payload.$3, payload.$4);
      return;
    }

    final initialMessage = await FirebaseMessaging.instance.getInitialMessage();
    if (initialMessage != null && _isCampaignMessage(initialMessage.data)) {
      _openCampaign(
        initialMessage.data['notification_type']?.toString(),
        initialMessage.data['campaign_id']?.toString(),
        initialMessage.data['destination_type']?.toString(),
        initialMessage.data['destination_value']?.toString(),
      );
    }
  }

  Future<void> registerDeviceToken({
    required String userId,
    required String? roleName,
  }) async {
    if (!_isAvailable || !_initialized) return;

    _activeUserId = userId;
    final normalizedRole = roleName?.trim().toLowerCase();
    if (normalizedRole != 'retailer' && normalizedRole != 'guest') {
      _allowTokenStorage = false;
      final token = _registeredToken ?? await _getFcmToken();
      if (token != null) await _deleteToken(userId, token);
      _registeredToken = null;
      return;
    }

    final permissionSettings = await FirebaseMessaging.instance
        .getNotificationSettings();
    _allowTokenStorage =
        permissionSettings.authorizationStatus ==
            AuthorizationStatus.authorized ||
        permissionSettings.authorizationStatus ==
            AuthorizationStatus.provisional;

    final profile = await _client
        .from('users')
        .select('is_active')
        .eq('user_id', userId)
        .maybeSingle();
    if (profile == null || profile['is_active'] != true) {
      _allowTokenStorage = false;
      final token = _registeredToken ?? await _getFcmToken();
      if (token != null) await _deleteToken(userId, token);
      _registeredToken = null;
      return;
    }

    final token = await _getFcmToken();
    if (token == null) {
      debugPrint('Firebase Messaging did not return a retailer FCM token.');
      return;
    }

    if (!_allowTokenStorage) {
      await _deleteToken(userId, token);
      _registeredToken = null;
      debugPrint(
        'Notification permission was not granted; retailer token not registered.',
      );
      return;
    }

    _registeredToken = token;
    await _storeToken(userId, token);
  }

  Future<void> unregisterDeviceToken(String userId) async {
    if (!_isAvailable || !_initialized) return;

    try {
      _allowTokenStorage = false;
      final token = _registeredToken ?? await _getFcmToken();
      if (token != null) await _deleteToken(userId, token);
    } finally {
      clearActiveUser();
    }
  }

  void clearActiveUser() {
    _activeUserId = null;
    _registeredToken = null;
    _allowTokenStorage = false;
  }

  Future<void> dispose() async {
    await _foregroundSubscription?.cancel();
    await _openedSubscription?.cancel();
    await _tokenRefreshSubscription?.cancel();
  }

  Future<String?> _getFcmToken() async {
    // FCM registration tokens are required by the server-side FCM sender.
    // ignore: deprecated_member_use
    return FirebaseMessaging.instance.getToken();
  }

  void _handleTokenRefresh(String token) {
    _registeredToken = token;
    unawaited(_storeRefreshedToken(token));
  }

  Future<void> _storeRefreshedToken(String token) async {
    final userId = _activeUserId;
    if (!_allowTokenStorage || userId == null) return;

    try {
      await _storeToken(userId, token);
    } catch (error) {
      debugPrint('Could not save refreshed retailer FCM token: $error');
    }
  }

  Future<void> _storeToken(String userId, String token) async {
    await _client.from('user_device_tokens').upsert({
      'fcm_token': token,
      'user_id': userId,
      'platform': 'android',
      'last_seen_at': DateTime.now().toUtc().toIso8601String(),
    }, onConflict: 'fcm_token');
  }

  Future<void> _deleteToken(String userId, String token) async {
    await _client
        .from('user_device_tokens')
        .delete()
        .eq('user_id', userId)
        .eq('fcm_token', token);
  }

  Future<void> _showForegroundNotification(RemoteMessage message) async {
    final campaignId = message.data['campaign_id']?.toString();
    final unreadCount = await _getUnreadNotificationCount();
    await AppBadgeService.update(unreadCount);

    await showCampaignNotification(
      campaignId: campaignId,
      notificationType: message.data['notification_type']?.toString(),
      title:
          message.notification?.title ??
          message.data['title']?.toString() ??
          'Retailer update',
      body:
          message.notification?.body ??
          message.data['body']?.toString() ??
          'There is a new update for your shop.',
      unreadCount: unreadCount,
      destinationType: message.data['destination_type']?.toString(),
      destinationValue: message.data['destination_value']?.toString(),
    );
  }

  Future<void> dismissCampaignNotification(String campaignId) async {
    if (!_isAvailable || !_initialized) return;
    await _localNotifications.cancel(id: _notificationId(campaignId, null));
    await AppBadgeService.cancelNotification(campaignId);
  }

  static Future<void> showCampaignNotification({
    required String? campaignId,
    required String? notificationType,
    required String title,
    required String body,
    int unreadCount = 0,
    String? destinationType,
    String? destinationValue,
  }) async {
    final notifications = FlutterLocalNotificationsPlugin();
    await notifications.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('@drawable/ic_notification'),
      ),
    );
    const channel = AndroidNotificationChannel(
      _channelId,
      _channelName,
      description: _channelDescription,
      importance: Importance.high,
    );
    await notifications
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >()
        ?.createNotificationChannel(channel);
    await _createPurchaseOrderChannel(notifications);

    await notifications.show(
      id: _notificationId(campaignId, null),
      title: title,
      body: body,
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          _channelId,
          _channelName,
          channelDescription: _channelDescription,
          importance: Importance.high,
          priority: Priority.high,
          number: unreadCount,
          icon: '@drawable/ic_notification',
          largeIcon: const DrawableResourceAndroidBitmap('app_logo_splash'),
        ),
      ),
      payload: _notificationPayload(
        campaignId,
        notificationType,
        destinationType,
        destinationValue,
      ),
    );
  }

  static int _notificationId(String? campaignId, String? messageId) {
    final value = campaignId ?? messageId ?? DateTime.now().toIso8601String();
    var hash = 0x811c9dc5;
    for (final codeUnit in value.codeUnits) {
      hash = ((hash ^ codeUnit) * 0x01000193) & 0x7fffffff;
    }
    return hash == 0 ? 1 : hash;
  }

  static Future<void> _createPurchaseOrderChannel([
    FlutterLocalNotificationsPlugin? notifications,
  ]) async {
    final plugin = notifications ?? FlutterLocalNotificationsPlugin();
    await plugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >()
        ?.createNotificationChannel(
          const AndroidNotificationChannel(
            _purchaseOrderChannelId,
            _purchaseOrderChannelName,
            description: _purchaseOrderChannelDescription,
            importance: Importance.high,
          ),
        );
  }

  static bool isCampaignMessage(Map<String, dynamic> data) {
    final type = data['notification_type']?.toString();
    return type == 'delivery_reminder' || type == 'offer';
  }

  bool _isCampaignMessage(Map<String, dynamic> data) => isCampaignMessage(data);

  void _openCampaign(
    String? notificationType,
    String? campaignId, [
    String? destinationType,
    String? destinationValue,
  ]) {
    if (campaignId != null) {
      unawaited(_markCampaignRead(campaignId));
    }
    _onCampaignTap?.call(
      notificationType,
      campaignId,
      destinationType,
      destinationValue,
    );
  }

  Future<void> _markCampaignRead(String campaignId) async {
    try {
      await _client.rpc(
        'mark_retailer_campaign_notification_read',
        params: {'p_campaign_id': campaignId},
      );
      await AppBadgeService.update(await _getUnreadNotificationCount());
    } catch (error) {
      debugPrint('Could not mark retailer notification read: $error');
    }
  }

  Future<int> _getUnreadNotificationCount() async {
    final count = await _client.rpc('get_retailer_unread_notification_count');
    return count is num ? count.toInt() : 0;
  }

  static String _notificationPayload(
    String? campaignId,
    String? notificationType,
    String? destinationType,
    String? destinationValue,
  ) => jsonEncode({
    'notification_type': notificationType,
    'campaign_id': campaignId,
    'destination_type': destinationType,
    'destination_value': destinationValue,
  });

  static (String?, String?, String?, String?) _notificationPayloadValues(
    String? payload,
  ) {
    if (payload == null || payload.isEmpty) return (null, null, null, null);
    try {
      final decoded = jsonDecode(payload);
      if (decoded is Map<String, dynamic>) {
        return (
          decoded['notification_type']?.toString(),
          decoded['campaign_id']?.toString(),
          decoded['destination_type']?.toString(),
          decoded['destination_value']?.toString(),
        );
      }
    } on FormatException {
      // Support payloads created by the previous app version.
    }

    final values = payload.split('|');
    final notificationType = values.isEmpty ? null : values.first;
    final campaignId = values.length < 2 ? null : values[1];
    return (
      notificationType?.isNotEmpty == true ? notificationType : null,
      campaignId?.isNotEmpty == true ? campaignId : null,
      null,
      null,
    );
  }
}
