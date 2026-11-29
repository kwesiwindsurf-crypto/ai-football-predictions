import 'dart:async';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../../models/match_model.dart' as model;
import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/app_tab_header.dart';
import '../../../../core/widgets/breathing_gradient.dart';
import '../../../../core/widgets/shimmer_loading.dart';
import '../../../match_details/presentation/pages/match_details_screen.dart';
import '../../../../core/services/api_service.dart';
import '../../../../core/services/notification_service.dart';
import '../../../../core/services/analytics_service.dart';
import '../../../../core/services/betting_tracker_service.dart';
import '../../../../core/services/app_settings_service.dart';
import '../widgets/dynamic_live_island.dart';
import '../widgets/featured_ai_banner.dart';
import '../widgets/live_matches_carousel.dart';
import 'package:flutter/foundation.dart';
import 'package:provider/provider.dart';
import '../../../../core/services/live_sync_engine.dart';
import '../../../../core/services/matches_provider.dart';
import '../../../../core/services/leagues_provider.dart';
import '../../../../core/services/pro_service.dart';
import '../../../pro/presentation/pages/paywall_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen>
    with AutomaticKeepAliveClientMixin, WidgetsBindingObserver {
  @override
  bool get wantKeepAlive => true;

  final ApiService _apiService = ApiService();
  DateTime? _selectedDate;
  bool _isLiveFilterSelected = false;

  // Last-view persistence so reopening the app resumes where the user left off
  // instead of snapping back to today's default view.
  static const String _prefsLastDate = 'home_last_selected_date';
  static const String _prefsLiveFilter = 'home_last_live_filter';
  static const String _prefsScrollOffset = 'home_last_scroll_offset';

  final ScrollController _scrollController = ScrollController();
  Timer? _scrollSaveTimer;
  bool _isRestoringScroll = false;
  bool _userScrolledBeforeRestore = false;

  // Header search: opens from the magnifier beside the league filter icon and
  // collapses again when it has been left untouched (or on focus loss).
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  Timer? _searchIdleTimer;
  bool _isSearchVisible = false;
  String _searchQuery = '';
  // Tapping the header action while the field is focused unfocuses it first (the
  // text field's tap-outside handler runs on pointer-down, before the action's
  // onTap). That focus-loss path already closes the bar, so by the time the tap
  // is handled `_isSearchVisible` is false and a naive toggle reopens it. This
  // timestamp lets the same gesture be treated as "close" instead of "open".
  DateTime? _searchClosedByFocusLossAt;
  static const Duration _searchIdleTimeout = Duration(seconds: 8);

  List<model.Match>? _matches = ApiService.inMemoryCache;
  bool _isLoading =
      ApiService.inMemoryCache == null || ApiService.inMemoryCache!.isEmpty;
  String? _error;

  List<String> _preferredLeagues = [];
  Set<String> _hiddenLeagues = {};
  final Map<String, bool> _leagueExpandedState = {};
  final Map<String, String> _previousScores = {};
  final Set<String> _notifiedPredictions = {};

  @override
  void initState() {
    super.initState();
    AnalyticsService.instance.logScreenView('HomeScreen');
    // Prefer the provider's copy: LiveSyncEngine may already have applied a
    // fresh tick before this screen was created, and the disk cache is only
    // a snapshot from the previous session.
    final latest = MatchesProvider.instance.allMatches;
    if (latest.isNotEmpty) {
      _matches = latest;
      _isLoading = false;
    }
    if (_matches != null && _matches!.isNotEmpty) {
      _updateSelectedDate(_matches!);
    }
    _scrollController.addListener(_onScrollChanged);
    _searchFocusNode.addListener(_onSearchFocusChanged);
    WidgetsBinding.instance.addObserver(this);
    _loadData();
    _loadPreferences();
    LiveSyncEngine.instance.addSyncListener(_onLiveTick);
    MatchesProvider.instance.addListener(_onProviderChanged);
  }

  void _onLiveTick(List<model.Match> freshMatches) {
    if (!mounted) return;
    try {
      _checkNotifications(freshMatches);
    } catch (_) {}
    _syncSnapshotFromProvider();
  }

  void _onProviderChanged() {
    if (!mounted) return;
    _syncSnapshotFromProvider();
  }

  /// Keeps the fixture snapshot in sync with live status transitions.
  ///
  /// Without this, the list is built from whatever was loaded at startup:
  /// matches that have since finished stay under LIVE, and matches that
  /// kicked off later never appear — while the LIVE badge (which reads
  /// MatchesProvider) keeps counting them.
  ///
  /// Only rebuilds when the set of live matches actually changed: score and
  /// clock updates are handled per-card by their own Selectors, so a plain
  /// 25s tick must not relayout the whole feed.
  void _syncSnapshotFromProvider() {
    final latest = MatchesProvider.instance.allMatches;
    if (latest.isEmpty) return;

    final currentLiveIds = (_matches ?? const <model.Match>[])
        .where((m) => m.status == model.MatchStatus.live)
        .map((m) => m.id)
        .toSet();
    final latestLiveIds = latest
        .where((m) => m.status == model.MatchStatus.live)
        .map((m) => m.id)
        .toSet();
    final liveSetChanged =
        currentLiveIds.length != latestLiveIds.length ||
        !currentLiveIds.containsAll(latestLiveIds);
    final countChanged = (_matches?.length ?? 0) != latest.length;

    if (liveSetChanged || countChanged) {
      setState(() {
        _matches = latest;
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Drop cached score baselines on background so reopening the app later does
    // not emit catch-up alerts for goals scored while outside the app.
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _previousScores.clear();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    LiveSyncEngine.instance.removeSyncListener(_onLiveTick);
    MatchesProvider.instance.removeListener(_onProviderChanged);
    _scrollSaveTimer?.cancel();
    _searchIdleTimer?.cancel();
    _searchFocusNode.removeListener(_onSearchFocusChanged);
    _searchFocusNode.dispose();
    _searchController.dispose();
    unawaited(_persistViewState());
    _scrollController.dispose();
    super.dispose();
  }

  // ── Header search ────────────────────────────────────────────────────────
  void _toggleSearch() {
    if (_isSearchVisible) {
      _hideSearch();
      return;
    }
    final closedAt = _searchClosedByFocusLossAt;
    _searchClosedByFocusLossAt = null;
    if (closedAt != null &&
        DateTime.now().difference(closedAt) <
            const Duration(milliseconds: 400)) {
      // This tap is the one that just closed the bar — don't reopen on it.
      return;
    }
    _showSearch();
  }

  void _showSearch() {
    if (_isSearchVisible) return;
    _searchClosedByFocusLossAt = null;
    setState(() => _isSearchVisible = true);
    _restartSearchIdleTimer();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _searchFocusNode.requestFocus();
    });
  }

  void _hideSearch({bool fromFocusLoss = false}) {
    _searchIdleTimer?.cancel();
    _searchController.clear();
    _searchFocusNode.unfocus();
    if (!_isSearchVisible && _searchQuery.isEmpty) return;
    if (fromFocusLoss) _searchClosedByFocusLossAt = DateTime.now();
    setState(() {
      _isSearchVisible = false;
      _searchQuery = '';
    });
  }

  void _onSearchFocusChanged() {
    if (!_isSearchVisible) return;
    if (!_searchFocusNode.hasFocus && _searchQuery.isEmpty) {
      _hideSearch(fromFocusLoss: true);
    } else if (_searchFocusNode.hasFocus) {
      _restartSearchIdleTimer();
    }
  }

  void _restartSearchIdleTimer() {
    _searchIdleTimer?.cancel();
    if (!_isSearchVisible) return;
    _searchIdleTimer = Timer(_searchIdleTimeout, () {
      if (!mounted) return;
      // Never tear down an active query: that would silently unfilter the feed.
      if (_searchQuery.isEmpty) _hideSearch();
    });
  }

  void _onSearchChanged(String value) {
    setState(() => _searchQuery = value.trim());
    _restartSearchIdleTimer();
  }

  void _clearSearch() {
    _searchController.clear();
    setState(() => _searchQuery = '');
    _searchFocusNode.requestFocus();
    _restartSearchIdleTimer();
  }

  Widget _buildSearchRow(BuildContext context) {
    final primary = AppSettingsService.instance.accentColor;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
      child: Container(
        height: 42,
        decoration: BoxDecoration(
          color: AppTheme.surfaceOf(context),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppTheme.cardBorderOf(context), width: 1),
        ),
        child: Row(
          children: [
            const SizedBox(width: 11),
            Icon(Icons.search_rounded, size: 18, color: primary),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                controller: _searchController,
                focusNode: _searchFocusNode,
                onChanged: _onSearchChanged,
                textInputAction: TextInputAction.search,
                style: TextStyle(
                  color: AppTheme.textPrimaryOf(context),
                  fontSize: 13.5,
                ),
                decoration: InputDecoration(
                  hintText: 'Search teams, leagues or picks...',
                  hintStyle: TextStyle(
                    color: AppTheme.textSecondaryOf(context),
                    fontSize: 13.5,
                  ),
                  border: InputBorder.none,
                  isDense: true,
                  contentPadding: EdgeInsets.zero,
                ),
              ),
            ),
            if (_searchQuery.isNotEmpty)
              GestureDetector(
                onTap: _clearSearch,
                behavior: HitTestBehavior.opaque,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Icon(
                    Icons.close_rounded,
                    size: 16,
                    color: AppTheme.textSecondaryOf(context),
                  ),
                ),
              ),
            const SizedBox(width: 8),
          ],
        ),
      ),
    );
  }

  // ── Last-view persistence ────────────────────────────────────────────────
  void _onScrollChanged() {
    if (_isRestoringScroll || !_scrollController.hasClients) return;
    _userScrolledBeforeRestore = true;
    _scrollSaveTimer?.cancel();
    _scrollSaveTimer = Timer(const Duration(milliseconds: 400), () {
      _persistScrollOffset(_scrollController.offset);
    });
  }

  Future<void> _persistScrollOffset(double offset) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble(_prefsScrollOffset, offset);
    } catch (_) {}
  }

  Future<void> _persistViewState() async {
    // Capture synchronously: this is also called from dispose().
    final scrollOffset = _scrollController.hasClients
        ? _scrollController.offset
        : null;
    final date = _selectedDate;
    final liveFilter = _isLiveFilterSelected;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_prefsLiveFilter, liveFilter);
      if (date != null) {
        await prefs.setString(
          _prefsLastDate,
          '${date.year.toString().padLeft(4, '0')}-'
          '${date.month.toString().padLeft(2, '0')}-'
          '${date.day.toString().padLeft(2, '0')}',
        );
      }
      if (scrollOffset != null) {
        await prefs.setDouble(_prefsScrollOffset, scrollOffset);
      }
    } catch (_) {}
  }

  /// Jumps to the saved scroll offset once the feed has real content.
  /// Retries because the list height is 0 (or still short) while the first
  /// network load is in flight.
  void _restoreScrollOffset(double offset, {int attempt = 0}) {
    if (!mounted || attempt > 15 || _userScrolledBeforeRestore) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _userScrolledBeforeRestore) return;
      void retry() {
        Future.delayed(const Duration(milliseconds: 150), () {
          _restoreScrollOffset(offset, attempt: attempt + 1);
        });
      }

      if (!_scrollController.hasClients) {
        retry();
        return;
      }
      final max = _scrollController.position.maxScrollExtent;
      if (max < offset) {
        retry();
        return;
      }
      _isRestoringScroll = true;
      _scrollController.jumpTo(offset.clamp(0.0, max).toDouble());
      // Keep the guard on for a few frames: applying new content dimensions
      // can clamp the offset, and that correction must not overwrite the
      // value we just restored.
      Timer(const Duration(milliseconds: 600), () {
        _isRestoringScroll = false;
      });
    });
  }

  Future<void> _loadPreferences() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;

    final savedLive = prefs.getBool(_prefsLiveFilter) ?? false;
    final savedDateRaw = prefs.getString(_prefsLastDate);
    final savedOffset = prefs.getDouble(_prefsScrollOffset);

    DateTime? savedDate;
    if (savedDateRaw != null) {
      final parsed = DateTime.tryParse(savedDateRaw);
      if (parsed != null) {
        // Only honour the saved date if it still exists in the current feed,
        // otherwise fall back to the default (today).
        final available = _getAvailableDates(_matches ?? []);
        final isValid = available.any(
          (d) =>
              d.year == parsed.year &&
              d.month == parsed.month &&
              d.day == parsed.day,
        );
        if (isValid) savedDate = parsed;
      }
    }

    final defaultTab = AppSettingsService.instance.defaultHomeTab;
    final useLiveDefault =
        ProService.instance.isPro &&
        AppSettingsService.instance.showLiveFilterChip &&
        defaultTab == 'Live';

    setState(() {
      _preferredLeagues = prefs.getStringList('preferred_leagues') ?? [];
      _hiddenLeagues = (prefs.getStringList('hidden_leagues') ?? []).toSet();
      _isLiveFilterSelected =
          ProService.instance.isPro &&
          (savedDateRaw != null ? savedLive : (savedLive || useLiveDefault));
      if (savedDate != null) _selectedDate = savedDate;
    });

    if (savedOffset != null && savedOffset > 0) {
      _restoreScrollOffset(savedOffset);
    }
  }

  List<DateTime> _getAvailableDates(List<model.Match> matches) {
    final Set<DateTime> dateSet = {};
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final yesterday = today.subtract(const Duration(days: 1));

    for (var m in matches) {
      final local = m.date.toLocal();
      final matchDate = DateTime(local.year, local.month, local.day);
      // Include yesterday, today, and future dates so users can review yesterday's results
      if (!matchDate.isBefore(yesterday)) {
        dateSet.add(matchDate);
      }
    }
    // If no recent/future dates, include all match dates so data is never hidden
    if (dateSet.isEmpty) {
      for (var m in matches) {
        final local = m.date.toLocal();
        dateSet.add(DateTime(local.year, local.month, local.day));
      }
    }
    final dates = dateSet.toList()..sort();
    return dates;
  }

  void _updateSelectedDate(List<model.Match> matches) {
    final dates = _getAvailableDates(matches);
    if (dates.isEmpty) return;

    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final tomorrow = today.add(const Duration(days: 1));

    if (_selectedDate != null &&
        dates.any(
          (d) =>
              d.year == _selectedDate!.year &&
              d.month == _selectedDate!.month &&
              d.day == _selectedDate!.day,
        )) {
      return;
    }

    final preferredDate =
        AppSettingsService.instance.defaultHomeTab == 'Tomorrow'
        ? tomorrow
        : today;

    final preferredHasMatches = matches.any((m) {
      final l = m.date.toLocal();
      return l.year == preferredDate.year &&
          l.month == preferredDate.month &&
          l.day == preferredDate.day;
    });

    if (dates.contains(preferredDate) && preferredHasMatches) {
      _selectedDate = preferredDate;
      return;
    }

    // Check if today has matches
    final todayHasMatches = matches.any((m) {
      final l = m.date.toLocal();
      return l.year == today.year &&
          l.month == today.month &&
          l.day == today.day;
    });

    if (dates.contains(today) && todayHasMatches) {
      _selectedDate = today;
    } else {
      // Pick the date that actually has matches
      _selectedDate = dates.firstWhere(
        (d) => matches.any((m) {
          final l = m.date.toLocal();
          return l.year == d.year && l.month == d.month && l.day == d.day;
        }),
        orElse: () => dates.first,
      );
    }
  }

  Future<void> _loadData({bool isBackground = false}) async {
    // 1. If we already have fresh in-memory matches from Render, use them instantly
    if (_matches == null || _matches!.isEmpty) {
      final inMemory = await _apiService.getCachedMatches();
      if (inMemory != null && inMemory.isNotEmpty && mounted) {
        setState(() {
          _matches = inMemory;
          _updateSelectedDate(inMemory);
          _isLoading = false;
          _error = null;
        });
      } else if (!isBackground && mounted) {
        // Otherwise leave on shimmering while waiting for Render
        setState(() {
          _isLoading = true;
          _error = null;
        });
      }
    }

    // 2. Fetch fresh matches from Render
    try {
      final freshMatches = await _apiService.fetchMatches();
      // fetchMatches() fires a background live sync that may already have
      // merged fresh statuses into the canonical cache. Prefer that copy so
      // the list, badge and island all start from the same data.
      final canonical = ApiService.inMemoryCache ?? freshMatches;
      if (mounted) {
        MatchesProvider.instance.setInitialMatches(canonical);
        LeaguesProvider.instance.updateFromMatches(canonical);
        try {
          _checkNotifications(canonical);
        } catch (_) {}
        try {
          await BettingTrackerService.instance.syncMatches(canonical);
        } catch (trackerErr) {
          debugPrint('⚠️ Tracker sync note: $trackerErr');
        }
        setState(() {
          _matches = canonical;
          _updateSelectedDate(canonical);
          _isLoading = false;
          _error = null;
        });
      }
    } catch (e, stack) {
      debugPrint('❌ HomeScreen fresh load error: $e\n$stack');
      // No fallback to mock data: if user has no data yet, keep them on shimmering and retry
      if (mounted && (_matches == null || _matches!.isEmpty)) {
        setState(() {
          _isLoading = true;
          _error = null;
        });
        // Auto-retry in 3 seconds if still empty
        Future.delayed(const Duration(seconds: 3), () {
          if (mounted && (_matches == null || _matches!.isEmpty)) {
            _loadData(isBackground: true);
          }
        });
      }
    }
  }

  void _checkNotifications(List<model.Match> freshMatches) {
    final bool canNotifyNow = NotificationService.instance.canShowActiveAlert;
    for (final match in freshMatches) {
      final key = match.id;
      final homeScore = match.homeScore ?? 0;
      final awayScore = match.awayScore ?? 0;
      final currentScoreStr = '$homeScore-$awayScore';

      // Goal notification check: only when actively in the app and this match is LIVE.
      if (canNotifyNow &&
          match.status == model.MatchStatus.live &&
          _previousScores.containsKey(key)) {
        final prevScoreStr = _previousScores[key];
        if (prevScoreStr != currentScoreStr) {
          final prevParts = prevScoreStr!.split('-');
          final prevHome = int.tryParse(prevParts[0]) ?? 0;
          final prevAway = int.tryParse(prevParts[1]) ?? 0;

          if (homeScore > prevHome || awayScore > prevAway) {
            final scoringTeam = homeScore > prevHome
                ? match.homeTeam
                : match.awayTeam;
            NotificationService.instance.showGoalAlert(
              id: key.hashCode,
              homeTeam: match.homeTeam,
              awayTeam: match.awayTeam,
              homeScore: homeScore,
              awayScore: awayScore,
              scoringTeam: scoringTeam,
            );
          }
        }
      }
      _previousScores[key] = currentScoreStr;
    }

    // High confidence AI pick notification check (>70%): filter strictly to
    // today's upcoming/live matches, rank by confidence, and notify only the
    // top 3 picks for today.
    if (canNotifyNow) {
      final now = DateTime.now();
      final todayTopPicks = <({model.Match match, String key, String pick, double conf})>[];
      for (final match in freshMatches) {
        final key = match.id;
        if (_notifiedPredictions.contains(key)) continue;
        if (match.status == model.MatchStatus.finished || match.isPostponed) {
          continue;
        }
        final localDate = match.date.toLocal();
        final isToday = localDate.year == now.year &&
            localDate.month == now.month &&
            localDate.day == now.day;
        if (!isToday) continue;

        final double homeWin = match.prediction.homeWinProbability;
        final double awayWin = match.prediction.awayWinProbability;
        final bool hasMarketOdds =
            (match.homeOdds ?? 0) > 0 && (match.awayOdds ?? 0) > 0;
        if (hasMarketOdds && (homeWin >= 70.0 || awayWin >= 70.0)) {
          todayTopPicks.add((
            match: match,
            key: key,
            pick: homeWin >= 70.0
                ? '${match.homeTeam} Win'
                : '${match.awayTeam} Win',
            conf: homeWin >= 70.0 ? homeWin : awayWin,
          ));
        }
      }

      todayTopPicks.sort((a, b) => b.conf.compareTo(a.conf));
      for (final item in todayTopPicks.take(3)) {
        _notifiedPredictions.add(item.key);
        NotificationService.instance.showHighConfidenceAlert(
          id: ('ai_${item.key}').hashCode,
          homeTeam: item.match.homeTeam,
          awayTeam: item.match.awayTeam,
          prediction: item.pick,
          confidence: item.conf,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final matches = _matches ?? [];
    final availableDates = _getAvailableDates(matches);
    debugPrint(
      '🔥🔥🔥 HomeScreen build called! matches=${matches.length}, dates=${availableDates.length}, isLoading=$_isLoading, error=$_error',
    );

    // Featured banner: strongest model pick for the date currently in view.
    final featuredMatch = _resolveFeaturedPick(matches, availableDates);

    // Count matches for today
    final now = DateTime.now();
    final todayCount = matches.where((m) {
      return m.date.year == now.year &&
          m.date.month == now.month &&
          m.date.day == now.day;
    }).length;
    final displayTodayCount = todayCount > 0 ? todayCount : matches.length;

    return ListenableBuilder(
      listenable: Listenable.merge([
        AppSettingsService.instance,
        ProService.instance,
      ]),
      builder: (context, _) {
        final primary = AppSettingsService.instance.accentColor;
        final surface = AppTheme.surfaceOf(context);
        final isPro = ProService.instance.isPro;
        final settings = AppSettingsService.instance;
        final showIsland = isPro && settings.showDynamicLiveIsland;
        final showCarousel = isPro && settings.showLiveMatchesCarousel;
        final showLiveTab = isPro && settings.showLiveFilterChip;
        if (!showLiveTab && _isLiveFilterSelected) {
          _isLiveFilterSelected = false;
        }

        final hasLive =
            showIsland &&
            context.select<MatchesProvider, bool>((p) => p.hasLiveMatches);
        final topInset = MediaQuery.paddingOf(context).top;

        return Scaffold(
          backgroundColor: Theme.of(context).scaffoldBackgroundColor,
          appBar: PreferredSize(
            preferredSize: Size.fromHeight(
              topInset +
                  (hasLive ? 40 : 0) +
                  AppTabHeader.contentHeight +
                  (_isSearchVisible ? 50 : 0),
            ),
            child: Container(
              color: surface,
              child: SafeArea(
                bottom: false,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Dynamic Island Centered on Top (Pro only)
                    if (showIsland)
                      Selector<MatchesProvider, List<model.Match>>(
                        selector: (_, p) => p.liveMatches,
                        shouldRebuild: (prev, next) {
                          if (prev.length != next.length) return true;
                          for (int i = 0; i < prev.length; i++) {
                            if (prev[i].id != next[i].id ||
                                prev[i].homeScore != next[i].homeScore ||
                                prev[i].awayScore != next[i].awayScore ||
                                prev[i].statusShort != next[i].statusShort ||
                                prev[i].elapsed != next[i].elapsed) {
                              return true;
                            }
                          }
                          return false;
                        },
                        builder: (context, liveList, _) {
                          if (liveList.isEmpty) return const SizedBox.shrink();
                          return Padding(
                            padding: const EdgeInsets.only(top: 4, bottom: 4),
                            child: Center(
                              child: DynamicLiveIsland(liveMatches: liveList),
                            ),
                          );
                        },
                      ),

                    AppTabHeader(
                      includeTopSafeArea: false,
                      icon: CrownIcon(size: 18, color: primary),
                      title: 'AI Scorecast',
                      subtitle: 'Live fixtures & model odds',
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          AppTabHeaderAction(
                            accentBorder: _isSearchVisible,
                            onTap: _toggleSearch,
                            child: Icon(
                              _isSearchVisible
                                  ? Icons.search_off_rounded
                                  : Icons.search_rounded,
                              size: 18,
                              color: _isSearchVisible
                                  ? primary
                                  : AppTheme.textSecondaryOf(context),
                            ),
                          ),
                          const SizedBox(width: 8),
                          AppTabHeaderAction(
                            accentBorder: true,
                            onTap: () => _showFiltersBottomSheet(context),
                            child: Stack(
                              clipBehavior: Clip.none,
                              children: [
                                Icon(
                                  Icons.tune_rounded,
                                  size: 18,
                                  color: primary,
                                ),
                                if (!ProService.instance.isPro)
                                  const Positioned(
                                    right: -3,
                                    bottom: -3,
                                    child: Icon(
                                      Icons.lock_rounded,
                                      size: 10,
                                      color: Color(0xFF00D06C),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (_isSearchVisible) _buildSearchRow(context),
                  ],
                ),
              ),
            ),
          ),
          body: RefreshIndicator(
            onRefresh: _loadData,
            color: primary,
            backgroundColor: surface,
            child: CustomScrollView(
              controller: _scrollController,
              physics: const AlwaysScrollableScrollPhysics(
                parent: BouncingScrollPhysics(),
              ),
              slivers: [
                // 1. Live Carousel (Pro only, scrolls with page)
                if (showCarousel && !_isLiveFilterSelected)
                  Selector<MatchesProvider, List<model.Match>>(
                    selector: (_, p) => p.liveMatches,
                    shouldRebuild: (prev, next) {
                      if (prev.length != next.length) return true;
                      for (int i = 0; i < prev.length; i++) {
                        if (prev[i].id != next[i].id ||
                            prev[i].homeScore != next[i].homeScore ||
                            prev[i].awayScore != next[i].awayScore ||
                            prev[i].elapsed != next[i].elapsed) {
                          return true;
                        }
                      }
                      return false;
                    },
                    builder: (context, liveList, _) {
                      if (liveList.isEmpty)
                        return const SliverToBoxAdapter(
                          child: SizedBox.shrink(),
                        );
                      return SliverToBoxAdapter(
                        child: LiveMatchesCarousel(liveMatches: liveList),
                      );
                    },
                  ),

                // 2. Featured AI Consensus Pick Banner (Scrolls with page)
                if (featuredMatch != null && !_isLiveFilterSelected)
                  SliverToBoxAdapter(
                    child: FeaturedAiBanner(featuredMatch: featuredMatch),
                  ),

                // 3. FotMob Date Ribbon (Pinned cleanly beneath AppBar when scrolling)
                if (availableDates.isNotEmpty)
                  SliverPersistentHeader(
                    pinned: true,
                    delegate: _DateSelectorHeaderDelegate(
                      child: _buildDateSelector(
                        availableDates,
                        displayTodayCount,
                        context.select<MatchesProvider, int>(
                          (p) => p.liveMatches.length,
                        ),
                      ),
                      height: 54.0,
                    ),
                  ),

                // 4. Main Matches Feed (Sliver List)
                ..._buildMatchesSlivers(context, availableDates),

                // Bottom padding to ensure last card is never obscured by navigation bar
                const SliverToBoxAdapter(child: SizedBox(height: 24)),
              ],
            ),
          ),
        );
      },
    );
  }

  /// Resolves the match featured in the AI banner: the single strongest model
  /// read for the day currently in view.
  ///
  /// Ranking mirrors the AI Insights tab (highest pick probability first, then
  /// highest 1X2 confidence), so the banner always advertises a real top pick
  /// instead of whichever match happened to be first in the feed.
  model.Match? _resolveFeaturedPick(
    List<model.Match> matches,
    List<DateTime> availableDates,
  ) {
    if (matches.isEmpty) return null;

    final selectedDate =
        _selectedDate ??
        (availableDates.isNotEmpty ? availableDates.first : null);

    // Stay aligned with the feed: same date and no hidden leagues.
    var pool = matches
        .where((m) => !_hiddenLeagues.contains(m.league))
        .toList(growable: false);
    if (selectedDate != null) {
      final onDate = pool
          .where((m) {
            final local = m.date.toLocal();
            return local.year == selectedDate.year &&
                local.month == selectedDate.month &&
                local.day == selectedDate.day;
          })
          .toList(growable: false);
      if (onDate.isNotEmpty) pool = onDate;
    }
    if (pool.isEmpty) return null;

    // Prefer unsettled fixtures; fall back to the whole pool for past dates.
    final pending = pool
        .where((m) => m.status != model.MatchStatus.finished)
        .toList(growable: false);
    final ranked = List<model.Match>.of(pending.isEmpty ? pool : pending);

    ranked.sort((a, b) {
      // Rank by the same confidence number the banner prints, so "Top Pick"
      // can never claim 45% while a stronger 70% read exists in the feed.
      final byConfidence = b.prediction.confidence.compareTo(
        a.prediction.confidence,
      );
      if (byConfidence != 0) return byConfidence;
      return b.resolvedPickProbability().compareTo(a.resolvedPickProbability());
    });

    return ranked.first;
  }

  List<Widget> _buildMatchesSlivers(
    BuildContext context,
    List<DateTime> availableDates,
  ) {
    if (_isLoading && (_matches == null || _matches!.isEmpty)) {
      return const [SliverToBoxAdapter(child: MatchListShimmer())];
    }

    if (_error != null && (_matches == null || _matches!.isEmpty)) {
      return [
        SliverToBoxAdapter(
          child: SizedBox(
            height: 400,
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(16.0),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(
                      Icons.cloud_off_rounded,
                      color: Colors.redAccent,
                      size: 48,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'Unable to load latest matches.\nPlease check your connection and tap retry.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: AppTheme.textSecondaryOf(context),
                        fontSize: 14,
                      ),
                    ),
                    const SizedBox(height: 16),
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppTheme.primary,
                        foregroundColor: Colors.black,
                      ),
                      onPressed: _loadData,
                      icon: const Icon(Icons.refresh),
                      label: const Text('Retry'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ];
    }

    final matches = _matches ?? [];
    final dates = availableDates;

    if (matches.isEmpty || dates.isEmpty) {
      return [
        SliverToBoxAdapter(
          child: SizedBox(
            height: 400,
            child: Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.sports_soccer_rounded,
                    size: 48,
                    color: AppTheme.textSecondaryOf(context),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'No matches available at this time.',
                    style: TextStyle(
                      color: AppTheme.textPrimaryOf(context),
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Pull down to refresh and sync with live worker data.',
                    style: TextStyle(
                      color: AppTheme.textSecondaryOf(context),
                      fontSize: 13,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ];
    }

    // Filter matches by selected date or live filter
    final selectedDate =
        _selectedDate ?? (dates.isNotEmpty ? dates.first : null);
    final hideFinished = AppSettingsService.instance.hideFinishedMatches;

    List<model.Match> filteredMatches;

    final isPro = ProService.instance.isPro;

    if (_isLiveFilterSelected && isPro) {
      filteredMatches = matches
          .where((match) => match.status == model.MatchStatus.live)
          .toList();
      if (filteredMatches.isEmpty) {
        return [
          SliverToBoxAdapter(
            child: SizedBox(
              height: 360,
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24.0),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: Colors.red.withValues(alpha: 0.12),
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(
                          Icons.sensors_off_rounded,
                          size: 40,
                          color: Colors.redAccent,
                        ),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        'No Live Matches Right Now',
                        style: TextStyle(
                          color: AppTheme.textPrimaryOf(context),
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'There are currently no games in play. Tap a date or switch back to today to browse upcoming fixtures.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: AppTheme.textSecondaryOf(context),
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(height: 18),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: AppTheme.primary,
                          side: const BorderSide(color: AppTheme.primary),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(20),
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 8,
                          ),
                        ),
                        onPressed: () {
                          setState(() {
                            _isLiveFilterSelected = false;
                            _leagueExpandedState.clear();
                          });
                          _persistViewState();
                        },
                        icon: const Icon(
                          Icons.calendar_today_rounded,
                          size: 14,
                        ),
                        label: const Text(
                          'Show All Fixtures',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 13,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ];
      }
    } else {
      filteredMatches = selectedDate == null
          ? List<model.Match>.from(matches)
          : matches.where((match) {
              if (hideFinished &&
                  match.status == model.MatchStatus.finished &&
                  !match.isPostponed) {
                return false;
              }
              final localDate = match.date.toLocal();
              return localDate.year == selectedDate.year &&
                  localDate.month == selectedDate.month &&
                  localDate.day == selectedDate.day;
            }).toList();

      // If hideFinished hid all matches on this date, show all matches for this date anyway
      if (filteredMatches.isEmpty && selectedDate != null) {
        filteredMatches = matches.where((match) {
          final localDate = match.date.toLocal();
          return localDate.year == selectedDate.year &&
              localDate.month == selectedDate.month &&
              localDate.day == selectedDate.day;
        }).toList();
      }

      // If still empty (e.g. date has 0 matches), show matches from the nearest date or all upcoming matches
      if (filteredMatches.isEmpty && matches.isNotEmpty) {
        if (dates.isNotEmpty) {
          final dateWithMatches = dates.firstWhere(
            (d) => matches.any((m) {
              final l = m.date.toLocal();
              return l.year == d.year && l.month == d.month && l.day == d.day;
            }),
            orElse: () => dates.first,
          );
          filteredMatches = matches.where((match) {
            final localDate = match.date.toLocal();
            return localDate.year == dateWithMatches.year &&
                localDate.month == dateWithMatches.month &&
                localDate.day == dateWithMatches.day;
          }).toList();
        } else {
          filteredMatches = matches;
        }
      }
    }

    // Apply the header search query (team, league or recommended market).
    final searchQuery = _searchQuery.trim().toLowerCase();
    if (searchQuery.isNotEmpty) {
      filteredMatches = filteredMatches.where((match) {
        final haystack =
            '${match.homeTeam} ${match.awayTeam} ${match.league} '
                    '${match.prediction.recommendation}'
                .toLowerCase();
        return haystack.contains(searchQuery);
      }).toList();

      if (filteredMatches.isEmpty) {
        return [
          SliverToBoxAdapter(
            child: SizedBox(
              height: 360,
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        Icons.search_off_rounded,
                        size: 44,
                        color: AppTheme.textSecondaryOf(context),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'No matches for "$searchQuery"',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: AppTheme.textPrimaryOf(context),
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Try a team, league or pick name.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: AppTheme.textSecondaryOf(context),
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(height: 16),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: AppTheme.primary,
                          side: const BorderSide(color: AppTheme.primary),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(20),
                          ),
                        ),
                        onPressed: _clearSearch,
                        icon: const Icon(Icons.close_rounded, size: 16),
                        label: const Text(
                          'Clear search',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 13,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ];
      }
    }

    if (filteredMatches.isEmpty) {
      return [
        SliverToBoxAdapter(
          child: SizedBox(
            height: 400,
            child: Center(
              child: Text(
                'No matches on this date.',
                style: TextStyle(color: AppTheme.textSecondaryOf(context)),
              ),
            ),
          ),
        ),
      ];
    }

    // Group matches by league
    final Map<String, List<model.Match>> grouped = {};
    for (var m in filteredMatches) {
      grouped.putIfAbsent(m.league, () => []).add(m);
      if (searchQuery.isNotEmpty) {
        // Search results must be visible even if the league was collapsed.
        _leagueExpandedState[m.league] = true;
      } else {
        _leagueExpandedState.putIfAbsent(m.league, () => true);
      }
    }

    // Filter out hidden leagues and sort based on _preferredLeagues with priority fallback
    final visibleLeagues = grouped.keys
        .where((l) => !_hiddenLeagues.contains(l))
        .toList();
    visibleLeagues.sort((a, b) {
      int indexA = _preferredLeagues.indexOf(a);
      int indexB = _preferredLeagues.indexOf(b);
      // If user hasn't explicitly customized either league, rank by top competition priority
      if (indexA == -1 && indexB == -1) {
        final rankA = getLeaguePriorityRank(a);
        final rankB = getLeaguePriorityRank(b);
        if (rankA != rankB) return rankA.compareTo(rankB);
        return a.compareTo(b);
      }
      if (indexA == -1) return 1;
      if (indexB == -1) return -1;
      return indexA.compareTo(indexB);
    });

    final displayLeagues = visibleLeagues.isNotEmpty
        ? visibleLeagues
        : grouped.keys.toList();

    if (displayLeagues.isEmpty) {
      return [
        SliverToBoxAdapter(
          child: SizedBox(
            height: 400,
            child: Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Text('All leagues hidden for this date.'),
                  const SizedBox(height: 12),
                  ElevatedButton.icon(
                    onPressed: () => _showFiltersBottomSheet(context),
                    icon: Icon(
                      ProService.instance.isPro
                          ? Icons.tune_rounded
                          : Icons.lock_rounded,
                      size: 18,
                    ),
                    label: Text(
                      ProService.instance.isPro
                          ? 'Configure Leagues'
                          : 'Configure Leagues (PRO)',
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppTheme.primary,
                      foregroundColor: Colors.black,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ];
    }

    return [
      SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        sliver: SliverList(
          delegate: SliverChildBuilderDelegate((context, index) {
            final league = displayLeagues[index];
            final leagueMatches = grouped[league]!;
            final isExpanded = _leagueExpandedState[league] ?? true;
            final flag = _getLeagueFlag(league);
            final liveCount = isPro
                ? leagueMatches
                      .where((m) => m.status == model.MatchStatus.live)
                      .length
                : 0;
            final hasLive = liveCount > 0;
            final accentSecondary =
                AppSettingsService.instance.accentSecondaryColor;

            final card = Container(
              decoration: BoxDecoration(
                color: AppTheme.surfaceOf(context),
                borderRadius: BorderRadius.circular(AppTheme.radiusLg),
                border: hasLive
                    ? null
                    : Border.all(
                        color: AppTheme.cardBorderOf(context),
                        width: 1,
                      ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(
                      alpha: AppTheme.isDark(context) ? 0.25 : 0.06,
                    ),
                    blurRadius: 10,
                    offset: const Offset(0, 4),
                  ),
                  if (hasLive)
                    BoxShadow(
                      color: accentSecondary.withValues(alpha: 0.14),
                      blurRadius: 14,
                      spreadRadius: 0,
                    ),
                ],
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // League Accordion Header (Click to collapse/expand)
                  InkWell(
                    onTap: () {
                      setState(() {
                        _leagueExpandedState[league] = !isExpanded;
                      });
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 11,
                      ),
                      decoration: BoxDecoration(
                        color: AppTheme.isDark(context)
                            ? const Color(0xFF10141D)
                            : const Color(0xFFEFF3F8),
                        border: Border(
                          bottom: BorderSide(
                            color: isExpanded
                                ? AppTheme.cardBorderOf(context)
                                : Colors.transparent,
                            width: 1,
                          ),
                        ),
                      ),
                      child: Row(
                        children: [
                          Text(flag, style: const TextStyle(fontSize: 16)),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    league,
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w800,
                                      color: AppTheme.textPrimaryOf(context),
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                if (isPro)
                                  Selector<LeaguesProvider, int>(
                                    selector: (_, p) =>
                                        p.getLiveCountForLeague(league),
                                    builder: (context, liveCount, _) {
                                      if (liveCount <= 0)
                                        return const SizedBox.shrink();
                                      return Padding(
                                        padding: const EdgeInsets.only(left: 6),
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 6,
                                            vertical: 1.5,
                                          ),
                                          decoration: BoxDecoration(
                                            color: Colors.red.withValues(
                                              alpha: 0.15,
                                            ),
                                            borderRadius: BorderRadius.circular(
                                              8,
                                            ),
                                            border: Border.all(
                                              color: Colors.red.withValues(
                                                alpha: 0.3,
                                              ),
                                            ),
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Container(
                                                width: 4,
                                                height: 4,
                                                decoration: const BoxDecoration(
                                                  color: Colors.red,
                                                  shape: BoxShape.circle,
                                                ),
                                              ),
                                              const SizedBox(width: 4),
                                              Text(
                                                '$liveCount Live',
                                                style: const TextStyle(
                                                  color: Colors.red,
                                                  fontSize: 9,
                                                  fontWeight: FontWeight.bold,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          // Expand / collapse control — match count shows only when collapsed
                          AnimatedContainer(
                            duration: const Duration(milliseconds: 180),
                            curve: Curves.easeOut,
                            padding: EdgeInsets.symmetric(
                              horizontal: isExpanded ? 7 : 5,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              color: AppTheme.isDark(context)
                                  ? Colors.white.withValues(alpha: 0.05)
                                  : Colors.black.withValues(alpha: 0.04),
                              borderRadius: BorderRadius.circular(
                                AppTheme.radiusPill,
                              ),
                              border: Border.all(
                                color: AppTheme.cardBorderOf(
                                  context,
                                ).withValues(alpha: 0.7),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (!isExpanded) ...[
                                  Container(
                                    width: 18,
                                    height: 18,
                                    alignment: Alignment.center,
                                    decoration: BoxDecoration(
                                      color: AppTheme.isDark(context)
                                          ? Colors.white.withValues(alpha: 0.08)
                                          : Colors.black.withValues(
                                              alpha: 0.06,
                                            ),
                                      shape: BoxShape.circle,
                                    ),
                                    child: Text(
                                      '${leagueMatches.length}',
                                      style: TextStyle(
                                        fontSize: 9,
                                        fontWeight: FontWeight.w800,
                                        color: AppTheme.textSecondaryOf(
                                          context,
                                        ),
                                        fontFamily: 'monospace',
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                ],
                                Icon(
                                  isExpanded
                                      ? Icons.keyboard_arrow_up_rounded
                                      : Icons.keyboard_arrow_down_rounded,
                                  color: AppTheme.textSecondaryOf(context),
                                  size: 17,
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (isExpanded)
                    ...leagueMatches.map(
                      (m) => _buildLiveAwareMatchCard(context, m),
                    ),
                ],
              ),
            );

            return Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: hasLive
                  ? BreathingHalo(
                      inset: 0,
                      strokeWidth: 1.6,
                      borderRadius: BorderRadius.circular(AppTheme.radiusLg),
                      child: card,
                    )
                  : card,
            );
          }, childCount: displayLeagues.length),
        ),
      ),
    ];
  }

  String _getLeagueFlag(String league) {
    if (league.contains('Spain')) return '🇪🇸';
    if (league.contains('England') || league.contains('UK')) return '🇬🇧';
    if (league.contains('France')) return '🇫🇷';
    if (league.contains('Germany')) return '🇩🇪';
    if (league.contains('Italy')) return '🇮🇹';
    if (league.contains('Netherlands')) return '🇳🇱';
    if (league.contains('Portugal')) return '🇵🇹';
    if (league.contains('Brazil')) return '🇧🇷';
    if (league.contains('Argentina')) return '🇦🇷';
    if (league.contains('Mexico')) return '🇲🇽';
    if (league.contains('USA') || league.contains('MLS')) return '🇺🇸';
    if (league.contains('Ecuador')) return '🇪🇨';
    if (league.contains('Saudi')) return '🇸🇦';
    if (league.contains('Turkey')) return '🇹🇷';
    if (league.contains('Belgium')) return '🇧🇪';
    if (league.contains('Scotland')) return '🏴󠁧󠁢󠁳󠁣󠁴󠁿';
    if (league.contains('Champions League') ||
        league.contains('Europa') ||
        league.contains('UEFA'))
      return '🏆';
    return '⚽';
  }

  Widget _buildDateSelector(
    List<DateTime> availableDates,
    int todayMatchCount,
    int liveMatchCount,
  ) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final yesterday = today.subtract(const Duration(days: 1));
    final tomorrow = today.add(const Duration(days: 1));

    final selectedDate = _selectedDate ?? availableDates.first;

    return Container(
      height: 54.0,
      decoration: BoxDecoration(
        color: AppTheme.surfaceOf(context),
        border: Border(
          bottom: BorderSide(color: AppTheme.cardBorderOf(context), width: 1),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.2),
            blurRadius: 4,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                  // ── LIVE FILTER BUTTON (Pro only) ──
                  if (ProService.instance.isPro &&
                      AppSettingsService.instance.showLiveFilterChip)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: GestureDetector(
                        onTap: () {
                          setState(() {
                            _isLiveFilterSelected = !_isLiveFilterSelected;
                            _leagueExpandedState.clear();
                          });
                          _persistViewState();
                        },
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 200),
                          padding: EdgeInsets.symmetric(
                            horizontal: _isLiveFilterSelected ? 15 : 12,
                            vertical: 7,
                          ),
                          decoration: BoxDecoration(
                            color: _isLiveFilterSelected
                                ? const Color(0xFFEF4444)
                                : (liveMatchCount > 0
                                      ? const Color(
                                          0xFFEF4444,
                                        ).withValues(alpha: 0.12)
                                      : Colors.transparent),
                            borderRadius: BorderRadius.circular(
                              AppTheme.radiusPill,
                            ),
                            border: Border.all(
                              color: _isLiveFilterSelected
                                  ? const Color(0xFFEF4444)
                                  : (liveMatchCount > 0
                                        ? const Color(
                                            0xFFEF4444,
                                          ).withValues(alpha: 0.5)
                                        : AppTheme.cardBorderOf(
                                            context,
                                          ).withValues(alpha: 0.6)),
                              width: 1,
                            ),
                            boxShadow: _isLiveFilterSelected
                                ? [
                                    BoxShadow(
                                      color: const Color(
                                        0xFFEF4444,
                                      ).withValues(alpha: 0.35),
                                      blurRadius: 8,
                                      offset: const Offset(0, 2),
                                    ),
                                  ]
                                : null,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 6,
                                height: 6,
                                decoration: BoxDecoration(
                                  color: _isLiveFilterSelected
                                      ? Colors.white
                                      : const Color(0xFFEF4444),
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: 6),
                              Text(
                                'LIVE',
                                style: TextStyle(
                                  color: _isLiveFilterSelected
                                      ? Colors.white
                                      : (liveMatchCount > 0
                                            ? const Color(0xFFEF4444)
                                            : AppTheme.textSecondaryOf(
                                                context,
                                              )),
                                  fontWeight: FontWeight.w900,
                                  fontSize: 13,
                                  letterSpacing: 0.4,
                                ),
                              ),
                              if (liveMatchCount > 0) ...[
                                const SizedBox(width: 5),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 5,
                                    vertical: 1,
                                  ),
                                  decoration: BoxDecoration(
                                    color: _isLiveFilterSelected
                                        ? Colors.white.withValues(alpha: 0.25)
                                        : const Color(
                                            0xFFEF4444,
                                          ).withValues(alpha: 0.2),
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Text(
                                    '$liveMatchCount',
                                    style: TextStyle(
                                      color: _isLiveFilterSelected
                                          ? Colors.white
                                          : const Color(0xFFEF4444),
                                      fontWeight: FontWeight.w900,
                                      fontFamily: 'monospace',
                                      fontSize: 11,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),

                  // ── DATES LIST ──
                  ...availableDates.map((date) {
                    final isSelected =
                        !_isLiveFilterSelected &&
                        selectedDate.year == date.year &&
                        selectedDate.month == date.month &&
                        selectedDate.day == date.day;
                    final isToday =
                        date.year == today.year &&
                        date.month == today.month &&
                        date.day == today.day;

                    String label;
                    if (isToday) {
                      label = 'Today';
                    } else if (date.year == yesterday.year &&
                        date.month == yesterday.month &&
                        date.day == yesterday.day) {
                      label = 'Yesterday';
                    } else if (date.year == tomorrow.year &&
                        date.month == tomorrow.month &&
                        date.day == tomorrow.day) {
                      label = 'Tomorrow';
                    } else {
                      label = DateFormat('MMM d').format(date);
                    }

                    return Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: GestureDetector(
                        onTap: () {
                          setState(() {
                            _isLiveFilterSelected = false;
                            _selectedDate = date;
                            _leagueExpandedState.clear();
                          });
                          _persistViewState();
                        },
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 200),
                          padding: EdgeInsets.symmetric(
                            horizontal: isSelected ? 16 : 14,
                            vertical: 7,
                          ),
                          decoration: BoxDecoration(
                            color: isSelected
                                ? AppTheme.primary
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(
                              AppTheme.radiusPill,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                label,
                                style: TextStyle(
                                  color: isSelected
                                      ? Colors.black
                                      : AppTheme.textSecondaryOf(context),
                                  fontWeight: isSelected
                                      ? FontWeight.w900
                                      : FontWeight.w600,
                                  fontSize: 13,
                                ),
                              ),
                              if (isToday && isSelected) ...[
                                const SizedBox(width: 6),
                                Container(
                                  width: 4,
                                  height: 4,
                                  decoration: const BoxDecoration(
                                    color: Colors.black,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  '$todayMatchCount',
                                  style: const TextStyle(
                                    color: Colors.black,
                                    fontWeight: FontWeight.w900,
                                    fontFamily: 'monospace',
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    );
                  }),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLiveAwareMatchCard(
    BuildContext context,
    model.Match initialMatch,
  ) {
    return Selector<MatchesProvider, model.Match?>(
      selector: (_, p) => p.getMatchById(initialMatch.id),
      shouldRebuild: (prev, next) {
        if (prev == null || next == null) return true;
        return prev.homeScore != next.homeScore ||
            prev.awayScore != next.awayScore ||
            prev.status != next.status ||
            prev.statusShort != next.statusShort ||
            prev.elapsed != next.elapsed ||
            !listEquals(prev.homeScorers, next.homeScorers) ||
            !listEquals(prev.awayScorers, next.awayScorers);
      },
      builder: (ctx, match, _) {
        return _buildMatchCard(ctx, match ?? initialMatch);
      },
    );
  }

  Widget _buildMatchCard(BuildContext context, model.Match match) {
    final isLive =
        ProService.instance.isPro && match.status == model.MatchStatus.live;
    final isPostponed = match.isPostponed;
    final isFinished =
        match.status == model.MatchStatus.finished && !isPostponed;

    return InkWell(
      onTap: () {
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => MatchDetailsScreen(match: match),
          ),
        );
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14.0, vertical: 12.0),
        decoration: BoxDecoration(
          color: Colors.transparent,
          border: Border(
            bottom: BorderSide(
              color: AppTheme.cardBorderOf(context).withValues(alpha: 0.5),
              width: 1,
            ),
          ),
        ),
        child: Column(
          children: [
            // Top Section: Teams on Left, Score/Time on Right
            Row(
              children: [
                // Team rows
                Expanded(
                  child: Column(
                    children: [
                      // Home Team Row
                      Row(
                        children: [
                          _buildMiniLogo(match.homeLogo, match.homeTeam),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              match.homeTeam,
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 13,
                                color:
                                    (isLive || isFinished) &&
                                        (match.homeScore ?? 0) >
                                            (match.awayScore ?? 0)
                                    ? AppTheme.textPrimaryOf(context)
                                    : AppTheme.textPrimaryOf(context),
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if ((isLive || isFinished) && !isPostponed)
                            Text(
                              '${match.homeScore ?? 0}',
                              style: TextStyle(
                                fontFamily: 'monospace',
                                fontWeight: FontWeight.w900,
                                fontSize: 14,
                                color:
                                    (match.homeScore ?? 0) >
                                        (match.awayScore ?? 0)
                                    ? AppTheme.primary
                                    : AppTheme.textSecondaryOf(context),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      // Away Team Row
                      Row(
                        children: [
                          _buildMiniLogo(match.awayLogo, match.awayTeam),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              match.awayTeam,
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 13,
                                color:
                                    (isLive || isFinished) &&
                                        (match.awayScore ?? 0) >
                                            (match.homeScore ?? 0)
                                    ? AppTheme.textPrimaryOf(context)
                                    : AppTheme.textPrimaryOf(context),
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if ((isLive || isFinished) && !isPostponed)
                            Text(
                              '${match.awayScore ?? 0}',
                              style: TextStyle(
                                fontFamily: 'monospace',
                                fontWeight: FontWeight.w900,
                                fontSize: 14,
                                color:
                                    (match.awayScore ?? 0) >
                                        (match.homeScore ?? 0)
                                    ? AppTheme.primary
                                    : AppTheme.textSecondaryOf(context),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),

                const SizedBox(width: 12),

                // Right Status / Time column
                Container(
                  width: 58,
                  padding: const EdgeInsets.only(left: 10),
                  decoration: BoxDecoration(
                    border: Border(
                      left: BorderSide(
                        color: AppTheme.cardBorderOf(
                          context,
                        ).withValues(alpha: 0.6),
                        width: 1,
                      ),
                    ),
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (isPostponed) ...[
                        const Text(
                          'PT',
                          style: TextStyle(
                            color: Color(0xFFF59E0B),
                            fontWeight: FontWeight.w900,
                            fontSize: 12,
                          ),
                        ),
                        const SizedBox(height: 2),
                        const Text(
                          'Postp.',
                          style: TextStyle(
                            color: Color(0xFFF59E0B),
                            fontSize: 9,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ] else if (isLive) ...[
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Container(
                              width: 5,
                              height: 5,
                              decoration: const BoxDecoration(
                                color: Colors.red,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 4),
                            Text(
                              match.statusShort == 'HT'
                                  ? 'HT'
                                  : "${match.elapsed ?? 80}'",
                              style: const TextStyle(
                                color: Colors.red,
                                fontFamily: 'monospace',
                                fontWeight: FontWeight.w900,
                                fontSize: 11,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 2),
                        const Text(
                          'LIVE',
                          style: TextStyle(
                            color: Colors.red,
                            fontWeight: FontWeight.bold,
                            fontSize: 9,
                            letterSpacing: 0.5,
                          ),
                        ),
                      ] else if (isFinished) ...[
                        Text(
                          'FT',
                          style: TextStyle(
                            color: AppTheme.textSecondaryOf(context),
                            fontWeight: FontWeight.w900,
                            fontSize: 12,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Ended',
                          style: TextStyle(
                            color: AppTheme.textSecondaryOf(
                              context,
                            ).withValues(alpha: 0.5),
                            fontSize: 9,
                          ),
                        ),
                      ] else ...[
                        Text(
                          DateFormat('HH:mm').format(match.date.toLocal()),
                          style: TextStyle(
                            color: AppTheme.textPrimaryOf(context),
                            fontFamily: 'monospace',
                            fontWeight: FontWeight.bold,
                            fontSize: 12,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Pre-match',
                          style: TextStyle(
                            color: AppTheme.textSecondaryOf(context),
                            fontSize: 9,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),

            // Bottom strip (postponed notice only — AI picks live in
            // match details → AI Insights & Odds)
            if (!isPostponed) _buildEvStrip(context, match),
            if (isPostponed)
              Container(
                margin: const EdgeInsets.only(top: 10),
                padding: const EdgeInsets.only(top: 8),
                decoration: BoxDecoration(
                  border: Border(
                    top: BorderSide(
                      color: const Color(0xFFF59E0B).withValues(alpha: 0.25),
                      width: 1,
                    ),
                  ),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.pause_circle_outline_rounded,
                      size: 13,
                      color: Color(0xFFF59E0B),
                    ),
                    const SizedBox(width: 6),
                    const Expanded(
                      child: Text(
                        'Postponed · Bet void / awaiting reschedule',
                        style: TextStyle(
                          color: Color(0xFFF59E0B),
                          fontWeight: FontWeight.w600,
                          fontSize: 10.5,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const Icon(
                      Icons.chevron_right_rounded,
                      size: 14,
                      color: Color(0xFFF59E0B),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// Positive expected-value badge for Pro users. EV% = (p × odds − 1) × 100,
  /// shown only for 1X2 picks that have a real market price, so a value signal
  /// is never fabricated for Double Chance / Goals / BTTS markets.
  Widget _buildEvStrip(BuildContext context, model.Match match) {
    if (!ProService.instance.isPro ||
        !AppSettingsService.instance.showExpectedValue) {
      return const SizedBox.shrink();
    }
    final market = match.resolvedPickMarket();
    final odds = market.odds;
    final prob = market.prob;
    if (odds == null || prob == null || odds <= 1.01) {
      return const SizedBox.shrink();
    }
    final ev = (prob / 100.0 * odds - 1.0) * 100.0;
    if (ev <= 0) return const SizedBox.shrink();

    final accent = AppTheme.primaryOf(context);
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.13),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: accent.withValues(alpha: 0.35)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.trending_up_rounded, size: 11, color: accent),
                const SizedBox(width: 4),
                Text(
                  '+${ev.toStringAsFixed(1)}% EV',
                  style: TextStyle(
                    color: accent,
                    fontSize: 10,
                    fontWeight: FontWeight.w900,
                    fontFamily: 'monospace',
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              'Value on ${match.resolvedPickLabel}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: AppTheme.textSecondaryOf(context),
                fontSize: 10,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMiniLogo(String logoUrl, String teamName, {double size = 22}) {
    if (logoUrl.isNotEmpty &&
        (logoUrl.startsWith('http://') || logoUrl.startsWith('https://'))) {
      return CachedNetworkImage(
        imageUrl: logoUrl,
        width: size,
        height: size,
        fit: BoxFit.contain,
        placeholder: (context, url) =>
            _buildTeamBadgeFallback(teamName, size: size),
        errorWidget: (context, url, error) =>
            _buildTeamBadgeFallback(teamName, size: size),
      );
    }
    return _buildTeamBadgeFallback(teamName, size: size);
  }

  Widget _buildTeamBadgeFallback(String teamName, {double size = 22}) {
    final words = teamName.trim().split(RegExp(r'\s+'));
    String initials;
    if (words.length >= 2) {
      initials = '${words[0][0]}${words[1][0]}'.toUpperCase();
    } else if (teamName.length >= 2) {
      initials = teamName.substring(0, 2).toUpperCase();
    } else {
      initials = teamName.toUpperCase();
    }

    final colors = [
      const [Color(0xFF1E3A8A), Color(0xFF3B82F6)], // Blue
      const [Color(0xFF831843), Color(0xFFEC4899)], // Crimson
      const [Color(0xFF065F46), Color(0xFF10B981)], // Emerald
      const [Color(0xFF581C87), Color(0xFF8B5CF6)], // Purple
      const [Color(0xFF7C2D12), Color(0xFFF97316)], // Amber
      const [Color(0xFF134E4A), Color(0xFF14B8A6)], // Teal
      const [Color(0xFF1E293B), Color(0xFF475569)], // Slate
      const [Color(0xFF701A75), Color(0xFFD946EF)], // Magenta
    ];
    final hash = teamName.codeUnits.fold(0, (acc, c) => acc + c);
    final pair = colors[hash % colors.length];

    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: pair,
        ),
        boxShadow: [
          BoxShadow(
            color: pair[0].withValues(alpha: 0.3),
            blurRadius: 3,
            offset: const Offset(0, 1),
          ),
        ],
        border: Border.all(color: Colors.white24, width: 0.8),
      ),
      child: Text(
        initials,
        style: TextStyle(
          color: Colors.white,
          fontSize: (size * 0.38).clamp(7.5, 12.0),
          fontWeight: FontWeight.w900,
          letterSpacing: -0.2,
        ),
      ),
    );
  }

  /// Priority ranking for competitions:
  /// UCL, Europa League, and European cups always top.
  /// Followed by Top 5 European leagues (Premier League, La Liga, Serie A, Bundesliga, Ligue 1)
  /// and then secondary leagues and domestic cups below.
  static int getLeaguePriorityRank(String league) {
    final lower = league.toLowerCase();
    final isOtherConfed = lower.contains('afc') ||
        lower.contains('caf') ||
        lower.contains('concacaf');

    // Rank 1: UEFA Champions League (Always on top)
    if (!isOtherConfed &&
        (lower.contains('champions league') || lower.contains('ucl'))) {
      return 1;
    }

    // Rank 2: UEFA Europa League
    if (!isOtherConfed &&
        (lower.contains('europa league') || lower.contains('uel'))) {
      return 2;
    }

    // Rank 3: UEFA Conference League / Super Cup
    if (!isOtherConfed &&
        (lower.contains('conference') || lower.contains('super cup'))) {
      return 3;
    }

    // Rank 4: Top 5 Leagues - 1. England Premier League
    if (lower == 'premier league' ||
        (lower.contains('england') && lower.contains('premier'))) {
      return 10;
    }

    // Rank 5: Top 5 Leagues - 2. Spain La Liga
    if ((lower.contains('la liga') && !lower.contains('2')) ||
        (lower.contains('spain') && lower.contains('primera'))) {
      return 11;
    }

    // Rank 6: Top 5 Leagues - 3. Italy Serie A
    if (lower.contains('serie a') &&
        !lower.contains('brazil') &&
        !lower.contains('ecuador')) {
      return 12;
    }

    // Rank 7: Top 5 Leagues - 4. Germany Bundesliga
    if (lower.contains('bundesliga') &&
        !lower.contains('2') &&
        !lower.contains('austria')) {
      return 13;
    }

    // Rank 8: Top 5 Leagues - 5. France Ligue 1
    if (lower.contains('ligue 1') &&
        !lower.contains('algeria') &&
        !lower.contains('tunisia') &&
        !lower.contains('senegal')) {
      return 14;
    }

    // AFC Champions League & Asian continental competitions (below Top 5)
    if (lower.contains('afc')) {
      if (lower.contains('elite')) return 18;
      if (lower.contains('two') || lower.contains('2')) return 19;
      return 20;
    }

    // Rank 9: Top secondary & popular global leagues
    if (lower.contains('championship')) return 20; // England Championship
    if (lower.contains('saudi')) return 21; // Saudi Pro League
    if (lower.contains('eredivisie')) return 22; // Netherlands
    if (lower.contains('liga portugal') ||
        (lower.contains('primeira') && lower.contains('portugal')))
      return 23;
    if (lower.contains('segunda')) return 24; // Spain 2nd
    if (lower.contains('serie b')) return 25; // Italy 2nd
    if (lower.contains('2. bundesliga')) return 26;
    if (lower.contains('ligue 2')) return 27;
    if (lower.contains('major league soccer') || lower.contains('mls'))
      return 28;
    if (lower.contains('league one')) return 29;
    if (lower.contains('league two')) return 30;

    // Domestic cups
    if (lower.contains('fa cup') ||
        lower.contains('copa del rey') ||
        lower.contains('coppa italia') ||
        lower.contains('dfb-pokal')) {
      return 35;
    }

    // Default for everything else
    return 100;
  }

  String _getLeagueCountry(String league) {
    if (league.contains('England') ||
        league == 'Premier League' ||
        league.contains('Championship'))
      return 'England';
    if (league.contains('La Liga') ||
        league.contains('Spain') ||
        league.contains('Copa del Rey'))
      return 'Spain';
    if (league.contains('Serie A') || league.contains('Italy')) return 'Italy';
    if (league.contains('Bundesliga') || league.contains('Germany'))
      return 'Germany';
    if (league.contains('Ligue 1') || league.contains('France'))
      return 'France';
    if (league.contains('Saudi')) return 'Saudi Arabia';
    if (league.contains('AFC')) return 'Asia';
    if (league.contains('Champions League') ||
        league.contains('Europa') ||
        league.contains('UEFA'))
      return 'Europe';
    if (league.contains('MLS') || league.contains('USA')) return 'USA';
    if (league.contains('Pro League') || league.contains('Belgium'))
      return 'Belgium';
    if (league.contains('Eredivisie') || league.contains('Netherlands'))
      return 'Netherlands';
    if (league.contains('Liga Portugal') || league.contains('Portugal'))
      return 'Portugal';
    if (league.contains('Brazil')) return 'Brazil';
    return 'International';
  }

  String _getLeagueBadge(String league) {
    if (league.contains('Saudi')) return 'SA';
    if (league.contains('Serie A') || league.contains('Italy')) return 'IT';
    if (league.contains('La Liga') || league.contains('Spain')) return 'ES';
    if (league.contains('Premier') || league.contains('England')) return 'EN';
    if (league.contains('Bundesliga') || league.contains('Germany'))
      return 'DE';
    if (league.contains('Ligue 1') || league.contains('France')) return 'FR';
    if (league.contains('MLS')) return 'US';
    if (league.contains('AFC')) return 'ACL';
    if (league.contains('Champions') || league.contains('UEFA')) return 'UCL';
    if (league.contains('Europa')) return 'UEL';
    if (league.contains('Portugal')) return 'PT';
    if (league.contains('Netherlands')) return 'NL';
    final words = league.split(' ');
    if (words.length >= 2) {
      return (words[0][0] + words[1][0]).toUpperCase();
    }
    return league
        .substring(0, league.length >= 2 ? 2 : league.length)
        .toUpperCase();
  }

  Widget _buildLeagueBadgeWidget(String league) {
    if (league == 'Premier League' || league.contains('England')) {
      return Container(
        width: 28,
        height: 28,
        decoration: BoxDecoration(
          color: const Color(0xFF7C3AED).withValues(alpha: 0.2),
          borderRadius: BorderRadius.circular(8),
        ),
        child: const Icon(
          Icons.flag_rounded,
          color: Color(0xFFA78BFA),
          size: 18,
        ),
      );
    }
    final code = _getLeagueBadge(league);
    return Container(
      width: 28,
      height: 28,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: AppTheme.isDark(context)
            ? Colors.white.withValues(alpha: 0.08)
            : Colors.black.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        code,
        style: TextStyle(
          fontWeight: FontWeight.w900,
          fontSize: 12,
          color: AppTheme.textPrimaryOf(context),
          fontFamily: 'monospace',
        ),
      ),
    );
  }

  void _showFiltersBottomSheet(BuildContext context) {
    if (!ProService.instance.isPro) {
      PaywallScreen.open(context);
      return;
    }
    // Collect all unique leagues from matches, preferences, and standard list
    final Set<String> allLeaguesSet = {};
    for (var m in (_matches ?? [])) {
      allLeaguesSet.add(m.league);
    }
    for (var l in _preferredLeagues) {
      allLeaguesSet.add(l);
    }
    const defaultLeagues = [
      'Premier League',
      'Saudi Pro League',
      'Serie A',
      'La Liga',
      'Bundesliga',
      'Ligue 1',
      'UEFA Champions League',
      'UEFA Europa League',
      'Pro League',
      'Major League Soccer',
    ];
    for (var l in defaultLeagues) {
      allLeaguesSet.add(l);
    }

    // Build the ordered list: if user hasn't explicitly ordered them, rank by top competition priority
    final List<String> orderedLeagues = [];
    for (var l in _preferredLeagues) {
      if (allLeaguesSet.contains(l) && !orderedLeagues.contains(l)) {
        orderedLeagues.add(l);
      }
    }
    final List<String> remainingLeagues = allLeaguesSet
        .where((l) => !orderedLeagues.contains(l))
        .toList();
    remainingLeagues.sort((a, b) {
      final rankA = getLeaguePriorityRank(a);
      final rankB = getLeaguePriorityRank(b);
      if (rankA != rankB) return rankA.compareTo(rankB);
      return a.compareTo(b);
    });
    orderedLeagues.addAll(remainingLeagues);

    // Selected leagues: all minus _hiddenLeagues
    final Set<String> selectedLeagues = orderedLeagues
        .where((l) => !_hiddenLeagues.contains(l))
        .toSet();

    // Match count per league for selected date (or total fallback)
    final Map<String, int> matchCounts = {};
    for (var m in (_matches ?? [])) {
      final isDateMatch =
          _selectedDate == null ||
          (m.date.toLocal().year == _selectedDate!.year &&
              m.date.toLocal().month == _selectedDate!.month &&
              m.date.toLocal().day == _selectedDate!.day);
      if (isDateMatch) {
        matchCounts[m.league] = (matchCounts[m.league] ?? 0) + 1;
      }
    }

    String searchQuery = '';
    final searchController = TextEditingController();

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setModalState) {
          final displayedLeagues = searchQuery.isEmpty
              ? orderedLeagues
              : orderedLeagues.where((l) {
                  final q = searchQuery.toLowerCase();
                  final c = _getLeagueCountry(l).toLowerCase();
                  return l.toLowerCase().contains(q) || c.contains(q);
                }).toList();

          return Container(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(context).size.height * 0.88,
            ),
            decoration: BoxDecoration(
              color: AppTheme.isDark(context)
                  ? const Color(0xFF0E1219)
                  : Colors.white,
              borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(24),
                topRight: Radius.circular(24),
              ),
            ),
            padding: EdgeInsets.only(
              bottom: MediaQuery.of(context).viewInsets.bottom,
            ),
            child: SafeArea(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Top Pill Drag Handle
                  Container(
                    margin: const EdgeInsets.only(top: 10, bottom: 12),
                    width: 44,
                    height: 4,
                    decoration: BoxDecoration(
                      color: AppTheme.isDark(context)
                          ? const Color(0xFF384355)
                          : Colors.black.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),

                  // Header Row: Sliders Icon + Title/Subtitle on left, Circular (X) on right
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 18.0),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            const Icon(
                              Icons.tune_rounded,
                              color: Color(0xFF00D06C),
                              size: 22,
                            ),
                            const SizedBox(width: 10),
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Choose Leagues to Display',
                                  style: TextStyle(
                                    fontSize: 18,
                                    fontWeight: FontWeight.w900,
                                    color: AppTheme.textPrimaryOf(context),
                                    letterSpacing: -0.3,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  'Toggle competitions to customize your feed',
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: AppTheme.textSecondaryOf(context),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                        GestureDetector(
                          onTap: () => Navigator.pop(ctx),
                          child: Container(
                            width: 34,
                            height: 34,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: AppTheme.surfaceOf(context),
                              border: Border.all(
                                color: AppTheme.cardBorderOf(context),
                                width: 1,
                              ),
                            ),
                            child: Icon(
                              Icons.close_rounded,
                              size: 18,
                              color: AppTheme.textSecondaryOf(context),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 16),

                  // Search & Quick Actions Row
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 18.0),
                    child: Row(
                      children: [
                        Expanded(
                          child: Container(
                            height: 40,
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            decoration: BoxDecoration(
                              color: AppTheme.surfaceOf(context),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: AppTheme.cardBorderOf(context),
                                width: 1,
                              ),
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  Icons.search_rounded,
                                  size: 18,
                                  color: AppTheme.textSecondaryOf(context),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: TextField(
                                    controller: searchController,
                                    onChanged: (val) {
                                      setModalState(() {
                                        searchQuery = val.trim();
                                      });
                                    },
                                    style: TextStyle(
                                      color: AppTheme.textPrimaryOf(context),
                                      fontSize: 13,
                                    ),
                                    decoration: InputDecoration(
                                      hintText: 'Search leagues or nations...',
                                      hintStyle: TextStyle(
                                        color: AppTheme.textSecondaryOf(
                                          context,
                                        ),
                                        fontSize: 13,
                                      ),
                                      border: InputBorder.none,
                                      isDense: true,
                                      contentPadding: EdgeInsets.zero,
                                    ),
                                  ),
                                ),
                                if (searchQuery.isNotEmpty)
                                  GestureDetector(
                                    onTap: () {
                                      searchController.clear();
                                      setModalState(() {
                                        searchQuery = '';
                                      });
                                    },
                                    child: Icon(
                                      Icons.cancel_rounded,
                                      size: 16,
                                      color: AppTheme.textSecondaryOf(context),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        GestureDetector(
                          onTap: () {
                            setModalState(() {
                              selectedLeagues.addAll(allLeaguesSet);
                            });
                          },
                          child: Container(
                            height: 40,
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: AppTheme.surfaceOf(context),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: AppTheme.cardBorderOf(context),
                                width: 1,
                              ),
                            ),
                            child: Text(
                              'Select All',
                              style: TextStyle(
                                color: AppTheme.textPrimaryOf(context),
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        GestureDetector(
                          onTap: () {
                            setModalState(() {
                              selectedLeagues.clear();
                            });
                          },
                          child: Container(
                            height: 40,
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: AppTheme.surfaceOf(context),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: AppTheme.cardBorderOf(context),
                                width: 1,
                              ),
                            ),
                            child: Text(
                              'Clear',
                              style: TextStyle(
                                color: AppTheme.textPrimaryOf(context),
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 14),

                  // Leagues Reorderable List
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 18.0),
                      child: searchQuery.isEmpty
                          ? ReorderableListView.builder(
                              buildDefaultDragHandles: false,
                              itemCount: displayedLeagues.length,
                              // ignore: deprecated_member_use
                              onReorder: (oldIndex, newIndex) {
                                setModalState(() {
                                  if (oldIndex < newIndex) {
                                    newIndex -= 1;
                                  }
                                  final item = orderedLeagues.removeAt(
                                    oldIndex,
                                  );
                                  orderedLeagues.insert(newIndex, item);
                                });
                              },
                              itemBuilder: (context, index) {
                                final league = displayedLeagues[index];
                                return _buildLeagueRow(
                                  league: league,
                                  index: index,
                                  isReorderable: true,
                                  isSelected: selectedLeagues.contains(league),
                                  country: _getLeagueCountry(league),
                                  matchCount: matchCounts[league] ?? 0,
                                  onToggle: () {
                                    setModalState(() {
                                      if (selectedLeagues.contains(league)) {
                                        selectedLeagues.remove(league);
                                      } else {
                                        selectedLeagues.add(league);
                                      }
                                    });
                                  },
                                );
                              },
                            )
                          : ListView.builder(
                              itemCount: displayedLeagues.length,
                              itemBuilder: (context, index) {
                                final league = displayedLeagues[index];
                                return _buildLeagueRow(
                                  league: league,
                                  index: index,
                                  isReorderable: false,
                                  isSelected: selectedLeagues.contains(league),
                                  country: _getLeagueCountry(league),
                                  matchCount: matchCounts[league] ?? 0,
                                  onToggle: () {
                                    setModalState(() {
                                      if (selectedLeagues.contains(league)) {
                                        selectedLeagues.remove(league);
                                      } else {
                                        selectedLeagues.add(league);
                                      }
                                    });
                                  },
                                );
                              },
                            ),
                    ),
                  ),

                  // Bottom Sticky Green Button (Matching Image 2)
                  SafeArea(
                    top: false,
                    bottom: true,
                    child: Padding(
                      padding: const EdgeInsets.all(18.0),
                      child: SizedBox(
                        width: double.infinity,
                        height: 50,
                        child: ElevatedButton(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF00D06C),
                            foregroundColor: Colors.black,
                            elevation: 0,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(
                                AppTheme.radiusPill,
                              ),
                            ),
                          ),
                          onPressed: () async {
                            final prefs = await SharedPreferences.getInstance();
                            await prefs.setStringList(
                              'preferred_leagues',
                              orderedLeagues,
                            );

                            final hidden = allLeaguesSet
                                .where((l) => !selectedLeagues.contains(l))
                                .toList();
                            await prefs.setStringList('hidden_leagues', hidden);

                            if (mounted) {
                              setState(() {
                                _preferredLeagues = List.from(orderedLeagues);
                                _hiddenLeagues = hidden.toSet();
                              });
                            }
                            if (ctx.mounted) {
                              Navigator.pop(ctx);
                            }
                          },
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              const Icon(
                                Icons.check_rounded,
                                color: Colors.black,
                                size: 20,
                              ),
                              const SizedBox(width: 8),
                              Text(
                                selectedLeagues.length == allLeaguesSet.length
                                    ? 'Show All Leagues'
                                    : 'Apply (${selectedLeagues.length} Leagues)',
                                style: const TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w900,
                                  color: Colors.black,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildLeagueRow({
    required String league,
    required int index,
    required bool isReorderable,
    required bool isSelected,
    required String country,
    required int matchCount,
    required VoidCallback onToggle,
  }) {
    final cardContent = Row(
      children: [
        // Left side: Drag Handle & Badge / Flag
        if (isReorderable)
          ReorderableDragStartListener(
            index: index,
            child: Container(
              color: Colors.transparent,
              padding: const EdgeInsets.only(
                left: 14,
                right: 10,
                top: 12,
                bottom: 12,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.drag_indicator_rounded,
                    color: AppTheme.textSecondaryOf(
                      context,
                    ).withValues(alpha: 0.5),
                    size: 20,
                  ),
                  const SizedBox(width: 8),
                  _buildLeagueBadgeWidget(league),
                ],
              ),
            ),
          )
        else
          Padding(
            padding: const EdgeInsets.only(
              left: 14,
              right: 10,
              top: 12,
              bottom: 12,
            ),
            child: _buildLeagueBadgeWidget(league),
          ),

        // Middle: Title & Country / Match Count
        Expanded(
          child: GestureDetector(
            onTap: onToggle,
            behavior: HitTestBehavior.opaque,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    league,
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 14.5,
                      color: AppTheme.textPrimaryOf(context),
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 3),
                  Text(
                    '$country • $matchCount ${matchCount == 1 ? 'Match' : 'Matches'}',
                    style: TextStyle(
                      fontSize: 12,
                      color: AppTheme.textSecondaryOf(context),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),

        // Right side: Checkbox Button (Green when active)
        GestureDetector(
          onTap: onToggle,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                color: isSelected
                    ? const Color(0xFF00D06C)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: isSelected
                      ? const Color(0xFF00D06C)
                      : AppTheme.cardBorderOf(context),
                  width: 1.5,
                ),
              ),
              child: isSelected
                  ? const Icon(
                      Icons.check_rounded,
                      color: Colors.black,
                      size: 18,
                    )
                  : null,
            ),
          ),
        ),
      ],
    );

    return Container(
      key: ValueKey(league),
      margin: const EdgeInsets.only(bottom: 9),
      decoration: BoxDecoration(
        color: AppTheme.surfaceOf(context),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isSelected
              ? const Color(0xFF00D06C).withValues(alpha: 0.45)
              : AppTheme.cardBorderOf(context),
          width: 1.2,
        ),
      ),
      child: cardContent,
    );
  }
}

class _DateSelectorHeaderDelegate extends SliverPersistentHeaderDelegate {
  final Widget child;
  final double height;

  _DateSelectorHeaderDelegate({required this.child, this.height = 54.0});

  @override
  double get minExtent => height;

  @override
  double get maxExtent => height;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    return SizedBox(height: height, child: child);
  }

  @override
  bool shouldRebuild(covariant _DateSelectorHeaderDelegate oldDelegate) {
    return true;
  }
}
