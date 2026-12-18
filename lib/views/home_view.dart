import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';
import '../controllers/home_controller.dart';
import '../services/agent_service.dart';
import '../widgets/chat_drawer.dart';
import 'chat_view.dart';
import 'first_run_view.dart';
import 'model_view.dart';
import 'developer_view.dart';
import 'settings_view.dart';
import '../core/haptics.dart';
import '../core/ui.dart';
import '../core/l10n.dart';

final _homeTabs = [
  _NavItem(
      icon: Icons.chat_bubble_outline_rounded,
      activeIcon: Icons.chat_bubble_rounded,
      label: 'ui_chat'),
  _NavItem(
      icon: Icons.layers_outlined,
      activeIcon: Icons.layers_rounded,
      label: 'nav_models'),
  _NavItem(
      icon: Icons.smart_toy_outlined,
      activeIcon: Icons.smart_toy_rounded,
      label: 'ui_agent'),
  _NavItem(
      icon: Icons.code_outlined,
      activeIcon: Icons.code_rounded,
      label: 'nav_developer'),
  _NavItem(
      icon: Icons.settings_outlined,
      activeIcon: Icons.settings,
      label: 'ui_settings'),
];

class HomeView extends StatefulWidget {
  const HomeView({super.key});
  @override
  State<HomeView> createState() => _HomeViewState();
}

class _HomeViewState extends State<HomeView> {
  HomeController get controller => Get.find<HomeController>();

  /// Tabs built so far. IndexedStack built ALL five sections at
  /// startup (two of them full SettingsViews) and kept every Obx
  /// listener live while hidden — heavy first frame and rebuild
  /// storms behind the visible tab (jank reported 2026-12-17).
  /// A tab now builds on first visit and stays alive after that.
  final _visited = <int>{0};

  bool get _isWide {
    // Force bottom navbar for all layouts per user request
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Obx(() {
      final showFirstRun = Get.find<AgentService>().showFirstRun;
      return Scaffold(
          key: controller.scaffoldKey,
          backgroundColor: AppTokens.of(context).bg,
          drawer: const ChatDrawer(),
          drawerScrimColor: Colors.black.withValues(alpha: isDark ? 0.6 : 0.32),
          // Edge-swipe only where the sidebar makes sense.
          drawerEnableOpenDragGesture: controller.currentTab.value == 0,
          drawerEdgeDragWidth: 16,
          body: showFirstRun
              ? const FirstRunView()
              : Obx(() {
            final tab = controller.currentTab.value;
            _visited.add(tab);
            Widget lazy(int i, Widget child) =>
                _visited.contains(i) ? child : const SizedBox.shrink();
            final content = IndexedStack(
              index: tab,
              children: [
                lazy(0, const ChatView()),
                lazy(1, const ModelView()),
                lazy(2, const SettingsView(mode: SettingsMode.agent)),
                lazy(3, const DeveloperView()),
                lazy(4, const SettingsView()),
              ],
            );
            // Light section-switch motion: the stack keeps every
            // visited tab alive; only opacity/rise animate.
            final animated = _SectionMotion(tab: tab, child: content);
            if (_isWide) {
              return Row(children: [
                _buildSidebar(context, isDark),
                VerticalDivider(
                    width: 0.5,
                    thickness: 0.5,
                    color: isDark
                        ? Colors.white.withValues(alpha: 0.08)
                        : Colors.black.withValues(alpha: 0.08)),
                Expanded(child: animated),
              ]);
            }
            return animated;
          }),
          bottomNavigationBar: showFirstRun
              ? null
              : (_isWide
                  ? null
                  : HomeBottomNav(
                      current: controller.currentTab.value,
                      onTap: (i) {
                        if (controller.currentTab.value != i) {
                          Haptics.selectionClick();
                        }
                        controller.changeTab(i);
                      },
                    )),
        );
    });
  }

  Widget _buildSidebar(BuildContext context, bool isDark) {
    final accent = AppTokens.of(context).accent;
    final muted = Theme.of(context).hintColor;

    return Container(
      width: 76,
      color: AppTokens.of(context).surface,
      child: Column(children: [
        // const SizedBox(height: 20),
        // Image.asset(
        //   'assets/icons/appicon.png',
        //   width: 40,
        //   height: 40,
        // ),
        // const SizedBox(height: 20),
        Expanded(child: Obx(() {
          final current = controller.currentTab.value;
          return ListView.builder(
            itemCount: _homeTabs.length,
            itemBuilder: (_, i) {
              final tab = _homeTabs[i];
              final sel = current == i;
              return Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                child: Material(
                  color: sel
                      ? AppTokens.of(context).accentSoft
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(999),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(999),
                    onTap: () => controller.changeTab(i),
                    child: SizedBox(
                      height: 52,
                      child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(sel ? tab.activeIcon : tab.icon,
                                color: sel ? accent : muted, size: 20),
                            SizedBox(height: 3),
                            Text(tab.label.loc,
                                style: GoogleFonts.inter(
                                    fontSize: 10,
                                    fontWeight:
                                        sel ? FontWeight.w600 : FontWeight.w400,
                                    color: sel ? accent : muted)),
                          ]),
                    ),
                  ),
                ),
              );
            },
          );
        })),
        const SizedBox(height: 16),
      ]),
    );
  }
}

/// The bottom navigation bar: five tabs, the active one inside an
/// accent-soft pill. Extracted from [HomeView] so the overflow
/// regression test can pump it alone at phone width.
///
/// The pill's horizontal padding is 11, not the roomier 18 the
/// elegance pass shipped: at phone width a tab is ~82dp, and
/// 18+18 left ~46dp for the label — "Terminal"/"Settings" at
/// 11pt wrapped, clipping the text and overflowing the bar's
/// 66dp height by 5px (device-proven 2026-12-12). The label is
/// also single-line inside a scale-down [FittedBox], so a larger
/// system text scale shrinks it instead of wrapping or clipping.
class HomeBottomNav extends StatelessWidget {
  final int current;
  final ValueChanged<int> onTap;
  const HomeBottomNav({super.key, required this.current, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final t = AppTokens.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      decoration: BoxDecoration(
        color: t.surface,
        border: Border(top: BorderSide(color: t.hairline, width: 0.5)),
        boxShadow: isDark
            ? null
            : [
                BoxShadow(
                    color: t.shadow,
                    blurRadius: 24,
                    offset: const Offset(0, -6)),
              ],
      ),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 66,
          child: Row(children: [
            for (var i = 0; i < _homeTabs.length; i++)
              Expanded(
                child: Semantics(
                  selected: current == i,
                  button: true,
                  label: _homeTabs[i].label.loc,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => onTap(i),
                    child: Center(
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 220),
                        curve: Curves.easeOutCubic,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 11, vertical: 7),
                        decoration: BoxDecoration(
                          color: current == i
                              ? t.accentSoft
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            AnimatedSwitcher(
                              duration: const Duration(milliseconds: 160),
                              child: Icon(
                                current == i
                                    ? _homeTabs[i].activeIcon
                                    : _homeTabs[i].icon,
                                key: ValueKey(current == i),
                                size: 24,
                                color: current == i ? t.accent : t.muted,
                              ),
                            ),
                            SizedBox(height: 3),
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(_homeTabs[i].label.loc,
                                  maxLines: 1,
                                  softWrap: false,
                                  style: GoogleFonts.inter(
                                      fontSize: 11,
                                      letterSpacing: 0.1,
                                      fontWeight: current == i
                                          ? FontWeight.w600
                                          : FontWeight.w500,
                                      color:
                                          current == i ? t.accent : t.muted)),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ]),
        ),
      ),
    );
  }
}

class _NavItem {
  final IconData icon;
  final IconData activeIcon;
  final String label;
  const _NavItem(
      {required this.icon, required this.activeIcon, required this.label});
}

/// Light section-switch motion without remounting the tab stack:
/// the child element (and every visited tab's state) survives;
/// only opacity and a 6dp rise animate on tab change.
class _SectionMotion extends StatefulWidget {
  final int tab;
  final Widget child;
  const _SectionMotion({required this.tab, required this.child});

  @override
  State<_SectionMotion> createState() => _SectionMotionState();
}

class _SectionMotionState extends State<_SectionMotion>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
    value: 1,
  );

  @override
  void didUpdateWidget(_SectionMotion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tab != widget.tab) {
      _controller.forward(from: 0.55);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        final value = Curves.easeOutCubic.transform(_controller.value);
        return Opacity(
          opacity: value.clamp(0.0, 1.0),
          child: Transform.translate(
              offset: Offset(0, 6 * (1 - value)), child: child),
        );
      },
      child: widget.child,
    );
  }
}
