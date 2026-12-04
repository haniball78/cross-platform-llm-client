import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:xterm2/xterm.dart' as xterm;

import 'package:privatelm/services/guest_browser_service.dart';

import '../services/agent_service.dart';
import '../services/terminal_service.dart';
import 'log_view.dart';

/// The Terminal tab: a live shell in the Ubuntu guest, as fake root.
///
/// The setup card shows until the first-run guest setup finishes; the
/// terminal itself is a separate PTY session from the agent's pipe
/// session, so typing here never interleaves with the model's commands.
///
/// The toolbar's Terminal | Browser toggle swaps the area to the
/// in-app browser — a headless Chromium in the guest, shown as a
/// screenshot — while the terminal session keeps running underneath.
class TerminalView extends StatelessWidget {
  const TerminalView({super.key});

  @override
  Widget build(BuildContext context) {
    final agent = Get.find<AgentService>();
    final terminal = Get.find<TerminalService>();
    final browser = Get.isRegistered<GuestBrowserService>()
        ? Get.find<GuestBrowserService>()
        : null;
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
      final showBrowser = browser != null && terminal.showBrowser.value;
      return SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _Toolbar(terminal: terminal, ready: ready, browser: browser),
            if (ready && !agent.guestPackagesInstalled.value)
              _PackagesBanner(agent: agent),
            Expanded(
              child: ready
                  ? showBrowser
                      ? _BrowserArea(browser: browser)
                      : _TerminalArea(terminal: terminal, isDark: isDark)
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
  final GuestBrowserService? browser;
  const _Toolbar({
    required this.terminal,
    required this.ready,
    required this.browser,
  });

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
          if (ready && browser != null)
            Obx(() => SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment<bool>(
                      value: false,
                      label: Text('Terminal'),
                    ),
                    ButtonSegment<bool>(
                      value: true,
                      label: Text('Browser'),
                    ),
                  ],
                  selected: {terminal.showBrowser.value},
                  onSelectionChanged: (selected) {
                    terminal.showBrowser.value = selected.first;
                  },
                )),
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

class _BrowserArea extends StatefulWidget {
  final GuestBrowserService browser;
  const _BrowserArea({required this.browser});

  @override
  State<_BrowserArea> createState() => _BrowserAreaState();
}

class _BrowserAreaState extends State<_BrowserArea> {
  late final TextEditingController _urlController;
  late final FocusNode _urlFocus;
  late final TextEditingController _typeController;
  // The page zoom the user picked (1.0 = 100%). Lives here, not in
  // the service: the style is per-document, so it is reset when the
  // URL changes (see build).
  double _zoomFactor = 1.0;
  String _zoomUrl = '';
  DateTime _lastScrollSent = DateTime.fromMillisecondsSinceEpoch(0);

  GuestBrowserService get _browser => widget.browser;

  @override
  void initState() {
    super.initState();
    _urlController = TextEditingController(text: _browser.currentUrl.value);
    _urlFocus = FocusNode();
    _typeController = TextEditingController();
    // Prepare on first open: prove Chromium is installed, start it
    // when it is not already running. The service is idempotent —
    // a running browser is left alone and only the screenshot is
    // refreshed.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _browser.prepare();
    });
  }

  @override
  void dispose() {
    _urlController.dispose();
    _urlFocus.dispose();
    _typeController.dispose();
    super.dispose();
  }

  void _go() {
    final url = _urlController.text.trim();
    if (url.isEmpty) return;
    FocusScope.of(context).unfocus();
    _browser.navigate(url);
  }

  /// Types the field's text into the page, exactly like the agent's
  /// guestBrowserType tool — same service call, Input.insertText into
  /// whatever page field is currently focused in Chromium. There is
  /// no focus detection: the user taps the page field first (which
  /// focuses it), then types here. Detecting the focused field via
  /// CDP is future work. Empty text sends nothing; typeText already
  /// refreshes the screenshot, so the user sees what was typed.
  void _type() {
    final text = _typeController.text;
    if (text.isEmpty) return;
    FocusScope.of(context).unfocus();
    _browser.typeText(text);
    _typeController.clear();
  }

  void _setZoom(double factor) {
    final clamped = factor.clamp(0.5, 2.0);
    setState(() => _zoomFactor = clamped);
    _browser.setZoom(clamped);
  }

  void _zoomIn() => _setZoom(_zoomFactor + 0.25);
  void _zoomOut() => _setZoom(_zoomFactor - 0.25);
  void _resetZoom() => _setZoom(1.0);

  void _onTapDown(TapDownDetails details, Size size) {
    final point = GuestBrowserService.mapTapToPage(
      size.width,
      size.height,
      details.localPosition.dx,
      details.localPosition.dy,
    );
    _browser.click(point.x, point.y);
  }

  void _onVerticalDragUpdate(DragUpdateDetails details) {
    // A drag down pulls the page down (scrolls up); a drag up
    // scrolls down. Throttled so a fast drag does not queue a
    // screenshot per pixel.
    final now = DateTime.now();
    if (now.difference(_lastScrollSent).inMilliseconds < 80) return;
    _lastScrollSent = now;
    _browser.scrollBy(-details.delta.dy.round());
  }

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final browser = _browser;
      // Keep the address bar on the current page (agent navigations
      // included) unless the user is typing in it.
      final current = browser.currentUrl.value;
      if (current.isNotEmpty &&
          _urlController.text != current &&
          !_urlFocus.hasFocus) {
        _urlController.text = current;
      }
      // A navigation loads a fresh document, which drops the CSS
      // zoom style — reset the factor so the label never claims a
      // zoom the page no longer has.
      if (current != _zoomUrl) {
        _zoomUrl = current;
        _zoomFactor = 1.0;
      }
      return Container(
        margin: const EdgeInsets.fromLTRB(12, 4, 12, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _urlController,
                    focusNode: _urlFocus,
                    decoration: const InputDecoration(
                      hintText: 'Enter URL',
                      border: OutlineInputBorder(),
                      contentPadding: EdgeInsets.symmetric(
                          horizontal: 12, vertical: 8),
                      isDense: true,
                    ),
                    textInputAction: TextInputAction.go,
                    onSubmitted: (_) => _go(),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _go,
                  child: const Text('Go'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _typeController,
                    decoration: const InputDecoration(
                      hintText: 'Type into the page',
                      border: OutlineInputBorder(),
                      contentPadding: EdgeInsets.symmetric(
                          horizontal: 12, vertical: 8),
                      isDense: true,
                    ),
                    textInputAction: TextInputAction.send,
                    onSubmitted: (_) => _type(),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _type,
                  child: const Text('Type'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                FilledButton(
                  onPressed: () => browser.pressKey('Enter'),
                  child: const Text('Enter'),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: () => browser.pressKey('Tab'),
                  child: const Text('Tab'),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: () => browser.pressKey('Escape'),
                  child: const Text('Esc'),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: () => browser.pressKey('Backspace'),
                  child: const Text('Backspace'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                IconButton(
                  tooltip: 'Back',
                  icon: const Icon(Icons.arrow_back_rounded),
                  onPressed: () => browser.goBack(),
                ),
                IconButton(
                  tooltip: 'Forward',
                  icon: const Icon(Icons.arrow_forward_rounded),
                  onPressed: () => browser.goForward(),
                ),
                IconButton(
                  tooltip: 'Reload',
                  icon: const Icon(Icons.refresh_rounded),
                  onPressed: () => browser.reload(),
                ),
                IconButton(
                  tooltip: 'Refresh screenshot',
                  icon: const Icon(Icons.image_rounded),
                  onPressed: () => browser.refreshScreenshot(),
                ),
                const Spacer(),
                if (browser.loading.value)
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                IconButton(
                  tooltip: 'Zoom out',
                  icon: const Icon(Icons.zoom_out_rounded),
                  onPressed: _zoomOut,
                ),
                Tooltip(
                  message: 'Reset zoom',
                  child: GestureDetector(
                    onTap: _resetZoom,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Text('${(_zoomFactor * 100).round()}%'),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Zoom in',
                  icon: const Icon(Icons.zoom_in_rounded),
                  onPressed: _zoomIn,
                ),
              ],
            ),
            const SizedBox(height: 4),
            Expanded(
              child: Container(
                decoration: BoxDecoration(
                  color: Colors.black,
                  borderRadius: BorderRadius.circular(12),
                ),
                clipBehavior: Clip.antiAlias,
                child: _browserScreenshot(browser),
              ),
            ),
            const SizedBox(height: 8),
            _browserStatus(browser),
          ],
        ),
      );
    });
  }

  Widget _browserScreenshot(GuestBrowserService browser) {
    if (!browser.chromeInstalled.value) {
      if (browser.installing.value) {
        return Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const CircularProgressIndicator(),
                const SizedBox(height: 12),
                Text(browser.installMessage.value),
              ],
            ),
          ),
        );
      }
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.public_rounded, size: 48),
              const SizedBox(height: 16),
              const Text(
                'The in-app browser needs Chromium in the Linux guest.',
                textAlign: TextAlign.center,
              ),
              if (browser.installMessage.value.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  browser.installMessage.value,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.red),
                ),
              ],
              const SizedBox(height: 16),
              FilledButton(
                onPressed: () => browser.installChrome(),
                child: const Text('Install browser'),
              ),
            ],
          ),
        ),
      );
    }
    final shot = browser.screenshot.value;
    if (browser.starting.value && shot == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (shot == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (browser.statusMessage.value.isNotEmpty)
                Text(
                  browser.statusMessage.value,
                  textAlign: TextAlign.center,
                ),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: () => browser.prepare(),
                child: const Text('Start browser'),
              ),
            ],
          ),
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        return GestureDetector(
          onTapDown: (details) => _onTapDown(details, size),
          onVerticalDragUpdate: _onVerticalDragUpdate,
          child: Image.memory(
            shot,
            fit: BoxFit.contain,
            width: size.width,
            height: size.height,
          ),
        );
      },
    );
  }

  Widget _browserStatus(GuestBrowserService browser) {
    final message = browser.statusMessage.value.isNotEmpty
        ? browser.statusMessage.value
        : browser.currentUrl.value;
    return Text(
      message,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: Theme.of(context).textTheme.bodySmall,
    );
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
