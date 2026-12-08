import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class RetailerPushNotificationService {
  RetailerPushNotificationService(this._client);

  static const _channelId = 'retailer_announcements';
  static const _channelName = 'Retailer announcements';
  static const _channelDescription =
      'Delivery reminders and offers for your shop.';

  final SupabaseClient _client;
  final FlutterLocalNotificationsPlugin _localNotifications =
      FlutterLocalNotificationsPlugin();

  StreamSubscription<RemoteMessage>? _foregroundSubscription;
  StreamSubscription<RemoteMessage>? _openedSubscription;
  StreamSubscription<String>? _tokenRefreshSubscription;
  void Function()? _onCampaignTap;
  String? _activeUserId;
  String? _registeredToken;
  bool _allowTokenStorage = false;
  bool _initialized = false;

  bool get _isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  bool get _isAvailable => _isAndroid && Firebase.apps.isNotEmpty;

  Future<void> initialize({required void Function() onCampaignTap}) async {
    if (!_isAvailable || _initialized) return;

    _onCampaignTap = onCampaignTap;
    await _localNotifications.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      ),
      onDidReceiveNotificationResponse: (_) => _openCampaign(),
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
        if (_isCampaignMessage(message.data)) _openCampaign();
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
      _openCampaign();
      return;
    }

    final initialMessage = await FirebaseMessaging.instance.getInitialMessage();
    if (initialMessage != null && _isCampaignMessage(initialMessage.data)) {
      _openCampaign();
    }
  }

  Future<void> registerDeviceToken({
    required String userId,
    required String? roleName,
  }) async {
    if (!_isAvailable || !_initialized) return;

    _activeUserId = userId;
    if (roleName?.trim().toLowerCase() != 'retailer') {
      _allowTokenStorage = false;
      final token = _registeredToken ?? await _getFcmToken();
      if (token != null) await _deleteToken(userId, token);
      _registeredToken = null;
      return;
    }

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

    final settings = await FirebaseMessaging.instance.requestPermission(
      alert: true,
      badge: true,
      sound: true,
    );
    _allowTokenStorage =
        settings.authorizationStatus == AuthorizationStatus.authorized ||
        settings.authorizationStatus == AuthorizationStatus.provisional;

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
    await _localNotifications.show(
      id: _notificationId(campaignId, message.messageId),
      title: message.notification?.title ?? 'Retailer update',
      body:
          message.notification?.body ?? 'There is a new update for your shop.',
      notificationDetails: const NotificationDetails(
        android: AndroidNotificationDetails(
          _channelId,
          _channelName,
          channelDescription: _channelDescription,
          importance: Importance.high,
          priority: Priority.high,
        ),
      ),
      payload: campaignId,
    );
  }

  int _notificationId(String? campaignId, String? messageId) {
    final value = campaignId ?? messageId ?? DateTime.now().toIso8601String();
    var hash = 0x811c9dc5;
    for (final codeUnit in value.codeUnits) {
      hash = ((hash ^ codeUnit) * 0x01000193) & 0x7fffffff;
    }
    return hash == 0 ? 1 : hash;
  }

  bool _isCampaignMessage(Map<String, dynamic> data) {
    final type = data['notification_type']?.toString();
    return type == 'delivery_reminder' || type == 'offer';
  }

  void _openCampaign() {
    _onCampaignTap?.call();
  }
}
