import 'package:flutter/material.dart';
import '../core/l10n.dart';
import 'package:get/get.dart';

import '../controllers/model_controller.dart';
import '../core/ui.dart';
import '../services/agent_service.dart';
import 'log_view.dart';

/// Minimal first-run screen: nothing is bundled in the app, so the
/// first launch downloads what the app needs — the Linux system first,
/// and optionally the recommended model — then opens the main app.
/// The user can always skip it ("Continue without Linux"); the Linux
/// guest stays available from the Terminal tab.
class FirstRunView extends StatelessWidget {
  const FirstRunView({super.key});

  static const _labels = {
    'downloading': 'Downloading the Linux system (28 MB)…',
    'extracting': 'Extracting the system…',
    'installing': 'Installing packages (python3, git, nodejs)…',
  };

  static const _recommendedModelName = 'Qwen3-1.7B Instruct (Q4_K_M)';

  @override
  Widget build(BuildContext context) {
    final agent = Get.find<AgentService>();
    final models = Get.find<ModelController>();
    final t = AppTokens.of(context);

    return Scaffold(
      backgroundColor: t.bg,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Obx(() {
              final state = agent.guestSetupState.value;
              final busy = _labels.containsKey(state);
              final failed = state == 'failed';
              final recommended = models.availableModels.firstWhereOrNull(
                  (m) => m.name == _recommendedModelName);
              final modelDownloaded = recommended != null &&
                  models.isDownloaded(recommended.filename);
              final modelDownloading = recommended != null &&
                  models.activeDownloads.containsKey(recommended.filename);
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.terminal_rounded, size: 56),
                  SizedBox(height: 16),
                  Text('MindLoca',
                      style: t.title.copyWith(fontSize: 24),
                      textAlign: TextAlign.center),
                  SizedBox(height: 8),
                  Text(
                    'ui_everything_downloads_on_first_launch_the_linux'.loc +
                    'system and the model are fetched, not bundled.',
                    style: t.body,
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 24),
                  if (busy) ...[
                    LinearProgressIndicator(
                        value: agent.guestSetupProgress.value > 0
                            ? agent.guestSetupProgress.value
                            : null),
                    const SizedBox(height: 12),
                    Text(
                      agent.guestSetupMessage.value.isNotEmpty
                          ? agent.guestSetupMessage.value
                          : _labels[state]!,
                      textAlign: TextAlign.center,
                    ),
                  ] else if (failed) ...[
                    const Icon(Icons.error_outline_rounded,
                        size: 32, color: Colors.red),
                    const SizedBox(height: 8),
                    Text(
                      agent.guestSetupMessage.value.isNotEmpty
                          ? agent.guestSetupMessage.value
                          : 'Setup failed — check storage and network.',
                      textAlign: TextAlign.center,
                    ),
                    SizedBox(height: 8),
                    TextButton(
                      onPressed: () => Get.to(() => LogView()),
                      child: Text('ui_view_logs'.loc),
                    ),
                    SizedBox(height: 12),
                    FilledButton(
                      onPressed: () => agent.startGuestSetup(),
                      child: Text('ui_retry_download'.loc),
                    ),
                  ] else ...[
                    FilledButton(
                      onPressed: () => agent.startGuestSetup(),
                      child: Text('ui_download_set_up_linux_28_mb'.loc),
                    ),
                  ],
                  const SizedBox(height: 12),
                  if (recommended != null)
                    OutlinedButton(
                      onPressed: modelDownloaded || modelDownloading
                          ? null
                          : () => models.downloadModel(recommended),
                      child: Text(modelDownloaded
                          ? 'Recommended model ready ✓'
                          : modelDownloading
                              ? 'Downloading model…'
                              : 'Download recommended model — Qwen3-1.7B (1.1 GB)'),
                    ),
                  SizedBox(height: 8),
                  TextButton(
                    onPressed: () => agent.dismissFirstRun(),
                    child: Text('ui_continue_without_linux'.loc),
                  ),
                ],
              );
            }),
          ),
        ),
      ),
    );
  }
}
