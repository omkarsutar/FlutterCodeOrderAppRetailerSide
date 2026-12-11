import 'dart:async';

import 'package:flutter_app_badger/flutter_app_badger.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/providers/auth_providers.dart';
import '../../../core/providers/core_providers.dart';
import 'retailer_notification.dart';

final retailerNotificationChangesProvider =
    StreamProvider.autoDispose<DateTime>((ref) {
      final client = ref.watch(supabaseClientProvider);
      final userId = client.auth.currentUser?.id;
      if (userId == null) return const Stream.empty();

      late final RealtimeChannel channel;
      final controller = StreamController<DateTime>();

      void emitChange() {
        if (!controller.isClosed) controller.add(DateTime.now());
      }

      channel = client.channel('retailer-notification-events:$userId')
        ..onPostgresChanges(
          event: PostgresChangeEvent.insert,
          schema: 'public',
          table: 'retailer_notification_events',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'user_id',
            value: userId,
          ),
          callback: (_) => emitChange(),
        )
        ..subscribe();

      ref.onDispose(() {
        channel.unsubscribe();
        controller.close();
      });

      return controller.stream;
    });

final retailerNotificationsProvider =
    FutureProvider.autoDispose<List<RetailerNotification>>((ref) async {
      final client = ref.watch(supabaseClientProvider);
      ref.watch(retailerNotificationChangesProvider);
      final userId = client.auth.currentUser?.id;
      if (userId == null) return const [];

      final rows = await client.rpc(
        'get_retailer_notifications',
        params: {'p_limit': 100},
      );
      return List<Map<String, dynamic>>.from(
        rows,
      ).map(RetailerNotification.fromMap).toList();
    });

final retailerUnreadNotificationCountProvider = FutureProvider.autoDispose<int>(
  (ref) async {
    final client = ref.watch(supabaseClientProvider);
    ref.watch(retailerNotificationChangesProvider);
    final userId = client.auth.currentUser?.id;
    if (userId == null) return 0;

    final count = await client.rpc('get_retailer_unread_notification_count');
    final unreadCount = count is num ? count.toInt() : 0;
    await FlutterAppBadger.updateBadgeCount(unreadCount);
    return unreadCount;
  },
);

Future<void> markRetailerNotificationRead(
  WidgetRef ref,
  String deliveryId,
  String campaignId,
) async {
  final client = ref.read(supabaseClientProvider);
  await client.rpc(
    'mark_retailer_notification_read',
    params: {'p_delivery_id': deliveryId},
  );
  ref.invalidate(retailerNotificationsProvider);
  ref.invalidate(retailerUnreadNotificationCountProvider);
  await ref
      .read(retailerPushNotificationServiceProvider)
      .dismissCampaignNotification(campaignId);
}

Future<void> markRetailerCampaignNotificationRead(
  WidgetRef ref,
  String campaignId,
) async {
  final client = ref.read(supabaseClientProvider);
  await client.rpc(
    'mark_retailer_campaign_notification_read',
    params: {'p_campaign_id': campaignId},
  );
  ref.invalidate(retailerNotificationsProvider);
  ref.invalidate(retailerUnreadNotificationCountProvider);
  await ref
      .read(retailerPushNotificationServiceProvider)
      .dismissCampaignNotification(campaignId);
}
