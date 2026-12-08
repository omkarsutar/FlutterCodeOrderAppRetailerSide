import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/auth_service.dart';
import '../services/retailer_push_notification_service.dart';
import 'core_providers.dart';
import '../../features/postLogin/users/user_barrel.dart';
import 'user_profile_state_provider.dart';

final retailerPushNotificationServiceProvider =
    Provider<RetailerPushNotificationService>((ref) {
      final service = RetailerPushNotificationService(
        ref.watch(supabaseClientProvider),
      );
      ref.onDispose(service.dispose);
      return service;
    });

/// Provides the authentication service
final authServiceProvider = Provider<AuthService>((ref) {
  final client = ref.watch(supabaseClientProvider);
  final rbacService = ref.watch(rbacServiceProvider);
  final pushNotificationService = ref.watch(
    retailerPushNotificationServiceProvider,
  );
  return AuthService(client, rbacService, ref, pushNotificationService);
});

/// Stream of authentication state changes
final authStateProvider = StreamProvider<AuthState>((ref) {
  final client = ref.watch(supabaseClientProvider);
  return client.auth.onAuthStateChange;
});

/// Stream of the current user's profile
final userProfileProvider = StreamProvider<ModelUser?>((ref) {
  final client = ref.watch(supabaseClientProvider);
  final authState = ref.watch(authStateProvider).value;

  final user = authState?.session?.user ?? client.auth.currentUser;
  if (user == null) return Stream.value(null);

  return client
      .from(ModelUserFields.table)
      .stream(primaryKey: [ModelUserFields.userId])
      .eq(ModelUserFields.userId, user.id)
      .handleError((error, stackTrace) {
        ref.read(loggerServiceProvider).error(
          'Error in userProfileProvider stream: $error',
          stackTrace is StackTrace ? stackTrace : null,
        );
        // On error, we could retry or just let the stream stay empty/prev-state
        // For now, logging satisfies the "stop crashing" requirement
      })
      .map((snapshot) {
        if (snapshot.isEmpty) return null;
        return ModelUser.fromMap(snapshot.first);
      });
});

/// Provider for the enriched user profile (with labels)
final enrichedUserProfileProvider = FutureProvider<ModelUser?>((ref) async {
  final client = ref.watch(supabaseClientProvider);
  final userProfile = ref.watch(userProfileProvider).value;

  if (userProfile == null) return null;

  final enriched = await client
      .from(ModelUserFields.tableViewWithForeignKeyLabels)
      .select()
      .eq(ModelUserFields.userId, userProfile.userId)
      .single();

  final updatedProfile = ModelUser.fromMap(enriched);
  // Optional: keep userProfileStateProvider in sync for legacy code
  ref.read(userProfileStateProvider.notifier).setProfile(updatedProfile);
  return updatedProfile;
});

/// Provider to extract the user's avatar URL from Supabase Auth metadata
final userAvatarUrlProvider = Provider<String?>((ref) {
  final client = ref.watch(supabaseClientProvider);
  final user = client.auth.currentUser;
  if (user == null) return null;

  final metadata = user.userMetadata;
  return metadata?['avatar_url'] as String?;
});
