import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:get/get.dart';

import '../core/l10n.dart';
import '../services/native_browser_service.dart';

/// The live native WebView, shared by the chat mini view and the
/// full BrowserView. Whichever pane mounted last owns the service's
/// controller; when the covering pane (full view) closes, the pane
/// underneath re-owns it and reloads the active url if the page
/// moved on while it was covered — so expanding and coming back
/// never shows a stale page.
///
/// Touch: eager gesture recognizers, so vertical/horizontal drags
/// and pinch-zoom go to the page itself (smooth native scrolling)
/// instead of fighting the chat list or a parent scroll view.
class BrowserPane extends StatefulWidget {
  const BrowserPane({super.key});

  @override
  State<BrowserPane> createState() => _BrowserPaneState();
}

class _BrowserPaneState extends State<BrowserPane> {
  final _service = Get.find<NativeBrowserService>();
  final _token = Object();
  InAppWebViewController? _controller;
  Worker? _ownerWorker;
  Worker? _desktopWorker;

  @override
  void initState() {
    super.initState();
    // Regain ownership when the covering pane goes away.
    _ownerWorker = ever(_service.controllerOwner, (owner) {
      if (!mounted || owner != null || _controller == null) return;
      _service.attachController(_controller!, _token);
      unawaited(_syncToActiveUrl());
    });
    // Desktop-mode toggle applies to the live view, then reloads so
    // the site serves the other layout.
    _desktopWorker = ever(_service.desktopMode, (desktop) {
      final controller = _controller;
      if (!mounted || controller == null) return;
      if (_service.controllerOwner.value != _token) return;
      unawaited(() async {
        await controller.setSettings(
            settings: NativeBrowserService.browserSettings(desktop: desktop));
        await controller.reload();
      }());
    });
  }

  Future<void> _syncToActiveUrl() async {
    final controller = _controller;
    if (controller == null) return;
    final current = (await controller.getUrl())?.toString();
    final wanted = _service.activeUrl.value;
    if (current != wanted && wanted.isNotEmpty) {
      await controller.loadUrl(urlRequest: URLRequest(url: WebUri(wanted)));
    }
  }

  @override
  void dispose() {
    _ownerWorker?.dispose();
    _desktopWorker?.dispose();
    _service.detachController(_token);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return InAppWebView(
      initialUrlRequest: URLRequest(url: WebUri(_service.activeUrl.value)),
      initialSettings: NativeBrowserService.browserSettings(
          desktop: _service.desktopMode.value),
      gestureRecognizers: {
        Factory<VerticalDragGestureRecognizer>(
            () => VerticalDragGestureRecognizer()),
        Factory<HorizontalDragGestureRecognizer>(
            () => HorizontalDragGestureRecognizer()),
        Factory<ScaleGestureRecognizer>(() => ScaleGestureRecognizer()),
        Factory<TapGestureRecognizer>(() => TapGestureRecognizer()),
        Factory<LongPressGestureRecognizer>(() => LongPressGestureRecognizer()),
        Factory<EagerGestureRecognizer>(() => EagerGestureRecognizer()),
      },
      onWebViewCreated: (controller) {
        _controller = controller;
        _service.attachController(controller, _token);
      },
      onLoadStart: (controller, url) => _service.onPageStarted(url?.toString()),
      onProgressChanged: (controller, progress) =>
          _service.onProgress(progress),
      onLoadStop: (controller, url) async {
        final pageTitle = await controller.getTitle();
        _service.onPageFinished(url?.toString(), pageTitle);
      },
      onTitleChanged: (controller, title) => _service.onTitleChanged(title),
      onUpdateVisitedHistory: (controller, url, isReload) {
        // SPA navigations never fire onLoadStart; keep the address
        // bar and the tab honest anyway.
        if (url != null) _service.onPageStarted(url.toString());
      },
      onCreateWindow: (controller, action) async {
        final url = action.request.url?.toString();
        if (url != null && url.isNotEmpty) {
          _service.openInNewTab(url);
        }
        return true;
      },
      shouldOverrideUrlLoading: (controller, action) async {
        final url = action.request.url?.toString() ?? '';
        // Only web pages load here; intent:/tel:/market: links must
        // not yank the user into another app from an agent click.
        if (url.startsWith('http://') ||
            url.startsWith('https://') ||
            url == 'about:blank') {
          return NavigationActionPolicy.ALLOW;
        }
        return NavigationActionPolicy.CANCEL;
      },
    );
  }
}

/// The chat mini live view: a compact live page above the composer
/// while the agent browses, with the current step, expand to the
/// full browser, stop/takeover (the agent's browser tools refuse
/// until resumed or closed), resume, and close. Renders nothing
/// when the service says it should not show.
class BrowserMiniView extends StatelessWidget {
  const BrowserMiniView({super.key, required this.onExpand});

  final VoidCallback onExpand;

  @override
  Widget build(BuildContext context) {
    if (!Get.isRegistered<NativeBrowserService>()) {
      return const SizedBox.shrink();
    }
    final service = Get.find<NativeBrowserService>();
    return Obx(() {
      if (!service.showInChat.value && !service.agentActive.value) {
        return const SizedBox.shrink();
      }
      final theme = Theme.of(context);
      return Padding(
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(18),
          child: Container(
            decoration: BoxDecoration(
              color: theme.colorScheme.surface,
              border:
                  Border.all(color: theme.dividerColor.withValues(alpha: 0.5)),
              borderRadius: BorderRadius.circular(18),
            ),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              // Header: live step + controls. Tapping the header (or
              // the expand button) opens the full browser.
              InkWell(
                onTap: onExpand,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
                  child: Row(children: [
                    Icon(
                      service.userTakeover.value
                          ? Icons.pan_tool_rounded
                          : Icons.public_rounded,
                      size: 16,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            service.lastAction.value.isEmpty
                                ? service.activeUrl.value
                                : service.lastAction.value,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelLarge,
                          ),
                          Text(
                            service.activeUrl.value,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall
                                ?.copyWith(color: theme.hintColor),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: service.userTakeover.value
                          ? 'browser_resume_agent'.loc
                          : 'browser_stop_takeover'.loc,
                      icon: Icon(service.userTakeover.value
                          ? Icons.play_arrow_rounded
                          : Icons.stop_circle_outlined),
                      onPressed: service.toggleTakeover,
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: 'browser_expand'.loc,
                      icon: const Icon(Icons.open_in_full_rounded),
                      onPressed: onExpand,
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: 'browser_close_mini'.loc,
                      icon: const Icon(Icons.close_rounded),
                      onPressed: service.closeMiniView,
                    ),
                  ]),
                ),
              ),
              if (service.isLoading)
                LinearProgressIndicator(
                  value: service.progress.value / 100,
                  minHeight: 2,
                ),
              // Keyboard open: shrink the live page so mini view +
              // composer + keyboard fit without the 47px overflow
              // seen on device (2026-12-18).
              SizedBox(
                height: MediaQuery.viewInsetsOf(context).bottom > 0
                    ? 96
                    : 180,
                child: const BrowserPane(),
              ),
            ]),
          ),
        ),
      );
    });
  }
}
