import 'dart:math' as math;
import 'dart:ui' show ImageFilter, lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../features/auth/domain/entities/staff.dart';
import '../../features/home/presentation/pages/work_log_entry_form_page.dart';
import 'soft_page.dart';

/// Bottom navigation - floating navy pill with the four tabs plus a round
/// "+" button beside it.
///
/// The active tab is a white pill with a blue icon and its name ("Home");
/// the others are light icons on the navy pill. "+" calls [onAddPressed],
/// or by default opens the work log form for today.
///
/// Each tab is its own page, so switching tabs builds a new bar. A tapped
/// tab's page starts its pill on the tab just left and slides it across to
/// its own tab, so the pill glides from tab to tab.
///
/// Behind the bar sits a frosted fade ([_NavBackdrop]) that blurs and fades
/// the page content scrolling under it; pages show it by setting
/// `extendBody: true` on their Scaffold.
class ModernBottomNavigation extends StatefulWidget {
  final int currentIndex;
  final Staff currentStaff;
  final VoidCallback? onAddPressed;

  const ModernBottomNavigation({
    super.key,
    required this.currentIndex,
    required this.currentStaff,
    this.onAddPressed,
  });

  @override
  State<ModernBottomNavigation> createState() => _ModernBottomNavigationState();
}

class _ModernBottomNavigationState extends State<ModernBottomNavigation>
    with SingleTickerProviderStateMixin {
  static const _items = [
    _NavItem('Home', '/dashboard', 'home stroke.svg', 'home fill.svg'),
    _NavItem('Jobs', '/jobs', 'jobs stroke.svg', 'jobs fill.svg'),
    _NavItem('Leave', '/leave', 'leave stroke.svg', 'leave fill.svg'),
    _NavItem('Pinboard', '/pinboard', 'pinboard stroke.svg', 'Pinboard fill.svg'),
  ];

  static const double _barHeight = 62;

  /// How far the frosted fade reaches above the bar's own area.
  static const double _fadeAbove = 44;

  /// Width of an inactive tab: a circle around the icon.
  static const double _iconTab = 48;

  /// Height of a tab (and of the active pill).
  static const double _tabHeight = 48;

  /// Space on either side of each tab.
  static const double _tabGap = 2;

  /// How long the pill takes to slide to the tapped tab.
  static const _slideDuration = Duration(milliseconds: 420);

  /// Tab the user just tapped away from. Set on tap and picked up (then
  /// cleared) by the next page's bar, so its pill starts there.
  static int? _slideFrom;

  late final AnimationController _slide;

  /// Tab the pill is sliding away from (the current tab once it has arrived).
  late int _from;

  static TextStyle _labelStyle(SoftPalette p) =>
      SoftText.caption(p, size: 13.5).copyWith(fontWeight: FontWeight.w600);

  /// Width of the active tab, sized for the longest name ("Pinboard") so
  /// the bar and the "+" button stay put when switching tabs.
  static double _activeTabWidth(BuildContext context, SoftPalette p) {
    var widest = 0.0;
    for (final item in _items) {
      final tp = TextPainter(
        text: TextSpan(text: item.label, style: _labelStyle(p)),
        textDirection: TextDirection.ltr,
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      widest = math.max(widest, tp.width);
      tp.dispose();
    }
    // padding 14 + icon 21 + gap 7 + name + padding 17
    return (14 + 21 + 7 + widest + 17).ceilToDouble();
  }

  @override
  void initState() {
    super.initState();
    final from = _slideFrom;
    _slideFrom = null;
    _from = (from != null && from >= 0 && from < _items.length) ? from : widget.currentIndex;
    _slide = AnimationController(vsync: this, duration: _slideDuration, value: 1);
    if (_from != widget.currentIndex) _slide.forward(from: 0);
  }

  @override
  void didUpdateWidget(ModernBottomNavigation oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.currentIndex != widget.currentIndex) {
      _from = oldWidget.currentIndex;
      _slide.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _slide.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = SoftPalette.of(context);
    final activeWidth = _activeTabWidth(context, p);
    final bottomPadding = MediaQuery.of(context).padding.bottom;
    // In light mode the bar and the "+" button are both near-black navy; in
    // dark mode the "+" uses the gold button colour [SoftPalette.pill].
    final navBg = p.isDark ? p.surfaceAlt : SoftPalette.navy;
    final shadow = p.isDark
        ? const <BoxShadow>[]
        : [
            BoxShadow(
              color: const Color(0xFF0B1A30).withValues(alpha: 0.22),
              blurRadius: 22,
              offset: const Offset(0, 10),
            ),
          ];

    final bar = Padding(
      padding: EdgeInsets.fromLTRB(20, 6, 20, bottomPadding > 0 ? bottomPadding + 4 : 16),
      // Centred; shrinks on narrow phones so the active tab's name fits.
      child: Align(
        heightFactor: 1,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Tab pill
              Container(
                height: _barHeight,
                padding: const EdgeInsets.symmetric(horizontal: 7),
                decoration: BoxDecoration(
                  color: navBg,
                  borderRadius: BorderRadius.circular(999),
                  boxShadow: shadow,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [_buildTabs(p, activeWidth)],
                ),
              ),
              const SizedBox(width: 12),
              // Add button
              Semantics(
                button: true,
                label: 'Add work log',
                // Near-black like the bar (light), gold button colour (dark).
                child: Material(
                  color: p.isDark ? p.pill : SoftPalette.navy,
                  shape: const CircleBorder(),
                  elevation: 0,
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: widget.onAddPressed ?? () => _openTodayLog(context),
                    child: Container(
                      width: _barHeight,
                      height: _barHeight,
                      decoration: BoxDecoration(shape: BoxShape.circle, boxShadow: shadow),
                      child: Icon(
                        Icons.add_rounded,
                        size: 28,
                        color: p.isDark ? p.onPill : Colors.white,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    return Stack(
      clipBehavior: Clip.none,
      children: [
        // Reaches above the bar so content fades out before it gets there.
        Positioned(
          left: 0,
          right: 0,
          top: -_fadeAbove,
          bottom: 0,
          child: IgnorePointer(child: _NavBackdrop(p)),
        ),
        bar,
      ],
    );
  }

  /// The four tabs and the active pill. The pill is drawn once and moved.
  /// The tabs are drawn twice: light icons on the bar (cut out where the
  /// pill is) and the active look - filled icon and name - shown only
  /// inside the pill, so whatever the pill passes over takes its colours.
  Widget _buildTabs(SoftPalette p, double activeWidth) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    // Active pill: white (light), gold (dark).
    final pillColor = p.isDark ? p.accent : Colors.white;

    return AnimatedBuilder(
      animation: _slide,
      builder: (context, _) {
        final to = widget.currentIndex;
        final from = _from;
        final t = (reduceMotion || from == to)
            ? 1.0
            : Curves.easeInOutCubicEmphasized.transform(_slide.value);

        // How far each tab is opened: 1 = icon and name, 0 = icon only.
        final open = [
          for (var i = 0; i < _items.length; i++)
            i == to ? t : (i == from ? 1 - t : 0.0),
        ];
        final widths = [
          for (final o in open) _iconTab + (activeWidth - _iconTab) * o,
        ];
        final lefts = <double>[];
        var total = 0.0;
        for (final w in widths) {
          lefts.add(total + _tabGap);
          total += w + _tabGap * 2;
        }

        // The pill moves from the old tab to the new one.
        final pillLeft = lerpDouble(lefts[from], lefts[to], t)!;
        final pillWidth = lerpDouble(widths[from], widths[to], t)!;
        final pill = RRect.fromLTRBR(
          pillLeft,
          0,
          pillLeft + pillWidth,
          _tabHeight,
          const Radius.circular(_tabHeight / 2),
        );

        Widget tabs({required bool active}) => Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < _items.length; i++)
                  Container(
                    width: widths[i],
                    height: _tabHeight,
                    margin: const EdgeInsets.symmetric(horizontal: _tabGap),
                    alignment: Alignment.center,
                    child: _tabContent(p, i, open[i], active: active),
                  ),
              ],
            );

        return SizedBox(
          width: total,
          height: _tabHeight,
          child: Stack(
            children: [
              ExcludeSemantics(
                child: Stack(
                  children: [
                    Positioned.fromRect(
                      rect: pill.outerRect,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: pillColor,
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                    ),
                    ClipPath(
                      clipper: _PillClip(pill, inside: false),
                      child: tabs(active: false),
                    ),
                    ClipPath(
                      clipper: _PillClip(pill, inside: true),
                      child: tabs(active: true),
                    ),
                  ],
                ),
              ),
              // Tap targets, one per tab, on top.
              Material(
                type: MaterialType.transparency,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var i = 0; i < _items.length; i++)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: _tabGap),
                        child: SizedBox(
                          width: widths[i],
                          height: _tabHeight,
                          child: Semantics(
                            selected: i == to,
                            button: true,
                            label: _items[i].label,
                            child: Tooltip(
                              message: _items[i].label,
                              child: InkWell(
                                onTap: () => _navigateTo(context, _items[i].route, i),
                                customBorder: const StadiumBorder(),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  /// Icon (and, while the tab is open, its name) for one tab. [active] is
  /// the look inside the pill: filled icon, blue (light) or dark (dark).
  /// Outside the pill the name is kept for layout but not drawn.
  Widget _tabContent(SoftPalette p, int index, double open, {required bool active}) {
    final item = _items[index];
    final Color iconColor;
    final Color labelColor;
    if (active) {
      iconColor = p.isDark ? p.background : p.accent;
      // The name shows only over the last half of opening, so it fades in
      // as the pill arrives and is gone early as the pill leaves.
      final fade = Curves.easeIn.transform(((open - 0.5) * 2).clamp(0.0, 1.0));
      final base = p.isDark ? p.background : p.pill;
      labelColor = base.withValues(alpha: base.a * fade);
    } else {
      iconColor = p.isDark ? p.muted : Colors.white.withValues(alpha: 0.62);
      labelColor = Colors.transparent;
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SvgPicture.asset(
          'assets/icons/powerca icons/${active ? item.selectedIcon : item.icon}',
          width: 21,
          height: 21,
          colorFilter: ColorFilter.mode(iconColor, BlendMode.srcIn),
        ),
        if (open > 0) ...[
          SizedBox(width: 7 * open),
          // Room for the name opens up with the tab.
          ClipRect(
            child: Align(
              alignment: Alignment.centerLeft,
              widthFactor: open,
              child: Text(
                item.label,
                maxLines: 1,
                softWrap: false,
                style: _labelStyle(p).copyWith(color: labelColor),
              ),
            ),
          ),
        ],
      ],
    );
  }

  void _openTodayLog(BuildContext context) {
    final now = DateTime.now();
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => WorkLogEntryFormPage(
          selectedDate: DateTime(now.year, now.month, now.day),
          staffId: widget.currentStaff.staffId,
        ),
      ),
    );
  }

  void _navigateTo(BuildContext context, String route, int index) {
    if (widget.currentIndex == index) return;
    // The next page's bar slides its pill over from this tab.
    _slideFrom = widget.currentIndex;
    if (index == 0) {
      Navigator.pushNamedAndRemoveUntil(
        context,
        route,
        (route) => false,
        arguments: widget.currentStaff,
      );
    } else {
      Navigator.pushReplacementNamed(
        context,
        route,
        arguments: widget.currentStaff,
      );
    }
  }
}

/// Clip for the two tab layers: [inside] keeps only what is inside the
/// pill, otherwise everything but the pill.
class _PillClip extends CustomClipper<Path> {
  final RRect pill;
  final bool inside;

  const _PillClip(this.pill, {required this.inside});

  @override
  Path getClip(Size size) {
    if (inside) return Path()..addRRect(pill);
    return Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addRRect(pill);
  }

  @override
  bool shouldReclip(_PillClip oldClipper) =>
      oldClipper.pill != pill || oldClipper.inside != inside;
}

/// Frosted fade behind the bottom bar. Content under it gets more blurred
/// and more faded into the page colour the nearer it is to the bottom, so
/// the bar floats over the page instead of cutting it off. Follows the
/// theme through [SoftPalette.background].
class _NavBackdrop extends StatelessWidget {
  final SoftPalette p;

  const _NavBackdrop(this.p);

  /// Blur bands: where each starts (fraction of the height from the top)
  /// and how much blur it adds. They overlap down to the bottom, so the
  /// blur builds up step by step; the colour fade on top hides the steps.
  static const _bands = [(0.0, 1.0), (0.2, 1.8), (0.4, 2.8), (0.6, 4.0)];

  @override
  Widget build(BuildContext context) {
    final bg = p.background;
    return LayoutBuilder(
      builder: (context, constraints) {
        final height = constraints.maxHeight;
        return Stack(
          children: [
            for (final (start, sigma) in _bands)
              Positioned(
                left: 0,
                right: 0,
                top: height * start,
                bottom: 0,
                child: ClipRect(
                  child: BackdropFilter(
                    filter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
                    child: const SizedBox.expand(),
                  ),
                ),
              ),
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      bg.withValues(alpha: 0),
                      bg.withValues(alpha: p.isDark ? 0.6 : 0.55),
                      bg.withValues(alpha: p.isDark ? 0.88 : 0.82),
                      bg.withValues(alpha: 0.95),
                    ],
                    stops: const [0, 0.3, 0.62, 1],
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _NavItem {
  final String label;
  final String route;
  final String icon;
  final String selectedIcon;
  const _NavItem(this.label, this.route, this.icon, this.selectedIcon);
}
