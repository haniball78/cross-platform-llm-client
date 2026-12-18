import 'package:flutter/material.dart';
import 'package:get/get.dart';
import '../core/l10n.dart';
import '../core/ui.dart';
import '../services/agent_service.dart';
import '../services/terminal_service.dart';
import 'cli_tools_view.dart';
import 'cluster_view.dart';
import 'log_view.dart';
import 'server_view.dart';
import 'browser_view.dart';
import 'terminal_view.dart';

/// Developer section: terminal/browser, CLI tools, server + wireless
/// pairing, cluster, logs and extra guest tools — moved here from
/// their old scattered homes, functions unchanged.
class DeveloperView extends StatelessWidget {
  const DeveloperView({super.key});

  static bool _probed = false;

  static void _probeOnce() {
    if (_probed || !Get.isRegistered<AgentService>()) return;
    _probed = true;
    final agent = Get.find<AgentService>();
    agent.refreshGuestSetup();
    agent.probeOpencodeInstalled();
    agent.probeClaudeInstalled();
    agent.probeAgyInstalled();
  }

  /// Terminal opens the guest screen (its Browser pane toggle still
  /// reaches the guest Chromium); Browser opens the native browser.
  void _openTerminal(BuildContext context) {
    if (Get.isRegistered<TerminalService>()) {
      Get.find<TerminalService>().showBrowser.value = false;
    }
    Get.to(() => Scaffold(
          appBar: appScreenBar(context,
              title: 'terminal'.loc, showBack: true),
          body: TerminalView(),
        ));
  }

  /// Guest + CLI status at a glance: Linux guest state and which
  /// CLI tools are installed, without opening each page. Probes run
  /// once when the section first builds (same probes the CLI page
  /// uses; a missing guest just reads as not ready).
  Widget _statusGlance(BuildContext context) {
    final t = AppTokens.of(context);
    final agent =
        Get.isRegistered<AgentService>() ? Get.find<AgentService>() : null;
    if (agent == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: FadeRise(
        child: AppCard(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                IconBadge(Icons.terminal_rounded, size: 36),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(arEn('حالة الضيف والأدوات', 'Guest & CLI status'),
                          style: t.bodyStrong),
                      const SizedBox(height: 2),
                      Text(
                        switch (agent.guestSetupState.value) {
                          'ready' || 'ready_no_packages' =>
                            arEn('ضيف لينكس جاهز', 'Linux guest ready'),
                          'downloading' || 'extracting' || 'installing' =>
                            arEn('عم يجهّز الضيف…', 'Guest setting up…'),
                          'failed' =>
                            arEn('تجهيز الضيف فشل', 'Guest setup failed'),
                          _ => arEn('الضيف غير مجهّز بعد',
                              'Guest not set up yet'),
                        },
                        style: t.caption,
                      ),
                    ],
                  ),
                ),
                StatusDot(agent.guestReady ? t.green : t.orange),
              ]),
              const SizedBox(height: 12),
              Wrap(spacing: 8, runSpacing: 8, children: [
                _cliChip(context, 'opencode', agent.opencodeInstalled.value),
                _cliChip(context, 'Claude Code', agent.claudeInstalled.value),
                _cliChip(context, 'agy', agent.agyInstalled.value),
              ]),
            ],
          ),
        ),
      ),
    );
  }

  Widget _cliChip(BuildContext context, String label, bool installed) {
    final t = AppTokens.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: installed ? t.accentSoft : t.fill,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(installed ? Icons.check_rounded : Icons.remove_rounded,
            size: 13, color: installed ? t.accent : t.muted),
        const SizedBox(width: 5),
        Text(label,
            style: t.small.copyWith(
                fontWeight: FontWeight.w600,
                color: installed ? t.accent : t.muted)),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    _probeOnce();
    final t = AppTokens.of(context);
    return Scaffold(
      backgroundColor: t.bg,
      appBar: appScreenBar(context, title: 'nav_developer'.loc),
      body: Obx(() => ListView(
            padding: kPagePadding,
            children: [
              _statusGlance(context),
              SectionHeader('developer_hint'.loc,
                  padding: EdgeInsets.fromLTRB(4, 8, 4, 8)),
              AppGroup(dividerIndent: 68, children: [
                AppRow(
                  icon: Icons.terminal_rounded,
                  title: 'terminal'.loc,
                  subtitle: 'Linux',
                  chevron: true,
                  onTap: () => _openTerminal(context),
                ),
                AppRow(
                  icon: Icons.public_rounded,
                  title: 'browser'.loc,
                  subtitle: 'WebView',
                  chevron: true,
                  onTap: () => Get.to(() => const BrowserView()),
                ),
                AppRow(
                  icon: Icons.code_rounded,
                  title: 'ui_cli_tools_2'.loc,
                  chevron: true,
                  onTap: () => Get.to(() => CliToolsPage()),
                ),
                AppRow(
                  icon: Icons.lan_rounded,
                  title: '${'server'.loc} / ${'wireless_pairing'.loc}',
                  chevron: true,
                  onTap: () => Get.to(() => ServerView()),
                ),
                AppRow(
                  icon: Icons.hub_outlined,
                  title: 'ui_cluster'.loc,
                  chevron: true,
                  onTap: () => Get.to(() => ClusterView()),
                ),
                AppRow(
                  icon: Icons.article_outlined,
                  title: 'ui_logs_2'.loc,
                  chevron: true,
                  onTap: () => Get.to(() => LogView()),
                ),
              ]),
              if (Get.isRegistered<AgentService>()) ...[
                SectionHeader('extra_guest_tools'.loc),
                AppGroup(dividerIndent: 68, children: [
                  AppRow(
                    icon: Icons.download_rounded,
                    title: 'ui_download_search_in_the_guest'.loc,
                    subtitle:
                        'ui_lets_the_agent_download_files_and_search_file_co'.loc,
                    trailing: Switch(
                      value: Get.find<AgentService>()
                          .extraGuestToolsEnabled
                          .value,
                      onChanged: (v) => Get.find<AgentService>()
                          .setExtraGuestToolsEnabled(v),
                    ),
                    onTap: () {
                      final agent = Get.find<AgentService>();
                      agent.setExtraGuestToolsEnabled(
                          !agent.extraGuestToolsEnabled.value);
                    },
                  ),
                ]),
              ],
            ],
          )),
    );
  }
}
