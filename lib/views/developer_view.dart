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

  @override
  Widget build(BuildContext context) {
    final t = AppTokens.of(context);
    return Scaffold(
      backgroundColor: t.bg,
      appBar: appScreenBar(context, title: 'nav_developer'.loc),
      body: Obx(() => ListView(
            padding: kPagePadding,
            children: [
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
