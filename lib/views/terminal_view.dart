import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:xterm2/xterm.dart' as xterm;

import '../services/agent_service.dart';
import '../services/terminal_service.dart';
import 'log_view.dart';

/// The Terminal tab: a live shell in the Ubuntu guest, as fake root.
///
/// The setup card shows until the first-run guest setup finishes; the
/// terminal itself is a separate PTY session from the agent's pipe
/// session, so typing here never interleaves with the model's commands.
class TerminalView extends StatelessWidget {
  const TerminalView({super.key});

  @override
  Widget build(BuildContext context) {
    final agent = Get.find<AgentService>();
    final terminal = Get.find<TerminalService>();
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Obx(() {
      final state = agent.guestSetupState.value;
      final ready = agent.guestReady;
      if (ready && !terminal.running.value && !terminal.starting.value) {
        // Auto-start once, after this frame, when setup just finished.
        // One-shot: after any session ends, only an explicit Restart
        // tap starts a new one (see TerminalService.start auto flag).
        Future.microtask(() => terminal.start(auto: true));
      }
      return SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _Toolbar(terminal: terminal, ready: ready),
            if (ready && !agent.guestPackagesInstalled.value)
              _PackagesBanner(agent: agent),
            Expanded(
              child: ready
                  ? _TerminalArea(terminal: terminal, isDark: isDark)
                  : _SetupArea(agent: agent, state: state, isDark: isDark),
            ),
          ],
        ),
      );
    });
  }
}

class _Toolbar extends StatelessWidget {
  final TerminalService terminal;
  final bool ready;
  const _Toolbar({required this.terminal, required this.ready});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        children: [
          Obx(() => Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: terminal.running.value
                      ? Colors.green
                      : Colors.grey,
                ),
              )),
          const SizedBox(width: 8),
          Text(
            'Terminal',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const Spacer(),
          if (ready)
            Obx(() => terminal.running.value
                ? IconButton(
                    tooltip: 'Restart session',
                    icon: const Icon(Icons.refresh_rounded),
                    onPressed: terminal.restart,
                  )
                : TextButton.icon(
                    icon: const Icon(Icons.play_arrow_rounded),
                    label: const Text('Restart'),
                    onPressed: terminal.restart,
                  )),
        ],
      ),
    );
  }
}

class _PackagesBanner extends StatelessWidget {
  final AgentService agent;
  const _PackagesBanner({required this.agent});

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.amber.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          const Icon(Icons.warning_amber_rounded,
              size: 18, color: Colors.amber),
          const SizedBox(width: 8),
          const Expanded(
            child: Text(
              'Packages (python3, git, nodejs) are not installed — '
              'the base system still works.',
              style: TextStyle(fontSize: 13),
            ),
          ),
          TextButton(
            onPressed: () => agent.retryGuestPackages(),
            child: const Text('Retry'),
          ),
        ],
      ),
    );
  }
}

class _TerminalArea extends StatelessWidget {
  final TerminalService terminal;
  final bool isDark;
  const _TerminalArea({required this.terminal, required this.isDark});

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      if (terminal.starting.value && !terminal.running.value) {
        return const Center(child: CircularProgressIndicator());
      }
      if (terminal.error.value.isNotEmpty && !terminal.running.value) {
        return Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.error_outline_rounded,
                    size: 40, color: Colors.red),
                const SizedBox(height: 12),
                Text(terminal.error.value,
                    textAlign: TextAlign.center),
                const SizedBox(height: 12),
                FilledButton(
                  onPressed: () => terminal.start(),
                  child: const Text('Try again'),
                ),
              ],
            ),
          ),
        );
      }
      return Container(
        margin: const EdgeInsets.fromLTRB(12, 4, 12, 12),
        decoration: BoxDecoration(
          color: Colors.black,
          borderRadius: BorderRadius.circular(12),
        ),
        clipBehavior: Clip.antiAlias,
        child: xterm.TerminalView(
          terminal.terminal,
          autofocus: true,
          theme: xterm.TerminalThemes.defaultTheme,
        ),
      );
    });
  }
}

class _SetupArea extends StatelessWidget {
  final AgentService agent;
  final String state;
  final bool isDark;
  const _SetupArea(
      {required this.agent, required this.state, required this.isDark});

  static const _labels = {
    'downloading': 'Downloading the system (28 MB)…',
    'extracting': 'Extracting the system…',
    'installing': 'Installing packages (python3, git, nodejs)…',
  };

  @override
  Widget build(BuildContext context) {
    final busy = _labels.containsKey(state);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.terminal_rounded, size: 48),
            const SizedBox(height: 16),
            Text(
              'Ubuntu 22.04, inside this app',
              style: Theme.of(context).textTheme.titleMedium,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            const Text(
              'A real Linux shell with python3, git and nodejs. '
              'The system downloads on first use (about 80 MB once '
              'installed). The agent uses the same system '
              'through its guest tools; this terminal is a separate '
              'session, so your typing never mixes with its commands.',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 20),
            if (busy) ...[
              const CircularProgressIndicator(),
              const SizedBox(height: 12),
              Text(_labels[state]!),
            ] else if (state == 'failed') ...[
              const Icon(Icons.error_outline_rounded,
                  size: 32, color: Colors.red),
              const SizedBox(height: 8),
              Text(
                agent.guestSetupMessage.value.isNotEmpty
                    ? agent.guestSetupMessage.value
                    : 'Setup failed — check storage and try again.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              TextButton(
                onPressed: () => Get.to(() => const LogView()),
                child: const Text('View logs'),
              ),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: () => agent.startGuestSetup(),
                child: const Text('Retry setup'),
              ),
            ] else
              FilledButton(
                onPressed: () => agent.startGuestSetup(),
                child: const Text('Set up Linux guest'),
              ),
          ],
        ),
      ),
    );
  }
}
