import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../shared/widgets/shared_widget_barrel.dart';
import '../products/product_routes_json.dart';
import 'retailer_notification.dart';
import 'retailer_notification_providers.dart';

class RetailerNotificationsPage extends ConsumerWidget {
  const RetailerNotificationsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notificationsAsync = ref.watch(retailerNotificationsProvider);

    return Scaffold(
      appBar: const CustomAppBar(title: 'Notifications', showBack: false),
      drawer: const CustomDrawer(),
      body: notificationsAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => _ErrorView(
          message: 'Could not load notifications: $error',
          onRetry: () => ref.invalidate(retailerNotificationsProvider),
        ),
        data: (notifications) {
          if (notifications.isEmpty) {
            return RefreshIndicator(
              onRefresh: () async {
                ref.invalidate(retailerNotificationsProvider);
                await ref.read(retailerNotificationsProvider.future);
              },
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                children: const [
                  SizedBox(height: 140),
                  Icon(Icons.notifications_none, size: 56),
                  SizedBox(height: 12),
                  Center(child: Text('No notifications yet')),
                ],
              ),
            );
          }

          return RefreshIndicator(
            onRefresh: () async {
              ref.invalidate(retailerNotificationsProvider);
              await ref.read(retailerNotificationsProvider.future);
            },
            child: ListView.separated(
              physics: const AlwaysScrollableScrollPhysics(),
              itemCount: notifications.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (context, index) {
                final notification = notifications[index];
                return _NotificationTile(notification: notification);
              },
            ),
          );
        },
      ),
    );
  }
}

class _NotificationTile extends ConsumerWidget {
  const _NotificationTile({required this.notification});

  final RetailerNotification notification;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final timestamp = notification.deliveredAt?.toLocal();

    return ListTile(
      leading: Icon(
        notification.isUnread
            ? Icons.notifications_active
            : Icons.notifications_none,
        color: notification.isUnread ? theme.colorScheme.primary : null,
      ),
      title: Text(
        notification.title,
        style: TextStyle(
          fontWeight: notification.isUnread ? FontWeight.w700 : FontWeight.w400,
        ),
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(notification.body),
          const SizedBox(height: 4),
          Text(
            timestamp == null
                ? ''
                : DateFormat('d MMM yyyy, h:mm a').format(timestamp),
            style: theme.textTheme.bodySmall,
          ),
        ],
      ),
      trailing: notification.isUnread
          ? Icon(Icons.circle, size: 10, color: theme.colorScheme.primary)
          : null,
      onTap: () async {
        try {
          if (notification.isUnread) {
            await markRetailerNotificationRead(
              ref,
              notification.deliveryId,
              notification.campaignId,
            );
          }
          if (notification.campaignType == 'delivery_reminder' &&
              context.mounted) {
            context.goNamed(ProductsRoutesJson.listRouteName);
          }
        } catch (error) {
          if (!context.mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Could not open notification: $error')),
          );
        }
      },
    );
  }
}

class _ErrorView extends StatelessWidget {
  const _ErrorView({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 12),
            FilledButton(onPressed: onRetry, child: const Text('Try again')),
          ],
        ),
      ),
    );
  }
}
