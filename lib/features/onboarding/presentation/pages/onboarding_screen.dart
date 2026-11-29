import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/services/app_settings_service.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/app_bottom_nav_bar.dart';
import '../../../../core/widgets/breathing_gradient.dart';

/// Aurora Glass — three-page tour shown once before the main shell.
///
/// Frosted panels over drifting cyan/violet light, Sora headlines and a
/// gradient pill CTA. The last page keeps the Telegram community CTA.
class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({super.key});

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen>
    with SingleTickerProviderStateMixin {
  static const _telegramUrl = 'https://t.me/ai_scorecast_football';

  static const List<_OnboardingPageData> _pages = [
    // NEW DYNAMIC ISLAND SLIDE
    _OnboardingPageData(
      kind: _VisualKind.dynamicIsland,
      eyebrow: 'DYNAMIC LIVE ISLAND',
      titleLead: 'Live games in full view',
      titleAccent: 'on your home screen',
      body:
          'Track live matches with the Dynamic Live Island. See real-time '
          'scores and odds directly from the main home screen.',
    ),
    // OLD SLIDE 1: AI FORECASTS
    _OnboardingPageData(
      kind: _VisualKind.prediction,
      eyebrow: 'AI FORECASTS',
      titleLead: 'See the edge',
      titleAccent: 'before kickoff',
      body:
          'Probability-backed 1X2 forecasts, confidence scores and fair-odds '
          'checks on every fixture.',
    ),
    // OLD SLIDE 2: LIVE & IN-PLAY
    _OnboardingPageData(
      kind: _VisualKind.live,
      eyebrow: 'LIVE & IN-PLAY',
      titleLead: 'Follow the game',
      titleAccent: 'in real time',
      body:
          'Live scores, goal alerts and odds movement — with value flags the '
          'moment they appear.',
    ),
    // OLD SLIDE 3: YOUR TRACKER
    _OnboardingPageData(
      kind: _VisualKind.tracker,
      eyebrow: 'YOUR TRACKER',
      titleLead: 'Prove your edge,',
      titleAccent: 'not your memory',
      body:
          'Log every pick, watch your profit curve and see exactly which '
          'leagues pay.',
    ),
  ];

  final PageController _pageController = PageController();
  late final AnimationController _drift;
  int _index = 0;
  bool _busy = false;

  bool get _isLastPage => _index == _pages.length - 1;

  @override
  void initState() {
    super.initState();
    _drift = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 16),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _pageController.dispose();
    _drift.dispose();
    super.dispose();
  }

  void _goToPage(int index) {
    _pageController.animateToPage(
      index,
      duration: const Duration(milliseconds: 420),
      curve: Curves.easeOutCubic,
    );
  }

  void _next() {
    if (_isLastPage) {
      _finish();
    } else {
      _goToPage(_index + 1);
    }
  }

  Future<void> _launchTelegram() async {
    final uri = Uri.parse(_telegramUrl);
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (e) {
      debugPrint('Could not launch Telegram: $e');
      try {
        await launchUrl(uri, mode: LaunchMode.platformDefault);
      } catch (e2) {
        debugPrint('Fallback launch failed: $e2');
      }
    }
  }

  Future<void> _finish({bool openTelegram = false}) async {
    if (_busy) return;
    setState(() => _busy = true);

    if (openTelegram) {
      await _launchTelegram();
    }

    await AppSettingsService.instance.setHasSeenOnboarding(true);
    if (!mounted) return;

    Navigator.of(context).pushReplacement(
      PageRouteBuilder(
        transitionDuration: const Duration(milliseconds: 420),
        pageBuilder: (_, _, _) => const MainNavigationShell(),
        transitionsBuilder: (_, animation, _, child) => FadeTransition(
          opacity: animation,
          child: child,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = AppTheme.isDark(context);
    final accent = AppTheme.primaryOf(context);
    final palette = _AuroraPalette.of(accent, isDark: isDark);

    return Scaffold(
      backgroundColor: AppTheme.backgroundOf(context),
      body: Stack(
        children: [
          _AuroraBackground(palette: palette, drift: _drift),
          SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 480),
                child: Column(
                  children: [
                    _TopBar(palette: palette, onSkip: _busy ? null : _finish),
                    Expanded(
                      child: PageView.builder(
                        controller: _pageController,
                        itemCount: _pages.length,
                        onPageChanged: (i) => setState(() => _index = i),
                        itemBuilder: (context, index) {
                          final page = _pages[index];
                          return LayoutBuilder(
                            builder: (context, constraints) {
                              final heroHeight =
                                  (constraints.maxHeight * 0.46)
                                      .clamp(270.0, 370.0);
                              return SingleChildScrollView(
                                padding: const EdgeInsets.fromLTRB(24, 8, 24, 8),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    SizedBox(
                                      height: heroHeight,
                                      child: _Hero(
                                        kind: page.kind,
                                        palette: palette,
                                        active: index == _index,
                                      ),
                                    ),
                                    const SizedBox(height: 26),
                                    Text(
                                      page.eyebrow,
                                      style: GoogleFonts.manrope(
                                        color: palette.eyebrow,
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w800,
                                        letterSpacing: 2.2,
                                      ),
                                    ),
                                    const SizedBox(height: 10),
                                    _Headline(
                                      lead: page.titleLead,
                                      accentText: page.titleAccent,
                                      palette: palette,
                                    ),
                                    const SizedBox(height: 12),
                                    Text(
                                      page.body,
                                      style: GoogleFonts.manrope(
                                        color: palette.textSecondary,
                                        fontSize: 14.5,
                                        height: 1.55,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                    const SizedBox(height: 20),
                                    _Pager(
                                      index: index,
                                      pageCount: _pages.length,
                                      palette: palette,
                                      onDotTap: _goToPage,
                                    ),
                                  ],
                                ),
                              );
                            },
                          );
                        },
                      ),
                    ),
                    _BottomControls(
                      palette: palette,
                      isLastPage: _isLastPage,
                      busy: _busy,
                      onNext: _next,
                      onJoinTelegram: () => _finish(openTelegram: true),
                      onContinueWithoutTelegram: _finish,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Palette
// ---------------------------------------------------------------------------

class _AuroraPalette {
  final bool isDark;
  final Color accent;
  final Color accentBright;
  final Color accentDeep;
  final Color eyebrow;
  final Color textPrimary;
  final Color textSecondary;
  final Color glassTop;
  final Color glassBottom;
  final Color glassBorder;
  final Color chipSurface;
  final Color chipBorder;
  final Color muted;
  final Color dotInactive;
  final Color ctaText;

  const _AuroraPalette({
    required this.isDark,
    required this.accent,
    required this.accentBright,
    required this.accentDeep,
    required this.eyebrow,
    required this.textPrimary,
    required this.textSecondary,
    required this.glassTop,
    required this.glassBottom,
    required this.glassBorder,
    required this.chipSurface,
    required this.chipBorder,
    required this.muted,
    required this.dotInactive,
    required this.ctaText,
  });

  factory _AuroraPalette.of(Color accent, {required bool isDark}) {
    final bright = Color.lerp(accent, Colors.white, isDark ? 0.34 : 0.10)!;
    final deep = Color.lerp(accent, AppTheme.accentViolet, 0.58)!;

    return _AuroraPalette(
      isDark: isDark,
      accent: accent,
      accentBright: bright,
      accentDeep: deep,
      eyebrow: isDark ? bright : Color.lerp(accent, Colors.black, 0.18)!,
      textPrimary: isDark ? const Color(0xFFF3F7FF) : const Color(0xFF0E1524),
      textSecondary:
          isDark ? const Color(0xFF93A2C0) : const Color(0xFF5A6580),
      glassTop: isDark
          ? Colors.white.withValues(alpha: 0.11)
          : Colors.white.withValues(alpha: 0.90),
      glassBottom: isDark
          ? Colors.white.withValues(alpha: 0.035)
          : Colors.white.withValues(alpha: 0.62),
      glassBorder: isDark
          ? Colors.white.withValues(alpha: 0.14)
          : const Color(0xFFE3E8F3),
      chipSurface: isDark
          ? Colors.white.withValues(alpha: 0.05)
          : const Color(0xFFF3F6FC),
      chipBorder: isDark
          ? Colors.white.withValues(alpha: 0.08)
          : const Color(0xFFE4E9F3),
      muted: isDark ? const Color(0xFF7F8FAE) : const Color(0xFF7A8499),
      dotInactive: isDark
          ? Colors.white.withValues(alpha: 0.20)
          : const Color(0xFFCBD3E1),
      ctaText: const Color(0xFF04060E),
    );
  }

  LinearGradient get ctaGradient => LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [accentBright, Color.lerp(accent, accentDeep, 0.55)!, accentDeep],
      );

  LinearGradient get textGradient => LinearGradient(
        begin: Alignment.centerLeft,
        end: Alignment.centerRight,
        colors: [
          isDark
              ? Color.lerp(accent, Colors.white, 0.45)!
              : Color.lerp(accent, Colors.black, 0.28)!,
          accentDeep,
        ],
      );
}

// ---------------------------------------------------------------------------
// Background
// ---------------------------------------------------------------------------

class _AuroraBackground extends StatelessWidget {
  final _AuroraPalette palette;
  final AnimationController drift;

  const _AuroraBackground({required this.palette, required this.drift});

  @override
  Widget build(BuildContext context) {
    final strength = palette.isDark ? 1.0 : 0.55;

    return Positioned.fill(
      child: IgnorePointer(
        child: AnimatedBuilder(
          animation: drift,
          builder: (context, _) {
            final t = Curves.easeInOut.transform(drift.value);
            return Stack(
              children: [
                Positioned(
                  top: -180 + 40 * t,
                  right: -140 + 30 * t,
                  child: _GlowBlob(
                    color: palette.accent.withValues(alpha: 0.18 * strength),
                    size: 420,
                  ),
                ),
                Positioned(
                  top: 120 - 40 * t,
                  left: -190 + 26 * t,
                  child: _GlowBlob(
                    color: AppTheme.accentViolet.withValues(alpha: 0.16 * strength),
                    size: 480,
                  ),
                ),
                Positioned(
                  bottom: -220 + 30 * t,
                  left: 40,
                  right: -120,
                  child: _GlowBlob(
                    color: palette.accent.withValues(alpha: 0.10 * strength),
                    size: 520,
                  ),
                ),
                Positioned(
                  bottom: -140,
                  right: -60,
                  child: _GlowBlob(
                    color: const Color(0xFFF472B6).withValues(alpha: 0.05 * strength),
                    size: 380,
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _GlowBlob extends StatelessWidget {
  final Color color;
  final double size;

  const _GlowBlob({required this.color, required this.size});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: RadialGradient(
          colors: [color, color.withValues(alpha: 0.0)],
          stops: const [0.0, 1.0],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Chrome
// ---------------------------------------------------------------------------

class _TopBar extends StatelessWidget {
  final _AuroraPalette palette;
  final VoidCallback? onSkip;

  const _TopBar({required this.palette, required this.onSkip});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 10, 2),
      child: Row(
        children: [
          Container(
            width: 26,
            height: 26,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              boxShadow: [
                BoxShadow(
                  color: palette.accent.withValues(alpha: 0.45),
                  blurRadius: 16,
                  spreadRadius: -2,
                ),
              ],
            ),
            clipBehavior: Clip.antiAlias,
            child: Image.asset(
              'assets/images/app_logo.jpg',
              fit: BoxFit.cover,
            ),
          ),
          const SizedBox(width: 9),
          Text(
            'AI Scorecast',
            style: GoogleFonts.manrope(
              color: palette.textPrimary,
              fontSize: 12.5,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.1,
            ),
          ),
          const Spacer(),
          TextButton(
            onPressed: onSkip,
            style: TextButton.styleFrom(
              foregroundColor: palette.textSecondary,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: Text(
              'Skip',
              style: GoogleFonts.manrope(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.3,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Headline extends StatelessWidget {
  final String lead;
  final String accentText;
  final _AuroraPalette palette;

  const _Headline({
    required this.lead,
    required this.accentText,
    required this.palette,
  });

  @override
  Widget build(BuildContext context) {
    final style = GoogleFonts.sora(
      fontSize: 34,
      fontWeight: FontWeight.w800,
      height: 1.08,
      letterSpacing: -1.2,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(lead, style: style.copyWith(color: palette.textPrimary)),
        ShaderMask(
          blendMode: BlendMode.srcIn,
          shaderCallback: (bounds) =>
              palette.textGradient.createShader(bounds),
          child: Text(accentText, style: style),
        ),
      ],
    );
  }
}

class _Pager extends StatelessWidget {
  final int index;
  final int pageCount;
  final _AuroraPalette palette;
  final ValueChanged<int> onDotTap;

  const _Pager({
    required this.index,
    required this.pageCount,
    required this.palette,
    required this.onDotTap,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: List.generate(pageCount, (i) {
        final active = i == index;
        return Semantics(
          label: 'Page ${i + 1} of $pageCount',
          button: true,
          child: GestureDetector(
            onTap: () => onDotTap(i),
            behavior: HitTestBehavior.opaque,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 260),
                curve: Curves.easeOutCubic,
                width: active ? 22 : 6,
                height: active ? 7 : 6,
                decoration: BoxDecoration(
                  gradient: active ? palette.ctaGradient : null,
                  color: active ? null : palette.dotInactive,
                  borderRadius: BorderRadius.circular(99),
                  boxShadow: active
                      ? [
                          BoxShadow(
                            color: palette.accent.withValues(alpha: 0.55),
                            blurRadius: 12,
                          ),
                        ]
                      : null,
                ),
              ),
            ),
          ),
        );
      }),
    );
  }
}

class _BottomControls extends StatelessWidget {
  final _AuroraPalette palette;
  final bool isLastPage;
  final bool busy;
  final VoidCallback onNext;
  final VoidCallback onJoinTelegram;
  final VoidCallback onContinueWithoutTelegram;

  const _BottomControls({
    required this.palette,
    required this.isLastPage,
    required this.busy,
    required this.onNext,
    required this.onJoinTelegram,
    required this.onContinueWithoutTelegram,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 6, 24, 18),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _GradientCta(
            palette: palette,
            busy: busy,
            isLastPage: isLastPage,
            onPressed: busy ? null : (isLastPage ? onJoinTelegram : onNext),
          ),
          SizedBox(
            height: 38,
            child: isLastPage
                ? TextButton(
                    onPressed: busy ? null : onContinueWithoutTelegram,
                    style: TextButton.styleFrom(
                      foregroundColor: palette.textSecondary,
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: Text(
                      'Continue without Telegram',
                      style: GoogleFonts.manrope(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  )
                : null,
          ),
        ],
      ),
    );
  }
}

class _GradientCta extends StatelessWidget {
  final _AuroraPalette palette;
  final bool busy;
  final bool isLastPage;
  final VoidCallback? onPressed;

  const _GradientCta({
    required this.palette,
    required this.busy,
    required this.isLastPage,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return AnimatedOpacity(
      duration: const Duration(milliseconds: 180),
      opacity: busy ? 0.6 : 1,
      child: Container(
        height: 52,
        decoration: BoxDecoration(
          gradient: palette.ctaGradient,
          borderRadius: BorderRadius.circular(15),
          boxShadow: [
            BoxShadow(
              color: palette.accent.withValues(alpha: 0.45),
              blurRadius: 28,
              spreadRadius: -6,
              offset: const Offset(0, 10),
            ),
          ],
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onPressed,
            borderRadius: BorderRadius.circular(15),
            child: Center(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (isLastPage) ...[
                    Icon(Icons.telegram, size: 18, color: palette.ctaText),
                    const SizedBox(width: 8),
                  ],
                  Text(
                    isLastPage ? 'Join Telegram & Continue' : 'Continue',
                    style: GoogleFonts.manrope(
                      color: palette.ctaText,
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.1,
                    ),
                  ),
                  if (!isLastPage) ...[
                    const SizedBox(width: 8),
                    Icon(
                      Icons.arrow_forward_rounded,
                      size: 18,
                      color: palette.ctaText,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Hero
// ---------------------------------------------------------------------------

enum _VisualKind { dynamicIsland, prediction, live, tracker }

class _OnboardingPageData {
  final _VisualKind kind;
  final String eyebrow;
  final String titleLead;
  final String titleAccent;
  final String body;

  const _OnboardingPageData({
    required this.kind,
    required this.eyebrow,
    required this.titleLead,
    required this.titleAccent,
    required this.body,
  });
}

class _Hero extends StatelessWidget {
  final _VisualKind kind;
  final _AuroraPalette palette;
  final bool active;

  const _Hero({
    required this.kind,
    required this.palette,
    required this.active,
  });

  @override
  Widget build(BuildContext context) {
    final visual = switch (kind) {
      _VisualKind.dynamicIsland => _DynamicIslandHomeCard(palette: palette),
      _VisualKind.prediction => _PredictionCard(palette: palette),
      _VisualKind.live => _LiveCard(palette: palette),
      _VisualKind.tracker => _TrackerCard(palette: palette),
    };

    return TweenAnimationBuilder<double>(
      key: ValueKey('$kind-$active'),
      tween: Tween(begin: active ? 0.0 : 1.0, end: 1.0),
      duration: const Duration(milliseconds: 560),
      curve: Curves.easeOutCubic,
      builder: (context, value, child) => Opacity(
        opacity: value,
        child: Transform.translate(
          offset: Offset(0, 20 * (1 - value)),
          child: Transform.scale(scale: 0.965 + 0.035 * value, child: child),
        ),
      ),
      child: SizedBox(width: double.infinity, child: visual),
    );
  }
}

class _GlassCard extends StatelessWidget {
  final Widget child;
  final _AuroraPalette palette;

  const _GlassCard({required this.child, required this.palette});

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(26);

    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: palette.isDark ? 0.50 : 0.10),
            blurRadius: 34,
            spreadRadius: -12,
            offset: const Offset(0, 18),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
          child: Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              borderRadius: radius,
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [palette.glassTop, palette.glassBottom],
              ),
              border: Border.all(color: palette.glassBorder),
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

class _MicroLabel extends StatelessWidget {
  final String text;
  final _AuroraPalette palette;

  const _MicroLabel({required this.text, required this.palette});

  @override
  Widget build(BuildContext context) {
    return Text(
      text.toUpperCase(),
      style: GoogleFonts.manrope(
        color: palette.muted,
        fontSize: 8,
        fontWeight: FontWeight.w800,
        letterSpacing: 1.8,
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  final String label;
  final Color color;
  final Color background;
  final IconData? icon;

  const _Chip({
    required this.label,
    required this.color,
    required this.background,
    this.icon,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(99),
        border: Border.all(color: color.withValues(alpha: 0.30)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 11, color: color),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: GoogleFonts.manrope(
              color: color,
              fontSize: 8.5,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.1,
            ),
          ),
        ],
      ),
    );
  }
}

class _Crest extends StatelessWidget {
  final String initials;
  final Color color;
  final String? asset;
  final _AuroraPalette palette;

  const _Crest({
    required this.initials,
    required this.color,
    required this.palette,
    this.asset,
  });

  @override
  Widget build(BuildContext context) {
    final size = 38.0;
    final image = asset;
    final palette = this.palette;

    return Container(
      width: size,
      height: size,
      padding: EdgeInsets.all(image == null ? 0 : 4),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: palette.isDark
            ? Colors.white.withValues(alpha: 0.14)
            : Colors.white.withValues(alpha: 0.92),
        shape: BoxShape.circle,
        border: Border.all(
          color: palette.isDark
              ? Colors.white.withValues(alpha: 0.14)
              : const Color(0xFFE1E7F2),
        ),
        boxShadow: image == null
            ? null
            : [
                BoxShadow(
                  color: Colors.black.withValues(
                    alpha: palette.isDark ? 0.35 : 0.12,
                  ),
                  blurRadius: 10,
                  offset: const Offset(0, 3),
                ),
              ],
      ),
      child: image == null
          ? Text(
              initials,
              style: GoogleFonts.manrope(
                color: color,
                fontSize: 8.5,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.2,
              ),
            )
          : Image.asset(
              image,
              fit: BoxFit.contain,
              filterQuality: FilterQuality.high,
              errorBuilder: (_, _, _) => Text(
                initials,
                style: GoogleFonts.manrope(
                  color: color,
                  fontSize: 8.5,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
    );
  }
}

class _DynamicIslandHomeCard extends StatelessWidget {
  final _AuroraPalette palette;

  const _DynamicIslandHomeCard({required this.palette});

  @override
  Widget build(BuildContext context) {
    final second = Color.lerp(palette.accent, AppTheme.accentViolet, 0.55)!;

    return _GlassCard(
      palette: palette,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 1. DynamicLiveIsland pill centered at top (matching home_screen.dart)
          Center(
            child: BreathingHalo(
              inset: 0,
              strokeWidth: 2.2,
              borderRadius: BorderRadius.circular(999),
              child: Container(
                height: 32,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.black,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: const Color(0xFF1F2937),
                    width: 1,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.55),
                      blurRadius: 10,
                      offset: const Offset(0, 3),
                    ),
                    BoxShadow(
                      color: palette.accent.withValues(alpha: 0.22),
                      blurRadius: 12,
                      spreadRadius: 1,
                    ),
                  ],
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        color: palette.accent,
                        shape: BoxShape.circle,
                        boxShadow: [
                          BoxShadow(
                            color: palette.accent.withValues(alpha: 0.7),
                            blurRadius: 6,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 7),
                    const Text(
                      "67'  2 - 1",
                      style: TextStyle(
                        color: Colors.white,
                        fontFamily: 'monospace',
                        fontSize: 11,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 0.5,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      width: 18,
                      height: 18,
                      decoration: const BoxDecoration(
                        color: Color(0xFF111827),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        Icons.sports_soccer,
                        size: 11,
                        color: palette.accent,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                      decoration: BoxDecoration(
                        color: Colors.white10,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: const Text(
                        '+3',
                        style: TextStyle(
                          fontSize: 8,
                          fontWeight: FontWeight.bold,
                          color: Colors.white70,
                          fontFamily: 'monospace',
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),

          // 2. Mini AppTabHeader matching home_screen.dart
          Row(
            children: [
              CrownIcon(size: 16, color: palette.accent),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'AI Scorecast',
                      style: GoogleFonts.manrope(
                        color: palette.textPrimary,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w900,
                        letterSpacing: -0.2,
                      ),
                    ),
                    Text(
                      'Live fixtures & model odds',
                      style: GoogleFonts.manrope(
                        color: palette.textSecondary,
                        fontSize: 9,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              _MiniHeaderAction(
                palette: palette,
                icon: Icons.search_rounded,
                highlighted: false,
              ),
              const SizedBox(width: 6),
              _MiniHeaderAction(
                palette: palette,
                icon: Icons.tune_rounded,
                highlighted: true,
              ),
            ],
          ),

          // 3. Date / Live filter strip
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: palette.accent.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(99),
                  border: Border.all(color: palette.accent.withValues(alpha: 0.45)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 5,
                      height: 5,
                      decoration: BoxDecoration(
                        color: palette.accent,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 4),
                    Text(
                      'LIVE · 4',
                      style: GoogleFonts.manrope(
                        color: palette.eyebrow,
                        fontSize: 8.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              _Chip(
                label: 'Today',
                color: palette.textSecondary,
                background: palette.chipSurface,
              ),
              const SizedBox(width: 6),
              _Chip(
                label: 'Tomorrow',
                color: palette.textSecondary,
                background: palette.chipSurface,
              ),
            ],
          ),

          // 4. Home feed match card preview
          Container(
            padding: const EdgeInsets.all(11),
            decoration: BoxDecoration(
              color: palette.chipSurface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: palette.chipBorder),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    _MicroLabel(
                      text: 'UEFA Champions League',
                      palette: palette,
                    ),
                    const Spacer(),
                    Text(
                      "LIVE 67'",
                      style: GoogleFonts.manrope(
                        color: palette.accent,
                        fontSize: 8.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 9),
                Row(
                  children: [
                    _Crest(
                      initials: 'ARS',
                      color: palette.accent,
                      asset: 'assets/images/teams/arsenal.png',
                      palette: palette,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Arsenal',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.manrope(
                          color: palette.textPrimary,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: palette.accent.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: palette.accent.withValues(alpha: 0.35),
                        ),
                      ),
                      child: Text(
                        '2 - 1',
                        style: GoogleFonts.sora(
                          color: palette.textPrimary,
                          fontSize: 13,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    Expanded(
                      child: Text(
                        'Chelsea',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.right,
                        style: GoogleFonts.manrope(
                          color: palette.textPrimary,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    _Crest(
                      initials: 'CHE',
                      color: second,
                      asset: 'assets/images/teams/chelsea.png',
                      palette: palette,
                    ),
                  ],
                ),
                const SizedBox(height: 9),
                Row(
                  children: [
                    _OddChip(palette: palette, label: '1', value: '1.85'),
                    const SizedBox(width: 6),
                    _OddChip(palette: palette, label: 'X', value: '3.60'),
                    const SizedBox(width: 6),
                    _OddChip(palette: palette, label: '2', value: '4.20'),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _MiniHeaderAction extends StatelessWidget {
  final _AuroraPalette palette;
  final IconData icon;
  final bool highlighted;

  const _MiniHeaderAction({
    required this.palette,
    required this.icon,
    required this.highlighted,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 28,
      height: 28,
      decoration: BoxDecoration(
        color: palette.chipSurface,
        borderRadius: BorderRadius.circular(9),
        border: Border.all(
          color: highlighted
              ? palette.accent.withValues(alpha: 0.5)
              : palette.chipBorder,
        ),
      ),
      child: Icon(
        icon,
        size: 14,
        color: highlighted ? palette.accent : palette.textSecondary,
      ),
    );
  }
}

class _PredictionCard extends StatelessWidget {
  final _AuroraPalette palette;

  const _PredictionCard({required this.palette});

  @override
  Widget build(BuildContext context) {
    final second = Color.lerp(palette.accent, AppTheme.accentViolet, 0.55)!;

    return _GlassCard(
      palette: palette,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: _MicroLabel(
                  text: 'AI match forecast',
                  palette: palette,
                ),
              ),
              const SizedBox(width: 6),
              _Chip(
                label: '78% confidence',
                color: palette.eyebrow,
                background: palette.accent.withValues(alpha: 0.13),
                icon: Icons.auto_awesome_rounded,
              ),
            ],
          ),
          Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _PredictionRow(
                palette: palette,
                initials: 'ARS',
                name: 'Arsenal',
                probability: '46%',
                color: palette.accent,
                logo: 'assets/images/teams/arsenal.png',
              ),
              const SizedBox(height: 10),
              _PredictionRow(
                palette: palette,
                initials: 'CHE',
                name: 'Chelsea',
                probability: '28%',
                color: second,
                logo: 'assets/images/teams/chelsea.png',
              ),
              const SizedBox(height: 14),
              Divider(height: 1, color: palette.glassBorder),
              const SizedBox(height: 10),
              Row(
                children: [
                  Icon(
                    Icons.handshake_outlined,
                    size: 13,
                    color: palette.textSecondary,
                  ),
                  const SizedBox(width: 5),
                  Text(
                    'Draw',
                    style: GoogleFonts.manrope(
                      color: palette.textSecondary,
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const Spacer(),
                  Text(
                    '26%',
                    style: GoogleFonts.manrope(
                      color: palette.textPrimary,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              ClipRRect(
                borderRadius: BorderRadius.circular(99),
                child: Row(
                  children: [
                    Expanded(
                      flex: 46,
                      child: _BarSegment(color: palette.accent),
                    ),
                    const SizedBox(width: 3),
                    Expanded(
                      flex: 26,
                      child: _BarSegment(color: palette.dotInactive),
                    ),
                    const SizedBox(width: 3),
                    Expanded(flex: 28, child: _BarSegment(color: second)),
                  ],
                ),
              ),
            ],
          ),
          Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Divider(height: 1, color: palette.glassBorder),
              const SizedBox(height: 10),
              Row(
                children: [
                  _MicroLabel(text: 'Fair odds', palette: palette),
                  const Spacer(),
                  Text(
                    '1  2.05',
                    style: GoogleFonts.manrope(
                      color: palette.textSecondary,
                      fontSize: 9,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.2,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    'X  3.40',
                    style: GoogleFonts.manrope(
                      color: palette.textSecondary,
                      fontSize: 9,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.2,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    '2  4.10',
                    style: GoogleFonts.manrope(
                      color: palette.textSecondary,
                      fontSize: 9,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.2,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _PredictionRow extends StatelessWidget {
  final _AuroraPalette palette;
  final String initials;
  final String name;
  final String probability;
  final Color color;
  final String? logo;

  const _PredictionRow({
    required this.palette,
    required this.initials,
    required this.name,
    required this.probability,
    required this.color,
    this.logo,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        _Crest(
          initials: initials,
          color: color,
          asset: logo,
          palette: palette,
        ),
        const SizedBox(width: 11),
        Expanded(
          child: Text(
            name,
            style: GoogleFonts.manrope(
              color: palette.textPrimary,
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        Text(
          probability,
          style: GoogleFonts.manrope(
            color: palette.textPrimary,
            fontSize: 14,
            fontWeight: FontWeight.w800,
          ),
        ),
      ],
    );
  }
}

class _BarSegment extends StatelessWidget {
  final Color color;

  const _BarSegment({required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 6,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(99),
      ),
    );
  }
}

class _LiveCard extends StatelessWidget {
  final _AuroraPalette palette;

  const _LiveCard({required this.palette});

  @override
  Widget build(BuildContext context) {
    final second = Color.lerp(palette.accent, AppTheme.accentViolet, 0.55)!;

    return _GlassCard(
      palette: palette,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 5,
                height: 5,
                decoration: const BoxDecoration(
                  color: Color(0xFFFF5A5A),
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(color: Color(0xFFFF5A5A), blurRadius: 8),
                  ],
                ),
              ),
              const SizedBox(width: 5),
              Text(
                "LIVE 67'",
                style: GoogleFonts.manrope(
                  color: const Color(0xFFFF7A7A),
                  fontSize: 8.5,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 1.2,
                ),
              ),
              const Spacer(),
              Text(
                'Premier League',
                style: GoogleFonts.manrope(
                  color: palette.textSecondary,
                  fontSize: 8.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: _LiveSide(
                      palette: palette,
                      initials: 'ARS',
                      name: 'Arsenal',
                      color: palette.accent,
                      logo: 'assets/images/teams/arsenal.png',
                    ),
                  ),
                  Text(
                    '2 – 1',
                    style: GoogleFonts.sora(
                      color: palette.textPrimary,
                      fontSize: 30,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.5,
                    ),
                  ),
                  Expanded(
                    child: _LiveSide(
                      palette: palette,
                      initials: 'CHE',
                      name: 'Chelsea',
                      color: second,
                      logo: 'assets/images/teams/chelsea.png',
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Divider(height: 1, color: palette.glassBorder),
              const SizedBox(height: 12),
              Row(
                children: [
                  _OddChip(palette: palette, label: '1', value: '1.85'),
                  const SizedBox(width: 6),
                  _OddChip(palette: palette, label: 'X', value: '3.60'),
                  const SizedBox(width: 6),
                  _OddChip(palette: palette, label: '2', value: '4.20'),
                ],
              ),
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerLeft,
                child: _Chip(
                  label: 'Over 2.5 @ 1.72  ·  +7.4% edge',
                  color: AppTheme.success,
                  background: AppTheme.success.withValues(alpha: 0.10),
                  icon: Icons.trending_up_rounded,
                ),
              ),
            ],
          ),
          Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Divider(height: 1, color: palette.glassBorder),
              const SizedBox(height: 12),
              Row(
                children: [
                  _StatTile(palette: palette, value: '58%', label: 'Possession'),
                  const SizedBox(width: 6),
                  _StatTile(palette: palette, value: '14', label: 'Shots'),
                  const SizedBox(width: 6),
                  _StatTile(palette: palette, value: '1.86', label: 'xG'),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _LiveSide extends StatelessWidget {
  final _AuroraPalette palette;
  final String initials;
  final String name;
  final Color color;
  final String? logo;

  const _LiveSide({
    required this.palette,
    required this.initials,
    required this.name,
    required this.color,
    this.logo,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        _Crest(
          initials: initials,
          color: color,
          asset: logo,
          palette: palette,
        ),
        const SizedBox(height: 6),
        Text(
          name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: GoogleFonts.manrope(
            color: Color.lerp(palette.textSecondary, palette.textPrimary, 0.5)!,
            fontSize: 9.5,
            fontWeight: FontWeight.w700,
          ),
        ),
      ],
    );
  }
}

class _OddChip extends StatelessWidget {
  final _AuroraPalette palette;
  final String label;
  final String value;

  const _OddChip({
    required this.palette,
    required this.label,
    required this.value,
  });

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 7),
        decoration: BoxDecoration(
          color: palette.chipSurface,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: palette.chipBorder),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              label,
              style: GoogleFonts.manrope(
                color: palette.muted,
                fontSize: 8.5,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(width: 5),
            Text(
              value,
              style: GoogleFonts.manrope(
                color: palette.textPrimary,
                fontSize: 9.5,
                fontWeight: FontWeight.w800,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TrackerCard extends StatelessWidget {
  final _AuroraPalette palette;

  const _TrackerCard({required this.palette});

  @override
  Widget build(BuildContext context) {
    return _GlassCard(
      palette: palette,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: _MicroLabel(
                  text: 'Cumulative profit',
                  palette: palette,
                ),
              ),
              const SizedBox(width: 6),
              _Chip(
                label: '+12.6u',
                color: AppTheme.success,
                background: AppTheme.success.withValues(alpha: 0.10),
                icon: Icons.north_east_rounded,
              ),
            ],
          ),
          const SizedBox(height: 14),
          Expanded(
            child: SizedBox(
              width: double.infinity,
              child: CustomPaint(
                painter: _SparklinePainter(
                  start: palette.accent,
                  end: Color.lerp(palette.accent, AppTheme.accentViolet, 0.75)!,
                ),
              ),
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              _StatTile(palette: palette, value: '+18.4%', label: 'Yield'),
              const SizedBox(width: 6),
              _StatTile(palette: palette, value: '61%', label: 'Hit rate'),
              const SizedBox(width: 6),
              _StatTile(palette: palette, value: '124', label: 'Picks'),
            ],
          ),
        ],
      ),
    );
  }
}

class _StatTile extends StatelessWidget {
  final _AuroraPalette palette;
  final String value;
  final String label;

  const _StatTile({
    required this.palette,
    required this.value,
    required this.label,
  });

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(
          color: palette.chipSurface,
          borderRadius: BorderRadius.circular(11),
          border: Border.all(color: palette.chipBorder),
        ),
        child: Column(
          children: [
            Text(
              value,
              style: GoogleFonts.manrope(
                color: palette.textPrimary,
                fontSize: 11.5,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 3),
            Text(
              label.toUpperCase(),
              style: GoogleFonts.manrope(
                color: palette.muted,
                fontSize: 7,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.5,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SparklinePainter extends CustomPainter {
  final Color start;
  final Color end;

  _SparklinePainter({required this.start, required this.end});

  static const _points = <double>[
    0.80, 0.70, 0.76, 0.56, 0.63, 0.43, 0.50, 0.30, 0.37, 0.16, 0.22, 0.08,
  ];

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;

    final path = Path();
    for (var i = 0; i < _points.length; i++) {
      final x = size.width * i / (_points.length - 1);
      final y = size.height * _points[i];
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }

    final area = Path.from(path)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();

    canvas.drawPath(
      area,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [start.withValues(alpha: 0.26), start.withValues(alpha: 0)],
        ).createShader(Offset.zero & size),
    );

    canvas.drawPath(
      path,
      Paint()
        ..shader = LinearGradient(colors: [start, end]).createShader(
          Rect.fromLTWH(0, 0, size.width, size.height),
        )
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.4
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );

    final tip = Offset(size.width, size.height * _points.last);
    canvas.drawCircle(tip, 7, Paint()..color = end.withValues(alpha: 0.22));
    canvas.drawCircle(tip, 3, Paint()..color = end);
  }

  @override
  bool shouldRepaint(covariant _SparklinePainter oldDelegate) =>
      oldDelegate.start != start || oldDelegate.end != end;
}
