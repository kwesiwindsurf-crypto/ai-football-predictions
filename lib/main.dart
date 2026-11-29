import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'core/services/ad_service.dart';
import 'core/services/api_service.dart';
import 'core/services/app_settings_service.dart';
import 'core/services/betting_tracker_service.dart';
import 'core/services/free_usage_service.dart';
import 'core/services/leagues_provider.dart';
import 'core/services/pro_service.dart';
import 'core/services/live_sync_engine.dart';
import 'core/services/matches_provider.dart';
import 'core/theme/app_theme.dart';
import 'features/splash/presentation/pages/splash_screen.dart';

import 'dart:ui';
import 'package:google_fonts/google_fonts.dart';

class CustomAppScrollBehavior extends MaterialScrollBehavior {
  const CustomAppScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => {
        PointerDeviceKind.touch,
        PointerDeviceKind.mouse,
        PointerDeviceKind.stylus,
        PointerDeviceKind.trackpad,
        PointerDeviceKind.unknown,
      };
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Allow GoogleFonts to use runtime fetching but fail gracefully without crashing
  GoogleFonts.config.allowRuntimeFetching = true;

  // Guard every startup service so a single init/cache failure never aborts
  // before runApp() in release builds.
  Future<void> safeInit(String label, FutureOr<void> Function() fn) async {
    try {
      await fn();
    } catch (e, st) {
      debugPrint('Startup init note ($label): $e\n$st');
    }
  }

  await safeInit('preWarmCache', () => ApiService.preWarmCache());
  await safeInit('LiveSyncEngine', () => LiveSyncEngine.instance.init());
  await safeInit('MatchesProvider', () => MatchesProvider.instance.init());
  await safeInit(
    'BettingTrackerService',
    () => BettingTrackerService.instance.init(),
  );
  await safeInit('LeaguesProvider', () => LeaguesProvider.instance.init());
  await safeInit('ProService', () => ProService.instance.init());
  await safeInit('FreeUsageService', () => FreeUsageService.instance.init());
  unawaited(safeInit('AdService', () => AdService.instance.init()));

  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: MatchesProvider.instance),
        ChangeNotifierProvider.value(value: BettingTrackerService.instance),
        ChangeNotifierProvider.value(value: LeaguesProvider.instance),
        ChangeNotifierProvider.value(value: AppSettingsService.instance),
        ChangeNotifierProvider.value(value: ProService.instance),
        ChangeNotifierProvider.value(value: FreeUsageService.instance),
        ChangeNotifierProvider.value(value: AdService.instance),
      ],
      child: const AIScorecastApp(),
    ),
  );
}

class AIScorecastApp extends StatelessWidget {
  const AIScorecastApp({super.key});

  @override
  Widget build(BuildContext context) {
    // Rebuild the whole theme when either the accent or the Pro entitlement
    // changes: accent switching is Pro-only, so a free/lapsed user must fall
    // back to brand green immediately.
    return ListenableBuilder(
      listenable: Listenable.merge([
        AppSettingsService.instance,
        ProService.instance,
      ]),
      builder: (context, _) {
        final settings = AppSettingsService.instance;
        final accent = settings.accentColor;
        final accentSecondary = settings.accentSecondaryColor;

        return MaterialApp(
          title: 'AI Scorecast',
          debugShowCheckedModeBanner: false,
          scrollBehavior: const CustomAppScrollBehavior(),
          themeMode: settings.themeMode,
          theme: AppTheme.lightTheme(accent, accentSecondary),
          darkTheme: AppTheme.darkTheme(accent, accentSecondary),
          home: const SplashScreen(),
        );
      },
    );
  }
}

