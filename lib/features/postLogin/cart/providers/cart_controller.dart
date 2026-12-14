import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../../core/providers/app_config_provider.dart';
import '../services/cart_order_service.dart';
import 'cart_providers.dart';
import 'cart_view_logic.dart';
import 'package:flutter_supabase_order_app_mobile/core/providers/core_providers.dart';
import 'package:flutter_supabase_order_app_mobile/router/app_routes.dart';
import '../../purchase_orders/purchase_order_barrel.dart';
import '../../po_items/providers/po_item_providers.dart';
import '../../../../core/utils/dialogs.dart';
import '../../../../core/providers/localization_provider.dart';

final cartOrderServiceProvider = Provider(
  (ref) => CartOrderService(
    client: ref.watch(supabaseClientProvider),
    poService: ref.watch(purchaseOrderServiceProvider),
    poItemService: ref.watch(poItemServiceProvider),
  ),
);

class CartController {
  final Ref ref;
  final CartOrderService _orderService;

  CartController(this.ref) : _orderService = ref.read(cartOrderServiceProvider);

  Future<void> initPendingOrder(BuildContext context) async {
    // If already acknowledged, don't show
    if (ref.read(cartProvider).isPromptAcknowledged) return;

    // Wait for the cart to finish loading its initial state if it's currently loading
    // This is crucial for post-login redirects where the notifier just started
    if (ref.read(cartProvider).isLoading) {
      // Poll briefly for loading to finish (max 2 seconds)
      for (int i = 0; i < 10; i++) {
        await Future.delayed(const Duration(milliseconds: 200));
        if (!ref.read(cartProvider).isLoading) break;
      }
    }

    final cartState = ref.read(cartProvider);
    if (cartState.items.isEmpty || cartState.isPromptAcknowledged) return;

    // Show dialog after UI has rebuilt and role is determined
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!context.mounted) return;

      // Wait for role to be resolved (up to 3 seconds)
      String? roleName;
      for (int i = 0; i < 15; i++) {
        roleName = ref.read(roleNameProvider);
        if (roleName != null) break;
        await Future.delayed(const Duration(milliseconds: 200));
        if (!context.mounted) return;
      }

      final normalizedRole = roleName?.toLowerCase();
      final isGuestOrRetailer =
          normalizedRole == 'guest' || normalizedRole == 'retailer';

      if (isGuestOrRetailer) {
        // Re-check acknowledgement just before showing
        if (!ref.read(cartProvider).isPromptAcknowledged) {
          final viewData = ref.read(cartViewLogicProvider);
          final userId = ref.read(supabaseClientProvider).auth.currentUser?.id;
          if (userId != null &&
              !await _checkMinimumOrderValue(
                context,
                viewData,
                userId,
                roleName,
              )) {
            ref.read(cartProvider.notifier).markPromptAsAcknowledged();
            return;
          }
          if (!context.mounted) return;

          final l10n = ref.read(l10nProvider);
          final confirm = await _showConfirmDialog(
            context: context,
            title: l10n['place_pending_order_title'] ?? 'Place Pending Order?',
            message:
                l10n['place_pending_order_msg'] ??
                'You have items in your cart. Do you want to place this order now?',
            confirmLabel: l10n['place_order'] ?? 'Place Order',
            confirmColor: Colors.green,
          );

          if (confirm == true && context.mounted) {
            await placeOrder(context, viewData, isPending: true);
          }

          // Mark as acknowledged regardless of action
          ref.read(cartProvider.notifier).markPromptAsAcknowledged();
        }
      }
    });
  }

  Future<void> handleOrderAction(
    BuildContext context,
    ProcessedCartData viewData,
  ) async {
    final l10n = ref.read(l10nProvider);
    final session = ref.read(supabaseClientProvider).auth.currentSession;
    if (session == null) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              l10n['cart_saved_login'] ??
                  'Cart saved. Please login to complete your order.',
            ),
            backgroundColor: Colors.orange,
          ),
        );
        context.pushNamed(AppRoute.loginName);
      }
      return;
    }

    final roleName = ref.read(roleNameProvider)?.toLowerCase();
    final isAuthorized =
        roleName == 'salesperson' ||
        roleName == 'guest' ||
        roleName == 'retailer';

    if (!isAuthorized) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              l10n['only_authorized_order'] ??
                  'Only guest, salesperson, and retailer can place orders.',
            ),
            backgroundColor: Colors.orange,
          ),
        );
      }
      return;
    }

    final userId = session.user.id;
    if (!await _checkMinimumOrderValue(context, viewData, userId, roleName) ||
        !context.mounted) {
      return;
    }

    final confirm = await _showConfirmDialog(
      context: context,
      title: 'Place Order?',
      message: 'Are you sure you want to place this order?',
      confirmLabel: l10n['confirm'] ?? 'Confirm',
      confirmColor: Colors.green,
    );

    if (confirm == true && context.mounted) {
      await placeOrder(context, viewData);
    }
  }

  Future<void> placeOrder(
    BuildContext context,
    ProcessedCartData viewData, {
    bool isPending = false,
  }) async {
    final l10n = ref.read(l10nProvider);
    final userId = ref.read(supabaseClientProvider).auth.currentUser!.id;
    final roleName = ref.read(roleNameProvider);

    if (!await _checkMinimumOrderValue(context, viewData, userId, roleName) ||
        !context.mounted) {
      return;
    }

    showLoadingDialog(
      context: context,
      message: l10n['please_wait'] ?? 'Placing order...',
    );

    try {
      await _orderService.placeOrder(
        viewData: viewData,
        userId: userId,
        roleName: roleName,
      );

      if (context.mounted) {
        // Dismiss loading dialog
        Navigator.of(context).pop();

        // Show premium Thank You dialog
        await _showThankYouDialog(
          context,
          isGuest: roleName?.toLowerCase() == 'guest',
        );
      }
      ref.read(cartProvider.notifier).clearCart();
    } catch (e) {
      if (context.mounted) {
        // Dismiss loading dialog
        Navigator.of(context).pop();

        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to place order: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  Future<bool> _checkMinimumOrderValue(
    BuildContext context,
    ProcessedCartData viewData,
    String userId,
    String? roleName,
  ) async {
    if (roleName?.toLowerCase() != 'retailer') return true;

    int minimumOrderValue;
    try {
      minimumOrderValue = await _orderService.getRetailerMinimumOrderValue(
        userId,
      );
    } catch (error, stackTrace) {
      debugPrint(
        'Could not load retailer minimum order value; allowing order: '
        '$error\n$stackTrace',
      );
      return true;
    }

    final orderTotal = viewData.items.fold<double>(
      0,
      (total, processedItem) => total + (processedItem.item.itemPrice ?? 0),
    );
    if (minimumOrderValue <= 0 || orderTotal >= minimumOrderValue) return true;
    if (!context.mounted) return false;

    final l10n = ref.read(l10nProvider);
    final message =
        (l10n['minimum_order_value_msg'] ??
                'Order value must be at least ₹{minimum} (Minimum order value: '
                    '₹{minimum}). Your cart total is ₹{current} (Current total: '
                    '₹{current}). Please add more items.')
            .replaceAll('{minimum}', minimumOrderValue.toString())
            .replaceAll('{current}', orderTotal.toStringAsFixed(2));

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(
          (l10n['minimum_order_value_title'] ??
                  'Minimum order value is ₹{minimum}')
              .replaceAll('{minimum}', minimumOrderValue.toString()),
        ),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(l10n['continue_editing'] ?? 'Continue editing'),
          ),
        ],
      ),
    );
    return false;
  }

  Future<void> _openGuestActivationWhatsApp(BuildContext context) async {
    final rawPhoneNumber = ref
        .read(appConfigProvider)
        .valueOrNull
        ?.guestActivationWhatsappNumber;
    if (rawPhoneNumber == null || rawPhoneNumber.isEmpty) {
      _showWhatsAppError(
        context,
        'WhatsApp activation number is not configured. Please contact support.',
      );
      return;
    }

    final phoneNumber = rawPhoneNumber.replaceAll(RegExp(r'\D'), '');
    if (!RegExp(r'^\d{7,15}$').hasMatch(phoneNumber)) {
      _showWhatsAppError(
        context,
        'WhatsApp activation number is invalid. Please contact support.',
      );
      return;
    }

    final userEmail = ref.read(supabaseClientProvider).auth.currentUser?.email;
    final message =
        'नमस्ते YourOrder,\n\n'
        'इस ऑर्डर को पूरा करने के लिए कृपया मेरा शॉप अकाउंट एक्टिवेट करें।'
        '${userEmail == null || userEmail.isEmpty ? '' : '\n\n$userEmail'}';
    final whatsappUri = Uri.https('wa.me', '/$phoneNumber', {'text': message});

    try {
      final launched = await launchUrl(
        whatsappUri,
        mode: LaunchMode.externalApplication,
      );
      if (!context.mounted) return;
      if (!launched) {
        _showWhatsAppError(context, 'Unable to open WhatsApp.');
      }
    } catch (error) {
      if (context.mounted) {
        _showWhatsAppError(context, 'Unable to open WhatsApp: $error');
      }
    }
  }

  void _showWhatsAppError(BuildContext context, String message) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> clearCart(BuildContext context) async {
    final l10n = ref.read(l10nProvider);
    final confirm = await _showConfirmDialog(
      context: context,
      title: l10n['clear_cart_title'] ?? 'Empty Cart?',
      message: l10n['clear_cart_msg'] ?? 'Remove all items?',
      confirmLabel: l10n['clear_all'] ?? 'Clear All',
      confirmColor: Colors.red,
    );
    if (confirm == true) {
      ref.read(cartProvider.notifier).clearCart();
    }
  }

  Future<bool?> _showConfirmDialog({
    required BuildContext context,
    required String title,
    required String message,
    required String confirmLabel,
    Color? confirmColor,
  }) {
    return showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(backgroundColor: confirmColor),
            child: Text(
              confirmLabel,
              style: const TextStyle(color: Colors.white),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _showThankYouDialog(
    BuildContext context, {
    required bool isGuest,
  }) {
    final l10n = ref.read(l10nProvider);
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        final theme = Theme.of(dialogContext);
        return Dialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(28),
          ),
          elevation: 0,
          backgroundColor: Colors.transparent,
          child: Container(
            padding: const EdgeInsets.all(32),
            decoration: BoxDecoration(
              color: theme.colorScheme.surface,
              borderRadius: BorderRadius.circular(28),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.1),
                  blurRadius: 20,
                  offset: const Offset(0, 10),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: Colors.green.withValues(alpha: 0.1),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.check_circle_rounded,
                    color: Colors.green[700],
                    size: 64,
                  ),
                ),
                const SizedBox(height: 24),
                Text(
                  l10n['thank_you'] ?? 'Thank You!',
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.bold,
                    color: theme.colorScheme.onSurface,
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  l10n['order_success'] ??
                      'Your order has been placed successfully.',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 32),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: () async {
                      Navigator.of(dialogContext).pop();
                      if (isGuest) {
                        await _openGuestActivationWhatsApp(context);
                      }
                      if (context.mounted) {
                        context.goNamed('products');
                      }
                    },
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.green[700],
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                      ),
                    ),
                    child: Text(
                      l10n['continue_shopping'] ?? 'Continue Shopping',
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

final cartControllerProvider = Provider((ref) => CartController(ref));
