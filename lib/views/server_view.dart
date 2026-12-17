import 'dart:async';
import '../core/l10n.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;

import '../controllers/server_controller.dart';
import '../core/constants.dart';
import '../services/agent_service.dart';
import '../services/cluster_service.dart';
import '../services/hive_service.dart';
import '../core/ui.dart';
import '../core/haptics.dart';

class ServerView extends GetView<ServerController> {
  const ServerView({super.key});

  @override
  Widget build(BuildContext context) {
    final t = AppTokens.of(context);

    return Scaffold(
      backgroundColor: t.bg,
      appBar: appScreenBar(context, title: 'ui_server'.loc, showBack: true),
      body: Obx(() {
        final isRunning = controller.isRunning.value;
        final isStarting = controller.isStarting.value;
        final allowNetwork = controller.allowNetwork.value;
        final hasKey = controller.apiKey.value.trim().isNotEmpty;
        final error = controller.lastError.value;

        return ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
          children: [
            _StatusHero(controller: controller),

            if (error != null) ...[
              const SizedBox(height: 12),
              AppNotice(error, icon: Icons.error_outline_rounded, color: t.red),
            ],

            // ── Model ──
            const SectionHeader('Model'),
            AppGroup(children: [
              AppRow(
                icon: Icons.memory_rounded,
                title: controller.modelName,
                subtitle: controller.hasLocalModel
                    ? 'Loaded on this device'
                    : 'Load a GGUF or LiteRT-LM model to serve it',
                trailing: controller.hasLocalModel
                    ? AppTag('Ready', color: t.green)
                    : AppTag('Not loaded', color: t.orange),
              ),
            ]),

            // ── Access ──
            SectionHeader('Access'),
            AppGroup(children: [
              AppRow(
                icon: Icons.lan_outlined,
                title: 'ui_allow_network_access'.loc,
                subtitle: allowNetwork
                    ? 'Reachable from other devices on your network'
                    : 'Only apps on this device can connect',
                trailing: Switch(
                  value: allowNetwork,
                  onChanged:
                      isStarting ? null : (v) => controller.setAllowNetwork(v),
                ),
              ),
              AppRow(
                icon: Icons.key_outlined,
                title: 'ui_require_api_key'.loc,
                subtitle: allowNetwork
                    ? 'Always on while network access is enabled'
                    : 'Clients send Authorization: Bearer <key>',
                trailing: Switch(
                  value: controller.requiresApiKey,
                  onChanged:
                      allowNetwork ? null : (v) => controller.setUseApiKey(v),
                ),
              ),
            ]),
            SizedBox(height: 12),
            AppField(
              label: 'ui_api_key'.loc,
              helper: controller.requiresApiKey
                  ? 'Required for every request.'
                  : 'Optional. Only checked when "Require API key" is on.',
              child: TextField(
                controller: controller.apiKeyCtrl,
                onChanged: controller.onApiKeyEdited,
                onSubmitted: (_) => controller.saveSettings(),
                style: t.mono.copyWith(fontSize: 13.5),
                autocorrect: false,
                enableSuggestions: false,
                decoration: appInputDecoration(
                  context,
                  hint: controller.requiresApiKey ? 'Required' : 'Optional',
                  suffix: Row(mainAxisSize: MainAxisSize.min, children: [
                    IconButton(
                      tooltip: 'ui_generate_key'.loc,
                      visualDensity: VisualDensity.compact,
                      onPressed: () {
                        Haptics.lightImpact();
                        controller.generateApiKey();
                      },
                      icon:
                          Icon(Icons.refresh_rounded, size: 19, color: t.muted),
                    ),
                    _CopyButton(
                      text: hasKey ? controller.apiKey.value : null,
                      tooltip: 'ui_copy_key'.loc,
                    ),
                    const SizedBox(width: 4),
                  ]),
                ),
              ),
            ),

            // ── Wireless debugging ──
            // Connect a PC to this phone over Wi-Fi, with no cable.
            // The phone's Wi-Fi address comes from ClusterService,
            // which already tracks it for the phone cluster.
            SectionHeader('Wireless debugging'),
            AppGroup(children: [
              AppRow(
                icon: Icons.wifi_rounded,
                title: 'ui_wi_fi_address'.loc,
                subtitle: _wifiIp ??
                    'Connect this phone to Wi-Fi first',
                trailing: _CopyButton(
                    text: _wifiIp, tooltip: 'ui_copy_wi_fi_address'.loc),
              ),
              if (allowNetwork && _wifiIp != null)
                _UrlRow(
                    label: 'ui_pc_url'.loc,
                    url:
                        'http://${_wifiIp!}:${ServerController.port}/v1'),
              if (!allowNetwork)
                Padding(
                  padding: EdgeInsets.fromLTRB(16, 4, 16, 12),
                  child: Text(
                      'Turn on "Allow network access" above to reach this server from your PC. The API key is required.'),
                ),
              AppRow(
                icon: Icons.refresh_rounded,
                title: 'ui_refresh_wi_fi_address'.loc,
                subtitle: 'ui_re_reads_the_address_if_the_phone_changed_networ'.loc,
                onTap: () {
                  if (Get.isRegistered<ClusterService>()) {
                    Get.find<ClusterService>().refreshWifiAddress();
                  }
                },
              ),
            ]),
            SizedBox(height: 12),
            _CodeBlock(
              title: 'ui_connect_from_a_pc'.loc,
              lang: 'adb',
              code: '1. On this phone: Settings → Developer options → '
                  'Wireless debugging → ON\n'
                  '2. Note the IP and port shown there\n'
                  '3. On the PC: adb connect ${_wifiIp ?? '<wifi-ip>'}:<port>\n'
                  '4. Use the PC URL above with your API key',
            ),
            SizedBox(height: 12),
            _WirelessPairingCard(),

            // ── Endpoints ──
            if (isRunning) ...[
              SectionHeader('Endpoints'),
              AppGroup(children: [
                _UrlRow(label: 'ui_base_url'.loc, url: controller.localUrl.value),
                _UrlRow(
                    label: 'ui_openai_base_url'.loc,
                    url: controller.localUrl.value == null
                        ? null
                        : controller.openAiBaseUrl),
              ]),
              SizedBox(height: 12),
              _HealthTest(baseUrl: controller.localUrl.value),

              // ── Examples ──
              SectionHeader('Usage examples'),
              _CodeBlock(
                title: 'ui_list_models'.loc,
                lang: 'curl',
                code: 'curl ${controller.baseUrl}/v1/models${_authHeader()}',
              ),
              SizedBox(height: 12),
              _CodeBlock(
                title: 'ui_chat_completion'.loc,
                lang: 'curl',
                code:
                    'curl ${controller.baseUrl}/v1/chat/completions \\\n  -H "Content-Type: application/json"${_authHeader()} \\\n  -d \'{"model":"${controller.inference.loadedModelName.value}","messages":[{"role":"user","content":"Hello"}]}\'',
              ),
              SizedBox(height: 12),
              _CodeBlock(
                title: 'ui_openai_sdk'.loc,
                lang: 'python',
                code:
                    'from openai import OpenAI\n\nclient = OpenAI(\n    base_url="${controller.baseUrl}/v1",\n    api_key="${controller.requiresApiKey ? controller.apiKey.value : "not-needed"}"\n)\n\nresponse = client.chat.completions.create(\n    model="${controller.inference.loadedModelName.value}",\n    messages=[{"role": "user", "content": "Hello"}],\n)\nprint(response.choices[0].message.content)',
              ),
            ],
          ],
        );
      }),
    );
  }

  /// This phone's Wi-Fi address, or null when it is not on Wi-Fi or the
  /// cluster service is not registered (web builds).
  String? get _wifiIp {
    if (!Get.isRegistered<ClusterService>()) return null;
    return Get.find<ClusterService>().wifiAddress.value;
  }

  String _authHeader() {
    if (controller.requiresApiKey && controller.apiKey.value.isNotEmpty) {
      return ' \\\n  -H "Authorization: Bearer ${controller.apiKey.value}"';
    }
    return '';
  }
}

// ── Status hero ─────────────────────────────────────────────────────────

class _StatusHero extends StatelessWidget {
  final ServerController controller;
  const _StatusHero({required this.controller});

  @override
  Widget build(BuildContext context) {
    final t = AppTokens.of(context);
    final isRunning = controller.isRunning.value;
    final isStarting = controller.isStarting.value;

    final Color dot;
    final String title;
    final String meta;
    if (isStarting) {
      dot = t.orange;
      title = 'Starting…';
      meta = controller.serverStatus.value;
    } else if (isRunning) {
      dot = t.green;
      title = 'Running on port ${ServerController.port}';
      meta = controller.allowNetwork.value
          ? 'Serving ${controller.modelName} · open to your network'
          : 'Serving ${controller.modelName} · this device only';
    } else {
      dot = t.faint;
      title = 'Stopped';
      meta = controller.hasLocalModel
          ? 'Expose ${controller.modelName} as an OpenAI-compatible API'
          : 'Expose a local model as an OpenAI-compatible API';
    }

    return AppCard(
      padding: EdgeInsets.fromLTRB(16, 16, 16, 16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          StatusDot(dot, size: 8),
          SizedBox(width: 8),
          Text('ui_local_api_server'.loc, style: t.small),
        ]),
        const SizedBox(height: 10),
        Text(title, style: t.title.copyWith(fontSize: 20, letterSpacing: -0.5)),
        SizedBox(height: 4),
        Text(meta,
            style: t.caption, maxLines: 2, overflow: TextOverflow.ellipsis),
        SizedBox(height: 16),
        if (isRunning && !isStarting)
          SizedBox(
            width: double.infinity,
            child: TonalButton.destructive(context, label: 'ui_stop_server'.loc,
                onTap: () {
              Haptics.mediumImpact();
              controller.toggleServer(false);
            }),
          )
        else
          PrimaryButton(
            label: isStarting ? 'Starting…' : 'Start server',
            icon: Icons.play_arrow_rounded,
            busy: isStarting,
            onPressed: () {
              Haptics.mediumImpact();
              controller.toggleServer(true);
            },
          ),
      ]),
    );
  }
}

// ── Copy button with inline confirmation ────────────────────────────────

class _CopyButton extends StatefulWidget {
  final String? text;
  final String tooltip;
  const _CopyButton({required this.text, this.tooltip = 'Copy'});

  @override
  State<_CopyButton> createState() => _CopyButtonState();
}

class _CopyButtonState extends State<_CopyButton> {
  bool _copied = false;
  Timer? _timer;

  Future<void> _copy() async {
    final text = widget.text;
    if (text == null) return;
    await Clipboard.setData(ClipboardData(text: text));
    Haptics.lightImpact();
    if (!mounted) return;
    setState(() => _copied = true);
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 1500), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = AppTokens.of(context);
    final enabled = widget.text != null;
    return IconButton(
      tooltip: _copied ? 'Copied' : widget.tooltip,
      visualDensity: VisualDensity.compact,
      onPressed: enabled ? _copy : null,
      icon: AnimatedSwitcher(
        duration: const Duration(milliseconds: 160),
        transitionBuilder: (child, anim) =>
            ScaleTransition(scale: anim, child: child),
        child: _copied
            ? Icon(Icons.check_rounded,
                key: const ValueKey('check'), size: 18, color: t.green)
            : Icon(Icons.copy_rounded,
                key: const ValueKey('copy'),
                size: 17,
                color: enabled ? t.muted : t.faint),
      ),
    );
  }
}

// ── URL row ─────────────────────────────────────────────────────────────

class _UrlRow extends StatelessWidget {
  final String label;
  final String? url;
  const _UrlRow({required this.label, required this.url});

  @override
  Widget build(BuildContext context) {
    final t = AppTokens.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 6, 10),
      child: Row(children: [
        Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: t.small),
            const SizedBox(height: 3),
            Text(
              url ?? 'Not available',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: t.mono.copyWith(color: url == null ? t.faint : t.text),
            ),
          ]),
        ),
        _CopyButton(text: url, tooltip: 'Copy $label'),
      ]),
    );
  }
}

// ── Health test ─────────────────────────────────────────────────────────

class _HealthTest extends StatefulWidget {
  final String? baseUrl;
  const _HealthTest({required this.baseUrl});

  @override
  State<_HealthTest> createState() => _HealthTestState();
}

class _HealthTestState extends State<_HealthTest> {
  bool _busy = false;
  bool? _ok;
  String? _message;

  Future<void> _run() async {
    final baseUrl = widget.baseUrl;
    if (baseUrl == null || _busy) return;
    Haptics.selectionClick();
    setState(() {
      _busy = true;
      _ok = null;
      _message = null;
    });
    try {
      final r = await http
          .get(Uri.parse('${baseUrl.replaceAll(RegExp(r'/$'), '')}/health'))
          .timeout(const Duration(seconds: 8));
      final ok = r.statusCode >= 200 && r.statusCode < 300;
      if (!mounted) return;
      setState(() {
        _ok = ok;
        _message = ok
            ? 'Server is healthy · HTTP ${r.statusCode}'
            : 'Health check returned HTTP ${r.statusCode}';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _ok = false;
        _message = 'Health check failed: $e';
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppTokens.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        PillButton(
          label: _busy ? 'Testing…' : 'Test connection',
          icon: Icons.network_check_rounded,
          onPressed: widget.baseUrl == null || _busy ? null : _run,
        ),
        SizedBox(width: 10),
        Expanded(
          child: Text('ui_calls_get_health'.loc,
              style: t.small, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      ]),
      if (_message != null) ...[
        const SizedBox(height: 10),
        AppNotice(
          _message!,
          icon: _ok == true
              ? Icons.check_circle_outline_rounded
              : Icons.error_outline_rounded,
          color: _ok == true ? t.green : t.red,
        ),
      ],
    ]);
  }
}

// ── Code block ──────────────────────────────────────────────────────────

class _CodeBlock extends StatelessWidget {
  final String title;
  final String lang;
  final String code;
  const _CodeBlock(
      {required this.title, required this.lang, required this.code});

  @override
  Widget build(BuildContext context) {
    final t = AppTokens.of(context);
    return Container(
      decoration: BoxDecoration(
        color: t.isDark ? const Color(0xFF0E0E10) : const Color(0xFFF0F0F2),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: t.hairline, width: 0.5),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 4, 4, 0),
          child: Row(children: [
            Flexible(
              child: Text(title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.label.copyWith(color: t.text)),
            ),
            SizedBox(width: 8),
            AppTag(lang),
            Spacer(),
            _CopyButton(text: code, tooltip: 'ui_copy_snippet'.loc),
          ]),
        ),
        Container(height: 0.5, color: t.hairline),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
          child: Text(code, style: t.mono.copyWith(height: 1.5)),
        ),
      ]),
    );
  }
}

// ── Wireless debugging pairing (phone-only) ─────────────────────────

/// In-app wireless debugging: the pairing port + 6-digit code from
/// Developer options → Wireless debugging. The app stores them for the
/// chat model's wireless tools. Honest limit, shown in the UI: the
/// pairing handshake is not implemented in this build yet, so saving
/// the code does not connect anything yet.
class _WirelessPairingCard extends StatefulWidget {
  const _WirelessPairingCard();

  @override
  State<_WirelessPairingCard> createState() => _WirelessPairingCardState();
}

class _WirelessPairingCardState extends State<_WirelessPairingCard> {
  final _portCtrl = TextEditingController();
  final _codeCtrl = TextEditingController();
  final _connectPortCtrl = TextEditingController();
  String? _message;

  AgentService? get _agent =>
      Get.isRegistered<AgentService>() ? Get.find<AgentService>() : null;

  @override
  void initState() {
    super.initState();
    if (!Get.isRegistered<HiveService>()) return;
    final hive = Get.find<HiveService>();
    _portCtrl.text = hive.getSetting<String>(
          AppConstants.keyWirelessPairPort,
          defaultValue: '',
        ) ??
        '';
    _codeCtrl.text = hive.getSetting<String>(
          AppConstants.keyWirelessPairCode,
          defaultValue: '',
        ) ??
        '';
    _connectPortCtrl.text = hive.getSetting<String>(
          AppConstants.keyWirelessConnectPort,
          defaultValue: '',
        ) ??
        '';
    if (_portCtrl.text.isNotEmpty && _codeCtrl.text.isNotEmpty) {
      _message = 'Pairing info saved.';
    }
  }

  @override
  void dispose() {
    _portCtrl.dispose();
    _codeCtrl.dispose();
    _connectPortCtrl.dispose();
    super.dispose();
  }

  Future<void> _pair() async {
    final agent = _agent;
    if (agent == null) return;
    final error = await agent.saveWirelessPairing(
      port: _portCtrl.text,
      code: _codeCtrl.text,
    );
    if (error != null) {
      setState(() => _message = error);
      return;
    }
    final connectError =
        await agent.saveWirelessConnectPort(_connectPortCtrl.text);
    if (connectError != null) {
      setState(() => _message = connectError);
      return;
    }
    setState(() => _message = 'Pairing…');
    final result = await agent.pairWireless(
      port: _portCtrl.text,
      code: _codeCtrl.text,
    );
    setState(() => _message = result);
  }

  Future<void> _clear() async {
    final agent = _agent;
    if (agent == null) return;
    await agent.clearWirelessPairing();
    setState(() {
      _portCtrl.clear();
      _codeCtrl.clear();
      _connectPortCtrl.clear();
      _message = 'Pairing info cleared.';
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = AppTokens.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SectionHeader('Wireless debugging on this phone'),
      AppGroup(children: [
        Padding(
          padding: EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Text(
            'ui_the_chat_model_can_check_wireless_debugging_and_'.loc +
            'commands on this phone. Open Settings → Developer options → '
            'Wireless debugging → Pair device with pairing code, enter '
            'the port + 6-digit code below, then tap Pair — the app '
            'pairs with the phone itself, and shell commands then run '
            'as the shell user. The connect port (the "IP address & '
            'Port" on the same screen) is only needed if the app cannot '
            'find it by itself.',
            style: t.caption,
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: Row(children: [
            Expanded(
              child: TextField(
                controller: _portCtrl,
                style: t.mono.copyWith(fontSize: 13.5),
                keyboardType: TextInputType.number,
                decoration:
                    appInputDecoration(context, hint: 'Pairing port'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: TextField(
                controller: _codeCtrl,
                style: t.mono.copyWith(fontSize: 13.5),
                keyboardType: TextInputType.number,
                decoration:
                    appInputDecoration(context, hint: '6-digit code'),
              ),
            ),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: TextField(
            controller: _connectPortCtrl,
            style: t.mono.copyWith(fontSize: 13.5),
            keyboardType: TextInputType.number,
            decoration: appInputDecoration(
              context,
              hint: 'Connect port (optional)',
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Row(children: [
            Expanded(
              child: PrimaryButton(
                label: 'ui_pair_now'.loc,
                icon: Icons.password_rounded,
                onPressed: _pair,
              ),
            ),
            SizedBox(width: 10),
            TonalButton.destructive(
              context,
              label: 'ui_clear'.loc,
              onTap: _clear,
            ),
          ]),
        ),
        if (_message != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Text(_message!, style: t.caption),
          ),
      ]),
    ]);
  }
}
