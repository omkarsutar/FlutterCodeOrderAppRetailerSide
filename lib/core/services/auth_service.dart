import 'dart:async';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../config/supabase_config.dart';
import '../utils/platform/web_utils.dart';
import '../providers/user_profile_state_provider.dart';

import '../../router/app_router.dart';

import '../providers/core_providers.dart';
import '../../features/postLogin/users/user_barrel.dart';
import '../exceptions/app_exceptions.dart';
import 'connectivity_service.dart';
import 'retailer_push_notification_service.dart';
import 'rbac_service.dart';
import 'error_handler.dart';

class AuthService {
  final SupabaseClient _client;
  final RbacService _rbacService;
  final Ref _ref;
  final RetailerPushNotificationService _pushNotificationService;
  StreamSubscription<List<Map<String, dynamic>>>? _profileSubscription;
  bool _googleSignInInitialized = false;

  AuthService(
    this._client,
    this._rbacService,
    this._ref,
    this._pushNotificationService,
  );

  /// Sign in with Google:
  /// - Web / PWA: uses Supabase OAuth redirect (works reliably in standalone PWAs)
  /// - Mobile (Android/iOS): uses native Google Sign-In + Supabase signInWithIdToken
  Future<void> signInWithGoogle() async {
    try {
      if (!await ConnectivityService.isOnline()) {
        throw NoInternetException();
      }

      if (kIsWeb) {
        final base = Uri.base;
        final normalizedPath = base.path.endsWith('/')
            ? base.path
            : '${base.path}/';
        await _client.auth.signInWithOAuth(
          OAuthProvider.google,
          redirectTo: '${base.origin}$normalizedPath',
        );
        return;
      }

      if (!_googleSignInInitialized) {
        await GoogleSignIn.instance.initialize(
          serverClientId: SupabaseConfig.googleWebClientId,
        );
        _googleSignInInitialized = true;
      }

      final googleUser = await GoogleSignIn.instance.authenticate();
      final idToken = googleUser.authentication.idToken;
      if (idToken == null) {
        throw const AuthException('No ID Token found from Google Sign-In.');
      }

      final authorization = await googleUser.authorizationClient
          .authorizationForScopes(const ['email', 'profile']);

      await _client.auth.signInWithIdToken(
        provider: OAuthProvider.google,
        idToken: idToken,
        accessToken: authorization?.accessToken,
      );
    } catch (e, stackTrace) {
      ErrorHandler.handle(
        e,
        stackTrace,
        context: 'Google Sign-In',
        showToUser: true,
      );
      rethrow;
    }
  }

  /// Listen for auth state changes and keep profile in sync
  void initializeAuthListener() {
    _client.auth.onAuthStateChange.listen((authState) async {
      switch (authState.event) {
        case AuthChangeEvent.signedIn:
          if (kIsWeb) {
            webUtils.cleanUrlParameters();
          }
          await loadAndStoreUserProfile();
          if (_client.auth.currentUser == null) return;
          await syncPushNotificationToken();
          initializeUserProfileStream();
          break;
        case AuthChangeEvent.signedOut:
          _pushNotificationService.clearActiveUser();
          disposeProfileStream();
          _ref.read(userProfileStateProvider.notifier).clearProfile();
          _ref.read(routerProvider).go('/'); // Navigate to welcome page
          break;
        case AuthChangeEvent.tokenRefreshed:
        case AuthChangeEvent.userUpdated:
          // Keep profile fresh when token or user info changes
          await loadAndStoreUserProfile();
          break;
        default:
          break;
      }
    });
  }

  /// Load user profile from Supabase and store globally, then initialize RBAC
  Future<void> loadAndStoreUserProfile() async {
    try {
      if (!await ConnectivityService.isOnline()) {
        throw NoInternetException();
      }
      final userId = _client.auth.currentUser?.id;
      if (userId == null) throw Exception('User not logged in');

      final userData = await _client
          .from(ModelUserFields.table)
          .select('*')
          .eq(ModelUserFields.userId, userId)
          .single();

      final profile = ModelUser.fromMap(userData);

      if (profile.isActive != true) {
        await signOut();
        return;
      }

      // Initialize RBAC for the logged-in user BEFORE marking profile as ready
      await _rbacService.initializeRbac(userId);

      _ref.read(userProfileStateProvider.notifier).setProfile(profile);
    } catch (e, st) {
      ErrorHandler.handle(
        e,
        st,
        context: 'Loading user profile',
        showToUser:
            e is! NoInternetException, // Don't show redundant offline toast
        logLevel: e is NoInternetException
            ? ErrorLogLevel.warning
            : ErrorLogLevel.error,
      );
      // We don't rethrow here to prevent crashing the global initialization flow
    }
  }

  /// Subscribe to realtime updates for the current user's profile
  void initializeUserProfileStream() {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) return;

    // Cancel any existing subscription
    _profileSubscription?.cancel();

    _profileSubscription = _client
        .from(ModelUserFields.table)
        .stream(primaryKey: [ModelUserFields.userId])
        .eq(ModelUserFields.userId, userId)
        .listen(
          (snapshot) async {
            if (snapshot.isNotEmpty) {
              final updatedProfile = ModelUser.fromMap(snapshot.first);
              if (updatedProfile.isActive != true) {
                await signOut();
                return;
              }
              _ref
                  .read(userProfileStateProvider.notifier)
                  .setProfile(updatedProfile);
            }
          },
          onError: (error, stackTrace) {
            _ref
                .read(loggerServiceProvider)
                .error(
                  'Error in userProfileStream (AuthService): $error',
                  stackTrace is StackTrace ? stackTrace : null,
                );
          },
        );
  }

  /// Cancel profile stream subscription
  void disposeProfileStream() {
    _profileSubscription?.cancel();
    _profileSubscription = null;
  }

  Future<void> syncPushNotificationToken() async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) return;

    try {
      await _pushNotificationService.registerDeviceToken(
        userId: userId,
        roleName: _rbacService.roleName,
      );
    } catch (error, stackTrace) {
      ErrorHandler.handle(
        error,
        stackTrace,
        context: 'Registering retailer push notification token',
        showToUser: false,
        logLevel: ErrorLogLevel.error,
      );
    }
  }

  /// Sign out the current user
  Future<void> signOut() async {
    final userId = _client.auth.currentUser?.id;
    if (userId != null) {
      try {
        await _pushNotificationService.unregisterDeviceToken(userId);
      } catch (error, stackTrace) {
        ErrorHandler.handle(
          error,
          stackTrace,
          context: 'Removing retailer push notification token on sign out',
          showToUser: false,
          logLevel: ErrorLogLevel.warning,
        );
      }
    }
    _rbacService.clearCache();
    if (!kIsWeb && _googleSignInInitialized) {
      try {
        await GoogleSignIn.instance.signOut();
      } catch (e) {
        debugPrint('AuthService: GoogleSignIn signOut warning: $e');
      }
    }
    await _client.auth.signOut();
    disposeProfileStream();
    _ref.read(userProfileStateProvider.notifier).clearProfile();
  }

  /// Get the current Supabase user
  User? get currentUser => _client.auth.currentUser;
}
