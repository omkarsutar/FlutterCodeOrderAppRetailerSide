import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../features/postLogin/notifications/retailer_notification_providers.dart';
import '../../router/app_routes.dart';
import '../../core/providers/localization_provider.dart';

class CustomAppBar extends ConsumerWidget implements PreferredSizeWidget {
  final String title;
  final bool showBack;
  final List<Widget>? actions;

  const CustomAppBar({
    required this.title,
    this.showBack = true,
    this.actions,
    super.key,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final effectivelyShowBack = showBack && context.canPop();
    final currentLang = ref.watch(languageProvider);
    final unreadCountAsync = ref.watch(retailerUnreadNotificationCountProvider);
    final unreadCount = unreadCountAsync.valueOrNull ?? 0;
    final notificationLoadFailed = unreadCountAsync.hasError;

    return AppBar(
      leading: effectivelyShowBack
          ? IconButton(
              icon: const Icon(Icons.arrow_back),
              onPressed: () => context.pop(),
            )
          : null,
      title: Text(title),
      automaticallyImplyLeading: !effectivelyShowBack,
      actions: [
        Padding(
          padding: const EdgeInsets.only(right: 8.0),
          child: TextButton(
            onPressed: () =>
                ref.read(languageProvider.notifier).toggleLanguage(),
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.onPrimaryContainer,
              backgroundColor: Theme.of(
                context,
              ).colorScheme.primaryContainer.withValues(alpha: 0.3),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 12),
            ),
            child: Text(
              currentLang == AppLanguage.english
                  ? 'EN'
                  : currentLang == AppLanguage.hindi
                  ? 'हि'
                  : 'म',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
        ),
        IconButton(
          tooltip: notificationLoadFailed
              ? 'Could not load unread notifications'
              : 'Notifications',
          onPressed: () => context.pushNamed(AppRoute.notificationsName),
          icon: Badge(
            isLabelVisible: unreadCount > 0 || notificationLoadFailed,
            label: Text(
              notificationLoadFailed
                  ? '!'
                  : unreadCount > 99
                  ? '99+'
                  : unreadCount.toString(),
            ),
            child: const Icon(Icons.notifications_outlined),
          ),
        ),
        ...?actions,
      ],
    );
  }

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);
}
