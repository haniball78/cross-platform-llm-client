import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:permission_handler/permission_handler.dart';

import '../core/ui.dart';
import '../services/overlay_service.dart';

/// Why PrivateLM needs each permission, in plain words.
///
/// Shown BEFORE the accessibility and overlay requests: the user reads
/// what each permission is for and grants it here, instead of the app
/// asking out of context. Android still does the actual granting — the
/// app can never grant these to itself; the buttons below only open the
/// right system screen (or the permission prompt).
class PermissionConsentView extends StatefulWidget {
  const PermissionConsentView({super.key});

  @override
  State<PermissionConsentView> createState() => _PermissionConsentViewState();
}

class _PermissionConsentViewState extends State<PermissionConsentView>
    with WidgetsBindingObserver {
  final _overlay = Get.find<OverlayService>();

  bool _notifications = false;
  bool _microphone = false;
  bool _batteryUnrestricted = false;
  bool _installPackages = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh() async {
    await _overlay.refreshStatus();
    final results = await Future.wait([
      Permission.notification.status,
      Permission.microphone.status,
      Permission.ignoreBatteryOptimizations.status,
      Permission.requestInstallPackages.status,
    ]);
    if (!mounted) return;
    setState(() {
      _notifications = results[0].isGranted;
      _microphone = results[1].isGranted;
      _batteryUnrestricted = results[2].isGranted;
      _installPackages = results[3].isGranted;
    });
  }

  Future<void> _request(Permission permission) async {
    await permission.request();
    await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final t = AppTokens.of(context);
    return Scaffold(
      backgroundColor: t.bg,
      appBar: appScreenBar(
        context,
        title: 'Why each permission',
        showBack: true,
      ),
      body: ListView(
        padding: kPagePadding,
        children: [
          Text(
            'PrivateLM only asks for what it actually uses. Nothing here '
            'is granted by the app itself — each button opens the Android '
            'screen where you decide.',
            style: t.body,
          ),
          const SizedBox(height: 16),
          Obx(() => _PermissionCard(
                icon: Icons.accessibility_new_rounded,
                title: 'Accessibility — agent hands',
                reason:
                    'Lets the chat model tap, swipe, press back/home and '
                    'read the screen of the app in front of it, so it can '
                    'do things on the phone for you. It reads other apps\' '
                    'screens ONLY while an agent run you explicitly started '
                    'is in progress, and never acts on its own.',
                granted: _overlay.isAccessibilityEnabled.value,
                grantLabel: 'Open Accessibility settings',
                onGrant: () => _overlay.openAccessibilitySettings(),
              )),
          Obx(() => _PermissionCard(
                icon: Icons.layers_outlined,
                title: 'Draw over other apps — floating bubble',
                reason:
                    'Shows the small floating bubble (and the green/grey '
                    'server dot on it) on top of other apps, so you can '
                    'jump back into PrivateLM from anywhere.',
                granted: _overlay.canDrawOverlays.value,
                grantLabel: 'Open overlay settings',
                onGrant: () => _overlay.requestOverlayPermission(),
              )),
          _PermissionCard(
            icon: Icons.notifications_outlined,
            title: 'Notifications',
            reason:
                'Tells you when a background image or model download '
                'finishes, and keeps the background service visible '
                'while it works.',
            granted: _notifications,
            grantLabel: 'Allow notifications',
            onGrant: () => _request(Permission.notification),
          ),
          _PermissionCard(
            icon: Icons.mic_outlined,
            title: 'Microphone — voice input',
            reason:
                'Lets you dictate messages in chat instead of typing. '
                'Audio is only captured while you hold the microphone '
                'button, and never leaves the phone except as text to '
                'the model you chose.',
            granted: _microphone,
            grantLabel: 'Allow microphone',
            onGrant: () => _request(Permission.microphone),
          ),
          _PermissionCard(
            icon: Icons.battery_charging_full_rounded,
            title: 'Battery unrestricted',
            reason:
                'Stops the phone from moving PrivateLM to slow cores or '
                'killing it in the background while a model or image is '
                'generating.',
            granted: _batteryUnrestricted,
            grantLabel: 'Open battery settings',
            onGrant: () =>
                _request(Permission.ignoreBatteryOptimizations),
          ),
          _PermissionCard(
            icon: Icons.system_update_rounded,
            title: 'Install packages — in-app self-update',
            reason:
                'Lets PrivateLM install its own update after downloading '
                'it from its GitHub releases, instead of making you '
                'sideload the APK by hand. It never installs anything '
                'else.',
            granted: _installPackages,
            grantLabel: 'Open install settings',
            onGrant: () => _request(Permission.requestInstallPackages),
          ),
          const _PermissionCard(
            icon: Icons.wifi_rounded,
            title: 'Wi-Fi multicast — wireless debugging discovery',
            reason:
                'Finds the phone\'s own wireless debugging service on '
                'the loopback network so the agent can talk to it. '
                'Android grants this automatically at install; there is '
                'nothing to allow.',
            granted: true,
            autoGranted: true,
          ),
          const _PermissionCard(
            icon: Icons.folder_off_outlined,
            title: 'Storage — not requested',
            reason:
                'PrivateLM does NOT ask for storage access. It only uses '
                'its own private folders, and the system file picker when '
                'you import a model yourself.',
            granted: true,
            autoGranted: true,
          ),
          const SizedBox(height: 16),
          Text(
            'Internet, the background service and starting after reboot '
            'are system permissions Android grants automatically at '
            'install — the app needs them to reach models and the Linux '
            'guest, and to keep the server running.',
            style: t.caption,
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}

class _PermissionCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String reason;
  final bool granted;
  final bool autoGranted;
  final String? grantLabel;
  final VoidCallback? onGrant;

  const _PermissionCard({
    required this.icon,
    required this.title,
    required this.reason,
    required this.granted,
    this.autoGranted = false,
    this.grantLabel,
    this.onGrant,
  });

  @override
  Widget build(BuildContext context) {
    final t = AppTokens.of(context);
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: t.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: t.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 22, color: t.accent),
              const SizedBox(width: 10),
              Expanded(
                child: Text(title, style: t.title),
              ),
              const SizedBox(width: 8),
              AppTag(
                granted ? 'Granted' : 'Not granted',
                color: granted ? t.green : t.orange,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(reason, style: t.body),
          if (!granted && !autoGranted && onGrant != null) ...[
            const SizedBox(height: 12),
            FilledButton(
              onPressed: onGrant,
              child: Text(grantLabel ?? 'Grant'),
            ),
          ],
        ],
      ),
    );
  }
}
