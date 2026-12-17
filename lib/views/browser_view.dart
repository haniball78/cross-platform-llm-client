import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../core/l10n.dart';
import '../core/ui.dart';
import '../services/native_browser_service.dart';
import '../widgets/browser_pane.dart';

/// Full-screen native browser: address bar, back/forward/reload,
/// tabs, desktop-mode toggle, load progress, and the live page with
/// smooth native touch scrolling and pinch zoom. The same service
/// (and active tab) backs the chat mini view, so expanding from
/// chat lands on the very page the agent is working on.
class BrowserView extends StatefulWidget {
  const BrowserView({super.key});

  @override
  State<BrowserView> createState() => _BrowserViewState();
}

class _BrowserViewState extends State<BrowserView> {
  final _service = Get.find<NativeBrowserService>();
  final _address = TextEditingController();
  final _addressFocus = FocusNode();
  Worker? _urlWorker;

  @override
  void initState() {
    super.initState();
    _address.text = _displayUrl(_service.activeUrl.value);
    // The address bar follows navigations, but never fights the
    // user while they are typing in it.
    _urlWorker = ever(_service.activeUrl, (url) {
      if (!_addressFocus.hasFocus) _address.text = _displayUrl(url);
    });
  }

  String _displayUrl(String url) =>
      url == NativeBrowserService.homeUrl ? '' : url;

  @override
  void dispose() {
    _urlWorker?.dispose();
    _address.dispose();
    _addressFocus.dispose();
    super.dispose();
  }

  void _go() {
    _addressFocus.unfocus();
    unawaited(_service.open(_address.text));
  }

  @override
  Widget build(BuildContext context) {
    final t = AppTokens.of(context);
    return Scaffold(
      backgroundColor: t.bg,
      appBar: appScreenBar(context, title: 'browser'.loc, showBack: true),
      body: Column(children: [
        // Address bar + navigation.
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
          child: Row(children: [
            IconButton(
              tooltip: 'ui_back'.loc,
              icon: const Icon(Icons.arrow_back_rounded),
              onPressed: () => unawaited(_service.goBack()),
            ),
            IconButton(
              tooltip: 'ui_forward'.loc,
              icon: const Icon(Icons.arrow_forward_rounded),
              onPressed: () => unawaited(_service.goForward()),
            ),
            IconButton(
              tooltip: 'ui_reload'.loc,
              icon: const Icon(Icons.refresh_rounded),
              onPressed: () => unawaited(_service.reload()),
            ),
            Expanded(
              child: TextField(
                controller: _address,
                focusNode: _addressFocus,
                keyboardType: TextInputType.url,
                textInputAction: TextInputAction.go,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  hintText: 'browser_address_hint'.loc,
                  isDense: true,
                  filled: true,
                  fillColor: t.fill,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(999),
                    borderSide: BorderSide.none,
                  ),
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                ),
                onSubmitted: (_) => _go(),
                onTap: () => _address.selection = TextSelection(
                    baseOffset: 0, extentOffset: _address.text.length),
              ),
            ),
            Obx(() => IconButton(
                  tooltip: 'browser_desktop_mode'.loc,
                  icon: Icon(_service.desktopMode.value
                      ? Icons.desktop_windows_rounded
                      : Icons.phone_android_rounded),
                  color: _service.desktopMode.value ? t.accent : null,
                  onPressed: () => unawaited(
                      _service.setDesktopMode(!_service.desktopMode.value)),
                )),
          ]),
        ),
        // Tabs row.
        Obx(() => SizedBox(
              height: 40,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                children: [
                  for (var i = 0; i < _service.tabs.length; i++)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: InputChip(
                        label: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 140),
                          child: Text(
                            _service.tabs[i].label ==
                                    NativeBrowserService.homeUrl
                                ? 'browser_new_tab'.loc
                                : _service.tabs[i].label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        selected: i == _service.activeTabIndex.value,
                        onPressed: () => unawaited(_service.switchTab(i)),
                        onDeleted: () => unawaited(_service.closeTab(i)),
                      ),
                    ),
                  IconButton(
                    tooltip: 'browser_new_tab'.loc,
                    icon: const Icon(Icons.add_rounded),
                    onPressed: () => unawaited(_service.newTab()),
                  ),
                ],
              ),
            )),
        Obx(() => _service.isLoading
            ? LinearProgressIndicator(
                value: _service.progress.value / 100, minHeight: 2)
            : const SizedBox(height: 2)),
        const Expanded(child: BrowserPane()),
      ]),
    );
  }
}
