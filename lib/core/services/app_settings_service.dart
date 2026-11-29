import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'pro_service.dart';

class AppSettingsService extends ChangeNotifier {
  static final AppSettingsService instance = AppSettingsService._internal();
  AppSettingsService._internal();

  // Theme settings
  ThemeMode _themeMode = ThemeMode.dark;
  // 'green' (free default), 'cyan', 'emerald', 'violet', 'amber'
  String _accentKey = 'green';
  String _oddsFormat = 'Decimal'; // 'Decimal', 'Fractional', 'American'
  String _timeFormat = '24-hour'; // '24-hour', '12-hour'
  String _cardCurveRadius = 'subtle'; // 'subtle' (14px), 'high' (28px), 'ultra' (36px)

  // Alert & Notification settings
  bool _masterAlerts = true;
  bool _alertKickoff = true;
  bool _alertGoals = true;
  bool _alertAiHighConfidence = true;
  bool _alertValueBets = true;
  bool _alertDailyDigest = true;
  bool _alertSoundHaptics = true;

  // AI & Content settings
  bool _hasSeenOnboarding = false;
  bool _hideFinishedMatches = false;
  int _minConfidenceFilter = 50; // 50, 60, 70, 80
  bool _showExpectedValue = true;
  String _defaultHomeTab = 'Today';
  bool _showDynamicLiveIsland = true;
  bool _showLiveMatchesCarousel = true;
  bool _showLiveFilterChip = true;

  // Getters
  ThemeMode get themeMode => _themeMode;
  String get accentKey => _accentKey;
  String get oddsFormat => _oddsFormat;
  String get timeFormat => _timeFormat;
  String get cardCurveRadius => _cardCurveRadius;

  double get radiusLg {
    switch (_cardCurveRadius) {
      case 'subtle':
        return 14.0;
      case 'high':
        return 28.0;
      case 'ultra':
      default:
        return 36.0;
    }
  }

  double get radiusMd {
    switch (_cardCurveRadius) {
      case 'subtle':
        return 10.0;
      case 'high':
        return 20.0;
      case 'ultra':
      default:
        return 26.0;
    }
  }

  double get radiusSm {
    switch (_cardCurveRadius) {
      case 'subtle':
        return 8.0;
      case 'high':
        return 14.0;
      case 'ultra':
      default:
        return 18.0;
    }
  }

  String get cardCurveRadiusBadgeText {
    switch (_cardCurveRadius) {
      case 'subtle':
        return '14px (Subtle)';
      case 'high':
        return '28px (High)';
      case 'ultra':
      default:
        return '36px (Ultra Pill)';
    }
  }

  bool get masterAlerts => _masterAlerts;
  bool get alertKickoff => _alertKickoff;
  bool get alertGoals => _masterAlerts && _alertGoals;
  bool get alertAiHighConfidence => _masterAlerts && _alertAiHighConfidence;
  bool get alertValueBets => _masterAlerts && _alertValueBets;
  bool get alertDailyDigest => _alertDailyDigest;
  bool get alertSoundHaptics => _alertSoundHaptics;

  bool get hasSeenOnboarding => _hasSeenOnboarding;
  bool get hideFinishedMatches => _hideFinishedMatches;
  int get minConfidenceFilter => _minConfidenceFilter;
  bool get showExpectedValue => _showExpectedValue;
  String get defaultHomeTab => _defaultHomeTab;
  bool get showDynamicLiveIsland => _showDynamicLiveIsland;
  bool get showLiveMatchesCarousel => _showLiveMatchesCarousel;
  bool get showLiveFilterChip => _showLiveFilterChip;

  /// Effective brand colour.
  ///
  /// Accent switching is a Pro feature. Free users — including lapsed
  /// subscribers with a stale accent stored in preferences — always resolve to
  /// the brand green, so freemium never gets a dynamic theme.
  Color get accentColor {
    if (!ProService.instance.isPro) {
      return const Color(0xFF00D06C); // Scorecast Green (free default)
    }
    switch (_accentKey) {
      case 'cyan':
        return const Color(0xFF38BDF8); // Arctic Pulse
      case 'emerald':
        return const Color(0xFF10B981); // Emerald Gold
      case 'violet':
        return const Color(0xFF8B5CF6); // Neon Dusk
      case 'amber':
        return const Color(0xFFF59E0B); // Solar Flare
      case 'crimson':
        return const Color(0xFFEF4444); // Crimson Volt
      case 'indigo':
        return const Color(0xFF6366F1); // Cyber Indigo
      case 'rose':
        return const Color(0xFFF43F5E); // Rose Mint
      case 'lime':
        return const Color(0xFF84CC16); // Electric Lime
      case 'cobalt':
        return const Color(0xFF2563EB); // Cobalt Gold
      case 'magenta':
        return const Color(0xFFD946EF); // Hyper Magenta
      case 'coral':
        return const Color(0xFFFB7185); // Coral Teal
      case 'gold':
        return const Color(0xFFEAB308); // Royal Gold
      case 'ocean':
        return const Color(0xFF0EA5E9); // Deep Ocean
      case 'green':
      default:
        return const Color(0xFF00D06C); // Scorecast Mint (brand default)
    }
  }

  /// Bottom/secondary colour of the active dual-tone accent palette.
  Color get accentSecondaryColor {
    if (!ProService.instance.isPro) {
      return const Color(0xFF00E5FF); // Electric Cyan (free default)
    }
    switch (_accentKey) {
      case 'cyan':
        return const Color(0xFF8B5CF6);
      case 'emerald':
        return const Color(0xFFF59E0B);
      case 'violet':
        return const Color(0xFFEC4899);
      case 'amber':
        return const Color(0xFFEF4444);
      case 'crimson':
        return const Color(0xFFF97316);
      case 'indigo':
        return const Color(0xFF06B6D4);
      case 'rose':
        return const Color(0xFF10B981);
      case 'lime':
        return const Color(0xFF14B8A6);
      case 'cobalt':
        return const Color(0xFFFACC15);
      case 'magenta':
        return const Color(0xFF38BDF8);
      case 'coral':
        return const Color(0xFF2DD4BF);
      case 'gold':
        return const Color(0xFFA855F7);
      case 'ocean':
        return const Color(0xFF22C55E);
      case 'green':
      default:
        return const Color(0xFF00E5FF);
    }
  }

  LinearGradient get accentGradient => LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [accentColor, accentSecondaryColor],
      );

  Future<void> loadSettings() async {
    final prefs = await SharedPreferences.getInstance();

    // Theme mode
    final themeStr = prefs.getString('app_theme_mode') ?? 'dark';
    if (themeStr == 'light') {
      _themeMode = ThemeMode.light;
    } else if (themeStr == 'system') {
      _themeMode = ThemeMode.system;
    } else {
      _themeMode = ThemeMode.dark;
    }

    _accentKey = prefs.getString('app_accent_key') ?? 'green';
    _oddsFormat = prefs.getString('app_odds_format') ?? 'Decimal';
    _timeFormat = prefs.getString('app_time_format') ?? '24-hour';
    _cardCurveRadius = prefs.getString('app_card_curve_radius') ?? 'subtle';

    _masterAlerts = prefs.getBool('app_master_alerts') ?? true;
    _alertKickoff = prefs.getBool('app_alert_kickoff') ?? true;
    _alertGoals = prefs.getBool('app_alert_goals') ?? true;
    _alertAiHighConfidence = prefs.getBool('app_alert_ai_high_confidence') ?? true;
    _alertValueBets = prefs.getBool('app_alert_value_bets') ?? true;
    _alertDailyDigest = prefs.getBool('app_alert_daily_digest') ?? true;
    _alertSoundHaptics = prefs.getBool('app_alert_sound_haptics') ?? true;

    _hasSeenOnboarding = prefs.getBool('app_has_seen_onboarding') ?? false;
    _hideFinishedMatches = prefs.getBool('app_hide_finished_matches') ?? false;
    _minConfidenceFilter = prefs.getInt('app_min_confidence_filter') ?? 50;
    _showExpectedValue = prefs.getBool('app_show_expected_value') ?? true;
    _defaultHomeTab = prefs.getString('app_default_home_tab') ?? 'Today';
    _showDynamicLiveIsland = prefs.getBool('app_show_dynamic_live_island') ?? true;
    _showLiveMatchesCarousel =
        prefs.getBool('app_show_live_matches_carousel') ?? true;
    _showLiveFilterChip = prefs.getBool('app_show_live_filter_chip') ?? true;

    notifyListeners();
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    _themeMode = mode;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    final str = mode == ThemeMode.light
        ? 'light'
        : mode == ThemeMode.system
            ? 'system'
            : 'dark';
    await prefs.setString('app_theme_mode', str);
  }

  Future<void> setAccentKey(String key) async {
    _accentKey = key;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('app_accent_key', key);
  }

  Future<void> setOddsFormat(String format) async {
    _oddsFormat = format;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('app_odds_format', format);
  }

  Future<void> setTimeFormat(String format) async {
    _timeFormat = format;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('app_time_format', format);
  }

  Future<void> setMasterAlerts(bool value) async {
    _masterAlerts = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('app_master_alerts', value);
  }

  Future<void> setAlertKickoff(bool value) async {
    _alertKickoff = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('app_alert_kickoff', value);
  }

  Future<void> setAlertGoals(bool value) async {
    _alertGoals = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('app_alert_goals', value);
  }

  Future<void> setAlertAiHighConfidence(bool value) async {
    _alertAiHighConfidence = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('app_alert_ai_high_confidence', value);
  }

  Future<void> setAlertValueBets(bool value) async {
    _alertValueBets = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('app_alert_value_bets', value);
  }

  Future<void> setAlertDailyDigest(bool value) async {
    _alertDailyDigest = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('app_alert_daily_digest', value);
  }

  Future<void> setAlertSoundHaptics(bool value) async {
    _alertSoundHaptics = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('app_alert_sound_haptics', value);
  }

  Future<void> setHasSeenOnboarding(bool value) async {
    _hasSeenOnboarding = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('app_has_seen_onboarding', value);
  }

  Future<void> setHideFinishedMatches(bool value) async {
    _hideFinishedMatches = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('app_hide_finished_matches', value);
  }

  Future<void> setMinConfidenceFilter(int value) async {
    _minConfidenceFilter = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('app_min_confidence_filter', value);
  }

  Future<void> setShowExpectedValue(bool value) async {
    _showExpectedValue = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('app_show_expected_value', value);
  }

  Future<void> setDefaultHomeTab(String value) async {
    _defaultHomeTab = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('app_default_home_tab', value);
  }

  Future<void> setCardCurveRadius(String preset) async {
    _cardCurveRadius = preset;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('app_card_curve_radius', preset);
  }

  Future<void> setShowDynamicLiveIsland(bool value) async {
    _showDynamicLiveIsland = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('app_show_dynamic_live_island', value);
  }

  Future<void> setShowLiveMatchesCarousel(bool value) async {
    _showLiveMatchesCarousel = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('app_show_live_matches_carousel', value);
  }

  Future<void> setShowLiveFilterChip(bool value) async {
    _showLiveFilterChip = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('app_show_live_filter_chip', value);
  }

  Future<void> resetAllSettings() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('app_theme_mode');
    await prefs.remove('app_accent_key');
    await prefs.remove('app_odds_format');
    await prefs.remove('app_time_format');
    await prefs.remove('app_card_curve_radius');
    await prefs.remove('app_master_alerts');
    await prefs.remove('app_alert_kickoff');
    await prefs.remove('app_alert_goals');
    await prefs.remove('app_alert_ai_high_confidence');
    await prefs.remove('app_alert_value_bets');
    await prefs.remove('app_alert_daily_digest');
    await prefs.remove('app_alert_sound_haptics');
    await prefs.remove('app_hide_finished_matches');
    await prefs.remove('app_min_confidence_filter');
    await prefs.remove('app_show_expected_value');
    await prefs.remove('app_default_home_tab');
    await prefs.remove('app_show_dynamic_live_island');
    await prefs.remove('app_show_live_matches_carousel');
    await prefs.remove('app_show_live_filter_chip');
    await loadSettings();
  }
}
