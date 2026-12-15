import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../shared/widgets/shared_widget_barrel.dart';
import '../products/product_routes_json.dart';
import 'retailer_notification.dart';
import 'retailer_notification_providers.dart';

class RetailerNotificationsPage extends ConsumerStatefulWidget {
  const RetailerNotificationsPage({super.key});

  @override
  ConsumerState<RetailerNotificationsPage> createState() =>
      _RetailerNotificationsPageState();
}

class _RetailerNotificationsPageState
    extends ConsumerState<RetailerNotificationsPage> {
  bool _showUnreadOnly = false;

  String _dayGroupLabel(DateTime? timestamp) {
    if (timestamp == null) return 'Earlier';

    final localTimestamp = timestamp.toLocal();
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final yesterday = today.subtract(const Duration(days: 1));
    final date = DateTime(
      localTimestamp.year,
      localTimestamp.month,
      localTimestamp.day,
    );

    if (date == today) return 'Today';
    if (date == yesterday) return 'Yesterday';
    return DateFormat('d MMM yyyy').format(localTimestamp);
  }

  List<_NotificationGroup> _groupNotificationsByDay(
    List<RetailerNotification> notifications,
  ) {
    final groups = <String, List<RetailerNotification>>{};
    for (final notification in notifications) {
      final label = _dayGroupLabel(notification.deliveredAt);
      groups.putIfAbsent(label, () => []).add(notification);
    }
    return groups.entries
        .map(
          (entry) => _NotificationGroup(label: entry.key, items: entry.value),
        )
        .toList();
  }

  @override
  Widget build(BuildContext context) {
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

          final unreadCount = notifications
              .where((item) => item.isUnread)
              .length;
          final visibleNotifications = _showUnreadOnly
              ? notifications.where((item) => item.isUnread).toList()
              : notifications;
          final groups = _groupNotificationsByDay(visibleNotifications);

          return Column(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    ChoiceChip(
                      label: Text('All (${notifications.length})'),
                      selected: !_showUnreadOnly,
                      onSelected: (_) =>
                          setState(() => _showUnreadOnly = false),
                    ),
                    const SizedBox(width: 8),
                    ChoiceChip(
                      label: Text('Unread ($unreadCount)'),
                      selected: _showUnreadOnly,
                      onSelected: (_) => setState(() => _showUnreadOnly = true),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: RefreshIndicator(
                  onRefresh: () async {
                    ref.invalidate(retailerNotificationsProvider);
                    await ref.read(retailerNotificationsProvider.future);
                  },
                  child: visibleNotifications.isEmpty
                      ? ListView(
                          physics: const AlwaysScrollableScrollPhysics(),
                          children: const [
                            SizedBox(height: 140),
                            Icon(Icons.mark_email_read_outlined, size: 56),
                            SizedBox(height: 12),
                            Center(child: Text('No unread notifications')),
                          ],
                        )
                      : ListView.builder(
                          physics: const AlwaysScrollableScrollPhysics(),
                          itemCount: groups.length,
                          itemBuilder: (context, groupIndex) {
                            final group = groups[groupIndex];
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Container(
                                  width: double.infinity,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 16,
                                    vertical: 8,
                                  ),
                                  color: Theme.of(context)
                                      .colorScheme
                                      .surfaceContainerHighest
                                      .withValues(alpha: 0.6),
                                  child: Row(
                                    mainAxisAlignment:
                                        MainAxisAlignment.spaceBetween,
                                    children: [
                                      Text(
                                        group.label,
                                        style: Theme.of(context)
                                            .textTheme
                                            .labelLarge
                                            ?.copyWith(
                                              fontWeight: FontWeight.w700,
                                              color: Theme.of(
                                                context,
                                              ).colorScheme.onSurfaceVariant,
                                            ),
                                      ),
                                      Text(
                                        '${group.items.length}',
                                        style: Theme.of(context)
                                            .textTheme
                                            .labelMedium
                                            ?.copyWith(
                                              color: Theme.of(
                                                context,
                                              ).colorScheme.onSurfaceVariant,
                                            ),
                                      ),
                                    ],
                                  ),
                                ),
                                ...List.generate(group.items.length, (
                                  itemIndex,
                                ) {
                                  final notification = group.items[itemIndex];
                                  return Column(
                                    children: [
                                      _NotificationTile(
                                        notification: notification,
                                        showTimeOnly: group.label != 'Earlier',
                                      ),
                                      if (itemIndex < group.items.length - 1)
                                        const Divider(height: 1),
                                    ],
                                  );
                                }),
                              ],
                            );
                          },
                        ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _NotificationTile extends ConsumerWidget {
  const _NotificationTile({
    required this.notification,
    required this.showTimeOnly,
  });

  final RetailerNotification notification;
  final bool showTimeOnly;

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
                : DateFormat(
                    showTimeOnly ? 'h:mm a' : 'd MMM yyyy, h:mm a',
                  ).format(timestamp),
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

class _NotificationGroup {
  final String label;
  final List<RetailerNotification> items;

  const _NotificationGroup({required this.label, required this.items});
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
