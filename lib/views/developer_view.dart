import 'package:flutter/material.dart';
import 'package:get/get.dart';
import '../core/l10n.dart';
import '../core/ui.dart';
import '../services/agent_service.dart';
import 'cli_tools_view.dart';
import 'cluster_view.dart';
import 'log_view.dart';
import 'server_view.dart';
import 'terminal_view.dart';

/// Developer section: terminal/browser, CLI tools, server + wireless
/// pairing, cluster, logs and extra guest tools — moved here from
/// their old scattered homes, functions unchanged.
class DeveloperView extends StatelessWidget {
  const DeveloperView({super.key});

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
                  padding: const EdgeInsets.fromLTRB(4, 8, 4, 8)),
              AppGroup(dividerIndent: 68, children: [
                AppRow(
                  icon: Icons.terminal_rounded,
                  title: '${'terminal'.loc} / ${'browser'.loc}',
                  chevron: true,
                  onTap: () => Get.to(() => Scaffold(
                        appBar: appScreenBar(context,
                            title: 'terminal'.loc, showBack: true),
                        body: const TerminalView(),
                      )),
                ),
                AppRow(
                  icon: Icons.code_rounded,
                  title: 'cli_tools'.loc,
                  chevron: true,
                  onTap: () => Get.to(() => const CliToolsPage()),
                ),
                AppRow(
                  icon: Icons.lan_rounded,
                  title: '${'server'.loc} / ${'wireless_pairing'.loc}',
                  chevron: true,
                  onTap: () => Get.to(() => const ServerView()),
                ),
                AppRow(
                  icon: Icons.hub_outlined,
                  title: 'cluster'.loc,
                  chevron: true,
                  onTap: () => Get.to(() => const ClusterView()),
                ),
                AppRow(
                  icon: Icons.article_outlined,
                  title: 'logs'.loc,
                  chevron: true,
                  onTap: () => Get.to(() => const LogView()),
                ),
              ]),
              if (Get.isRegistered<AgentService>()) ...[
                SectionHeader('extra_guest_tools'.loc),
                AppGroup(dividerIndent: 68, children: [
                  AppRow(
                    icon: Icons.download_rounded,
                    title: 'Download & search in the guest',
                    subtitle:
                        'Lets the agent download files and search file contents in the Linux guest',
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
