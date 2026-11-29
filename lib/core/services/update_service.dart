import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:in_app_update/in_app_update.dart';

class UpdateService {
  /// Automatically checks and triggers the Flexible Update UI (Bottom Sheet)
  /// This matches the UI from your image.
  static Future<void> checkForUpdates({BuildContext? context}) async {
    // Cannot run on web
    if (kIsWeb) return;

    // Don't check for updates in debug mode to avoid unnecessary errors
    if (kDebugMode) {
      debugPrint('[UpdateService] Update checks disabled in debug mode');
      return;
    }

    try {
      debugPrint('[UpdateService] Checking for updates via Play Store...');

      // The package automatically uses your App ID from build.gradle
      AppUpdateInfo info = await InAppUpdate.checkForUpdate();

      if (info.updateAvailability == UpdateAvailability.updateAvailable) {
        debugPrint('[UpdateService] Update found: Version ${info.availableVersionCode}');

        // TRIGGERS THE BOTTOM SHEET UI (Flexible flow)
        // User can still use the app while it downloads.
        await InAppUpdate.startFlexibleUpdate();

        // Once the background download finishes, show a prompt to install/restart
        if (context != null && context.mounted) {
          _showRestartSnackbar(context);
        }
      } else {
        debugPrint('[UpdateService] App is already up to date.');
      }
    } catch (e) {
      debugPrint('[UpdateService] Native update failed: $e');
      // If the native process fails (e.g. Play Services missing),
      // we don't redirect to a URL anymore. You can log the error here.
    }
  }

  /// Shows a Snackbar to finalize the "Flexible" update installation
  static void _showRestartSnackbar(BuildContext context) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text('An update has just been downloaded.'),
        duration: const Duration(days: 1), // Keep it visible until action is taken
        backgroundColor: Colors.green[800],
        action: SnackBarAction(
          label: 'RESTART',
          textColor: Colors.white,
          onPressed: () async {
            // This closes the app and installs the update immediately
            await InAppUpdate.completeFlexibleUpdate();
          },
        ),
      ),
    );
  }
}
