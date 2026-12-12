import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/providers/app_config_provider.dart';
import '../../core/providers/package_info_provider.dart';

class RetailerForceUpdateGate extends ConsumerWidget {
  final Widget child;

  const RetailerForceUpdateGate({super.key, required this.child});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return child;
    }

    final packageInfo = ref.watch(packageInfoProvider);
    final appConfigAsync = ref.watch(appConfigProvider);
    if (appConfigAsync.hasError) {
      debugPrint(
        'Could not load retailer update configuration: '
        '${appConfigAsync.error}',
      );
    }
    final appConfig = appConfigAsync.valueOrNull;

    return packageInfo.when(
      data: (info) {
        final currentBuildNumber = int.tryParse(info.buildNumber);
        if (appConfig == null ||
            currentBuildNumber == null ||
            !appConfig.requiresUpdate(currentBuildNumber)) {
          return child;
        }

        return _ForceUpdateScreen(packageInfo: info);
      },
      loading: () => child,
      error: (error, stackTrace) {
        debugPrint('Could not read retailer app version: $error');
        return _VersionCheckErrorScreen(
          onRetry: () => ref.invalidate(packageInfoProvider),
        );
      },
    );
  }
}

class _ForceUpdateScreen extends StatelessWidget {
  final PackageInfo packageInfo;

  const _ForceUpdateScreen({required this.packageInfo});

  Future<void> _openStore(BuildContext context) async {
    final storeUri = Uri.https('play.google.com', '/store/apps/details', {
      'id': packageInfo.packageName,
    });

    try {
      final opened = await launchUrl(
        storeUri,
        mode: LaunchMode.externalApplication,
      );
      if (!opened && context.mounted) {
        _showStoreError(context);
      }
    } catch (error) {
      debugPrint('Could not open retailer app listing: $error');
      if (context.mounted) {
        _showStoreError(context);
      }
    }
  }

  void _showStoreError(BuildContext context) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Could not open Google Play. Please update manually.'),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: Scaffold(
        body: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.system_update, size: 64),
                    const SizedBox(height: 20),
                    Text(
                      'Update required',
                      style: Theme.of(context).textTheme.headlineSmall,
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'A newer version of YourOrder is required to continue. '
                      'Please update the app from Google Play.',
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 24),
                    FilledButton.icon(
                      onPressed: () => _openStore(context),
                      icon: const Icon(Icons.open_in_new),
                      label: const Text('Update now'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _VersionCheckErrorScreen extends StatelessWidget {
  final VoidCallback onRetry;

  const _VersionCheckErrorScreen({required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('Could not verify the app version.'),
                const SizedBox(height: 16),
                FilledButton(onPressed: onRetry, child: const Text('Retry')),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
