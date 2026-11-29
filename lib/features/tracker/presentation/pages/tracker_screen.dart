import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:intl/intl.dart' show DateFormat;
import 'package:provider/provider.dart';
import '../../../../core/services/api_service.dart';
import '../../../../core/services/betting_tracker_service.dart';
import '../../../../core/services/analytics_service.dart';
import '../../../../core/services/matches_provider.dart';
import '../../../../core/services/pro_service.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/app_tab_header.dart';
import '../../../../core/widgets/breathing_gradient.dart';
import '../../../../core/widgets/pro_gate_widget.dart';
import '../../../pro/presentation/pages/paywall_screen.dart';

class TrackerScreen extends StatefulWidget {
  final VoidCallback? onLeave;
  const TrackerScreen({super.key, this.onLeave});

  @override
  State<TrackerScreen> createState() => TrackerScreenState();
}

class TrackerScreenState extends State<TrackerScreen>
    with AutomaticKeepAliveClientMixin, TickerProviderStateMixin {
  @override
  bool get wantKeepAlive => true;

  final ApiService _apiService = ApiService();
  final BettingTrackerService _tracker = BettingTrackerService.instance;

  String _selectedTimeframe = 'all'; // 'all', 'today'
  String _selectedStatusFilter = 'all'; // 'all', 'won', 'lost', 'live'
  bool _isRefreshing = false;
  final Set<String> _adUnlockedBets = <String>{};
  static const int _freeTrackerPicks = 3;

  int _animRun = 0;

  late final AnimationController _entranceCtrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 950),
  );

  /// Replays the staggered section entrance, number count-up, and chart draw
  /// when the user navigates to the Tracker tab.
  void replayEntrance() {
    if (!mounted) return;
    setState(() => _animRun++);
    _entranceCtrl.forward(from: 0);
  }

  /// Re-locks any ad-unlocked picks when leaving the screen
  void resetAdUnlockedPicks() {
    if (_adUnlockedBets.isNotEmpty && mounted) {
      setState(() => _adUnlockedBets.clear());
    }
  }

  @override
  void initState() {
    super.initState();
    AnalyticsService.instance.logScreenView('TrackerScreen');
    _entranceCtrl.forward();
    _refreshData();
  }

  @override
  void dispose() {
    _entranceCtrl.dispose();
    super.dispose();
  }

  Widget _stagger(double start, double end, Widget child) {
    final curve = CurvedAnimation(
      parent: _entranceCtrl,
      curve: Interval(start, end, curve: Curves.easeOutCubic),
    );
    return AnimatedBuilder(
      animation: curve,
      builder: (context, c) => Opacity(
        opacity: curve.value,
        child: Transform.translate(
          offset: Offset(0, 24 * (1 - curve.value)),
          child: Transform.scale(
            scale: 0.97 + 0.03 * curve.value,
            child: c,
          ),
        ),
      ),
      child: child,
    );
  }

  Future<void> _refreshData({bool force = false}) async {
    setState(() => _isRefreshing = true);
    try {
      final matches = await _apiService.fetchMatches(forceRefresh: force);
      await _apiService.fetchLiveUpdates(forceSync: true);
      final canonical = ApiService.inMemoryCache ?? matches;
      MatchesProvider.instance.setInitialMatches(canonical);
      await _tracker.syncMatches(canonical);
    } catch (_) {
      // API error handled gracefully, local tracker history is always available
    } finally {
      if (mounted) {
        setState(() => _isRefreshing = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final primary = Theme.of(context).primaryColor;
    final surface = AppTheme.surfaceOf(context);
    final borderColor = AppTheme.cardBorderOf(context);
    final textPrimary = AppTheme.textPrimaryOf(context);
    final textSecondary = AppTheme.textSecondaryOf(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppTabHeader.asAppBar(
        context,
        icon: const Icon(Icons.trending_up_rounded),
        title: 'Betting Tracker',
        subtitle: '1-unit flat simulation',
        trailing: AppTabHeaderAction(
          onTap: _isRefreshing ? null : () => _refreshData(force: true),
          child: _isRefreshing
              ? Padding(
                  padding: const EdgeInsets.all(9),
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: primary,
                  ),
                )
              : Icon(
                  Icons.refresh_rounded,
                  size: 18,
                  color: AppTheme.textSecondaryOf(context),
                ),
        ),
      ),
          body: RefreshIndicator(
            color: primary,
            onRefresh: () => _refreshData(force: true),
            child: SingleChildScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
              // 1. User Start Date Timeline Banner
              _stagger(
                0.0,
                0.45,
                Selector<BettingTrackerService, ({DateTime startDate, int daysActive})>(
                  selector: (_, tracker) => (
                    startDate: tracker.userStartDate,
                    daysActive: tracker.daysActive,
                  ),
                  builder: (context, data, _) {
                    final formattedStartDate = DateFormat('MMM d, yyyy').format(data.startDate);
                    return _buildUserTimelineBanner(
                      formattedStartDate: formattedStartDate,
                      daysActive: data.daysActive,
                      primary: primary,
                      surface: surface,
                      borderColor: borderColor,
                      textPrimary: textPrimary,
                      textSecondary: textSecondary,
                    );
                  },
                ),
              ),
              const SizedBox(height: 14),

              // 2. Timeframe Selector Pills
              _stagger(
                0.10,
                0.55,
                _buildTimeframeSelector(primary, surface, borderColor, textPrimary, textSecondary),
              ),
              const SizedBox(height: 16),

              // 3. Main Hero Analytics Card (Win Rate, Units Profit, ROI)
              _stagger(
                0.20,
                0.68,
                Selector<BettingTrackerService, TrackerStats>(
                  selector: (_, tracker) => tracker.getCachedStats(timeframe: _selectedTimeframe),
                  builder: (context, stats, _) {
                    return _buildHeroPerformanceCard(stats, primary, surface, borderColor, isDark);
                  },
                ),
              ),
              const SizedBox(height: 16),

              // 4. Cumulative Units & Win Rate Trend Chart (Vintage Points)
              _stagger(
                0.32,
                0.80,
                Selector<BettingTrackerService, List<CumulativePoint>>(
                  selector: (_, tracker) => tracker.getCachedStats(timeframe: _selectedTimeframe).progression,
                  shouldRebuild: (prev, next) {
                    if (prev.length != next.length) return true;
                    if (prev.isEmpty) return false;
                    return prev.last.cumulativeUnits != next.last.cumulativeUnits;
                  },
                  builder: (context, points, _) {
                    return _buildTrendProgressionCard(points, primary, surface, borderColor, textPrimary, textSecondary);
                  },
                ),
              ),
              const SizedBox(height: 20),

              // 5. Recent Form Row
              Selector<BettingTrackerService, List<String>>(
                selector: (_, tracker) => tracker.cachedStats.recentForm,
                shouldRebuild: (prev, next) => !listEquals(prev, next),
                builder: (context, recentForm, _) {
                  if (recentForm.isEmpty) return const SizedBox.shrink();
                  return _stagger(
                    0.44,
                    0.90,
                    Padding(
                      padding: const EdgeInsets.only(bottom: 20),
                      child: _buildFormGuideRow(recentForm, surface, borderColor, textPrimary, textSecondary),
                    ),
                  );
                },
              ),

              // 6. Outcome Filter Header & Chips (Tabs)
              _stagger(
                0.52,
                0.96,
                Selector<BettingTrackerService, ({int total, int won, int lost, int live, int pending})>(
                  selector: (_, tracker) {
                    final s = tracker.getCachedStats(timeframe: _selectedTimeframe);
                    return (
                      total: s.totalBets,
                      won: s.wins,
                      lost: s.losses,
                      live: s.live,
                      pending: s.pending,
                    );
                  },
                  builder: (context, counts, _) {
                    return _buildOutcomeFilterBar(counts, primary, surface, borderColor, textPrimary, textSecondary);
                  },
                ),
              ),
              const SizedBox(height: 12),

              // 7. Tracked Bets List (Tier 1 Structural Selector)
              Selector<BettingTrackerService, List<String>>(
                selector: (_, tracker) => tracker.getBetIdsForFilter(
                  timeframe: _selectedTimeframe,
                  statusFilter: _selectedStatusFilter,
                ),
                shouldRebuild: (prev, next) => !listEquals(prev, next),
                builder: (context, betIds, _) {
                  final Widget listContent;
                  if (betIds.isEmpty) {
                    listContent = KeyedSubtree(
                      key: ValueKey('empty-$_selectedTimeframe-$_selectedStatusFilter'),
                      child: _buildEmptyState(surface, borderColor, textSecondary),
                    );
                  } else {
                    final isPro = ProService.instance.isPro;
                    listContent = ListView.builder(
                      key: ValueKey('list-$_selectedTimeframe-$_selectedStatusFilter'),
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      itemCount: betIds.length,
                      itemBuilder: (context, index) {
                        final isLocked = !isPro &&
                            index >= _freeTrackerPicks &&
                            !_adUnlockedBets.contains(betIds[index]);

                        return TrackedBetCardTile(
                          key: ValueKey(betIds[index]),
                          betId: betIds[index],
                          surface: surface,
                          borderColor: borderColor,
                          textPrimary: textPrimary,
                          textSecondary: textSecondary,
                          primary: primary,
                          isLocked: isLocked,
                          onUnlockTap: () => _showUnlockTrackerSheet(betIds[index]),
                        );
                      },
                    );
                  }

                  return AnimatedSwitcher(
                    duration: const Duration(milliseconds: 280),
                    switchInCurve: Curves.easeOutCubic,
                    switchOutCurve: Curves.easeInCubic,
                    transitionBuilder: (child, anim) => FadeTransition(
                      opacity: anim,
                      child: SlideTransition(
                        position: Tween<Offset>(
                          begin: const Offset(0, 0.04),
                          end: Offset.zero,
                        ).animate(anim),
                        child: child,
                      ),
                    ),
                    child: listContent,
                  );
                },
              ),

              const SizedBox(height: 32),
            ],
          ),
        ),
      ),
    );
  }

  void _showUnlockTrackerSheet(String betId) {
    final bet = _tracker.getBetById(betId);
    final matchLabel = bet != null ? '${bet.homeTeam} vs ${bet.awayTeam}' : 'this match';

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => Container(
        decoration: BoxDecoration(
          color: Theme.of(sheetContext).scaffoldBackgroundColor,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: SafeArea(
          top: false,
          child: ProGateWidget(
            icon: Icons.lock_rounded,
            title: 'Reveal this tracked pick',
            message:
                'Go Pro to see every tracked pick and outcome, or watch one short video ad to '
                'reveal $matchLabel for this session.',
            onUpgrade: () {
              Navigator.of(sheetContext).pop();
              PaywallScreen.open(context);
            },
            onRewardUnlocked: () {
              Navigator.of(sheetContext).pop();
              setState(() => _adUnlockedBets.add(betId));
            },
          ),
        ),
      ),
    );
  }

  Widget _buildUserTimelineBanner({
    required String formattedStartDate,
    required int daysActive,
    required Color primary,
    required Color surface,
    required Color borderColor,
    required Color textPrimary,
    required Color textSecondary,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: primary.withValues(alpha: 0.35)),
        boxShadow: [
          BoxShadow(
            color: primary.withValues(alpha: 0.06),
            blurRadius: 10,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: primary.withValues(alpha: 0.15),
              shape: BoxShape.circle,
            ),
            child: Icon(Icons.history_toggle_off_rounded, color: primary, size: 22),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      'ACTIVE TRACKING',
                      style: TextStyle(
                        color: primary,
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 1.1,
                      ),
                    ),
                    const Spacer(),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: primary.withValues(alpha: 0.18),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        'DAY $daysActive',
                        style: TextStyle(
                          color: primary,
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  'Started on $formattedStartDate',
                  style: TextStyle(
                    color: textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                Text(
                  'Every match and prediction is verified & logged continuously.',
                  style: TextStyle(
                    color: textSecondary,
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTimeframeSelector(
    Color primary,
    Color surface,
    Color borderColor,
    Color textPrimary,
    Color textSecondary,
  ) {
    final timeframes = [
      {'id': 'all', 'label': 'All Time'},
      {'id': 'today', 'label': 'Today'},
    ];

    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: borderColor),
      ),
      child: Row(
        children: timeframes.map((tf) {
          final isSelected = _selectedTimeframe == tf['id'];
          return Expanded(
            child: GestureDetector(
              onTap: () {
                setState(() {
                  _selectedTimeframe = tf['id']!;
                });
              },
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                padding: const EdgeInsets.symmetric(vertical: 8),
                decoration: BoxDecoration(
                  color: isSelected ? primary : Colors.transparent,
                  borderRadius: BorderRadius.circular(10),
                  boxShadow: isSelected
                      ? [
                          BoxShadow(
                            color: primary.withValues(alpha: 0.3),
                            blurRadius: 6,
                            offset: const Offset(0, 2),
                          ),
                        ]
                      : null,
                ),
                child: Text(
                  tf['label']!,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: isSelected ? Colors.white : textSecondary,
                    fontWeight: isSelected ? FontWeight.bold : FontWeight.w600,
                    fontSize: 12,
                  ),
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _buildHeroPerformanceCard(
    TrackerStats stats,
    Color primary,
    Color surface,
    Color borderColor,
    bool isDark,
  ) {
    final profitPositive = stats.netProfit >= 0;
    final profitColor = profitPositive ? AppTheme.success : AppTheme.secondary;

    return Container(
      key: ValueKey('hero-$_animRun-$_selectedTimeframe'),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        // Dark keeps its tinted gradient; light mode gets a clean white card
        // with a neutral border — colour lives only in the label and chips.
        gradient: isDark
            ? LinearGradient(
                colors: [
                  surface,
                  primary.withValues(alpha: 0.12),
                ],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              )
            : null,
        color: isDark ? null : Colors.white,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(
          color: isDark
              ? primary.withValues(alpha: 0.35)
              : borderColor,
        ),
        boxShadow: isDark
            ? [
                BoxShadow(
                  color: primary.withValues(alpha: 0.08),
                  blurRadius: 16,
                  offset: const Offset(0, 4),
                ),
              ]
            : const [
                BoxShadow(
                  color: Color(0x0A101828),
                  blurRadius: 3,
                  offset: Offset(0, 1),
                ),
              ],
      ),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              // Win Rate Display
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'WIN RATE OVER TIME',
                    style: TextStyle(
                      color: primary,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 1.1,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      TweenAnimationBuilder<double>(
                        tween: Tween<double>(begin: 0, end: stats.winRate),
                        duration: const Duration(milliseconds: 650),
                        curve: Curves.easeOutCubic,
                        builder: (context, val, _) => Text(
                          val.toStringAsFixed(1),
                          style: TextStyle(
                            color: isDark ? Colors.white : Colors.black87,
                            fontSize: 42,
                            fontWeight: FontWeight.w900,
                            height: 1,
                          ),
                        ),
                      ),
                      Text(
                        '%',
                        style: TextStyle(
                          color: primary,
                          fontSize: 22,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                  Text(
                    '${stats.wins} Won • ${stats.losses} Lost',
                    style: TextStyle(
                      color: AppTheme.textSecondaryOf(context),
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),

              // Net Profit & ROI Unit Badge
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                decoration: BoxDecoration(
                  color: profitColor.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: profitColor.withValues(alpha: 0.4)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      'NET PROFIT',
                      style: TextStyle(
                        color: profitColor,
                        fontSize: 10,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.8,
                      ),
                    ),
                    const SizedBox(height: 2),
                    TweenAnimationBuilder<double>(
                      tween: Tween<double>(begin: 0, end: stats.netProfit),
                      duration: const Duration(milliseconds: 650),
                      curve: Curves.easeOutCubic,
                      builder: (context, val, _) => Text(
                        '${val >= 0 ? '+' : ''}${val.toStringAsFixed(2)}u',
                        style: TextStyle(
                          color: profitColor,
                          fontSize: 24,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ),
                    TweenAnimationBuilder<double>(
                      tween: Tween<double>(begin: 0, end: stats.roi),
                      duration: const Duration(milliseconds: 650),
                      curve: Curves.easeOutCubic,
                      builder: (context, val, _) => Text(
                        'ROI: ${val >= 0 ? '+' : ''}${val.toStringAsFixed(1)}%',
                        style: TextStyle(
                          color: profitColor.withValues(alpha: 0.9),
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          Divider(color: borderColor, height: 1),
          const SizedBox(height: 16),

          // 4 Grid metrics - responsive Wrap for clean centered layout on small screens
          Wrap(
            alignment: WrapAlignment.spaceAround,
            runSpacing: 12,
            spacing: 12,
            children: [
              _buildMiniMetric(
                'Total Bets',
                stats.totalBets.toString(),
                isDark ? Colors.white : Colors.black87,
                Icons.analytics_outlined,
              ),
              _buildMiniMetric(
                'Avg Odds',
                stats.averageOdds > 0 ? '@${stats.averageOdds.toStringAsFixed(2)}' : '-',
                primary,
                Icons.trending_up_rounded,
              ),
              _buildMiniMetric(
                'Streak',
                stats.currentStreak > 0
                    ? '🔥 ${stats.currentStreak}W'
                    : (stats.currentStreak < 0 ? '❄️ ${stats.currentStreak.abs()}L' : '-'),
                stats.currentStreak > 0 ? AppTheme.success : AppTheme.secondary,
                Icons.bolt_rounded,
              ),
              _buildMiniMetric(
                'Pending',
                stats.live.toString(),
                Colors.orange,
                Icons.timelapse_rounded,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildMiniMetric(String label, String value, Color color, IconData icon) {
    final textSecondary = AppTheme.textSecondaryOf(context);
    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 65),
      child: Column(
        children: [
          Icon(icon, size: 18, color: color.withValues(alpha: 0.8)),
          const SizedBox(height: 4),
          Text(
            value,
            style: TextStyle(
              color: color,
              fontSize: 15,
              fontWeight: FontWeight.bold,
            ),
          ),
          Text(
            label,
            style: TextStyle(
              color: textSecondary,
              fontSize: 11,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTrendProgressionCard(
    List<CumulativePoint> points,
    Color primary,
    Color surface,
    Color borderColor,
    Color textPrimary,
    Color textSecondary,
  ) {

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.show_chart_rounded, color: primary, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Cumulative Profit Trajectory (Units)',
                  style: TextStyle(
                    color: textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                'Over Time',
                style: TextStyle(
                  color: textSecondary,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            'Visual progress of 1-unit flat staking strategy — drag the line to inspect any match:',
            style: TextStyle(color: textSecondary, fontSize: 11),
          ),
          const SizedBox(height: 16),
          if (points.isEmpty)
            SizedBox(
              height: 120,
              child: Center(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.timeline_rounded, color: primary.withValues(alpha: 0.5), size: 32),
                    const SizedBox(height: 8),
                    Text(
                      'Awaiting First Settled Match',
                      style: TextStyle(color: textPrimary, fontWeight: FontWeight.bold, fontSize: 13),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Your profit & win rate trajectory curve starts logging upon full-time results.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: textSecondary, fontSize: 11),
                    ),
                  ],
                ),
              ),
            )
          else
            _ProfitTrajectoryChart(
              key: ValueKey('chart-$_animRun-$_selectedTimeframe'),
              points: points,
              primary: primary,
              surface: surface,
              borderColor: borderColor,
              textPrimary: textPrimary,
              textSecondary: textSecondary,
            ),
        ],
      ),
    );
  }

  Widget _buildFormGuideRow(
    List<String> form,
    Color surface,
    Color borderColor,
    Color textPrimary,
    Color textSecondary,
  ) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: borderColor),
      ),
      child: Row(
        children: [
          Text(
            'Recent Form:',
            style: TextStyle(
              color: textPrimary,
              fontWeight: FontWeight.bold,
              fontSize: 13,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              child: Row(
                children: form.map((res) {
                  final isWin = res == 'W';
                  return Container(
                    margin: const EdgeInsets.only(right: 6),
                    width: 28,
                    height: 28,
                    decoration: BoxDecoration(
                      color: isWin ? AppTheme.success : AppTheme.secondary,
                      borderRadius: BorderRadius.circular(8),
                      boxShadow: [
                        BoxShadow(
                          color: (isWin ? AppTheme.success : AppTheme.secondary).withValues(alpha: 0.3),
                          blurRadius: 4,
                          offset: const Offset(0, 1),
                        ),
                      ],
                    ),
                    child: Center(
                      child: Text(
                        res,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                          fontSize: 13,
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            'Last ${form.length} picks',
            style: TextStyle(color: textSecondary, fontSize: 11),
          ),
        ],
      ),
    );
  }

  Widget _buildOutcomeFilterBar(
    ({int total, int won, int lost, int live, int pending}) counts,
    Color primary,
    Color surface,
    Color borderColor,
    Color textPrimary,
    Color textSecondary,
  ) {
    final filters = [
      {'id': 'all', 'label': 'All (${counts.total})'},
      {'id': 'won', 'label': 'Won (${counts.won})'},
      {'id': 'lost', 'label': 'Lost (${counts.lost})'},
      if (counts.live > 0) {'id': 'live', 'label': 'Live (${counts.live})'},
      if (counts.pending > 0) {'id': 'pending', 'label': 'Upcoming (${counts.pending})'},
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Tracked Picks',
          style: TextStyle(
            color: textPrimary,
            fontSize: 16,
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 8),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: filters.map((f) {
              final isSelected = _selectedStatusFilter == f['id'];
              return Padding(
                padding: const EdgeInsets.only(right: 6),
                child: GestureDetector(
                  onTap: () {
                    setState(() {
                      _selectedStatusFilter = f['id']!;
                    });
                  },
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 150),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: isSelected ? primary.withValues(alpha: 0.18) : surface,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: isSelected ? primary : borderColor,
                        width: isSelected ? 1.5 : 1,
                      ),
                    ),
                    child: Text(
                      f['label']!,
                      style: TextStyle(
                        color: isSelected ? primary : textSecondary,
                        fontSize: 11,
                        fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                      ),
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
        ),
      ],
    );
  }

  Widget _buildEmptyState(Color surface, Color borderColor, Color textSecondary) {
    return Container(
      padding: const EdgeInsets.all(32),
      decoration: BoxDecoration(
        color: surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: borderColor),
      ),
      child: Center(
        child: Column(
          children: [
            Icon(Icons.inbox_rounded, size: 40, color: textSecondary.withValues(alpha: 0.5)),
            const SizedBox(height: 12),
            Text(
              'No predictions match the selected filter.',
              style: TextStyle(color: textSecondary, fontSize: 13),
            ),
          ],
        ),
      ),
    );
  }

}

/// 🎯 Tier 2 Leaf Selector Widget:
/// Observes only this individual bet ID. Rebuilds ONLY when its score, status, or profit changes!
class TrackedBetCardTile extends StatelessWidget {
  final String betId;
  final Color surface;
  final Color borderColor;
  final Color textPrimary;
  final Color textSecondary;
  final Color primary;
  final bool isLocked;
  final VoidCallback? onUnlockTap;

  const TrackedBetCardTile({
    super.key,
    required this.betId,
    required this.surface,
    required this.borderColor,
    required this.textPrimary,
    required this.textSecondary,
    required this.primary,
    this.isLocked = false,
    this.onUnlockTap,
  });

  /// Neutral placeholder for a locked tracked pick. Shows no pick, odds,
  /// outcome, or accent colours so the hidden selection cannot be inferred.
  Widget _buildLockedBetStrip(BuildContext context) {
    return GestureDetector(
      onTap: onUnlockTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: textSecondary.withValues(alpha: 0.05),
          border: Border.all(color: borderColor),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          children: [
            Icon(Icons.lock_rounded, size: 15, color: textSecondary),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Tracked pick hidden',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      color: textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Watch ad or go PRO to reveal this pick',
                    style: TextStyle(fontSize: 10.5, color: textSecondary),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Icon(Icons.play_circle_fill_rounded, size: 22, color: primary),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Selector<BettingTrackerService, TrackedBet?>(
      selector: (_, tracker) => tracker.getBetById(betId),
      shouldRebuild: (prev, next) {
        if (prev == null || next == null) return true;
        return prev.status != next.status ||
               prev.homeScore != next.homeScore ||
               prev.awayScore != next.awayScore ||
               prev.pick != next.pick ||
               prev.odds != next.odds ||
               prev.profit != next.profit;
      },
      builder: (context, bet, _) {
        if (bet == null) return const SizedBox.shrink();

        final isWon = bet.status == 'won';
        final isLost = bet.status == 'lost';
        final isLive = bet.status == 'live';
        final isPending = bet.status == 'pending';

        Color badgeColor;
        String badgeText;
        IconData badgeIcon;

        if (isLive) {
          badgeColor = Colors.orange;
          badgeText = 'LIVE';
          badgeIcon = Icons.sensors_rounded;
        } else if (isWon) {
          badgeColor = AppTheme.success;
          badgeText = 'WON +${bet.profit.toStringAsFixed(2)}u';
          badgeIcon = Icons.check_circle_rounded;
        } else if (isLost) {
          badgeColor = AppTheme.secondary;
          badgeText = 'LOST -1.00u';
          badgeIcon = Icons.cancel_rounded;
        } else if (isPending) {
          badgeColor = primary;
          badgeText = 'UPCOMING';
          badgeIcon = Icons.schedule_rounded;
        } else {
          badgeColor = Colors.grey;
          badgeText = 'VOID';
          badgeIcon = Icons.remove_circle_outline_rounded;
        }

        final matchDate = DateFormat('MMM d • HH:mm').format(bet.date);

        final card = Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: surface,
            borderRadius: BorderRadius.circular(18),
            border: (isLive && ProService.instance.isPro)
                ? null
                : Border.all(color: borderColor),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.03),
                blurRadius: 8,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // League & Date Row
              Row(
                children: [
                  Flexible(
                    child: Text(
                      bet.league.toUpperCase(),
                      style: TextStyle(
                        color: primary,
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 0.8,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    matchDate,
                    style: TextStyle(
                      color: textSecondary,
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),

              // Match Teams Text
              Text(
                '${bet.homeTeam} vs ${bet.awayTeam}',
                style: TextStyle(
                  color: textPrimary,
                  fontSize: 15,
                  fontWeight: FontWeight.bold,
                ),
              ),
              if (bet.homeScore != null && bet.awayScore != null) ...[
                const SizedBox(height: 6),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                    decoration: BoxDecoration(
                      color: isLive
                          ? Colors.orange.withValues(alpha: 0.15)
                          : (textPrimary.withValues(alpha: 0.08)),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: isLive ? Colors.orange.withValues(alpha: 0.4) : borderColor,
                      ),
                    ),
                    child: Text(
                      'Score: ${bet.homeScore} - ${bet.awayScore}',
                      style: TextStyle(
                        color: isLive ? Colors.orange : textPrimary,
                        fontSize: 12,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 10),

              // AI Pick & Outcome chips. Locked picks render a neutral
              // placeholder so the pick, odds, and outcome cannot be guessed.
              if (isLocked)
                _buildLockedBetStrip(context)
              else
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  alignment: WrapAlignment.spaceBetween,
                  children: [
                    // AI Pick Badge
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: primary.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.smart_toy_outlined, size: 14, color: primary),
                          const SizedBox(width: 6),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 170),
                            child: Text(
                              'Pick: ${bet.pick}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: textPrimary,
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          Text(
                            '@${bet.odds.toStringAsFixed(2)}',
                            style: TextStyle(
                              color: primary,
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                    ),

                    // Outcome Badge
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: badgeColor.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: badgeColor.withValues(alpha: 0.35)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(badgeIcon, size: 13, color: badgeColor),
                          const SizedBox(width: 4),
                          Text(
                            badgeText,
                            style: TextStyle(
                              color: badgeColor,
                              fontSize: 11,
                              fontWeight: FontWeight.w800,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
            ],
          ),
        );

        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: isLive && ProService.instance.isPro
              ? BreathingHalo(
                  inset: 0,
                  strokeWidth: 1.5,
                  borderRadius: BorderRadius.circular(18),
                  child: card,
                )
              : card,
        );
      },
    );
  }
}

/// Drag-to-inspect wrapper for the cumulative profit curve.
class _ProfitTrajectoryChart extends StatefulWidget {
  final List<CumulativePoint> points;
  final Color primary;
  final Color surface;
  final Color borderColor;
  final Color textPrimary;
  final Color textSecondary;

  const _ProfitTrajectoryChart({
    super.key,
    required this.points,
    required this.primary,
    required this.surface,
    required this.borderColor,
    required this.textPrimary,
    required this.textSecondary,
  });

  @override
  State<_ProfitTrajectoryChart> createState() => _ProfitTrajectoryChartState();
}

class _ProfitTrajectoryChartState extends State<_ProfitTrajectoryChart>
    with TickerProviderStateMixin {
  late final AnimationController _glide;
  late final AnimationController _drawCtrl;
  late final Animation<double> _drawAnim;
  int? _selected;
  bool _scrubbing = false;
  double _fromIndex = 0;
  double _toIndex = 0;
  int _lastTick = -1;

  int get _latestIndex => widget.points.length - 1;
  int get _index => _selected ?? _latestIndex;

  double get _displayIndex {
    final t = Curves.easeOut.transform(_glide.value);
    return _fromIndex + (_toIndex - _fromIndex) * t;
  }

  @override
  void initState() {
    super.initState();
    _fromIndex = _toIndex = _latestIndex.toDouble();
    _glide = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 120),
      value: 1,
    );
    _drawCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1150),
    )..forward();
    _drawAnim = CurvedAnimation(
      parent: _drawCtrl,
      curve: Curves.easeOutCubic,
    );
  }

  @override
  void didUpdateWidget(covariant _ProfitTrajectoryChart oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.points.length != oldWidget.points.length) {
      final target = _selected?.clamp(0, _latestIndex);
      _selected = target;
      _fromIndex = _toIndex = target?.toDouble() ?? _latestIndex.toDouble();
      _glide.value = 1;
      _drawCtrl.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _glide.dispose();
    _drawCtrl.dispose();
    super.dispose();
  }

  void _glideTo(double target) {
    if (_glide.isCompleted && (_toIndex - target).abs() < 0.01) return;
    _fromIndex = _displayIndex;
    _toIndex = target;
    _glide.forward(from: 0);
  }

  void _select(int index) {
    final clamped = index.clamp(0, _latestIndex);
    if (clamped == _index) return;
    _selected = clamped;
    _glideTo(clamped.toDouble());
    if (clamped != _lastTick) {
      _lastTick = clamped;
      HapticFeedback.selectionClick();
    }
    setState(() {});
  }

  void _beginScrub(int index) {
    setState(() => _scrubbing = true);
    _select(index);
  }

  void _endScrub() {
    if (!_scrubbing) return;
    setState(() {
      _scrubbing = false;
      _selected = null;
    });
    _glideTo(_latestIndex.toDouble());
  }

  int _indexAt(double dx, double width) {
    if (widget.points.length <= 1) return 0;
    final ratio = (dx / width).clamp(0.0, 1.0);
    return (ratio * _latestIndex).round();
  }

  @override
  Widget build(BuildContext context) {
    final point = widget.points[_index];
    final profitPositive = point.cumulativeUnits >= 0;
    final valueStyle = TextStyle(
      color: widget.textPrimary,
      fontSize: 13,
      fontWeight: FontWeight.w800,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: (d) => _beginScrub(_indexAt(d.localPosition.dx, width)),
              onTapUp: (_) => _endScrub(),
              onTapCancel: _endScrub,
              onHorizontalDragStart: (d) =>
                  _beginScrub(_indexAt(d.localPosition.dx, width)),
              onHorizontalDragUpdate: (d) =>
                  _select(_indexAt(d.localPosition.dx, width)),
              onHorizontalDragEnd: (_) => _endScrub(),
              onHorizontalDragCancel: _endScrub,
              child: SizedBox(
                height: 140,
                width: double.infinity,
                child: AnimatedBuilder(
                  animation: Listenable.merge([_glide, _drawCtrl]),
                  builder: (context, _) {
                    return CustomPaint(
                      painter: _ProgressionChartPainter(
                        points: widget.points,
                        lineColor: widget.primary,
                        fillColor: widget.primary.withValues(alpha: 0.18),
                        baselineColor: widget.borderColor,
                        textColor: widget.textSecondary,
                        highlightIndex: _scrubbing ? _displayIndex : null,
                        highlightPulse:
                            1 + 0.3 * math.sin(math.pi * _glide.value),
                        highlightSurface: widget.surface,
                        drawProgress: _drawAnim.value,
                      ),
                    );
                  },
                ),
              ),
            );
          },
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              flex: 11,
              child: _readoutCell(
                label: _scrubbing ? 'Match date' : 'Latest date',
                value: _switchedValue(
                  DateFormat('MMM d').format(point.date.toLocal()),
                  valueStyle,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              flex: 9,
              child: _readoutCell(
                label: 'Profit',
                value: _switchedValue(
                  '${profitPositive ? '+' : ''}${point.cumulativeUnits.toStringAsFixed(2)}u',
                  valueStyle.copyWith(
                    color: profitPositive
                        ? AppTheme.success
                        : AppTheme.secondary,
                    fontFamily: 'monospace',
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              flex: 12,
              child: _readoutCell(
                label: 'Win rate',
                value: _switchedValue(
                  '${point.runningWinRate.toStringAsFixed(0)}% · ${point.totalBets} bets',
                  valueStyle,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _readoutCell({required String label, required Widget value}) {
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 7, 10, 8),
      decoration: BoxDecoration(
        color: Theme.of(context).scaffoldBackgroundColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: widget.borderColor.withValues(alpha: 0.7),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: widget.textSecondary,
              fontSize: 9.5,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.4,
            ),
          ),
          const SizedBox(height: 3),
          ClipRect(child: value),
        ],
      ),
    );
  }

  Widget _switchedValue(String text, TextStyle style) {
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 160),
      switchInCurve: Curves.easeOut,
      switchOutCurve: Curves.easeIn,
      layoutBuilder: (current, previous) => Stack(
        alignment: Alignment.centerLeft,
        children: [...previous, ?current],
      ),
      transitionBuilder: (child, animation) => FadeTransition(
        opacity: animation,
        child: SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(0, 0.35),
            end: Offset.zero,
          ).animate(animation),
          child: child,
        ),
      ),
      child: Text(
        text,
        key: ValueKey(text),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style,
      ),
    );
  }
}

/// Custom painter for rendering a smooth cumulative units trajectory chart
class _ProgressionChartPainter extends CustomPainter {
  final List<CumulativePoint> points;
  final Color lineColor;
  final Color fillColor;
  final Color baselineColor;
  final Color textColor;
  final double? highlightIndex;
  final double highlightPulse;
  final Color highlightSurface;
  final double drawProgress;

  _ProgressionChartPainter({
    required this.points,
    required this.lineColor,
    required this.fillColor,
    required this.baselineColor,
    required this.textColor,
    this.highlightIndex,
    this.highlightPulse = 1,
    this.highlightSurface = Colors.black,
    this.drawProgress = 1.0,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (points.isEmpty) return;

    double minVal = 0.0;
    double maxVal = 0.0;
    for (final p in points) {
      if (p.cumulativeUnits < minVal) minVal = p.cumulativeUnits;
      if (p.cumulativeUnits > maxVal) maxVal = p.cumulativeUnits;
    }

    // Give some vertical breathing space
    final span = (maxVal - minVal) == 0 ? 1.0 : (maxVal - minVal);
    final rangeMin = minVal - (span * 0.15);
    final rangeMax = maxVal + (span * 0.15);
    final rangeTotal = rangeMax - rangeMin;

    double getY(double val) {
      final norm = (val - rangeMin) / rangeTotal;
      return size.height - (norm * size.height);
    }

    double getX(int index) {
      if (points.length <= 1) return size.width / 2;
      return (index / (points.length - 1)) * size.width;
    }

    // 1. Draw Zero baseline
    final zeroY = getY(0.0);
    final dashPaint = Paint()
      ..color = baselineColor
      ..strokeWidth = 1
      ..style = PaintingStyle.stroke;
    canvas.drawLine(Offset(0, zeroY), Offset(size.width, zeroY), dashPaint);

    // Text: 0.0u indicator
    final tpZero = TextPainter(
      text: TextSpan(
        text: '0.0u',
        style: TextStyle(color: textColor, fontSize: 9),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tpZero.paint(canvas, Offset(4, zeroY - 12));

    // 2. Build line and fill paths
    final linePath = Path();
    final fillPath = Path();

    linePath.moveTo(getX(0), getY(points.first.cumulativeUnits));
    fillPath.moveTo(getX(0), zeroY);
    fillPath.lineTo(getX(0), getY(points.first.cumulativeUnits));

    for (int i = 1; i < points.length; i++) {
      final prevX = getX(i - 1);
      final prevY = getY(points[i - 1].cumulativeUnits);
      final curX = getX(i);
      final curY = getY(points[i].cumulativeUnits);

      // Smooth cubic bezier
      final cpX1 = prevX + (curX - prevX) / 2;
      final cpY1 = prevY;
      final cpX2 = prevX + (curX - prevX) / 2;
      final cpY2 = curY;

      linePath.cubicTo(cpX1, cpY1, cpX2, cpY2, curX, curY);
      fillPath.cubicTo(cpX1, cpY1, cpX2, cpY2, curX, curY);
    }

    fillPath.lineTo(getX(points.length - 1), zeroY);
    fillPath.close();

    // Fill under curve + stroke line clipped by drawProgress for smooth reveal
    canvas.save();
    canvas.clipRect(
      Rect.fromLTWH(0, -16, size.width * drawProgress.clamp(0.0, 1.0), size.height + 32),
    );
    final fillPaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          fillColor,
          fillColor.withValues(alpha: 0.0),
        ],
      ).createShader(Rect.fromLTWH(0, 0, size.width, size.height))
      ..style = PaintingStyle.fill;
    canvas.drawPath(fillPath, fillPaint);

    // Stroke line
    final strokePaint = Paint()
      ..color = lineColor
      ..strokeWidth = 2.5
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(linePath, strokePaint);
    canvas.restore();

    // 3. Draw milestone dots progressively as the curve draws past them
    for (int i = 0; i < points.length; i++) {
      final pointProgress = points.length <= 1 ? 0.0 : i / (points.length - 1);
      if (pointProgress > drawProgress + 0.01) continue;

      final px = getX(i);
      final py = getY(points[i].cumulativeUnits);

      canvas.drawCircle(
        Offset(px, py),
        3.0,
        Paint()..color = lineColor,
      );

      // Last point glowing aura + label once the ball arrives
      if (i == points.length - 1 && drawProgress >= 0.96) {
        canvas.drawCircle(
          Offset(px, py),
          7.0,
          Paint()..color = lineColor.withValues(alpha: 0.30),
        );
        canvas.drawCircle(
          Offset(px, py),
          4.0,
          Paint()..color = Colors.white,
        );

        final val = points[i].cumulativeUnits;
        final tpLast = TextPainter(
          text: TextSpan(
            text: '${val >= 0 ? '+' : ''}${val.toStringAsFixed(2)}u',
            style: TextStyle(
              color: lineColor,
              fontSize: 11,
              fontWeight: FontWeight.bold,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        tpLast.paint(canvas, Offset(size.width - tpLast.width - 2, py - 18));
      }
    }

    // 4. Traveling glowing ball riding the curve from start (down) to end (up),
    // or scrub highlight ring when the user drags the chart.
    final double? activeIndex = highlightIndex ??
        (drawProgress < 1.0 && points.isNotEmpty
            ? drawProgress * (points.length - 1)
            : null);
    if (activeIndex != null) {
      final spot = _curvePoint(activeIndex, size, rangeMin, rangeTotal);
      if (highlightIndex != null) {
        _drawDashedLine(
          canvas,
          Offset(spot.dx, 0),
          Offset(spot.dx, size.height),
          Paint()
            ..color = lineColor.withValues(alpha: 0.45)
            ..strokeWidth = 1,
        );
      }
      final radius = highlightIndex != null ? 7.0 * highlightPulse : 6.5;
      canvas.drawCircle(
        spot,
        radius + 3.5,
        Paint()..color = lineColor.withValues(alpha: 0.25),
      );
      canvas.drawCircle(spot, radius, Paint()..color = highlightSurface);
      canvas.drawCircle(
        spot,
        radius,
        Paint()
          ..color = lineColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.2,
      );
      canvas.drawCircle(spot, 3.0, Paint()..color = Colors.white);
    }
  }

  /// Position along the actual bezier segment so the ring never drifts off the line.
  Offset _curvePoint(double index, Size size, double rangeMin, double rangeTotal) {
    double getY(double val) =>
        size.height - (((val - rangeMin) / rangeTotal) * size.height);

    if (points.length <= 1) {
      return Offset(size.width / 2, getY(points.first.cumulativeUnits));
    }

    final clamped = index.clamp(0.0, (points.length - 1).toDouble());
    final i = clamped.floor().clamp(0, points.length - 2);
    final t = clamped - i;
    final x1 = (i / (points.length - 1)) * size.width;
    final x2 = ((i + 1) / (points.length - 1)) * size.width;
    final y1 = getY(points[i].cumulativeUnits);
    final y2 = getY(points[i + 1].cumulativeUnits);

    final x = x1 + (x2 - x1) * (1.5 * t * (1 - t) + t * t * t);
    final y = y1 + (y2 - y1) * (3 * t * t - 2 * t * t * t);
    return Offset(x, y);
  }

  void _drawDashedLine(Canvas canvas, Offset from, Offset to, Paint paint) {
    final total = (to - from).distance;
    if (total <= 0) return;
    final dir = (to - from) / total;
    const dash = 4.0;
    const gap = 4.0;
    var d = 0.0;
    while (d < total) {
      final end = math.min(d + dash, total);
      canvas.drawLine(from + dir * d, from + dir * end, paint);
      d += dash + gap;
    }
  }

  @override
  bool shouldRepaint(covariant _ProgressionChartPainter oldDelegate) {
    return oldDelegate.points != points ||
        oldDelegate.lineColor != lineColor ||
        oldDelegate.highlightIndex != highlightIndex ||
        oldDelegate.highlightPulse != highlightPulse ||
        oldDelegate.drawProgress != drawProgress;
  }
}
