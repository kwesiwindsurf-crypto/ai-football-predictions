import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../../core/services/app_settings_service.dart';
import '../../../../core/services/matches_provider.dart';
import '../../../../core/services/analytics_service.dart';
import '../../../../core/services/notification_service.dart';
import '../../../../core/services/pro_service.dart';
import '../../../../core/widgets/app_tab_header.dart';
import '../../../../core/widgets/breathing_gradient.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../pro/presentation/pages/paywall_screen.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  final AppSettingsService _settings = AppSettingsService.instance;

  @override
  void initState() {
    super.initState();
    AnalyticsService.instance.logScreenView('SettingsScreen');
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return ListenableBuilder(
      listenable: Listenable.merge([_settings, ProService.instance]),
      builder: (context, _) {
        final primary = Theme.of(context).primaryColor;
        final textPrimary = AppTheme.textPrimaryOf(context);
        final textSecondary = AppTheme.textSecondaryOf(context);

        return Scaffold(
          backgroundColor: Theme.of(context).scaffoldBackgroundColor,
          appBar: AppTabHeader.asAppBar(
            context,
            icon: const Icon(Icons.tune_rounded),
            title: 'Settings',
            subtitle: 'Engine, alerts & theme',
            trailing: const AppTabHeaderBadge(label: 'v3.4'),
          ),
          body: ListView(
            padding: const EdgeInsets.symmetric(
              horizontal: 16.0,
              vertical: 8.0,
            ),
            children: [
              // VIP / Pro Member Banner
              _buildProBanner(),
              const SizedBox(height: 24),

              // SECTION 1: APPEARANCE & THEME
              _buildSectionHeader('APPEARANCE & THEME', textSecondary),
              _buildCardCurveRadiusSelector(),
              const SizedBox(height: 14),
              _buildGroupedCard([
                _buildThemeModeSelector(primary, textPrimary, textSecondary),
                _buildDivider(),
                _buildAccentColorSelector(primary, textPrimary, textSecondary),
                _buildDivider(),
                _buildSettingsTile(
                  icon: Icons.calculate_outlined,
                  iconBg: const Color(0xFF0EA5E9),
                  title: 'Odds Format',
                  subtitle: _settings.oddsFormat,
                  trailing: Icon(
                    Icons.chevron_right_rounded,
                    color: textSecondary,
                  ),
                  onTap: () => _showOddsFormatPicker(context),
                ),
                _buildDivider(),
                _buildSettingsTile(
                  icon: Icons.schedule_rounded,
                  iconBg: const Color(0xFF6366F1),
                  title: 'Time Format',
                  subtitle: _settings.timeFormat == '24-hour'
                      ? '24-Hour (20:45)'
                      : '12-Hour (8:45 PM)',
                  trailing: Icon(
                    Icons.chevron_right_rounded,
                    color: textSecondary,
                  ),
                  onTap: () => _showTimeFormatPicker(context),
                ),
                _buildDivider(),
                _buildSettingsTile(
                  icon: Icons.tab_rounded,
                  iconBg: const Color(0xFF8B5CF6),
                  title: 'Default Home Tab',
                  subtitle: (!ProService.instance.isPro &&
                          _settings.defaultHomeTab == 'Live')
                      ? 'Today'
                      : _settings.defaultHomeTab,
                  trailing: Icon(
                    Icons.chevron_right_rounded,
                    color: textSecondary,
                  ),
                  onTap: () => _showDefaultTabPicker(context),
                ),
              ]),
              const SizedBox(height: 24),

              // SECTION 2: NOTIFICATIONS & ALERTS
              _buildSectionHeader('NOTIFICATIONS & ALERTS', textSecondary),
              ListenableBuilder(
                listenable: ProService.instance,
                builder: (context, _) {
                  final isPro = ProService.instance.isPro;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _buildAlertsStatusCard(
                        primary,
                        textPrimary,
                        textSecondary,
                        isPro: isPro,
                      ),
                      const SizedBox(height: 10),
                      _buildGroupedCard([
                        _buildSwitchTile(
                          icon: Icons.today_rounded,
                          iconBg: const Color(0xFF0EA5E9),
                          title: 'Daily Picks Reminder',
                          subtitle:
                              'Don\'t forget to check today\'s picks (free)',
                          value: _settings.alertDailyDigest,
                          onChanged: (val) async {
                            await _settings.setAlertDailyDigest(val);
                            await NotificationService.instance
                                .syncDailyPicksReminder();
                          },
                          primary: primary,
                        ),
                        _buildDivider(),
                        ...(isPro
                            ? [
                                _buildSwitchTile(
                                  icon: Icons.notifications_active_rounded,
                                  iconBg: const Color(0xFF10B981),
                                  title: 'Match Notifications',
                                  subtitle:
                                      'In-app alerts only while matches are live',
                                  value: _settings.masterAlerts,
                                  onChanged: (val) =>
                                      _settings.setMasterAlerts(val),
                                  primary: primary,
                                ),
                                if (_settings.masterAlerts) ...[
                                  _buildDivider(),
                                  _buildSwitchTile(
                                    icon: Icons.alarm_on_rounded,
                                    iconBg: const Color(0xFF14B8A6),
                                    title: 'Kickoff Reminders',
                                    subtitle:
                                        '15 minutes before scheduled kickoff',
                                    value: _settings.alertKickoff,
                                    onChanged: (val) =>
                                        _settings.setAlertKickoff(val),
                                    primary: primary,
                                  ),
                                  _buildDivider(),
                                  _buildSwitchTile(
                                    icon: Icons.sports_soccer_rounded,
                                    iconBg: const Color(0xFF22C55E),
                                    title: 'Goal & Score Alerts',
                                    subtitle:
                                        'In-app alerts when an active live match scores',
                                    value: _settings.alertGoals,
                                    onChanged: (val) =>
                                        _settings.setAlertGoals(val),
                                    primary: primary,
                                  ),
                                  _buildDivider(),
                                  _buildSwitchTile(
                                    icon: Icons.auto_awesome_rounded,
                                    iconBg: const Color(0xFFA855F7),
                                    title: 'High AI Confidence Alerts',
                                    subtitle:
                                        'Notify on high value picks (>70% confidence)',
                                    value: _settings.alertAiHighConfidence,
                                    onChanged: (val) => _settings
                                        .setAlertAiHighConfidence(val),
                                    primary: primary,
                                  ),
                                  _buildDivider(),
                                  _buildSwitchTile(
                                    icon: Icons.trending_up_rounded,
                                    iconBg: const Color(0xFFEC4899),
                                    title: 'Value Bet (+EV) Signals',
                                    subtitle:
                                        'Market drops & mathematical value alerts',
                                    value: _settings.alertValueBets,
                                    onChanged: (val) =>
                                        _settings.setAlertValueBets(val),
                                    primary: primary,
                                  ),
                                  _buildDivider(),
                                  _buildSwitchTile(
                                    icon: Icons.vibration_rounded,
                                    iconBg: const Color(0xFF64748B),
                                    title: 'Sound & Haptic Feedback',
                                    subtitle: 'Vibrate on major match events',
                                    value: _settings.alertSoundHaptics,
                                    onChanged: (val) =>
                                        _settings.setAlertSoundHaptics(val),
                                    primary: primary,
                                  ),
                                ],
                              ]
                            : [
                                _buildProLockedAlertTile(
                                  context,
                                  icon: Icons.notifications_active_rounded,
                                  iconBg: const Color(0xFF10B981),
                                  title: 'Match Notifications',
                                  subtitle:
                                      'PRO only · live in-app match alerts',
                                  textSecondary: textSecondary,
                                ),
                                _buildDivider(),
                                _buildProLockedAlertTile(
                                  context,
                                  icon: Icons.alarm_on_rounded,
                                  iconBg: const Color(0xFF14B8A6),
                                  title: 'Kickoff Reminders',
                                  subtitle:
                                      'PRO only · 15 minutes before kickoff',
                                  textSecondary: textSecondary,
                                ),
                                _buildDivider(),
                                _buildProLockedAlertTile(
                                  context,
                                  icon: Icons.sports_soccer_rounded,
                                  iconBg: const Color(0xFF22C55E),
                                  title: 'Goal & Score Alerts',
                                  subtitle:
                                      'PRO only · instant live goal notifications',
                                  textSecondary: textSecondary,
                                ),
                                _buildDivider(),
                                _buildProLockedAlertTile(
                                  context,
                                  icon: Icons.auto_awesome_rounded,
                                  iconBg: const Color(0xFFA855F7),
                                  title: 'High AI Confidence Alerts',
                                  subtitle:
                                      'PRO only · >70% confidence pick alerts',
                                  textSecondary: textSecondary,
                                ),
                                _buildDivider(),
                                _buildProLockedAlertTile(
                                  context,
                                  icon: Icons.trending_up_rounded,
                                  iconBg: const Color(0xFFEC4899),
                                  title: 'Value Bet (+EV) Signals',
                                  subtitle:
                                      'PRO only · market drops & +EV alerts',
                                  textSecondary: textSecondary,
                                ),
                                _buildDivider(),
                                _buildProLockedAlertTile(
                                  context,
                                  icon: Icons.vibration_rounded,
                                  iconBg: const Color(0xFF64748B),
                                  title: 'Sound & Haptic Feedback',
                                  subtitle:
                                      'PRO only · vibrate on major match events',
                                  textSecondary: textSecondary,
                                ),
                              ]),
                      ]),
                    ],
                  );
                },
              ),
              const SizedBox(height: 24),

              // SECTION 3: FEED & DISPLAY
              _buildSectionHeader('FEED & DISPLAY', textSecondary),
              ListenableBuilder(
                listenable: ProService.instance,
                builder: (context, _) {
                  final isPro = ProService.instance.isPro;
                  return _buildGroupedCard([
                    _buildSwitchTile(
                      icon: Icons.visibility_off_outlined,
                      iconBg: const Color(0xFF6B7280),
                      title: 'Hide Finished Matches',
                      subtitle: 'Only show upcoming & live matches in feed',
                      value: _settings.hideFinishedMatches,
                      onChanged: (val) => _settings.setHideFinishedMatches(val),
                      primary: primary,
                    ),
                    _buildDivider(),
                    if (isPro) ...[
                      _buildSwitchTile(
                        icon: Icons.bolt_rounded,
                        iconBg: const Color(0xFF00D06C),
                        title: 'Dynamic Live Island',
                        subtitle:
                            'Floating live score pill in the home header',
                        value: _settings.showDynamicLiveIsland,
                        onChanged: (val) =>
                            _settings.setShowDynamicLiveIsland(val),
                        primary: primary,
                      ),
                      _buildDivider(),
                      _buildSwitchTile(
                        icon: Icons.view_carousel_rounded,
                        iconBg: const Color(0xFFEF4444),
                        title: 'Live Matches Carousel',
                        subtitle:
                            'Horizontal live match cards at top of feed',
                        value: _settings.showLiveMatchesCarousel,
                        onChanged: (val) =>
                            _settings.setShowLiveMatchesCarousel(val),
                        primary: primary,
                      ),
                      _buildDivider(),
                      _buildSwitchTile(
                        icon: Icons.sensors_rounded,
                        iconBg: const Color(0xFFF59E0B),
                        title: 'Live Filter Tab',
                        subtitle: 'Quick LIVE filter pill in the date bar',
                        value: _settings.showLiveFilterChip,
                        onChanged: (val) =>
                            _settings.setShowLiveFilterChip(val),
                        primary: primary,
                      ),
                    ] else ...[
                      _buildProLockedAlertTile(
                        context,
                        icon: Icons.bolt_rounded,
                        iconBg: const Color(0xFF00D06C),
                        title: 'Dynamic Live Island',
                        subtitle:
                            'PRO only · floating live score pill in header',
                        textSecondary: textSecondary,
                      ),
                      _buildDivider(),
                      _buildProLockedAlertTile(
                        context,
                        icon: Icons.view_carousel_rounded,
                        iconBg: const Color(0xFFEF4444),
                        title: 'Live Matches Carousel',
                        subtitle:
                            'PRO only · live match cards at top of feed',
                        textSecondary: textSecondary,
                      ),
                      _buildDivider(),
                      _buildProLockedAlertTile(
                        context,
                        icon: Icons.sensors_rounded,
                        iconBg: const Color(0xFFF59E0B),
                        title: 'Live Filter Tab',
                        subtitle: 'PRO only · quick LIVE filter in date bar',
                        textSecondary: textSecondary,
                      ),
                    ],
                  ]);
                },
              ),
              const SizedBox(height: 24),

              // SECTION 4: AI PREDICTIONS & ANALYTICS
              _buildSectionHeader('AI ENGINE & PREDICTIONS', textSecondary),
              ListenableBuilder(
                listenable: ProService.instance,
                builder: (context, _) {
                  final isPro = ProService.instance.isPro;
                  return _buildGroupedCard([
                    _buildSettingsTile(
                      icon: Icons.tune_rounded,
                      iconBg: const Color(0xFF8B5CF6),
                      title: 'Confidence Filter',
                      subtitle: isPro
                          ? 'Min ${_settings.minConfidenceFilter}% confidence'
                          : 'Min ${_settings.minConfidenceFilter}% · 70%+ is PRO',
                      trailing: Icon(
                        isPro
                            ? Icons.chevron_right_rounded
                            : Icons.lock_outline_rounded,
                        color: textSecondary,
                      ),
                      onTap: () => _showConfidenceFilterPicker(context),
                    ),
                    _buildDivider(),
                    if (isPro)
                      _buildSwitchTile(
                        icon: Icons.insights_rounded,
                        iconBg: const Color(0xFF10B981),
                        title: 'Expected Value (+EV) Badges',
                        subtitle:
                            'Display positive EV percentage on match cards',
                        value: _settings.showExpectedValue,
                        onChanged: (val) => _settings.setShowExpectedValue(val),
                        primary: primary,
                      )
                    else
                      _buildSettingsTile(
                        icon: Icons.insights_rounded,
                        iconBg: const Color(0xFF10B981),
                        title: 'Expected Value (+EV) Badges',
                        subtitle: 'PRO only · unlock EV insights',
                        trailing: Icon(
                          Icons.lock_outline_rounded,
                          color: textSecondary,
                        ),
                        onTap: () => PaywallScreen.open(context),
                      ),
                  ]);
                },
              ),
              const SizedBox(height: 24),

              // SECTION 5: APP MAINTENANCE & INFO
              _buildSectionHeader('DATA & ABOUT', textSecondary),
              _buildGroupedCard([
                _buildSettingsTile(
                  icon: Icons.cleaning_services_rounded,
                  iconBg: const Color(0xFFEF4444),
                  title: 'Clear Cache & Sync Data',
                  subtitle: 'Refresh local storage and match history',
                  trailing: const Icon(
                    Icons.arrow_forward_ios_rounded,
                    size: 14,
                  ),
                  onTap: () => _clearCache(context),
                ),
                _buildDivider(),
                _buildSettingsTile(
                  icon: Icons.restore_rounded,
                  iconBg: const Color(0xFF64748B),
                  title: 'Reset All Preferences',
                  subtitle: 'Restore factory default settings',
                  trailing: const Icon(
                    Icons.arrow_forward_ios_rounded,
                    size: 14,
                  ),
                  onTap: () => _confirmResetPreferences(context),
                ),
                _buildDivider(),
                _buildSettingsTile(
                  icon: Icons.info_outline_rounded,
                  iconBg: const Color(0xFF3B82F6),
                  title: 'App Version',
                  subtitle: 'v1.4.2 · Pro Neural Engine',
                  trailing: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.green.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: const Text(
                      'Latest',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: Colors.green,
                      ),
                    ),
                  ),
                ),
                _buildDivider(),
                _buildSettingsTile(
                  icon: Icons.privacy_tip_outlined,
                  iconBg: const Color(0xFF6366F1),
                  title: 'Privacy & Terms',
                  subtitle: 'Data usage & prediction disclaimer',
                  trailing: Icon(
                    Icons.chevron_right_rounded,
                    color: textSecondary,
                  ),
                  onTap: () => _showPrivacyDialog(context),
                ),
              ]),
              const SizedBox(height: 32),
            ],
          ),
        );
      },
    );
  }

  // --- SECTION WIDGETS ---

  Widget _buildSectionHeader(String title, Color textColor) {
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 8),
      child: Text(
        title,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.bold,
          letterSpacing: 0.8,
          color: textColor,
        ),
      ),
    );
  }

  Widget _buildGroupedCard(List<Widget> children) {
    final surface = AppTheme.surfaceOf(context);
    final borderColor = AppTheme.cardBorderOf(context);

    return Container(
      decoration: BoxDecoration(
        color: surface,
        borderRadius: BorderRadius.circular(AppTheme.radiusLg),
        border: Border.all(color: borderColor, width: 0.8),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.03),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(children: children),
    );
  }

  Widget _buildDivider() {
    final borderColor = AppTheme.cardBorderOf(context);
    return Divider(height: 1, indent: 58, thickness: 0.7, color: borderColor);
  }

  Widget _buildSettingsTile({
    required IconData icon,
    required Color iconBg,
    required String title,
    required String subtitle,
    Widget? trailing,
    VoidCallback? onTap,
  }) {
    final textPrimary = AppTheme.textPrimaryOf(context);
    final textSecondary = AppTheme.textSecondaryOf(context);

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: iconBg.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(icon, size: 20, color: iconBg),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: TextStyle(fontSize: 12, color: textSecondary),
                  ),
                ],
              ),
            ),
            ?trailing,
          ],
        ),
      ),
    );
  }

  Widget _buildProLockedAlertTile(
    BuildContext context, {
    required IconData icon,
    required Color iconBg,
    required String title,
    required String subtitle,
    required Color textSecondary,
  }) {
    return _buildSettingsTile(
      icon: icon,
      iconBg: iconBg,
      title: title,
      subtitle: subtitle,
      trailing: Icon(Icons.lock_outline_rounded, color: textSecondary),
      onTap: () => PaywallScreen.open(context),
    );
  }

  Widget _buildAlertsStatusCard(
    Color primary,
    Color textPrimary,
    Color textSecondary, {
    required bool isPro,
  }) {
    if (!isPro) {
      return GestureDetector(
        onTap: () => PaywallScreen.open(context),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: primary.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: primary.withValues(alpha: 0.28)),
          ),
          child: Row(
            children: [
              Icon(Icons.lock_outline_rounded, size: 18, color: primary),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Live alerts are a PRO feature · Upgrade to enable',
                  style: TextStyle(
                    color: textPrimary,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Icon(Icons.chevron_right_rounded, size: 18, color: primary),
            ],
          ),
        ),
      );
    }

    // Mirrors the status that used to live behind the Matches bell icon.
    return ListenableBuilder(
      listenable: MatchesProvider.instance,
      builder: (context, _) {
        final alertsOn = _settings.masterAlerts;
        final isLiveNow = MatchesProvider.instance.hasLiveMatches;
        final label = !alertsOn
            ? 'Alerts paused'
            : (isLiveNow
                  ? 'Live alerts active now'
                  : 'Quiet until a live match kicks off');
        final color = !alertsOn
            ? textSecondary
            : (isLiveNow ? primary : AppTheme.secondary);

        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: color.withValues(alpha: 0.28)),
          ),
          child: Row(
            children: [
              Icon(
                alertsOn && isLiveNow
                    ? Icons.notifications_active_rounded
                    : Icons.notifications_none_rounded,
                size: 18,
                color: color,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    color: textPrimary,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildSwitchTile({
    required IconData icon,
    required Color iconBg,
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
    required Color primary,
  }) {
    final textPrimary = AppTheme.textPrimaryOf(context);
    final textSecondary = AppTheme.textSecondaryOf(context);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: iconBg.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, size: 20, color: iconBg),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: TextStyle(fontSize: 12, color: textSecondary),
                ),
              ],
            ),
          ),
          Switch(
            value: value,
            activeThumbColor: primary,
            activeTrackColor: primary.withValues(alpha: 0.4),
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }

  // --- CARD CURVE RADIUS SELECTOR ---

  Widget _buildCardCurveRadiusSelector() {
    final surface = AppTheme.surfaceOf(context);
    final borderColor = AppTheme.cardBorderOf(context);
    final textSecondary = AppTheme.textSecondaryOf(context);
    final currentPreset = _settings.cardCurveRadius;
    final badgeLabel = _settings.cardCurveRadiusBadgeText;

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: surface,
        borderRadius: BorderRadius.circular(AppTheme.radiusLg),
        border: Border.all(color: borderColor, width: 1),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.12),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header: Shapes Icon + CARD CURVE RADIUS + Badge
          Row(
            children: [
              Expanded(
                child: Row(
                  children: [
                    _buildShapesIcon(),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        'CARD CURVE RADIUS',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 0.6,
                          color: AppTheme.textPrimaryOf(context),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                fit: FlexFit.loose,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFF00D06C).withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(AppTheme.radiusPill),
                    border: Border.all(
                      color: const Color(0xFF00D06C).withValues(alpha: 0.28),
                      width: 1,
                    ),
                  ),
                  child: Text(
                    badgeLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF00D06C),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            'Adjust the corner curvature of match cards, leagues, and modals live:',
            style: TextStyle(fontSize: 13, height: 1.35, color: textSecondary),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: _buildCurveRadiusButton(
                  title: 'Subtle',
                  sizeLabel: '14px',
                  presetKey: 'subtle',
                  isSelected: currentPreset == 'subtle',
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _buildCurveRadiusButton(
                  title: 'High',
                  sizeLabel: '28px',
                  presetKey: 'high',
                  isSelected: currentPreset == 'high',
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _buildCurveRadiusButton(
                  title: 'Ultra',
                  sizeLabel: '36px',
                  presetKey: 'ultra',
                  isSelected: currentPreset == 'ultra',
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildCurveRadiusButton({
    required String title,
    required String sizeLabel,
    required String presetKey,
    required bool isSelected,
  }) {
    final textPrimary = AppTheme.textPrimaryOf(context);
    final textSecondary = AppTheme.textSecondaryOf(context);
    final isDark = AppTheme.isDark(context);
    final isPro = ProService.instance.isPro;
    // 'subtle' (14px) is free default; 'high' (28px) and 'ultra' (36px) are Pro gated
    final isLocked = !isPro && presetKey != 'subtle';

    final unselectedBg = isDark
        ? const Color(0xFF161C24)
        : const Color(0xFFF1F5F9);
    final unselectedBorder = isDark
        ? const Color(0xFF263040)
        : const Color(0xFFCBD5E1);

    return GestureDetector(
      onTap: () {
        if (isLocked) {
          PaywallScreen.open(context);
          return;
        }
        _settings.setCardCurveRadius(presetKey);
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(vertical: 14),
        decoration: BoxDecoration(
          color: isSelected ? const Color(0xFF00D06C) : unselectedBg,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: isSelected ? const Color(0xFF00D06C) : unselectedBorder,
            width: isSelected ? 1.5 : 1,
          ),
          boxShadow: isSelected
              ? [
                  BoxShadow(
                    color: const Color(0xFF00D06C).withValues(alpha: 0.35),
                    blurRadius: 10,
                    offset: const Offset(0, 3),
                  ),
                ]
              : null,
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: isSelected ? FontWeight.w900 : FontWeight.w600,
                    color: isSelected ? Colors.black : textPrimary,
                  ),
                ),
                if (isLocked) ...[
                  const SizedBox(width: 4),
                  Icon(
                    Icons.lock_rounded,
                    size: 13,
                    color: isSelected ? Colors.black : textSecondary,
                  ),
                ],
              ],
            ),
            const SizedBox(height: 3),
            Text(
              sizeLabel,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                color: isSelected ? const Color(0xFF0A2E16) : textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildShapesIcon() {
    const color = Color(0xFF00D06C);
    return SizedBox(
      width: 18,
      height: 18,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          CustomPaint(
            size: const Size(10, 8),
            painter: const _TrianglePainter(color),
          ),
          const SizedBox(height: 2),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 5.5,
                height: 5.5,
                decoration: const BoxDecoration(
                  color: color,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 3),
              Container(
                width: 5.5,
                height: 5.5,
                decoration: const BoxDecoration(
                  color: color,
                  shape: BoxShape.circle,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // --- THEME & ACCENT PICKERS ---

  Widget _buildThemeModeSelector(
    Color primary,
    Color textPrimary,
    Color textSecondary,
  ) {
    return Padding(
      padding: const EdgeInsets.all(16.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: primary.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(Icons.palette_rounded, size: 20, color: primary),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'App Theme',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Choose your preferred appearance mode',
                      style: TextStyle(fontSize: 12, color: textSecondary),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          // 3-way segmented controller
          Row(
            children: [
              Expanded(
                child: _buildThemeSegmentOption(
                  title: 'Light',
                  icon: Icons.light_mode_rounded,
                  mode: ThemeMode.light,
                  isSelected: _settings.themeMode == ThemeMode.light,
                  primary: primary,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _buildThemeSegmentOption(
                  title: 'Dark',
                  icon: Icons.dark_mode_rounded,
                  mode: ThemeMode.dark,
                  isSelected: _settings.themeMode == ThemeMode.dark,
                  primary: primary,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _buildThemeSegmentOption(
                  title: 'System',
                  icon: Icons.phone_android_rounded,
                  mode: ThemeMode.system,
                  isSelected: _settings.themeMode == ThemeMode.system,
                  primary: primary,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildThemeSegmentOption({
    required String title,
    required IconData icon,
    required ThemeMode mode,
    required bool isSelected,
    required Color primary,
  }) {
    final borderColor = AppTheme.cardBorderOf(context);
    final textPrimary = AppTheme.textPrimaryOf(context);

    return GestureDetector(
      onTap: () => _settings.setThemeMode(mode),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(
          color: isSelected
              ? primary.withValues(alpha: 0.15)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isSelected ? primary : borderColor,
            width: isSelected ? 1.5 : 1,
          ),
        ),
        child: Column(
          children: [
            Icon(
              icon,
              size: 20,
              color: isSelected ? primary : AppTheme.textSecondaryOf(context),
            ),
            const SizedBox(height: 4),
            Text(
              title,
              style: TextStyle(
                fontSize: 12,
                fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                color: isSelected ? primary : textPrimary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAccentColorSelector(
    Color primary,
    Color textPrimary,
    Color textSecondary,
  ) {
    final accents = [
      (
        key: 'green',
        name: 'Scorecast Mint',
        top: const Color(0xFF00D06C),
        bottom: const Color(0xFF00E5FF),
      ),
      (
        key: 'cyan',
        name: 'Arctic Pulse',
        top: const Color(0xFF38BDF8),
        bottom: const Color(0xFF8B5CF6),
      ),
      (
        key: 'emerald',
        name: 'Emerald Gold',
        top: const Color(0xFF10B981),
        bottom: const Color(0xFFF59E0B),
      ),
      (
        key: 'violet',
        name: 'Neon Dusk',
        top: const Color(0xFF8B5CF6),
        bottom: const Color(0xFFEC4899),
      ),
      (
        key: 'amber',
        name: 'Solar Flare',
        top: const Color(0xFFF59E0B),
        bottom: const Color(0xFFEF4444),
      ),
      (
        key: 'crimson',
        name: 'Crimson Volt',
        top: const Color(0xFFEF4444),
        bottom: const Color(0xFFF97316),
      ),
      (
        key: 'indigo',
        name: 'Cyber Indigo',
        top: const Color(0xFF6366F1),
        bottom: const Color(0xFF06B6D4),
      ),
      (
        key: 'rose',
        name: 'Rose Mint',
        top: const Color(0xFFF43F5E),
        bottom: const Color(0xFF10B981),
      ),
      (
        key: 'lime',
        name: 'Electric Lime',
        top: const Color(0xFF84CC16),
        bottom: const Color(0xFF14B8A6),
      ),
      (
        key: 'cobalt',
        name: 'Cobalt Gold',
        top: const Color(0xFF2563EB),
        bottom: const Color(0xFFFACC15),
      ),
      (
        key: 'magenta',
        name: 'Hyper Magenta',
        top: const Color(0xFFD946EF),
        bottom: const Color(0xFF38BDF8),
      ),
      (
        key: 'coral',
        name: 'Coral Teal',
        top: const Color(0xFFFB7185),
        bottom: const Color(0xFF2DD4BF),
      ),
      (
        key: 'gold',
        name: 'Royal Gold',
        top: const Color(0xFFEAB308),
        bottom: const Color(0xFFA855F7),
      ),
      (
        key: 'ocean',
        name: 'Deep Ocean',
        top: const Color(0xFF0EA5E9),
        bottom: const Color(0xFF22C55E),
      ),
    ];

    final isPro = ProService.instance.isPro;
    final activeKey = isPro ? _settings.accentKey : 'green';
    final activePalette = accents.firstWhere(
      (a) => a.key == activeKey,
      orElse: () => accents.first,
    );

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: const [0.5, 0.5],
                    colors: [
                      activePalette.top.withValues(alpha: 0.25),
                      activePalette.bottom.withValues(alpha: 0.25),
                    ],
                  ),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: activePalette.top.withValues(alpha: 0.35),
                  ),
                ),
                child: Icon(Icons.color_lens_rounded, size: 20, color: primary),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Accent Palette',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      isPro
                          ? '${activePalette.name} · 2-tone theme'
                          : 'Scorecast Mint is free · 13 more combos with PRO',
                      style: TextStyle(
                        fontSize: 12,
                        color: isPro ? textSecondary : const Color(0xFF00D06C),
                        fontWeight: isPro ? FontWeight.normal : FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              children: [
                for (int i = 0; i < accents.length; i++) ...[
                  if (i > 0) const SizedBox(width: 12),
                  Builder(
                    builder: (context) {
                      final acc = accents[i];
                      final isSelected = activeKey == acc.key;
                      final isLocked = !isPro && acc.key != 'green';

                      return Tooltip(
                        message: acc.name,
                        child: GestureDetector(
                          onTap: () {
                            if (isLocked) {
                              PaywallScreen.open(context);
                              return;
                            }
                            _settings.setAccentKey(acc.key);
                          },
                          child: Container(
                            width: 34,
                            height: 34,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                stops: const [0.5, 0.5],
                                colors: [acc.top, acc.bottom],
                              ),
                              border: Border.all(
                                color: isSelected
                                    ? Colors.white
                                    : Colors.white.withValues(alpha: 0.16),
                                width: isSelected ? 2.5 : 1,
                              ),
                              boxShadow: isSelected
                                  ? [
                                      BoxShadow(
                                        color: acc.top.withValues(alpha: 0.45),
                                        blurRadius: 8,
                                        offset: const Offset(0, -2),
                                      ),
                                      BoxShadow(
                                        color: acc.bottom.withValues(
                                          alpha: 0.45,
                                        ),
                                        blurRadius: 8,
                                        offset: const Offset(0, 2),
                                      ),
                                    ]
                                  : null,
                            ),
                            child: Center(
                              child: isSelected
                                  ? Container(
                                      padding: const EdgeInsets.all(2),
                                      decoration: BoxDecoration(
                                        color: Colors.black.withValues(
                                          alpha: 0.45,
                                        ),
                                        shape: BoxShape.circle,
                                      ),
                                      child: const Icon(
                                        Icons.check_rounded,
                                        size: 15,
                                        color: Colors.white,
                                      ),
                                    )
                                  : (isLocked
                                        ? Container(
                                            padding: const EdgeInsets.all(2.5),
                                            decoration: BoxDecoration(
                                              color: Colors.black.withValues(
                                                alpha: 0.45,
                                              ),
                                              shape: BoxShape.circle,
                                            ),
                                            child: const Icon(
                                              Icons.lock_rounded,
                                              size: 12,
                                              color: Colors.white,
                                            ),
                                          )
                                        : null),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  // --- PRO BANNER ---

  Widget _buildProBanner() {
    final isDark = AppTheme.isDark(context);
    return ListenableBuilder(
      listenable: ProService.instance,
      builder: (context, _) {
        final isPro = ProService.instance.isPro;
        final accent = AppSettingsService.instance.accentColor;
        return GestureDetector(
          onTap: () => PaywallScreen.open(context),
          behavior: HitTestBehavior.opaque,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              // Dark mode keeps the dark premium slab; light mode gets a clean
              // mint tint so the banner doesn't read as a black block on white.
              color: isDark ? const Color(0xFF09140F) : const Color(0xFFE9F7EF),
              borderRadius: BorderRadius.circular(36),
              border: Border.all(
                color: accent.withValues(alpha: isDark ? 0.35 : 0.3),
                width: 1.2,
              ),
            ),
            child: Row(
              children: [
                BreathingTile(
                  size: 44,
                  radius: 16,
                  child: Center(
                    child: _CrownIcon(size: 22, color: Colors.white),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        isPro ? 'AI Scorecast PRO' : 'AI Scorecast',
                        style: TextStyle(
                          color: isDark
                              ? Colors.white
                              : AppTheme.textPrimaryOf(context),
                          fontSize: 16.5,
                          fontWeight: FontWeight.w900,
                          letterSpacing: -0.2,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        isPro
                            ? '${ProService.instance.planLabel} · ads removed'
                            : 'Ad-free insights, filters & unlimited picks',
                        style: TextStyle(
                          color: isDark
                              ? const Color(0xFF94A3B8)
                              : const Color(0xFF52796F),
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: accent,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    isPro ? 'ACTIVE' : 'GO PRO',
                    style: const TextStyle(
                      color: Colors.black,
                      fontWeight: FontWeight.w900,
                      fontSize: 11,
                      letterSpacing: 0.6,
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

  // --- MODAL PICKERS ---

  void _showOddsFormatPicker(BuildContext context) {
    _showSelectionSheet(
      title: 'Select Odds Format',
      options: ['Decimal', 'Fractional', 'American'],
      current: _settings.oddsFormat,
      onSelect: (val) => _settings.setOddsFormat(val),
    );
  }

  void _showTimeFormatPicker(BuildContext context) {
    _showSelectionSheet(
      title: 'Select Time Format',
      options: ['24-hour', '12-hour'],
      current: _settings.timeFormat,
      onSelect: (val) => _settings.setTimeFormat(val),
    );
  }

  void _showDefaultTabPicker(BuildContext context) {
    final isPro = ProService.instance.isPro;
    _showSelectionSheet(
      title: 'Default Home Tab',
      options: const ['Today', 'Tomorrow', 'Live'],
      lockedOptions: isPro ? const {} : const {'Live'},
      formatLabel: (val) => (val == 'Live' && !isPro) ? 'Live (PRO)' : val,
      current: (!isPro && _settings.defaultHomeTab == 'Live')
          ? 'Today'
          : _settings.defaultHomeTab,
      onSelect: (val) => _settings.setDefaultHomeTab(val),
    );
  }

  void _showConfidenceFilterPicker(BuildContext context) {
    final isPro = ProService.instance.isPro;
    _showSelectionSheet(
      title: isPro
          ? 'Minimum Confidence Threshold'
          : 'Minimum Confidence Threshold (PRO for 70%+)',
      options: isPro ? const ['50', '60', '70', '80'] : const ['50', '60'],
      formatLabel: (val) => '$val% Minimum Win Probability',
      current: _settings.minConfidenceFilter.toString(),
      onSelect: (val) => _settings.setMinConfidenceFilter(int.parse(val)),
    );
  }

  void _showSelectionSheet({
    required String title,
    required List<String> options,
    required String current,
    required ValueChanged<String> onSelect,
    String Function(String)? formatLabel,
    Set<String> lockedOptions = const {},
  }) {
    final primary = Theme.of(context).primaryColor;
    final surface = AppTheme.surfaceOf(context);
    final textPrimary = AppTheme.textPrimaryOf(context);
    final textSecondary = AppTheme.textSecondaryOf(context);

    showModalBottomSheet(
      context: context,
      backgroundColor: surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 16.0),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 8,
                  ),
                  child: Text(
                    title,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      color: textPrimary,
                    ),
                  ),
                ),
                const Divider(),
                ...options.map((opt) {
                  final isLocked = lockedOptions.contains(opt);
                  final isSelected = !isLocked && opt == current;
                  final label = formatLabel != null ? formatLabel(opt) : opt;

                  return ListTile(
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 2,
                    ),
                    title: Text(
                      label,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: isSelected
                            ? FontWeight.bold
                            : FontWeight.normal,
                        color: isSelected
                            ? primary
                            : (isLocked ? textSecondary : textPrimary),
                      ),
                    ),
                    trailing: isLocked
                        ? Icon(
                            Icons.lock_outline_rounded,
                            color: textSecondary,
                          )
                        : (isSelected
                              ? Icon(Icons.check_circle_rounded, color: primary)
                              : Icon(
                                  Icons.radio_button_unchecked,
                                  color: textSecondary,
                                )),
                    onTap: () {
                      Navigator.pop(context);
                      if (isLocked) {
                        PaywallScreen.open(this.context);
                        return;
                      }
                      onSelect(opt);
                    },
                  );
                }),
              ],
            ),
          ),
        );
      },
    );
  }

  void _clearCache(BuildContext context) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('cached_matches_json');
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Cache cleared & data refreshed successfully!'),
          duration: Duration(seconds: 2),
        ),
      );
    }
  }

  void _confirmResetPreferences(BuildContext context) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.surfaceOf(context),
        title: Text(
          'Reset Preferences?',
          style: TextStyle(color: AppTheme.textPrimaryOf(context)),
        ),
        content: Text(
          'This will reset all theme, alert, and feed customization settings back to default.',
          style: TextStyle(color: AppTheme.textSecondaryOf(context)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(
              'Cancel',
              style: TextStyle(color: AppTheme.textSecondaryOf(context)),
            ),
          ),
          TextButton(
            onPressed: () async {
              Navigator.pop(ctx);
              await _settings.resetAllSettings();
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Preferences reset to default')),
                );
              }
            },
            child: const Text(
              'Reset',
              style: TextStyle(color: Colors.red, fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );
  }

  void _showPrivacyDialog(BuildContext context) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.surfaceOf(context),
        title: Text(
          'Privacy & Terms',
          style: TextStyle(color: AppTheme.textPrimaryOf(context)),
        ),
        content: SingleChildScrollView(
          child: Text(
            'AI Scorecast provides automated football analytics, probability models, and team insights for informational purposes only.\n\n'
            'We do not accept bets or operate gambling services. Odds ratings and predictions represent statistical probabilities and do not guarantee future match outcomes.\n\n'
            'All match data is periodically synced and processed locally.',
            style: TextStyle(
              color: AppTheme.textSecondaryOf(context),
              fontSize: 13,
              height: 1.5,
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(
              'Close',
              style: TextStyle(color: Theme.of(context).primaryColor),
            ),
          ),
        ],
      ),
    );
  }
}

class _TrianglePainter extends CustomPainter {
  final Color color;
  const _TrianglePainter(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;
    final path = Path()
      ..moveTo(size.width / 2, 0)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _CrownIcon extends StatelessWidget {
  final double size;
  final Color color;

  const _CrownIcon({this.size = 22, this.color = const Color(0xFF00D06C)});

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: Size(size, size * 0.72),
      painter: _CrownPainter(color: color),
    );
  }
}

class _CrownPainter extends CustomPainter {
  final Color color;
  _CrownPainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;

    final w = size.width;
    final h = size.height;

    final path = Path();
    path.moveTo(w * 0.12, h * 0.88);
    path.lineTo(w * 0.88, h * 0.88);
    path.lineTo(w * 0.86, h * 0.38);
    path.lineTo(w * 0.66, h * 0.60);
    path.lineTo(w * 0.50, h * 0.18);
    path.lineTo(w * 0.34, h * 0.60);
    path.lineTo(w * 0.14, h * 0.38);
    path.close();

    canvas.drawPath(path, paint);

    final r = w * 0.055;
    canvas.drawCircle(Offset(w * 0.14, h * 0.34), r, paint);
    canvas.drawCircle(Offset(w * 0.50, h * 0.14), r * 1.15, paint);
    canvas.drawCircle(Offset(w * 0.86, h * 0.34), r, paint);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
