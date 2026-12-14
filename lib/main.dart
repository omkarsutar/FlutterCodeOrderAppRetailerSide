import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_supabase_order_app_mobile/features/postLogin/products/product_routes_json.dart';
import 'package:flutter_supabase_order_app_mobile/features/postLogin/products/product_barrel.dart';
import 'package:flutter_supabase_order_app_mobile/features/postLogin/retailer_shop_links/retailer_shop_link_barrel.dart';
import 'package:flutter_supabase_order_app_mobile/features/postLogin/users/user_barrel.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'core/constants/app_colors.dart';
import 'core/utils/platform/web_utils.dart';
import 'core/config/supabase_config.dart';
import 'core/globals.dart';
import 'core/providers/auth_providers.dart';
import 'core/providers/core_providers.dart';
import 'core/providers/localization_provider.dart';
import 'core/services/connectivity_service.dart';
import 'features/postLogin/notifications/retailer_notification_providers.dart';
import 'router/app_router.dart';
import 'router/app_routes.dart';
import 'shared/widgets/retailer_force_update_gate.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
    try {
      await Firebase.initializeApp();
    } catch (error, stackTrace) {
      debugPrint(
        'Firebase initialization failed; retailer notifications are '
        'unavailable: $error\n$stackTrace',
      );
    }
  }

  await Supabase.initialize(
    url: SupabaseConfig.supabaseUrl,
    publishableKey: SupabaseConfig.supabaseAnonKey,
    authOptions: const FlutterAuthClientOptions(autoRefreshToken: true),
  );

  // Extract and store utm_source from URL parameters on web
  if (kIsWeb) {
    try {
      final translatedUtmSource = webUtils.getUtmSource();
      if (translatedUtmSource != null) {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('utm_source', translatedUtmSource);
        debugPrint('UTM Source translated and saved: $translatedUtmSource');
      }

      // Memory Diagnostic Logger
      Stream.periodic(const Duration(seconds: 10)).listen((_) {
        webUtils.logMemoryDiagnostics();
      });
    } catch (e) {
      debugPrint('Error in web diagnostics: $e');
    }
  }

  // Initialize JSON-based routes
  await ProductsRoutesJson.initialize();

  // Make error messages selectable on web
  ErrorWidget.builder = (FlutterErrorDetails details) {
    return SelectableText(
      details.exceptionAsString(),
      style: const TextStyle(color: Color(0xFFE53935), fontSize: 14),
    );
  };

  runApp(const ProviderScope(child: MainApp()));
}

class MainApp extends ConsumerStatefulWidget {
  const MainApp({super.key});

  @override
  ConsumerState<MainApp> createState() => _MainAppState();
}

class _MainAppState extends ConsumerState<MainApp> {
  @override
  void initState() {
    super.initState();

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final pushNotificationService = ref.read(
        retailerPushNotificationServiceProvider,
      );
      try {
        await pushNotificationService.initialize(
          onCampaignTap:
              (
                notificationType,
                campaignId,
                destinationType,
                destinationValue,
              ) {
                if (campaignId != null) {
                  unawaited(
                    markRetailerCampaignNotificationRead(ref, campaignId),
                  );
                }
                final router = ref.read(routerProvider);
                final hasSession =
                    Supabase.instance.client.auth.currentSession != null;
                final isRbacInitialized = ref
                    .read(rbacServiceProvider)
                    .isInitialized;
                if (hasSession && !isRbacInitialized) {
                  router.go(AppRoute.loading);
                  return;
                }
                switch (destinationType) {
                  case 'products':
                    router.goNamed(ProductsRoutesJson.listRouteName);
                  case 'category':
                    if (destinationValue == null || destinationValue.isEmpty) {
                      router.goNamed(ProductsRoutesJson.listRouteName);
                    } else {
                      router.goNamed(
                        ProductsRoutesJson.listRouteName,
                        queryParameters: {'category': destinationValue},
                      );
                    }
                  case 'product':
                    if (destinationValue == null || destinationValue.isEmpty) {
                      router.goNamed(ProductsRoutesJson.listRouteName);
                    } else {
                      router.go(
                        ProductsRoutesJson.viewProductRoute(destinationValue),
                      );
                    }
                  case 'notification_history':
                    router.goNamed(AppRoute.notificationsName);
                  case 'default':
                  case null:
                  case '':
                    router.goNamed(
                      notificationType == 'delivery_reminder'
                          ? ProductsRoutesJson.listRouteName
                          : AppRoute.notificationsName,
                    );
                  default:
                    router.goNamed(ProductsRoutesJson.listRouteName);
                }
              },
        );
      } catch (error, stackTrace) {
        debugPrint(
          'Retailer push notification initialization failed: '
          '$error\n$stackTrace',
        );
      }

      final authService = ref.read(authServiceProvider);
      authService.initializeAuthListener();
      final session = Supabase.instance.client.auth.currentSession;
      if (session != null) {
        await authService.loadAndStoreUserProfile();
        await authService.syncPushNotificationToken();
      }
      await pushNotificationService.handleInitialNotificationTap();
    });
  }

  @override
  Widget build(BuildContext context) {
    final router = ref.watch(routerProvider);

    return ConnectivityToastListener(
      child: RoleChangeDetector(
        child: RetailerShopLinkChangeDetector(
          child: MaterialApp.router(
            title: 'YourOrder',
            scaffoldMessengerKey: scaffoldMessengerKey,
            routerConfig: router,
            builder: (context, child) => RetailerForceUpdateGate(
              child: child ?? const SizedBox.shrink(),
            ),
            theme: ThemeData(
              useMaterial3: true,
              fontFamily: 'Roboto',
              colorScheme:
                  ColorScheme.fromSeed(
                    seedColor: AppColors.primary,
                    brightness: Brightness.light,
                  ).copyWith(
                    primary: AppColors.primary,
                    onPrimary: AppColors.onPrimary,
                    primaryContainer: AppColors.primaryContainer,
                    secondary: AppColors.secondary,
                    onSecondary: AppColors.onSecondary,
                    tertiary: AppColors.tertiary,
                    onTertiary: AppColors.onTertiary,
                    surface: AppColors.surface,
                    surfaceContainer: AppColors.surfaceContainer,
                  ),
              cardTheme: CardThemeData(
                elevation: 2,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                color: AppColors.surfaceContainer,
              ),
              inputDecorationTheme: InputDecorationTheme(
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
                filled: true,
                fillColor: AppColors.surfaceContainer,
              ),
              appBarTheme: const AppBarTheme(
                centerTitle: false,
                elevation: 0,
                backgroundColor: AppColors.primary,
                foregroundColor: AppColors.onPrimary,
              ),
              floatingActionButtonTheme: FloatingActionButtonThemeData(
                backgroundColor: AppColors.secondary,
                foregroundColor: AppColors.onSecondary,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A widget that listens for real-time changes to the user's role
/// and automatically refreshes the app state and RBAC permissions.
class RoleChangeDetector extends ConsumerWidget {
  final Widget child;
  const RoleChangeDetector({super.key, required this.child});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.listen<AsyncValue<ModelUser?>>(userProfileProvider, (previous, next) {
      if (previous == null || previous.value == null) return;
      if (next.value == null) return;

      final oldRoleId = previous.value?.roleId;
      final newRoleId = next.value?.roleId;

      if (oldRoleId != null && newRoleId != null && oldRoleId != newRoleId) {
        debugPrint(
          'RoleChangeDetector: Role change detected from $oldRoleId to $newRoleId',
        );

        // Show notification to user
        scaffoldMessengerKey.currentState?.clearSnackBars();
        scaffoldMessengerKey.currentState?.showSnackBar(
          SnackBar(
            content: Row(
              children: [
                const Icon(Icons.security, color: Colors.white),
                const SizedBox(width: 12),
                const Expanded(
                  child: Text(
                    'Your access permissions have changed. Reloading app...',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
            backgroundColor: Colors.orange.shade800,
            duration: const Duration(seconds: 4),
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
          ),
        );

        // Re-initialize RBAC system and refresh routing
        Future.delayed(const Duration(milliseconds: 500), () async {
          try {
            // 1. Force reload profile and RBAC permissions
            final authService = ref.read(authServiceProvider);
            await authService.loadAndStoreUserProfile();
            await authService.syncPushNotificationToken();

            // 2. Refresh router to re-evaluate redirects and home page
            ref.read(routerProvider).refresh();

            debugPrint(
              'RoleChangeDetector: App successfully reloaded with new role',
            );
          } catch (e) {
            debugPrint('RoleChangeDetector: Error during role reload: $e');
          }
        });
      }
    });

    return child;
  }
}

/// A widget that listens for real-time changes to retailer_shop_links
/// and automatically refreshes the app state when links are created or updated for the current user.
class RetailerShopLinkChangeDetector extends ConsumerWidget {
  final Widget child;
  const RetailerShopLinkChangeDetector({super.key, required this.child});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.listen<
      AsyncValue<List<ModelRetailerShopLink>>
    >(retailerShopLinksStreamProvider, (previous, next) {
      // Only proceed if next has data
      if (!next.hasValue) return;
      if (previous == null || !previous.hasValue) return;

      final previousLinks = previous.value!;
      final currentLinks = next.value!;

      // Check if there are changes (additions, updates, or deletions)
      if (previousLinks.length != currentLinks.length ||
          _hasLinkChanges(previousLinks, currentLinks)) {
        debugPrint(
          'RetailerShopLinkChangeDetector: Retailer shop link changes detected',
        );

        // Show notification to user
        scaffoldMessengerKey.currentState?.clearSnackBars();
        scaffoldMessengerKey.currentState?.showSnackBar(
          SnackBar(
            content: Row(
              children: [
                const Icon(Icons.link, color: Colors.white),
                const SizedBox(width: 12),
                const Expanded(
                  child: Text(
                    'Your shop assignments have changed. Reloading app...',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
            backgroundColor: Colors.blue.shade800,
            duration: const Duration(seconds: 4),
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
          ),
        );

        // Refresh app state
        Future.delayed(const Duration(milliseconds: 500), () async {
          try {
            // 1. Force reload profile and RBAC permissions
            await ref.read(authServiceProvider).loadAndStoreUserProfile();

            // 2. Refresh router to re-evaluate redirects and home page
            ref.read(routerProvider).refresh();

            debugPrint(
              'RetailerShopLinkChangeDetector: App successfully reloaded with new shop links',
            );
          } catch (e) {
            debugPrint(
              'RetailerShopLinkChangeDetector: Error during reload: $e',
            );
          }
        });
      }
    });

    return child;
  }

  /// Check if there are actual changes in the retailer shop links
  bool _hasLinkChanges(
    List<ModelRetailerShopLink> previousLinks,
    List<ModelRetailerShopLink> currentLinks,
  ) {
    // Create maps for easier comparison
    final previousMap = {for (var link in previousLinks) link.linkId: link};
    final currentMap = {for (var link in currentLinks) link.linkId: link};

    // Check for changes in existing links
    for (final entry in previousMap.entries) {
      final linkId = entry.key;
      final previousLink = entry.value;
      final currentLink = currentMap[linkId];

      if (currentLink == null) {
        // Link was deleted
        return true;
      }

      // Check if link data changed (userId or shopId)
      if (previousLink.userId != currentLink.userId ||
          previousLink.shopId != currentLink.shopId) {
        return true;
      }
    }

    // Check for new links
    for (final linkId in currentMap.keys) {
      if (!previousMap.containsKey(linkId)) {
        // New link was added
        return true;
      }
    }

    return false;
  }
}

/// A widget that listens for internet connectivity changes
/// and shows localized toast notifications immediately.
class ConnectivityToastListener extends ConsumerStatefulWidget {
  final Widget child;
  const ConnectivityToastListener({super.key, required this.child});

  @override
  ConsumerState<ConnectivityToastListener> createState() =>
      _ConnectivityToastListenerState();
}

class _ConnectivityToastListenerState
    extends ConsumerState<ConnectivityToastListener> {
  bool? _previousStatus;

  @override
  Widget build(BuildContext context) {
    ref.listen<AsyncValue<bool>>(connectivityStatusProvider, (previous, next) {
      final isOnline = next.valueOrNull;
      if (isOnline == null) return;

      // Skip the very first emission to avoid showing toast on app start
      if (_previousStatus == null) {
        _previousStatus = isOnline;
        return;
      }

      // Only show toast when status actually changes
      if (_previousStatus == isOnline) return;
      _previousStatus = isOnline;

      final l10n = ref.read(l10nProvider);

      scaffoldMessengerKey.currentState?.clearSnackBars();
      scaffoldMessengerKey.currentState?.showSnackBar(
        SnackBar(
          content: Row(
            children: [
              Icon(isOnline ? Icons.wifi : Icons.wifi_off, color: Colors.white),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  isOnline
                      ? (l10n['internet_connected'] ?? 'Back online!')
                      : (l10n['internet_disconnected'] ??
                            'You are offline. Some features may not work.'),
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
          backgroundColor: isOnline
              ? Colors.green.shade700
              : Colors.red.shade700,
          duration: Duration(seconds: isOnline ? 3 : 5),
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ),
      );

      debugPrint(
        'ConnectivityToastListener: ${isOnline ? "Connected" : "Disconnected"}',
      );
    });

    return widget.child;
  }
}
