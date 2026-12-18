import 'dart:async';
import '../core/l10n.dart';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:get/get.dart';
import 'package:image_picker/image_picker.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';
import '../controllers/chat_controller.dart';
import '../controllers/cloud_model_controller.dart';
import '../controllers/settings_controller.dart';
import '../controllers/model_controller.dart';
import '../controllers/home_controller.dart';
import '../models/space.dart';
import '../models/tool_bundle.dart';
import '../services/agent_service.dart';
import '../services/cluster_service.dart';
import '../services/hive_service.dart';
import '../services/inference_service.dart';
import '../services/local_image_service.dart';
import '../ffi/sd_ffi_bindings.dart';
import '../utils/file_marker.dart';
import '../utils/thought_parser.dart';
import '../widgets/attachment_preview.dart';
import '../widgets/browser_pane.dart';
import 'browser_view.dart';
import '../widgets/approval_card.dart';
import '../widgets/agent_inspector.dart';
import '../widgets/task_card.dart';
import '../widgets/chat_bubble.dart';
import '../widgets/chat_drawer.dart';
import 'create_bot_sheet.dart';
import '../widgets/home_empty_state.dart';
import '../widgets/shared_file_card.dart';
import '../core/ui.dart';
import '../core/constants.dart';
import '../widgets/thought_disclosure.dart';
import '../core/haptics.dart';

// ── Soft Calm color helpers (bone + deep green) ──
Color _accent(BuildContext c) => AppTokens.of(c).accent;

Color _sep(BuildContext c) => AppTokens.of(c).hairline;

String _prettyModelName(String n) => n.replaceAll(
    RegExp(r'\.(gguf|litertlm|task|bin)$', caseSensitive: false), '');

IconData _spaceIcon(SpaceKind kind) => switch (kind) {
      SpaceKind.general => Icons.chat_bubble_outline_rounded,
      SpaceKind.coding => Icons.terminal_rounded,
      SpaceKind.phoneAutomation => Icons.phone_iphone_rounded,
      SpaceKind.writing => Icons.edit_note_rounded,
      SpaceKind.private => Icons.lock_outline_rounded,
    };

/// The picker's icon for a bot, by its stored icon key.
IconData _botIcon(String icon) => switch (icon) {
      'chat' => Icons.forum_rounded,
      'phone' => Icons.phone_iphone_rounded,
      _ => Icons.smart_toy_rounded,
    };

/// A custom bot's icon is the first letter of its name — there is
/// no icon picker. Built-ins keep their mapped icons.
class _BotLetterAvatar extends StatelessWidget {
  const _BotLetterAvatar(this.name, {this.active = false});

  final String name;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final letter =
        name.trim().isEmpty ? '?' : name.trim()[0].toUpperCase();
    final color = active ? _accent(context) : Theme.of(context).hintColor;
    return CircleAvatar(
      radius: 10,
      backgroundColor: color.withValues(alpha: 0.18),
      child: Text(letter,
          style: GoogleFonts.inter(
              fontSize: 12, fontWeight: FontWeight.w700, color: color)),
    );
  }
}

/// The small "Custom" mark on a user-made bot in the picker.
class _CustomBadge extends StatelessWidget {
  const _CustomBadge();

  @override
  Widget build(BuildContext context) {
    final hint = Theme.of(context).hintColor;
    return Container(
      padding: EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: hint.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text('ui_custom'.loc,
          style: GoogleFonts.inter(
              fontSize: 10.5, fontWeight: FontWeight.w600, color: hint)),
    );
  }
}

/// One tool bundle chip in the bot picker row: a tool bundle name, "All tool bundles"
/// when the bot loads everything, "No tool bundles" when it loads none.
/// Same shape as [_CustomBadge], one size smaller than the row text.
class _ToolBundleChip extends StatelessWidget {
  const _ToolBundleChip(this.label);

  final String label;

  @override
  Widget build(BuildContext context) {
    final hint = Theme.of(context).hintColor;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: hint.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(label,
          style: GoogleFonts.inter(
              fontSize: 10.5, fontWeight: FontWeight.w500, color: hint)),
    );
  }
}

class ChatView extends GetView<ChatController> {
  const ChatView({super.key});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    Widget scaffold = Scaffold(
      backgroundColor: AppTokens.of(context).bg,
      appBar: _appBar(context, isDark),
      body: Column(
        children: [
          _chatSearchBar(context),
          _modelLoadingBar(context, isDark),
          _taskRunCard(context),
          Expanded(child: Obx(() {
            if (controller.currentSessionId.value.isEmpty ||
                controller.messages.isEmpty) {
              return _emptyState(context, isDark);
            }
            final streaming = controller.isStreaming.value &&
                controller.chatSearchQuery.value.trim().isEmpty;
            final text = controller.streamingResponse.value;
            final visible = controller.visibleMessages;
            if (visible.isEmpty &&
                controller.chatSearchQuery.value.trim().isNotEmpty) {
              return EmptyState(
                icon: Icons.search_off_rounded,
                title: arEn('لا نتائج', 'No matches'),
                message: arEn('جرّب كلمة ثانية من المحادثة',
                    'Try another word from this conversation'),
                action: PillButton(
                  label: arEn('امسح البحث', 'Clear search'),
                  onPressed: controller.closeChatSearch,
                ),
              );
            }
            final n = visible.length;
            return NotificationListener<ScrollUpdateNotification>(
              onNotification: (note) {
                if (note.dragDetails != null && streaming) {
                  if ((note.scrollDelta ?? 0) < 0) {
                    controller.pauseStreamingFollow();
                  } else {
                    controller.resumeStreamingFollowIfNearBottom();
                  }
                }
                return false;
              },
              child: ListView.builder(
                controller: controller.scrollController,
                padding: const EdgeInsets.only(top: 8, bottom: 8),
                itemCount: n + (streaming ? 1 : 0),
                itemBuilder: (_, i) {
                  if (i == n && streaming) {
                    return _streamBubble(context, text, isDark);
                  }
                  return ChatBubble(message: visible[i]);
                },
              ),
            );
          })),
          _inputBar(context, isDark),
        ],
      ),
    );

    if (Platform.isIOS) {
      return GestureDetector(
        onTap: () => FocusManager.instance.primaryFocus?.unfocus(),
        behavior: HitTestBehavior.translucent,
        child: scaffold,
      );
    }
    return scaffold;
  }

  // ── AppBar ──
  PreferredSizeWidget _appBar(BuildContext context, bool isDark) {
    return AppBar(
      backgroundColor: AppTokens.of(context).bg,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      bottom: PreferredSize(
        preferredSize: Size.fromHeight(0.5),
        child: Obx(() => Container(
            height: 0.5,
            color: controller.messages.isEmpty
                ? Colors.transparent
                : _sep(context))),
      ),
      titleSpacing: 0,
      leadingWidth: 52,
      leading: IconButton(
        tooltip: 'ui_chats'.loc,
        onPressed: () {
          FocusManager.instance.primaryFocus?.unfocus();
          Get.find<HomeController>().openSidebar();
        },
        icon: SidebarGlyph(color: AppTokens.of(context).text),
      ),
      title: Obx(() {
        final text = isDark ? Colors.white : Colors.black;
        // Home: a quiet wordmark — the model card below carries the status.
        if (controller.messages.isEmpty) {
          return Padding(
            padding: const EdgeInsets.only(right: 16),
            child: Text('MindLoca',
                style: GoogleFonts.inter(
                    fontWeight: FontWeight.w700,
                    fontSize: 18,
                    letterSpacing: -0.5,
                    color: text)),
          );
        }
        final sid = controller.currentSessionId.value;
        final info = _modelInfo(context);
        final title =
            controller.sessions.firstWhereOrNull((s) => s.id == sid)?.title ??
                'Chat';
        // Title + model line; tapping opens the model sheet.
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _showModelSheet(context),
          child: Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.inter(
                          fontWeight: FontWeight.w600,
                          fontSize: 16,
                          letterSpacing: -0.3,
                          color: text)),
                  const SizedBox(height: 1),
                  Row(children: [
                    Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                            shape: BoxShape.circle, color: info.dot)),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(info.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GoogleFonts.inter(
                              fontSize: 12.5,
                              color: Theme.of(context).hintColor)),
                    ),
                    Icon(Icons.expand_more_rounded,
                        size: 16, color: Theme.of(context).hintColor),
                  ]),
                ]),
          ),
        );
      }),
      actions: [
        // Phase 0: the Agent Inspector is hidden by default; this small
        // button opens it. The chat itself is unchanged.
        Obx(() {
          if (controller.messages.isEmpty) return const SizedBox.shrink();
          return IconButton(
            tooltip: 'ui_agent_activity'.loc,
            icon: Icon(Icons.smart_toy_outlined,
                size: 20, color: AppTokens.of(context).text),
            onPressed: () => showAgentInspector(context),
          );
        }),
        // The Files button shows whenever the chat exists, even with
        // zero messages: a new empty chat has files to show as soon
        // as the agent shares one, and the sheet's own empty state
        // ('No files in this chat yet…') already handles the
        // zero-file case. No Obx: the button reads no observable
        // (an Obx with nothing to observe throws in GetX).
        IconButton(
          tooltip: 'ui_files'.loc,
          icon: Icon(Icons.folder_outlined,
              size: 20, color: AppTokens.of(context).text),
          onPressed: () => _showFilesSheet(context),
        ),
        Obx(() {
          if (controller.messages.isEmpty) return const SizedBox.shrink();
          final usage = _contextUsage();
          if (usage == null) return const SizedBox.shrink();
          final warn = usage.pct >= 0.75;
          return IconButton(
            tooltip: 'Context ${(usage.pct * 100).round()}% used',
            onPressed: () => _showModelSheet(context),
            icon: SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                value: usage.pct < 0.02 ? 0.02 : usage.pct,
                strokeWidth: 2.4,
                strokeCap: StrokeCap.round,
                backgroundColor: _sep(context),
                color: warn
                    ? const Color(0xFFC77400)
                    : Theme.of(context).hintColor,
              ),
            ),
          );
        }),
        Obx(() {
          if (controller.messages.isEmpty) return const SizedBox.shrink();
          return IconButton(
            tooltip: arEn('ابحث في المحادثة', 'Search in conversation'),
            icon: Icon(
                controller.chatSearchOpen.value
                    ? Icons.search_off_rounded
                    : Icons.search_rounded,
                size: 20,
                color: AppTokens.of(context).text),
            onPressed: () {
              if (controller.chatSearchOpen.value) {
                controller.closeChatSearch();
              } else {
                controller.chatSearchOpen.value = true;
              }
            },
          );
        }),
        Obx(() {
          if (controller.messages.isEmpty) return const SizedBox.shrink();
          return IconButton(
            tooltip: arEn('تصدير المحادثة', 'Export conversation'),
            icon: Icon(Icons.ios_share_rounded,
                size: 20, color: AppTokens.of(context).text),
            onPressed: () => _showExportSheet(context),
          );
        }),
        Obx(() {
          // Already on a blank chat — a "new chat" button would only create
          // empty sessions.
          if (controller.messages.isEmpty) return const SizedBox(width: 8);
          return IconButton(
              tooltip: 'ui_new_chat'.loc,
              icon: Icon(Icons.edit_square,
                  size: 20, color: AppTokens.of(context).text),
              onPressed: () {
                Haptics.selectionClick();
                controller.createNewChat();
              });
        }),
        const SizedBox(width: 4),
      ],
    );
  }

  /// In-conversation search bar (toggled from the app bar): filters
  /// the message list to matches, with a live count and clear.
  Widget _chatSearchBar(BuildContext context) {
    return Obx(() {
      if (!controller.chatSearchOpen.value) {
        return const SizedBox.shrink();
      }
      final t = AppTokens.of(context);
      final count = controller.chatSearchMatchCount;
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
        child: Row(children: [
          Expanded(
            child: TextField(
              autofocus: true,
              onChanged: (v) => controller.chatSearchQuery.value = v,
              style: t.body,
              decoration: appInputDecoration(
                context,
                hint: arEn('ابحث في هالمحادثة…', 'Search this conversation…'),
                prefix:
                    Icon(Icons.search_rounded, size: 20, color: t.muted),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            controller.chatSearchQuery.value.trim().isEmpty
                ? ''
                : '$count',
            style: t.caption.copyWith(fontWeight: FontWeight.w600),
          ),
          IconButton(
            tooltip: arEn('إغلاق البحث', 'Close search'),
            icon: Icon(Icons.close_rounded, size: 20, color: t.muted),
            onPressed: controller.closeChatSearch,
          ),
        ]),
      );
    });
  }

  /// Export this conversation as plain text: share sheet or copy.
  void _showExportSheet(BuildContext context) {
    final text = controller.exportCurrentChatText();
    showAppSheet<void>(
      context,
      title: arEn('تصدير المحادثة', 'Export conversation'),
      subtitle: arEn('نص عادي — الأدوار والوقت ومصدر كل رد',
          'Plain text — roles, times and each reply source'),
      builder: (ctx) => AppGroup(dividerIndent: 68, children: [
        AppRow(
          icon: Icons.ios_share_rounded,
          title: arEn('مشاركة كنص', 'Share as text'),
          chevron: true,
          onTap: () {
            Navigator.pop(ctx);
            Share.share(text);
          },
        ),
        AppRow(
          icon: Icons.content_copy_rounded,
          title: arEn('نسخ كنص', 'Copy as text'),
          chevron: true,
          onTap: () async {
            Navigator.pop(ctx);
            await Clipboard.setData(ClipboardData(text: text));
            showToast(arEn('اننسخت', 'Copied'),
                arEn('المحادثة كنص في الحافظة', 'Conversation text is on the clipboard'),
                tone: ToastTone.success);
          },
        ),
      ]),
    );
  }

  /// Name and status colour of whatever will answer the next message.
  ({String name, String meta, Color dot, bool canUnload}) _modelInfo(
      BuildContext context) {
    final settings = Get.find<SettingsController>();
    final inf = Get.find<InferenceService>();
    final img = Get.find<LocalImageService>();
    const green = Color(0xFF2F8F5B);
    const orange = Color(0xFFC77400);

    if (settings.inferenceMode.value != 'local') {
      final m = settings.selectedCloudModelName;
      return (
        name: m.isEmpty ? 'No model selected' : m,
        meta: 'Cloud · ${providerLabel(settings)}',
        dot: _accent(context),
        canUnload: false,
      );
    }
    if (inf.isLoadingModel.value) {
      final loadingName = inf.loadingModelName.value;
      return (
        name: loadingName.isEmpty
            ? 'Loading model…'
            : 'Loading ${_prettyModelName(loadingName)}…',
        meta: 'Loading model…',
        dot: orange,
        canUnload: false,
      );
    }
    if (inf.isModelLoaded.value) {
      return (
        name: _prettyModelName(inf.loadedModelName.value),
        meta: [
          'Ready',
          Get.isRegistered<ClusterService>()
              ? Get.find<ClusterService>().splitSummary ??
                  (inf.isGpuAccelerated.value ? 'GPU' : 'CPU')
              : (inf.isGpuAccelerated.value ? 'GPU' : 'CPU'),
          inf.loadedModelRuntime.value == 'litert' ? 'LiteRT' : 'GGUF',
        ].join(' · '),
        dot: green,
        canUnload: true,
      );
    }
    if (img.isModelLoaded.value) {
      final b = img.currentBackend.value;
      return (
        name: _prettyModelName(img.loadedModelName.value),
        meta:
            'Ready · Image generation · ${b == Backend.cpu ? 'CPU' : b.displayName.split(' ').first}',
        dot: green,
        canUnload: true,
      );
    }
    return (
      name: 'No model loaded',
      meta: 'Load a model to continue this chat',
      dot: orange,
      canUnload: false,
    );
  }

  /// Local context-window usage, or null when it doesn't apply.
  ({int used, int total, double pct})? _contextUsage() {
    final settings = Get.find<SettingsController>();
    final inf = Get.find<InferenceService>();
    if (settings.inferenceMode.value != 'local' || !inf.isModelLoaded.value) {
      return null;
    }
    final total = inf.contextTokensTotal.value > 0
        ? inf.contextTokensTotal.value
        : settings.contextSize.value;
    final est =
        controller.messages.fold<int>(0, (s, m) => s + m.content.length);
    final used = (inf.contextTokensUsed.value > 0
            ? inf.contextTokensUsed.value
            : (est / 4).ceil())
        .clamp(0, total)
        .toInt();
    final pct = total == 0 ? 0.0 : (used / total).clamp(0.0, 1.0).toDouble();
    return (used: used, total: total, pct: pct);
  }

  // ── Model sheet ──
  void _showModelSheet(BuildContext context) {
    Haptics.selectionClick();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: isDark ? const Color(0xFF1B211D) : Colors.white,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 12),
          child: Obx(() {
            final info = _modelInfo(ctx);
            final usage = _contextUsage();
            final text = isDark ? Colors.white : const Color(0xFF1A1F1C);
            final muted = Theme.of(ctx).hintColor;
            final warn = (usage?.pct ?? 0) >= 0.75;
            final agent = Get.isRegistered<AgentService>()
                ? Get.find<AgentService>()
                : null;
            final models = Get.find<ModelController>();
            final quickModels = models.quickSwitchModels;
            final inf = Get.find<InferenceService>();
            final settings = Get.find<SettingsController>();
            // The cloud picker needs the provider lists and key state;
            // absent only in tests that do not register it — then the
            // sheet shows the local sections only, never a crash.
            final cloud = Get.isRegistered<CloudModelController>()
                ? Get.find<CloudModelController>()
                : null;
            // Scrollable so the lower sections ("Phone tools" and the
            // brain-mode chips) stay reachable when the content is
            // taller than the viewport: a plain Column overflows
            // instead ("BOTTOM OVERFLOWED BY 161 PIXELS" on the phone).
            return SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      decoration: BoxDecoration(
                          color: _sep(ctx).withValues(alpha: 0.3),
                          borderRadius: BorderRadius.circular(2)),
                    ),
                  ),
                  SizedBox(height: 18),
                  Text('ui_model'.loc,
                      style: GoogleFonts.inter(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: muted)),
                  const SizedBox(height: 6),
                  Text(info.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.inter(
                          fontSize: 18,
                          fontWeight: FontWeight.w600,
                          letterSpacing: -0.3,
                          color: text)),
                  const SizedBox(height: 4),
                  Row(children: [
                    Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                            shape: BoxShape.circle, color: info.dot)),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(info.meta,
                          style: GoogleFonts.inter(fontSize: 13, color: muted)),
                    ),
                  ]),
                  if (usage != null) ...[
                    SizedBox(height: 22),
                    Row(children: [
                      Expanded(
                        child: Text('ui_context'.loc,
                            style: GoogleFonts.inter(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: muted)),
                      ),
                      Text(
                          '${_fmtK(usage.used)} / ${_fmtK(usage.total)} tokens',
                          style: GoogleFonts.inter(
                              fontSize: 13,
                              color: warn ? const Color(0xFFC77400) : muted,
                              fontFeatures: const [
                                FontFeature.tabularFigures()
                              ])),
                    ]),
                    const SizedBox(height: 8),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(3),
                      child: LinearProgressIndicator(
                        value: usage.pct,
                        minHeight: 5,
                        backgroundColor: isDark
                            ? Colors.white.withValues(alpha: 0.08)
                            : Colors.black.withValues(alpha: 0.06),
                        color: warn ? Color(0xFFC77400) : _accent(ctx),
                      ),
                    ),
                    if (warn) ...[
                      SizedBox(height: 8),
                      Text('ui_almost_full_start_a_new_chat_for_best_results'.loc,
                          style:
                              GoogleFonts.inter(fontSize: 12.5, color: muted)),
                    ],
                  ],
                  if (quickModels.isNotEmpty) ...[
                    SizedBox(height: 22),
                    Text('ui_local_models'.loc,
                        style: GoogleFonts.inter(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: muted)),
                    const SizedBox(height: 6),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 216),
                      child: ListView.builder(
                        shrinkWrap: true,
                        itemCount: quickModels.length,
                        itemBuilder: (context, index) {
                          final m = quickModels[index];
                          // "Current" means selected, not merely loaded:
                          // a loaded local model while inference runs on
                          // the cloud stays tappable, so one tap brings
                          // the brain and the model back together.
                          final isCurrent =
                              m.filename == inf.loadedModelName.value &&
                                  settings.inferenceMode.value == 'local';
                          final isLoadingThis =
                              m.filename == inf.loadingModelName.value;
                          return InkWell(
                            borderRadius: BorderRadius.circular(10),
                            onTap: isCurrent || isLoadingThis
                                ? null
                                : () {
                                    Navigator.pop(ctx);
                                    // One tap switches everything: the
                                    // local model loads and the brain
                                    // follows it when it was Cloud.
                                    // Without an agent (tests), the old
                                    // behaviour — load only — applies.
                                    if (agent != null) {
                                      agent.pickChatModel(
                                          localFilename: m.filename);
                                    } else {
                                      models.switchModel(m.filename);
                                    }
                                  },
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                  vertical: 9, horizontal: 4),
                              child: Row(children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(_prettyModelName(m.filename),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: GoogleFonts.inter(
                                              fontSize: 14,
                                              fontWeight: isCurrent
                                                  ? FontWeight.w600
                                                  : FontWeight.w400,
                                              color: text)),
                                      Text(models.modelSizeLabel(m),
                                          style: GoogleFonts.inter(
                                              fontSize: 12, color: muted)),
                                    ],
                                  ),
                                ),
                                if (isLoadingThis)
                                  SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: _accent(ctx),
                                    ),
                                  )
                                else if (isCurrent)
                                  Icon(Icons.check_rounded,
                                      size: 18, color: _accent(ctx)),
                              ]),
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                  // ── Cloud models: one tap picks the provider + the
                  // model and switches the brain to Cloud with it, so
                  // the picked model is the one that answers. A
                  // provider without a saved key shows its models
                  // greyed out; tapping one opens the Models tab,
                  // where the key is added — never a silent failure.
                  if (cloud != null) ...[
                    SizedBox(height: 22),
                    Text('ui_cloud_models'.loc,
                        style: GoogleFonts.inter(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: muted)),
                    for (final providerId
                        in AgentService.cloudPickerProviders) ...[
                      Builder(builder: (context) {
                        final provider = cloud.providers
                            .firstWhereOrNull((p) => p.id == providerId);
                        if (provider == null) {
                          return const SizedBox.shrink();
                        }
                        final configured =
                            cloud.isConfigured(providerId);
                        final active = cloud.activeModelFor(providerId);
                        final shown = <String>[
                          if (active.isNotEmpty &&
                              !CloudModelController.defaultModelsFor(
                                      providerId)
                                  .contains(active))
                            active,
                          ...CloudModelController.defaultModelsFor(
                              providerId),
                        ];
                        return Column(
                          crossAxisAlignment:
                              CrossAxisAlignment.stretch,
                          children: [
                            const SizedBox(height: 10),
                            Row(children: [
                              Expanded(
                                child: Text(provider.name,
                                    style: GoogleFonts.inter(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600,
                                        color: text)),
                              ),
                              Text(
                                  configured ? 'Connected' : 'Needs key',
                                  style: GoogleFonts.inter(
                                      fontSize: 12,
                                      color: configured
                                          ? Color(0xFF2F8F5B)
                                          : Color(0xFFC77400))),
                            ]),
                            if (!configured) ...[
                              SizedBox(height: 2),
                              Text(
                                  'ui_add_a_key_in_models_to_use_these_models'.loc,
                                  style: GoogleFonts.inter(
                                      fontSize: 12, color: muted)),
                            ],
                            for (final modelId in shown)
                              _cloudModelRow(
                                ctx: ctx,
                                text: text,
                                muted: muted,
                                modelId: modelId,
                                configured: configured,
                                isCurrent: configured &&
                                    settings.cloudProvider.value ==
                                        providerId &&
                                    active == modelId &&
                                    settings.inferenceMode.value ==
                                        'cloud',
                                onTap: () {
                                  Navigator.pop(ctx);
                                  if (!configured) {
                                    // Keys live in the Models tab
                                    // (provider card → Add API key).
                                    Get.find<HomeController>()
                                        .changeTab(1);
                                    return;
                                  }
                                  agent?.pickChatModel(
                                    cloudProvider: providerId,
                                    cloudModel: modelId,
                                  );
                                },
                              ),
                          ],
                        );
                      }),
                    ],
                  ],
                  // ── All: every model in one list — locals first,
                  // then cloud grouped by provider — for when he just
                  // wants to pick from everything.
                  if (quickModels.isNotEmpty || cloud != null) ...[
                    SizedBox(height: 22),
                    Text('ui_all'.loc,
                        style: GoogleFonts.inter(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: muted)),
                    const SizedBox(height: 6),
                    // A plain Column, not a capped ListView: the list
                    // is short and fixed (downloaded + 9 cloud
                    // defaults), so every row is built and the sheet's
                    // own scroll view does the scrolling — no nested
                    // list scrolling inside the sheet.
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final m in quickModels)
                          _pickerRow(
                            ctx: ctx,
                            text: text,
                            muted: muted,
                            title: _prettyModelName(m.filename),
                            subtitle:
                                '${models.modelSizeLabel(m)} · On device',
                            isCurrent: m.filename ==
                                    inf.loadedModelName.value &&
                                settings.inferenceMode.value == 'local',
                            isLoading: m.filename ==
                                inf.loadingModelName.value,
                            onTap: () {
                              Navigator.pop(ctx);
                              if (agent != null) {
                                agent.pickChatModel(
                                    localFilename: m.filename);
                              } else {
                                models.switchModel(m.filename);
                              }
                            },
                          ),
                          if (cloud != null)
                            for (final providerId in AgentService
                                .cloudPickerProviders) ...[
                              Builder(builder: (context) {
                                final provider = cloud.providers
                                    .firstWhereOrNull(
                                        (p) => p.id == providerId);
                                if (provider == null) {
                                  return const SizedBox.shrink();
                                }
                                final configured =
                                    cloud.isConfigured(providerId);
                                final active =
                                    cloud.activeModelFor(providerId);
                                final shown = <String>[
                                  if (active.isNotEmpty &&
                                      !CloudModelController
                                              .defaultModelsFor(providerId)
                                          .contains(active))
                                    active,
                                  ...CloudModelController
                                      .defaultModelsFor(providerId),
                                ];
                                return Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    for (final modelId in shown)
                                      _pickerRow(
                                        ctx: ctx,
                                        text: text,
                                        muted: muted,
                                        title: modelId,
                                        subtitle:
                                            'Cloud · ${provider.name}',
                                        isCurrent: configured &&
                                            settings.cloudProvider.value ==
                                                providerId &&
                                            active == modelId &&
                                            settings.inferenceMode.value ==
                                                'cloud',
                                        isLoading: false,
                                        enabled: configured,
                                        onTap: () {
                                          Navigator.pop(ctx);
                                          if (!configured) {
                                            Get.find<HomeController>()
                                                .changeTab(1);
                                            return;
                                          }
                                          agent?.pickChatModel(
                                            cloudProvider: providerId,
                                            cloudModel: modelId,
                                          );
                                        },
                                      ),
                                  ],
                                );
                              }),
                            ],
                        ],
                      ),
                  ],
                  SizedBox(height: 24),
                  Row(children: [
                    Expanded(
                      child: TonalButton.neutral(ctx, label: 'ui_all_models'.loc,
                          onTap: () {
                        Navigator.pop(ctx);
                        Get.find<HomeController>().changeTab(1);
                      }),
                    ),
                    if (info.canUnload) ...[
                      SizedBox(width: 10),
                      Expanded(
                        child: TonalButton.destructive(ctx, label: 'ui_unload'.loc,
                            onTap: () async {
                          Navigator.pop(ctx);
                          // One tap used to drop both loaded models with no
                          // undo (test #12) — ask first, on the page's
                          // context, after this sheet is gone.
                          final confirmed = await confirmSheet(
                            context,
                            title: 'Unload ${info.name}?',
                            message:
                                'Chat and image generation stop until you load a model again.',
                            confirmLabel: 'Unload',
                            destructive: true,
                          );
                          if (confirmed) {
                            Get.find<ModelController>()
                                .unloadModel(source: 'chat-sheet');
                          }
                        }),
                      ),
                    ],
                  ]),
                  SizedBox(height: 24),
                  Text('ui_phone_tools'.loc,
                      style: GoogleFonts.inter(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: muted)),
                  SizedBox(height: 6),
                  Text(
                      'ui_let_the_chat_model_tap_the_screen_and_use_wirele'.loc,
                      style: GoogleFonts.inter(fontSize: 12.5, color: muted)),
                  SizedBox(height: 8),
                  Row(children: [
                    Expanded(
                      child: Text('ui_phone_tools'.loc,
                          style: GoogleFonts.inter(fontSize: 14, color: text)),
                    ),
                    Switch(
                      value: agent?.toolsEnabled.value ?? false,
                      onChanged: agent == null
                          ? null
                          : (v) => agent.setToolsEnabled(v),
                    ),
                  ]),
                  const SizedBox(height: 4),
                  Row(children: [
                    for (final entry in const [
                      ('both', 'Both'),
                      ('local', 'Local'),
                      ('cloud', 'Cloud'),
                    ])
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(
                          label: Text(entry.$2),
                          selected: agent?.brainMode.value == entry.$1,
                          onSelected: agent == null
                              ? null
                              : (_) => agent.setBrainMode(entry.$1),
                        ),
                      ),
                  ]),
                ],
              ),
            );
          }),
        ),
      ),
    );
  }

  // ── Files sheet ──
  /// Every file the agent shared into this chat, newest first.
  /// Markers only: a file written in the guest but never shared is
  /// not "of the chat". Scrollable like the model sheet (a plain
  /// Column overflows once the cards exceed the viewport).
  /// Phase 4: pick the space for this chat. Switching on a chat with
  /// history starts a new chat (handled by the controller), so this sheet
  /// only needs to show the list and hand the id over.
  void _showSpaceSheet(BuildContext context) {
    Haptics.selectionClick();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final muted = Theme.of(context).hintColor;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: isDark ? const Color(0xFF1B211D) : Colors.white,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 12),
          child: Obx(() {
            final activeId = controller.activeSpaceId.value;
            final spaces = controller.spaces;
            final text = isDark ? Colors.white : const Color(0xFF1A1F1C);
            final blue = _accent(ctx);
            final hint = Theme.of(ctx).hintColor;
            return SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      decoration: BoxDecoration(
                          color: _sep(ctx).withValues(alpha: 0.3),
                          borderRadius: BorderRadius.circular(2)),
                    ),
                  ),
                  SizedBox(height: 18),
                  Text('ui_space'.loc,
                      style: GoogleFonts.inter(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: muted)),
                  SizedBox(height: 6),
                  Text('ui_rules_tools_and_memory_for_this_chat'.loc,
                      style: GoogleFonts.inter(fontSize: 13, color: hint)),
                  const SizedBox(height: 10),
                  for (final space in spaces)
                    InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () {
                        Haptics.selectionClick();
                        controller.setActiveSpace(space.id);
                        Navigator.of(ctx).pop();
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 4, vertical: 10),
                        child: Row(children: [
                          Icon(_spaceIcon(space.kind),
                              size: 20,
                              color: space.id == activeId ? blue : hint),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(children: [
                                    Flexible(
                                      child: Text(space.name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: GoogleFonts.inter(
                                              fontSize: 15,
                                              fontWeight: FontWeight.w600,
                                              color: text)),
                                    ),
                                    if (space.cloud ==
                                        SpaceCloudPolicy.localOnly) ...[
                                      SizedBox(width: 6),
                                      Icon(Icons.lock_outline_rounded,
                                          size: 13, color: hint),
                                    ],
                                  ]),
                                  const SizedBox(height: 2),
                                  Text(space.description,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: GoogleFonts.inter(
                                          fontSize: 12.5, color: hint)),
                                ]),
                          ),
                          SizedBox(width: 8),
                          if (space.id == activeId)
                            Icon(Icons.check_circle_rounded,
                                size: 20, color: blue),
                        ]),
                      ),
                    ),
                  SizedBox(height: 6),
                  Text(
                      'ui_switching_space_on_a_chat_with_history_starts_a'.loc +
                      'new chat.',
                      style: GoogleFonts.inter(fontSize: 11.5, color: hint)),
                ],
              ),
            );
          }),
        ),
      ),
    );
  }

  /// Bots: pick the bot for this chat. Switching on a chat with
  /// history starts a new chat (handled by the controller), so this sheet
  /// only needs to show the list and hand the id over. Unlike the
  /// space sheet, this one is always available — bots are on by
  /// default and there is no off state.
  void _showBotSheet(BuildContext context) {
    Haptics.selectionClick();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final muted = Theme.of(context).hintColor;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: isDark ? const Color(0xFF1B211D) : Colors.white,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 12),
          child: Obx(() {
            final activeId = controller.activeBotId.value;
            final bots = controller.bots;
            // The tool bundles behind each bot's chips. Guarded: the picker
            // never runs without HiveService in the app, but a test
            // pumping ChatView alone must not crash on the lookup.
            final toolBundles = Get.isRegistered<HiveService>()
                ? Get.find<HiveService>().getToolBundles()
                : const <ToolBundle>[];
            final text = isDark ? Colors.white : const Color(0xFF1A1F1C);
            final blue = _accent(ctx);
            final hint = Theme.of(ctx).hintColor;
            return SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      decoration: BoxDecoration(
                          color: _sep(ctx).withValues(alpha: 0.3),
                          borderRadius: BorderRadius.circular(2)),
                    ),
                  ),
                  SizedBox(height: 18),
                  Text('ui_bot'.loc,
                      style: GoogleFonts.inter(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: muted)),
                  SizedBox(height: 6),
                  Text('ui_who_you_talk_to_in_this_chat'.loc,
                      style: GoogleFonts.inter(fontSize: 13, color: hint)),
                  const SizedBox(height: 10),
                  for (final bot in bots)
                    InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () {
                        Haptics.selectionClick();
                        controller.setActiveBot(bot.id);
                        Navigator.of(ctx).pop();
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 4, vertical: 10),
                        child: Row(children: [
                          bot.isBuiltIn
                              ? Icon(_botIcon(bot.icon),
                                  size: 20,
                                  color: bot.id == activeId &&
                                          !controller.isOpencodeDirect
                                      ? blue
                                      : hint)
                              : _BotLetterAvatar(bot.name,
                                  active: bot.id == activeId),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(children: [
                                    Flexible(
                                      child: Text(bot.name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: GoogleFonts.inter(
                                              fontSize: 15,
                                              fontWeight: FontWeight.w600,
                                              color: text)),
                                    ),
                                    if (!bot.isBuiltIn) ...[
                                      const SizedBox(width: 6),
                                      const _CustomBadge(),
                                    ],
                                  ]),
                                  const SizedBox(height: 2),
                                  Text(bot.description,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: GoogleFonts.inter(
                                          fontSize: 12.5, color: hint)),
                                  const SizedBox(height: 6),
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 4,
                                    children: [
                                      for (final label
                                          in bot.toolBundleLabels(toolBundles))
                                        _ToolBundleChip(label),
                                    ],
                                  ),
                                ]),
                          ),
                          const SizedBox(width: 8),
                          if (bot.id == activeId &&
                              !controller.isOpencodeDirect)
                            Icon(Icons.check_circle_rounded,
                                size: 20, color: blue),
                        ]),
                      ),
                    ),
                  InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: () {
                      Haptics.selectionClick();
                      controller.setChatMode('opencode');
                      Navigator.of(ctx).pop();
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 4, vertical: 10),
                      child: Row(children: [
                        Icon(Icons.terminal_rounded,
                            size: 20,
                            color: controller.isOpencodeDirect
                                ? blue
                                : hint),
                        SizedBox(width: 12),
                        Expanded(
                          child: Column(
                              crossAxisAlignment:
                                  CrossAxisAlignment.start,
                              children: [
                                Text('ui_direct_opencode'.loc,
                                    style: GoogleFonts.inter(
                                        fontSize: 15,
                                        fontWeight: FontWeight.w600,
                                        color: text)),
                                SizedBox(height: 2),
                                Text(
                                    'ui_you_talk_to_opencode_directly_without'.loc +
                                    'الموديل المحلي وبدون متصفح',
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: GoogleFonts.inter(
                                        fontSize: 12.5, color: hint)),
                              ]),
                        ),
                        const SizedBox(width: 8),
                        if (controller.isOpencodeDirect)
                          Icon(Icons.check_circle_rounded,
                              size: 20, color: blue),
                      ]),
                    ),
                  ),
                  InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: () async {
                      Haptics.selectionClick();
                      Navigator.of(ctx).pop();
                      final id = await showCreateBotSheet(context);
                      if (id != null) controller.setActiveBot(id);
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 4, vertical: 10),
                      child: Row(children: [
                        Icon(Icons.add_rounded, size: 20, color: blue),
                        SizedBox(width: 12),
                        Expanded(
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('ui_create_bot'.loc,
                                    style: GoogleFonts.inter(
                                        fontSize: 15,
                                        fontWeight: FontWeight.w600,
                                        color: text)),
                                SizedBox(height: 2),
                                Text(
                                    'ui_name_instructions_and_tools_for_a_new_bot'.loc,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: GoogleFonts.inter(
                                        fontSize: 12.5, color: hint)),
                              ]),
                        ),
                      ]),
                    ),
                  ),
                  SizedBox(height: 6),
                  Text(
                      'ui_switching_bot_on_a_chat_with_history_starts_a'.loc +
                      'new chat.',
                      style: GoogleFonts.inter(fontSize: 11.5, color: hint)),
                ],
              ),
            );
          }),
        ),
      ),
    );
  }

  void _showFilesSheet(BuildContext context) {
    Haptics.selectionClick();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final files = collectChatFiles(
        controller.messages.map((m) => m.content).toList());
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: isDark ? const Color(0xFF1B211D) : Colors.white,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 12),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                        color: _sep(ctx).withValues(alpha: 0.3),
                        borderRadius: BorderRadius.circular(2)),
                  ),
                ),
                const SizedBox(height: 18),
                Text('Files (${files.length})',
                    style: GoogleFonts.inter(
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                        letterSpacing: -0.3,
                        color: isDark ? Colors.white : Color(0xFF1A1F1C))),
                SizedBox(height: 12),
                if (files.isEmpty)
                  Text(
                      'ui_no_files_in_this_chat_yet_ask_the_agent_to_share'.loc,
                      style: GoogleFonts.inter(
                          fontSize: 14, color: Theme.of(ctx).hintColor))
                else
                  for (final file in files) SharedFileCard(file: file),
                const SizedBox(height: 12),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// One cloud-model row inside its provider group in the 'Cloud
  /// models' section. A keyless provider's rows are greyed out and
  /// tapping one opens the Models tab (where the key is added);
  /// the current model shows a check and is not tappable.
  Widget _cloudModelRow({
    required BuildContext ctx,
    required Color text,
    required Color muted,
    required String modelId,
    required bool configured,
    required bool isCurrent,
    required VoidCallback onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: isCurrent ? null : onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 4),
        child: Row(children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(modelId,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.inter(
                        fontSize: 14,
                        fontWeight:
                            isCurrent ? FontWeight.w600 : FontWeight.w400,
                        color: configured ? text : muted)),
                Text(
                    isCurrent
                        ? 'Active'
                        : (configured ? 'Cloud' : 'Needs key'),
                    style:
                        GoogleFonts.inter(fontSize: 12, color: muted)),
              ],
            ),
          ),
          if (isCurrent)
            Icon(Icons.check_rounded, size: 18, color: _accent(ctx)),
        ]),
      ),
    );
  }

  /// One row in the 'All' section: a local or a cloud model with a
  /// tag saying which kind it is. [enabled] only greys the title
  /// (a keyless cloud row still navigates to the Models tab on tap);
  /// the current or loading row is not tappable.
  Widget _pickerRow({
    required BuildContext ctx,
    required Color text,
    required Color muted,
    required String title,
    required String subtitle,
    required bool isCurrent,
    required bool isLoading,
    bool enabled = true,
    required VoidCallback onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: (isCurrent || isLoading) ? null : onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 4),
        child: Row(children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.inter(
                        fontSize: 14,
                        fontWeight:
                            isCurrent ? FontWeight.w600 : FontWeight.w400,
                        color: enabled ? text : muted)),
                Text(subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.inter(fontSize: 12, color: muted)),
              ],
            ),
          ),
          if (isLoading)
            SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: _accent(ctx),
              ),
            )
          else if (isCurrent)
            Icon(Icons.check_rounded, size: 18, color: _accent(ctx)),
        ]),
      ),
    );
  }

  // ── Model Loading ──
  Widget _modelLoadingBar(BuildContext context, bool isDark) {
    return Obx(() {
      final inf = Get.find<InferenceService>();
      if (!inf.isLoadingModel.value) return const SizedBox.shrink();
      final pct = (inf.modelLoadProgress.value * 100).round();
      return Padding(
        padding: EdgeInsets.fromLTRB(20, 8, 20, 8),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(
              child: Text('ui_loading_model'.loc,
                  style: GoogleFonts.inter(
                      fontSize: 12.5,
                      color: Theme.of(context).hintColor,
                      fontWeight: FontWeight.w500)),
            ),
            Text('$pct%',
                style: GoogleFonts.inter(
                    fontSize: 12.5,
                    color: Theme.of(context).hintColor,
                    fontFeatures: const [FontFeature.tabularFigures()])),
          ]),
          const SizedBox(height: 6),
          ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: LinearProgressIndicator(
                  value: inf.modelLoadProgress.value,
                  backgroundColor: _sep(context),
                  color: _accent(context),
                  minHeight: 3)),
        ]),
      );
    });
  }

  // ── Task run card (Phase 5) ──
  Widget _taskRunCard(BuildContext context) {
    if (!Get.isRegistered<AgentService>()) return const SizedBox.shrink();
    final agent = Get.find<AgentService>();
    return Obx(() {
      final run = agent.activeTaskRun.value;
      if (run == null) return const SizedBox.shrink();
      final steps = agent.taskRunSteps.toList();
      return TaskRunCard(run: run, steps: steps);
    });
  }

  // ── Empty State ──
  Widget _emptyState(BuildContext context, bool isDark) =>
      const HomeEmptyState();

  // ── Streaming Bubble ──
  Widget _streamBubble(BuildContext context, String text, bool isDark) {
    final attType = controller.streamingAttachmentType.value;
    final isImageGen = controller.imageGenTotal.value > 0;
    final clean = _cleanStream(text).trimLeft();
    final parts = splitThoughtTags(clean);
    final answer = parts.answer.trimLeft();
    final hasText = parts.hasThought || _hasPrintable(answer);

    // Matches ChatBubble's assistant layout: plain text on the
    // background, no bubble, so text does not jump when done.
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 10, 56, 4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (isImageGen)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: _ImageGenIndicator(
                        controller: controller, isDark: isDark),
                  )
                else if (!hasText)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child:
                        _typingHint(context, isDark, attachmentType: attType),
                  )
                else ...[
                  if (parts.hasThought)
                    ThoughtDisclosure(
                        thought: parts.thought,
                        isThinking: parts.isThinking,
                        styleSheet: _thoughtMd(context, isDark)),
                  if (_hasPrintable(answer))
                    Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                      Expanded(
                          child: MarkdownBody(
                              data: answer,
                              selectable: true,
                              styleSheet: _streamMd(context, isDark))),
                      _BlinkingCursor(color: Theme.of(context).hintColor),
                    ]),
                ],
              ]),
        if (hasText && !isImageGen)
          Obx(() {
            final inf = Get.find<InferenceService>();
            if (inf.tokensPerSecond.value <= 0) {
              return const SizedBox(height: 28);
            }
            return SizedBox(
              height: 28,
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                    '${inf.tokensPerSecond.value.toStringAsFixed(1)} tok/s',
                    style: GoogleFonts.inter(
                        fontSize: 12,
                        color:
                            Theme.of(context).hintColor.withValues(alpha: 0.8),
                        fontFeatures: const [FontFeature.tabularFigures()])),
              ),
            );
          }),
      ]),
    );
  }

  Widget _typingHint(BuildContext context, bool isDark,
      {String? attachmentType}) {
    final msg = attachmentType == 'image'
        ? 'Reading image…'
        : attachmentType == 'audio'
            ? 'Listening to audio…'
            : null;
    if (msg == null) return _TypingDots(isDark: isDark);
    return Row(mainAxisSize: MainAxisSize.min, children: [
      _TypingDots(isDark: isDark),
      const SizedBox(width: 10),
      Flexible(
          child: Text(msg,
              style: GoogleFonts.inter(
                  fontSize: 12,
                  color: Theme.of(context).hintColor,
                  fontWeight: FontWeight.w400))),
    ]);
  }

  /// The active space chip, extracted so the input bar can show the
  /// bot chip first and the space chip after it. Only called while
  /// spaces are enabled.
  Widget _spaceChip(BuildContext context, Color accent) {
    final space = controller.activeSpace;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _showSpaceSheet(context),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: accent.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(14),
          border:
              Border.all(color: accent.withValues(alpha: 0.22), width: 0.5),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(_spaceIcon(space.kind), size: 13, color: accent),
          SizedBox(width: 6),
          Text(space.name,
              style: GoogleFonts.inter(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: accent)),
          if (space.cloud == SpaceCloudPolicy.localOnly) ...[
            SizedBox(width: 5),
            Icon(Icons.lock_outline_rounded, size: 12, color: accent),
          ],
          const SizedBox(width: 2),
          Icon(Icons.expand_more_rounded, size: 14, color: accent),
        ]),
      ),
    );
  }

  // ── Input Bar ──
  Widget _inputBar(BuildContext context, bool isDark) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
      color: AppTokens.of(context).bg,
      child: SafeArea(
          top: false,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            // Native browser mini live view: while the agent browses,
            // the page itself sits above the composer with the
            // current step; expand opens the full browser, stop
            // hands control to the user. Collapses to nothing when
            // the agent is not browsing, so chat layout/keyboard are
            // untouched the rest of the time.
            BrowserMiniView(
                onExpand: () => Get.to(() => const BrowserView())),
            // Bots: the active bot — tap to switch. Always visible:
            // bots are on by default and General Bot is the default.
            // Phase 4: the active space — tap to switch. The chip names
            // the context the next reply runs in; Private also shows a
            // lock so its local-only rule is visible, not buried.
            // Slice 6: while spaces are off there is no space chip at
            // all, exactly as before spaces — the bot chip stays.
            Obx(() {
              final bot = controller.activeBot;
              final direct = controller.isOpencodeDirect;
              final accent = _accent(context);
              return Padding(
                padding: const EdgeInsets.fromLTRB(4, 0, 4, 6),
                child: Row(children: [
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => _showBotSheet(context),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: 0.10),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                            color: accent.withValues(alpha: 0.22),
                            width: 0.5),
                      ),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Icon(
                            direct
                                ? Icons.terminal_rounded
                                : _botIcon(bot.icon),
                            size: 13,
                            color: accent),
                        const SizedBox(width: 6),
                        Text(direct ? 'opencode مباشر' : bot.name,
                            style: GoogleFonts.inter(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: accent)),
                        const SizedBox(width: 2),
                        Icon(Icons.expand_more_rounded,
                            size: 14, color: accent),
                      ]),
                    ),
                  ),
                  if (controller.spacesEnabled) ...[
                    const SizedBox(width: 8),
                    _spaceChip(context, accent),
                  ],
                ]),
              );
            }),
            // Compound approval: a prepared message / dangerous
            // action waits here for موافق or إلغاء. Nothing has
            // been sent or executed yet.
            if (Get.isRegistered<AgentService>())
              Obx(() {
                final pending =
                    Get.find<AgentService>().pendingDestructive.value;
                if (pending == null) return const SizedBox.shrink();
                return ApprovalCard(
                  pending: pending,
                  onApprove: controller.approvePending,
                  onCancel: controller.cancelPending,
                );
              }),
            // Attachment preview
            Obx(() {
              final name = controller.selectedFileName.value;
              if (name == null) return const SizedBox.shrink();
              return Padding(
                  padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
                  child: AttachmentPreview(
                    fileName: name,
                    fileType: controller.selectedFileType.value,
                    fileSize: controller.selectedFileSize.value > 0
                        ? controller.selectedFileSize.value
                        : null,
                    imagePath: controller.selectedImagePath.value,
                    imageBase64: controller.selectedImageBase64.value,
                    onRemove: () {
                      controller.clearImage();
                      controller.clearFile();
                    },
                  ));
            }),
            // STT listening indicator
            Obx(() {
              if (!controller.isListening.value) return const SizedBox.shrink();
              return Padding(
                padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  decoration: BoxDecoration(
                    color: const Color(0xFFC93A2E).withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                        color: Color(0xFFC93A2E).withValues(alpha: 0.3)),
                  ),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    _PulsingDot(),
                    SizedBox(width: 8),
                    Text('ui_listening_tap_mic_to_stop'.loc,
                        style: GoogleFonts.inter(
                            fontSize: 12,
                            color: const Color(0xFFC93A2E),
                            fontWeight: FontWeight.w500)),
                  ]),
                ),
              );
            }),
            Obx(() {
              final settings = Get.find<SettingsController>();
              final localImage = Get.find<LocalImageService>();
              if (settings.inferenceMode.value != 'local' ||
                  !localImage.isModelLoaded.value) {
                return const SizedBox.shrink();
              }
              // Subscribe to every settings observable an edit can
              // change: effectiveGenerationSettings() reads Hive
              // (non-reactive), so without these reads the chip
              // kept showing the preset's 12 steps after the user
              // set 24 — generation used 24, the screen said 12
              // (device-proven 2026-12-13).
              settings.imageSteps.value;
              settings.imageGenWidth.value;
              settings.imageGenHeight.value;
              settings.imageGenCfg.value;
              settings.imageSampleMethod.value;
              settings.imageSchedule.value;
              settings.imageNegativePrompt.value;
              settings.imageGenPresetModel.value;
              settings.imageImproveNegativePrompt.value;
              settings.imageImprovePresetQuality.value;
              settings.imageImproveLargeDimensions.value;
              settings.imageImproveMoreSteps.value;
              // Revision bumps after an edit's Hive record lands:
              // without it this chip resolved from the previous
              // record and the stepper lagged one edit behind.
              settings.imageSettingsRevision.value;
              final generation = localImage.effectiveGenerationSettings();
              final steps = generation.steps;
              final sizeLabel = generation.sizeLabel;
              final backend = localImage.currentBackend.value;
              final backendLabel = backend == Backend.cpu
                  ? 'CPU'
                  : (backend == Backend.metal
                      ? 'APPLE NPU'
                      : backend.displayName.split(' ').first.toUpperCase());
              final accent = backend == Backend.cpu
                  ? const Color(0xFFC77400)
                  : const Color(0xFF2F8F5B);
              return Padding(
                padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: accent.withValues(alpha: 0.10),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                            color: accent.withValues(alpha: 0.24),
                            width: 0.5,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.auto_awesome_rounded,
                                size: 13, color: accent),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                'Image gen · $steps ${steps == 1 ? "step" : "steps"} · $sizeLabel · $backendLabel',
                                overflow: TextOverflow.ellipsis,
                                style: GoogleFonts.inter(
                                  fontSize: 11,
                                  color: accent,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      height: 30,
                      decoration: BoxDecoration(
                        color: isDark
                            ? Colors.white.withValues(alpha: 0.06)
                            : Colors.black.withValues(alpha: 0.04),
                        borderRadius: BorderRadius.circular(15),
                        border: Border.all(color: _sep(context), width: 0.5),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _StepButton(
                            icon: Icons.remove_rounded,
                            enabled: steps > 1,
                            onTap: () => settings.applyImageGenerationPreset(
                              generation.copyWith(steps: steps - 1),
                              modelName: localImage.loadedModelName.value,
                              userEdit: true,
                            ),
                          ),
                          Text(
                            steps.toString(),
                            style: GoogleFonts.inter(
                              fontSize: 12,
                              color: isDark ? Colors.white : Colors.black,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          _StepButton(
                            icon: Icons.add_rounded,
                            enabled: steps < AppConstants.maxImageSteps,
                            onTap: () => settings.applyImageGenerationPreset(
                              generation.copyWith(steps: steps + 1),
                              modelName: localImage.loadedModelName.value,
                              userEdit: true,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              );
            }),
            Obx(() {
              if (controller.lastBatchImagesBase64.isEmpty) {
                return const SizedBox.shrink();
              }
              return Container(
                margin: const EdgeInsets.fromLTRB(4, 0, 4, 8),
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: const Color(0xFF2F8F5B).withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                      color: const Color(0xFF2F8F5B).withValues(alpha: 0.3)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.check_circle_rounded,
                        size: 18, color: Color(0xFF2F8F5B)),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Batch complete! (${controller.lastBatchImagesBase64.length} images)',
                        style: GoogleFonts.inter(
                            fontWeight: FontWeight.w600,
                            fontSize: 13,
                            color: AppTokens.of(context).text),
                      ),
                    ),
                    TextButton(
                      onPressed: () => controller.lastBatchImagesBase64.clear(),
                      style: TextButton.styleFrom(
                        padding: EdgeInsets.symmetric(horizontal: 12),
                        minimumSize: Size(0, 32),
                        foregroundColor: Theme.of(context).hintColor,
                      ),
                      child: Text('ui_dismiss'.loc),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.icon(
                      onPressed: () => controller.downloadLastBatch(),
                      style: FilledButton.styleFrom(
                        backgroundColor: Color(0xFF2F8F5B),
                        padding: EdgeInsets.symmetric(horizontal: 16),
                        minimumSize: Size(0, 32),
                      ),
                      icon: Icon(Icons.download_rounded, size: 16),
                      label: Text('ui_save_all'.loc),
                    ),
                  ],
                ),
              );
            }),
            Obx(() {
              if (controller.batchPrompts.isEmpty) {
                return const SizedBox.shrink();
              }
              return Container(
                margin: const EdgeInsets.fromLTRB(4, 0, 4, 8),
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: _accent(context).withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                      color: _accent(context).withValues(alpha: 0.3)),
                ),
                child: Row(
                  children: [
                    Icon(Icons.layers_rounded,
                        size: 18, color: _accent(context)),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '${controller.batchPrompts.length}/20 batch prompts',
                        style: GoogleFonts.inter(
                            fontWeight: FontWeight.w600,
                            fontSize: 13,
                            color: AppTokens.of(context).text),
                      ),
                    ),
                    TextButton(
                      onPressed: () => controller.batchPrompts.clear(),
                      style: TextButton.styleFrom(
                        padding: EdgeInsets.symmetric(horizontal: 12),
                        minimumSize: Size(0, 32),
                        foregroundColor: AppTokens.of(context).red,
                      ),
                      child: Text('ui_clear'.loc),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      onPressed: controller.isLoading.value
                          ? null
                          : () => controller.generateBatch(),
                      style: FilledButton.styleFrom(
                        backgroundColor: _accent(context),
                        padding: EdgeInsets.symmetric(horizontal: 16),
                        minimumSize: Size(0, 32),
                      ),
                      child: Text('ui_start_batch'.loc),
                    ),
                  ],
                ),
              );
            }),
            // Composer: one rounded surface holding the field and its actions.
            Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: AppTokens.of(context).surface,
                  borderRadius: BorderRadius.circular(32),
                  border: Border.all(
                      color: AppTokens.of(context).hairline, width: 0.5),
                  boxShadow: isDark
                      ? null
                      : [
                          BoxShadow(
                              color: AppTokens.of(context).shadow,
                              blurRadius: 26,
                              offset: const Offset(0, 10)),
                        ],
                ),
                child:
                    Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  // Attach button (image + file) — shown for cloud & local vision
                  Obx(() {
                    final s = Get.find<SettingsController>();
                    final inf = Get.find<InferenceService>();
                    final isCloud = s.inferenceMode.value == 'cloud';
                    // LiteRT vision models or GGUF models with a vision
                    // projector can take photos.
                    final isLocalVision = s.inferenceMode.value == 'local' &&
                        inf.isVisionLoaded.value;
                    // Audio files only work with cloud and LiteRT models.
                    final audioOk = isCloud ||
                        (isLocalVision &&
                            inf.loadedModelRuntime.value == 'litert');
                    // Any local text model can read documents: their text is
                    // extracted and inlined into the prompt.
                    final isLocalText = s.inferenceMode.value == 'local' &&
                        inf.isModelLoaded.value;
                    if (!isCloud && !isLocalText) {
                      return const SizedBox.shrink();
                    }
                    final mediaOk = isCloud || isLocalVision;
                    return _AttachButton(
                      isDark: isDark,
                      isCloud: isCloud,
                      allowMedia: mediaOk,
                      onCamera: () =>
                          controller.pickImage(source: ImageSource.camera),
                      onImage: controller.pickImage,
                      onFile: () =>
                          controller.pickFile(documentsOnly: !audioOk),
                      context: context,
                    );
                  }),
                  // Text field
                  // Same 40px base height as the buttons so a single line sits
                  // centred; taller multi-line input keeps buttons at the bottom.
                  Expanded(child: Obx(() {
                    // Local mode with nothing loaded: the field is disabled
                    // and tapping it goes to Models. Cloud mode is unaffected.
                    final noModel = _localModelMissing();
                    final loadingModel =
                        Get.find<InferenceService>().isLoadingModel.value ||
                            Get.find<LocalImageService>().isLoadingModel.value;
                    return GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: noModel && !loadingModel
                            ? () => Get.find<HomeController>().changeTab(1)
                            : null,
                        child: Container(
                          constraints: const BoxConstraints(minHeight: 40),
                          alignment: Alignment.centerLeft,
                          child: TextField(
                            enabled: !noModel,
                            controller: controller.textController,
                            focusNode: controller.inputFocus,
                            textCapitalization: TextCapitalization.sentences,
                            onChanged: (v) => controller.inputText.value = v,
                            maxLines: 5,
                            minLines: 1,
                            style: GoogleFonts.inter(
                                fontSize: 15,
                                color: AppTokens.of(context).text),
                            decoration: InputDecoration(
                              hintText: !noModel
                                  ? 'Ask anything'
                                  : loadingModel
                                      ? 'Loading model…'
                                      : 'Load a model to start chatting',
                              hintStyle: GoogleFonts.inter(
                                  fontSize: 15,
                                  color: Theme.of(context).hintColor),
                              border: InputBorder.none,
                              enabledBorder: InputBorder.none,
                              focusedBorder: InputBorder.none,
                              disabledBorder: InputBorder.none,
                              contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 12, vertical: 8),
                              isDense: true,
                              filled: false,
                            ),
                            onSubmitted: (_) => controller.sendMessage(),
                          ),
                        ));
                  })),
                  const SizedBox(width: 6),
                  // Batch add button
                  Obx(() {
                    final settings = Get.find<SettingsController>();
                    final localImage = Get.find<LocalImageService>();
                    if (settings.inferenceMode.value == 'local' &&
                        localImage.isModelLoaded.value &&
                        localImage.currentBackend.value == Backend.metal) {
                      return Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: GestureDetector(
                          onLongPress: () {
                            // Testing mode: Populate batch with 15 fresh alternative prompts
                            final testPrompts = [
                              "Portrait of a goth girl with dark makeup, realistic photography, 8k",
                              "Realistic photo of an elf girl in a forest, cinematic lighting",
                              "A fluffy orange cat sleeping on a sunny couch, photorealistic",
                              "A handsome man in a sharp suit, realistic portrait, studio lighting",
                              "A futuristic city street at night, realistic photography",
                              "A beautiful young woman with freckles, natural sunlight",
                              "A majestic lion resting in the savanna, highly detailed",
                              "An old man with a weathered face, realistic portrait, high detail",
                              "A delicious looking cup of coffee on a wooden table, macro photography",
                              "A medieval knight holding a sword, realistic cinematic lighting",
                              "A golden retriever playing fetch, sharp focus, photography",
                              "A realistic cyberpunk character with neon reflections",
                              "A vintage muscle car driving down a desert highway, photorealistic",
                              "A serene mountain lake at sunrise, realistic landscape photography",
                              "A close-up of a beautiful eye with detailed iris, macro shot"
                            ];
                            // Shuffle them before adding
                            testPrompts.shuffle();
                            controller.batchPrompts.clear();
                            controller.batchPrompts.addAll(testPrompts);
                            showToast('Test mode',
                                'Added 15 test prompts to the batch.',
                                tone: ToastTone.success);
                          },
                          onTap: () async {
                            final text = controller.textController.text.trim();
                            if (text.isEmpty) return;
                            if (controller.batchPrompts.length >= 20) {
                              showToast('Batch limit',
                                  'You can add up to 20 prompts per batch.',
                                  tone: ToastTone.warning);
                              return;
                            }
                            if (!controller.batchModeAccepted.value) {
                              final accepted = await confirmSheet(
                                context,
                                title: 'ui_batch_generation'.loc,
                                message:
                                    'Generating multiple images back-to-back is demanding. Your device may get warm and use more battery.',
                                confirmLabel: 'Continue',
                              );
                              if (!accepted) return;
                              controller.acceptBatchMode();
                            }
                            controller.batchPrompts.add(text);
                            controller.textController.clear();
                            controller.inputText.value = '';
                          },
                          child: Container(
                            // 3px margins → 40px row height, matching the field.
                            margin: const EdgeInsets.symmetric(vertical: 3),
                            width: 34,
                            height: 34,
                            decoration: BoxDecoration(
                              color:
                                  _accent(context).withValues(alpha: 0.15),
                              shape: BoxShape.circle,
                            ),
                            child: Icon(Icons.add_rounded,
                                size: 22, color: _accent(context)),
                          ),
                        ),
                      );
                    }
                    return const SizedBox.shrink();
                  }),
                  // Unified mic / send / stop button
                  Obx(() {
                    final loading = controller.isLoading.value;
                    final listening = controller.isListening.value;
                    final noModel = _localModelMissing();
                    final hasContent = controller.inputText.value.isNotEmpty ||
                        controller.selectedFileName.value != null ||
                        controller.selectedImagePath.value != null;

                    // Determine state
                    final Color bgColor;
                    final IconData iconData;
                    final VoidCallback? onTap;

                    if (loading) {
                      // AI generating → solid neutral stop
                      bgColor = AppTokens.of(context).text;
                      iconData = Icons.stop_rounded;
                      onTap = controller.stopGenerating;
                    } else if (listening) {
                      // STT active → red stop
                      bgColor = const Color(0xFFC93A2E);
                      iconData = Icons.stop_rounded;
                      onTap = controller.toggleListening;
                    } else if (noModel) {
                      // Nothing to talk to: inert, faded mic
                      bgColor = Colors.transparent;
                      iconData = Icons.mic_none_rounded;
                      onTap = null;
                    } else if (hasContent) {
                      // Has text or attachment → green send
                      bgColor = _accent(context);
                      iconData = Icons.arrow_upward_rounded;
                      onTap = controller.sendMessage;
                    } else {
                      // Empty → bare mic glyph
                      bgColor = Colors.transparent;
                      iconData = Icons.mic_none_rounded;
                      onTap = controller.toggleListening;
                    }

                    return GestureDetector(
                      onTap: onTap,
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 200),
                        curve: Curves.easeInOut,
                        margin: const EdgeInsets.symmetric(vertical: 1),
                        width: 38,
                        height: 38,
                        decoration: BoxDecoration(
                            color: bgColor, shape: BoxShape.circle),
                        child: AnimatedSwitcher(
                          duration: const Duration(milliseconds: 180),
                          transitionBuilder: (child, anim) =>
                              ScaleTransition(scale: anim, child: child),
                          child: Icon(iconData,
                              key: ValueKey(iconData),
                              color: loading
                                  ? AppTokens.of(context).bg
                                  : (listening || (hasContent && !noModel))
                                      ? Colors.white
                                      : Theme.of(context)
                                          .hintColor
                                          .withValues(alpha: noModel ? 0.4 : 1),
                              size: 20),
                        ),
                      ),
                    );
                  }),
                ])),
          ])),
    );
  }

  /// Local mode with no text or image model loaded (cloud never counts).
  bool _localModelMissing() {
    if (Get.find<SettingsController>().inferenceMode.value != 'local') {
      return false;
    }
    return !Get.find<InferenceService>().isModelLoaded.value &&
        !Get.find<LocalImageService>().isModelLoaded.value;
  }

  // ── Markdown styles ──
  MarkdownStyleSheet _streamMd(BuildContext c, bool isDark) =>
      ChatBubble.answerStyle(c);

  MarkdownStyleSheet _thoughtMd(BuildContext c, bool isDark) {
    final muted = Theme.of(c).hintColor;
    final base = GoogleFonts.inter(fontSize: 13, color: muted, height: 1.4);
    final codeBg = AppTokens.of(c).fill;
    return MarkdownStyleSheet.fromTheme(Theme.of(c)).copyWith(
        p: base,
        strong: base.copyWith(fontWeight: FontWeight.w600),
        em: base.copyWith(fontStyle: FontStyle.italic),
        listBullet: base,
        code: GoogleFonts.firaCode(
            fontSize: 11, color: muted, backgroundColor: codeBg),
        codeblockDecoration: BoxDecoration(
            color: codeBg, borderRadius: BorderRadius.circular(10)));
  }

  // ── Helpers ──
  String _cleanStream(String t) => t
      .replaceAll(
          RegExp(r'[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F-\u009F]'), '')
      .replaceAll(RegExp(r'[\u200B-\u200D\uFEFF]'), '')
      .replaceAll('\uFFFD', '')
      .replaceAll('<|endoftext|>', '')
      .replaceAll('<|im_end|>', '')
      .replaceAll('<|end|>', '');

  bool _hasPrintable(String t) {
    for (final r in t.runes) {
      if (r > 32 &&
          r != 0x7F &&
          r != 0x200B &&
          r != 0x200C &&
          r != 0x200D &&
          r != 0xFEFF &&
          r != 0xFFFD) {
        return true;
      }
    }
    return false;
  }

  String _fmtK(int v) => v >= 1000000
      ? '${(v / 1000000).toStringAsFixed(1)}M'
      : v >= 1000
          ? '${(v / 1000).toStringAsFixed(1)}K'
          : v.toString();
}

// ── Attach Button ──
class _AttachButton extends StatelessWidget {
  final bool isDark;
  final bool isCloud;

  /// Photos/camera need a vision-capable model; documents work everywhere.
  final bool allowMedia;
  final VoidCallback onCamera;
  final VoidCallback onImage;
  final VoidCallback onFile;
  final BuildContext context;

  const _AttachButton({
    required this.isDark,
    required this.isCloud,
    required this.allowMedia,
    required this.onCamera,
    required this.onImage,
    required this.onFile,
    required this.context,
  });

  @override
  Widget build(BuildContext buildContext) {
    return Padding(
      padding: const EdgeInsets.only(right: 2),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _showMenu(buildContext),
        child: SizedBox(
          width: 36,
          height: 40,
          child: Icon(Icons.add_rounded,
              color: Theme.of(buildContext)
                  .colorScheme
                  .onSurface
                  .withValues(alpha: 0.7),
              size: 24),
        ),
      ),
    );
  }

  /// Popover anchored above the + button, growing out of it.
  void _showMenu(BuildContext ctx) {
    Haptics.selectionClick();
    FocusManager.instance.primaryFocus?.unfocus();
    final box = ctx.findRenderObject() as RenderBox;
    final origin = box.localToGlobal(Offset.zero);
    final screen = MediaQuery.of(ctx).size;
    final dark = Theme.of(ctx).brightness == Brightness.dark;

    final items = [
      (
        icon: Icons.photo_camera_outlined,
        label: 'ui_camera'.loc,
        enabled: allowMedia,
        onTap: onCamera,
      ),
      (
        icon: Icons.photo_outlined,
        label: 'ui_photos'.loc,
        enabled: allowMedia,
        onTap: onImage,
      ),
      (
        icon: Icons.attach_file_rounded,
        label: 'ui_files'.loc,
        enabled: true,
        onTap: onFile,
      ),
    ];

    showGeneralDialog(
      context: ctx,
      barrierDismissible: true,
      barrierLabel: 'Close',
      barrierColor: Colors.black.withValues(alpha: dark ? 0.35 : 0.12),
      transitionDuration: const Duration(milliseconds: 200),
      pageBuilder: (dialogCtx, _, __) {
        final fg = dark ? Colors.white : const Color(0xFF1A1F1C);
        final muted = dark ? const Color(0xFFA9B0A4) : const Color(0xFF6B7268);
        return Stack(children: [
          Positioned(
            // Clamp inside the screen: in RTL the + button sits near
            // the right edge and origin.dx-6 pushed the 236dp menu
            // partly off-screen, so taps missed their item.
            left: (origin.dx - 6).clamp(8.0, screen.width - 244.0),
            bottom: screen.height - origin.dy + 10,
            child: Material(
              color: Colors.transparent,
              child: Container(
                width: 236,
                padding: const EdgeInsets.symmetric(vertical: 8),
                decoration: BoxDecoration(
                  color: dark ? const Color(0xFF242C26) : Colors.white,
                  borderRadius: BorderRadius.circular(28),
                  border: Border.all(
                      color: dark
                          ? Colors.white.withValues(alpha: 0.08)
                          : Colors.black.withValues(alpha: 0.06),
                      width: 0.5),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: dark ? 0.5 : 0.12),
                      blurRadius: 32,
                      offset: const Offset(0, 12),
                    ),
                  ],
                ),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  for (final it in items)
                    Opacity(
                      opacity: it.enabled ? 1 : 0.4,
                      child: InkWell(
                        onTap: it.enabled
                            ? () {
                                Navigator.pop(dialogCtx);
                                it.onTap();
                              }
                            : null,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 6),
                          child: Row(children: [
                            Container(
                              width: 44,
                              height: 44,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: dark
                                    ? Colors.white.withValues(alpha: 0.08)
                                    : Colors.black.withValues(alpha: 0.05),
                              ),
                              child: Icon(it.icon, size: 21, color: fg),
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(it.label,
                                        style: GoogleFonts.inter(
                                            fontSize: 16,
                                            fontWeight: FontWeight.w500,
                                            letterSpacing: -0.2,
                                            color: fg)),
                                    if (!it.enabled)
                                      Text('ui_needs_a_vision_model'.loc,
                                          style: GoogleFonts.inter(
                                              fontSize: 12, color: muted)),
                                  ]),
                            ),
                          ]),
                        ),
                      ),
                    ),
                ]),
              ),
            ),
          ),
        ]);
      },
      transitionBuilder: (_, anim, __, child) {
        final curved =
            CurvedAnimation(parent: anim, curve: Curves.easeOutCubic);
        return FadeTransition(
          opacity: curved,
          child: ScaleTransition(
            scale: Tween(begin: 0.92, end: 1.0).animate(curved),
            alignment: Alignment(-1 + 2 * (origin.dx / screen.width),
                -1 + 2 * (origin.dy / screen.height)),
            child: child,
          ),
        );
      },
    );
  }
}

class _PulsingDot extends StatefulWidget {
  const _PulsingDot();

  @override
  State<_PulsingDot> createState() => _PulsingDotState();
}

class _PulsingDotState extends State<_PulsingDot>
    with SingleTickerProviderStateMixin {
  late AnimationController _c;
  late Animation<double> _scale;

  @override
  void initState() {
    super.initState();
    _c = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 900))
      ..repeat(reverse: true);
    _scale = Tween<double>(begin: 0.7, end: 1.3)
        .animate(CurvedAnimation(parent: _c, curve: Curves.easeInOut));
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ScaleTransition(
      scale: _scale,
      child: Container(
        width: 8,
        height: 8,
        decoration: const BoxDecoration(
            color: Color(0xFFC93A2E), shape: BoxShape.circle),
      ),
    );
  }
}

class _StepButton extends StatelessWidget {
  final IconData icon;
  final bool enabled;
  final VoidCallback onTap;

  const _StepButton({
    required this.icon,
    required this.enabled,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final color = enabled
        ? _accent(context)
        : Theme.of(context).hintColor.withValues(alpha: 0.35);
    return GestureDetector(
      onTap: enabled ? onTap : null,
      behavior: HitTestBehavior.opaque,
      child: SizedBox(
        width: 30,
        height: 30,
        child: Icon(icon, size: 16, color: color),
      ),
    );
  }
}

// ── Image Generation Indicator ──
class _ImageGenIndicator extends StatefulWidget {
  final ChatController controller;
  final bool isDark;
  const _ImageGenIndicator({required this.controller, required this.isDark});

  @override
  State<_ImageGenIndicator> createState() => _ImageGenIndicatorState();
}

class _ImageGenIndicatorState extends State<_ImageGenIndicator>
    with SingleTickerProviderStateMixin {
  late AnimationController _c;
  late Timer _timer;
  int _elapsedSeconds = 0;

  @override
  void initState() {
    super.initState();
    _c = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1800),
    )..repeat();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      final start = widget.controller.imageGenStartTime.value;
      if (start != null) {
        setState(() {
          _elapsedSeconds = DateTime.now().difference(start).inSeconds;
        });
      }
    });
  }

  @override
  void dispose() {
    _timer.cancel();
    _c.dispose();
    super.dispose();
  }

  String _fmtEta(int seconds) {
    if (seconds <= 0) return '';
    if (seconds < 60) return '~$seconds s remaining';
    final m = seconds ~/ 60;
    final s = seconds % 60;
    return s > 0 ? '~$m m $s s remaining' : '~$m m remaining';
  }

  String _fmtElapsed(int seconds) {
    if (seconds < 60) return '${seconds}s';
    final m = seconds ~/ 60;
    final s = seconds % 60;
    return s > 0 ? '${m}m ${s}s' : '${m}m';
  }

  Widget _backendChip(BuildContext context) {
    final localImage = Get.find<LocalImageService>();
    final backend = localImage.currentBackend.value;
    final isCpu = backend == Backend.cpu;
    final color = isCpu
        ? const Color(0xFFC77400) // Orange for CPU
        : const Color(0xFF2F8F5B); // Green for GPU
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.3), width: 0.5),
      ),
      child: Text(
        isCpu
            ? 'CPU · Slow'
            : backend == Backend.metal
                ? 'APPLE NPU'
                : backend.displayName.split(' ').first.toUpperCase(),
        style: GoogleFonts.inter(
          fontSize: 9,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      builder: (_, __) {
        final dots = Row(
          mainAxisSize: MainAxisSize.min,
          children: List.generate(3, (i) {
            final t = ((_c.value - i * 0.18) % 1.0).clamp(0.0, 1.0);
            final pulse = math.sin(t * math.pi).clamp(0.0, 1.0);
            return Padding(
              padding: EdgeInsets.only(right: i < 2 ? 5 : 0),
              child: Opacity(
                opacity: 0.25 + 0.75 * pulse,
                child: Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: widget.isDark
                        ? Colors.white.withValues(alpha: 0.6)
                        : Colors.black.withValues(alpha: 0.35),
                  ),
                ),
              ),
            );
          }),
        );

        return Obx(() {
          final step = widget.controller.imageGenStep.value;
          final total = widget.controller.imageGenTotal.value;
          final eta = widget.controller.imageGenEstimatedSecs.value;
          final decoding = widget.controller.imageGenDecoding.value;
          final hasProgress = total > 0;
          final pct = hasProgress ? (step / total).clamp(0.0, 1.0) : 0.0;
          final isDone = decoding || (hasProgress && step >= total);

          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              dots,
              const SizedBox(height: 10),
              Text(
                isDone ? 'Decoding image' : 'Generating image',
                style: GoogleFonts.inter(
                  fontSize: 13,
                  color: Theme.of(context).hintColor,
                  fontWeight: FontWeight.w400,
                ),
              ),
              if (hasProgress) ...[
                const SizedBox(height: 10),
                // Progress bar (pulse at 100% during decode)
                Container(
                  width: 160,
                  height: 4,
                  decoration: BoxDecoration(
                    color: (widget.isDark ? Colors.white : Colors.black)
                        .withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(2),
                  ),
                  child: FractionallySizedBox(
                    alignment: Alignment.centerLeft,
                    widthFactor: isDone ? 1.0 : pct,
                    child: Container(
                      decoration: BoxDecoration(
                        color: _accent(context),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                // Percentage + steps / decoding message
                Text(
                  isDone
                      ? 'VAE decode in progress…'
                      : '${(pct * 100).toStringAsFixed(0)}% · Step $step of $total',
                  style: GoogleFonts.inter(
                    fontSize: 11,
                    color: Theme.of(context).hintColor.withValues(alpha: 0.6),
                    fontWeight: FontWeight.w500,
                  ),
                ),
                // Backend badge
                const SizedBox(height: 5),
                _backendChip(context),
                // Elapsed time
                const SizedBox(height: 3),
                Text(
                  'Elapsed: ${_fmtElapsed(_elapsedSeconds)}',
                  style: GoogleFonts.inter(
                    fontSize: 10,
                    color: Theme.of(context).hintColor.withValues(alpha: 0.45),
                  ),
                ),
                // ETA (only if we have a real estimate and not done)
                if (eta > 0 && step >= 2 && !isDone) ...[
                  const SizedBox(height: 3),
                  Text(
                    _fmtEta(eta),
                    style: GoogleFonts.inter(
                      fontSize: 10,
                      color:
                          Theme.of(context).hintColor.withValues(alpha: 0.45),
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                // Cancel button
                GestureDetector(
                  onTap: widget.controller.stopGenerating,
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                    decoration: BoxDecoration(
                      color: const Color(0xFFC93A2E).withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.stop_rounded,
                            size: 12, color: Color(0xFFC93A2E)),
                        SizedBox(width: 4),
                        Text(
                          'ui_cancel'.loc,
                          style: GoogleFonts.inter(
                            fontSize: 11,
                            color: const Color(0xFFC93A2E),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          );
        });
      },
    );
  }
}

// ── Typing Dots ──
class _TypingDots extends StatefulWidget {
  final bool isDark;
  const _TypingDots({required this.isDark});
  @override
  State<_TypingDots> createState() => _TypingDotsState();
}

class _TypingDotsState extends State<_TypingDots>
    with SingleTickerProviderStateMixin {
  late AnimationController _c;
  @override
  void initState() {
    super.initState();
    _c = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 1400))
      ..repeat();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
        animation: _c,
        builder: (_, __) {
          return Row(
              mainAxisSize: MainAxisSize.min,
              children: List.generate(3, (i) {
                final t = ((_c.value - i * 0.2) % 1.0).clamp(0.0, 1.0);
                final pulse = math.sin(t * math.pi).clamp(0.0, 1.0);
                return Padding(
                    padding: EdgeInsets.only(right: i < 2 ? 5 : 0),
                    child: Opacity(
                        opacity: 0.25 + 0.75 * pulse,
                        child: Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: widget.isDark
                                    ? Colors.white.withValues(alpha: 0.6)
                                    : Colors.black.withValues(alpha: 0.35)))));
              }));
        });
  }
}

// ── Blinking Cursor ──
class _BlinkingCursor extends StatefulWidget {
  final Color color;
  const _BlinkingCursor({required this.color});
  @override
  State<_BlinkingCursor> createState() => _BlinkingCursorState();
}

class _BlinkingCursorState extends State<_BlinkingCursor>
    with SingleTickerProviderStateMixin {
  late AnimationController _c;
  @override
  void initState() {
    super.initState();
    _c = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 600))
      ..repeat(reverse: true);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
        animation: _c,
        builder: (_, __) => Opacity(
            opacity: _c.value,
            child: Container(
                width: 2,
                height: 16,
                margin: const EdgeInsets.only(left: 2, bottom: 2),
                decoration: BoxDecoration(
                    color: widget.color,
                    borderRadius: BorderRadius.circular(1)))));
  }
}
