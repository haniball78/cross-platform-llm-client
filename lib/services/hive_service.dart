import 'package:get/get.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:uuid/uuid.dart';
import '../core/constants.dart';
import '../models/bot.dart';
import '../models/skill.dart';
import '../models/space.dart';
import 'tool_registry.dart';

class HiveService extends GetxService {
  late Box _sessionsBox;
  late Box _messagesBox;
  late Box _tasksBox;
  late Box _settingsBox;

  Box get sessionsBox => _sessionsBox;
  Box get messagesBox => _messagesBox;
  Box get tasksBox => _tasksBox;
  Box get settingsBox => _settingsBox;

  Future<HiveService> init() async {
    _sessionsBox = await Hive.openBox(AppConstants.chatSessionsBox);
    _messagesBox = await Hive.openBox(AppConstants.chatMessagesBox);
    _tasksBox = await Hive.openBox(AppConstants.tasksBox);
    _settingsBox = await Hive.openBox(AppConstants.settingsBox);
    // Preserve current local-server settings and purge obsolete provider data.
    // Any new server_* setting must be added here or it is wiped on launch.
    const currentServerKeys = {
      AppConstants.keyServerApiKey,
      AppConstants.keyServerUseApiKey,
      AppConstants.keyServerAllowNetwork,
    };
    final obsoleteServerKeys = _settingsBox.keys.where((key) =>
        key is String &&
        key.startsWith('server_') &&
        !currentServerKeys.contains(key));
    await _settingsBox.deleteAll(obsoleteServerKeys);
    await _seedSpaces();
    await _seedBots();
    await _seedSkills();
    return this;
  }

  // ─── Settings helpers ───────────────────────────

  T? getSetting<T>(String key, {T? defaultValue}) {
    return _settingsBox.get(key, defaultValue: defaultValue) as T?;
  }

  Future<void> setSetting(String key, dynamic value) async {
    await _settingsBox.put(key, value);
  }

  Future<void> deleteSetting(String key) async {
    await _settingsBox.delete(key);
  }

  // ─── Chat Sessions ─────────────────────────────

  List<Map<dynamic, dynamic>> getAllSessions() {
    return _sessionsBox.values
        .map((v) => Map<dynamic, dynamic>.from(v))
        .toList();
  }

  Future<void> saveSession(String id, Map<String, dynamic> data) async {
    await _sessionsBox.put(id, data);
  }

  Future<void> deleteSession(String id) async {
    await _sessionsBox.delete(id);
    // Delete all messages for this session
    final keysToDelete = <dynamic>[];
    for (var key in _messagesBox.keys) {
      final msg = _messagesBox.get(key);
      if (msg is Map && msg['chatId'] == id) {
        keysToDelete.add(key);
      }
    }
    await _messagesBox.deleteAll(keysToDelete);
  }

  // ─── Chat Messages ─────────────────────────────

  List<Map<dynamic, dynamic>> getMessagesForChat(String chatId) {
    return _messagesBox.values
        .where((v) => v is Map && v['chatId'] == chatId)
        .map((v) => Map<dynamic, dynamic>.from(v))
        .toList();
  }

  Future<void> saveMessage(String id, Map<String, dynamic> data) async {
    await _messagesBox.put(id, data);
  }

  // ─── Tasks ─────────────────────────────────────

  List<Map<dynamic, dynamic>> getAllTasks() {
    return _tasksBox.values.map((v) => Map<dynamic, dynamic>.from(v)).toList();
  }

  Future<void> saveTask(String id, Map<String, dynamic> data) async {
    await _tasksBox.put(id, data);
  }

  Future<void> deleteTask(String id) async {
    await _tasksBox.delete(id);
  }

  // ─── Agent: session summaries + task runs (Phase 2/3) ──────────
  // Stored in the settings box as plain maps, keyed by id. Small
  // (one entry per session / run), read once per agent run.

  static const String _sessionSummaryPrefix = 'session_summary_';
  static const String _taskRunPrefix = 'task_run_';

  Map<String, dynamic>? getSessionSummary(String sessionId) {
    final value = _settingsBox.get('$_sessionSummaryPrefix$sessionId');
    if (value is Map) return Map<String, dynamic>.from(value);
    return null;
  }

  Future<void> saveSessionSummary(
    String sessionId,
    Map<String, dynamic> data,
  ) async {
    await _settingsBox.put('$_sessionSummaryPrefix$sessionId', data);
  }

  Future<void> deleteSessionSummary(String sessionId) async {
    await _settingsBox.delete('$_sessionSummaryPrefix$sessionId');
  }

  Map<String, dynamic>? getTaskRun(String id) {
    final value = _settingsBox.get('$_taskRunPrefix$id');
    if (value is Map) return Map<String, dynamic>.from(value);
    return null;
  }

  Future<void> saveTaskRun(String id, Map<String, dynamic> data) async {
    await _settingsBox.put('$_taskRunPrefix$id', data);
  }

  Future<void> deleteTaskRun(String id) async {
    await _settingsBox.delete('$_taskRunPrefix$id');
  }

  /// Recent task runs, newest first (for history; the Inspector only
  /// needs the active one, which lives in memory).
  List<Map<String, dynamic>> getRecentTaskRuns({int limit = 20}) {
    final runs = <Map<String, dynamic>>[];
    for (final key in _settingsBox.keys) {
      if (key is String && key.startsWith(_taskRunPrefix)) {
        final value = _settingsBox.get(key);
        if (value is Map) runs.add(Map<String, dynamic>.from(value));
      }
    }
    runs.sort((a, b) =>
        '${b['createdAt'] ?? ''}'.compareTo('${a['createdAt'] ?? ''}'));
    return runs.length > limit ? runs.sublist(0, limit) : runs;
  }

  // ─── Spaces (Phase 4) ──────────────────────────
  // Stored in the settings box as plain maps, keyed `space_<id>`. The
  // five built-ins are seeded once at startup; a stored row always wins
  // over the code default, which is how a user-edited system card (or a
  // future custom space) survives. Nothing here reads or writes outside
  // the space prefix.

  static const String _spacePrefix = 'space_';

  /// Seeds the built-in spaces once. Idempotent: an existing row is
  /// never overwritten, so user edits are preserved across launches.
  Future<void> _seedSpaces() async {
    for (final space in Space.builtIns) {
      final key = '$_spacePrefix${space.id}';
      if (!_settingsBox.containsKey(key)) {
        await _settingsBox.put(key, space.toMap());
      }
    }
  }

  /// One space by id: the stored version when present, otherwise the
  /// built-in with that id. Null for an unknown, never-seeded id.
  Space? getSpace(String id) {
    if (id.isEmpty) return null;
    final value = _settingsBox.get('$_spacePrefix$id');
    if (value is Map) return Space.fromMap(value);
    for (final space in Space.builtIns) {
      if (space.id == id) return space;
    }
    return null;
  }

  /// Every space: the built-ins in their canonical order (with stored
  /// overrides applied), then any custom space stored under the
  /// prefix, sorted by name.
  List<Space> getSpaces() {
    final result = <Space>[];
    final seen = <String>{};
    for (final builtIn in Space.builtIns) {
      result.add(getSpace(builtIn.id) ?? builtIn);
      seen.add(builtIn.id);
    }
    final custom = <Space>[];
    for (final key in _settingsBox.keys) {
      if (key is! String || !key.startsWith(_spacePrefix)) continue;
      final id = key.substring(_spacePrefix.length);
      if (seen.contains(id)) continue;
      final value = _settingsBox.get(key);
      if (value is Map) custom.add(Space.fromMap(value));
    }
    custom.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    result.addAll(custom);
    return result;
  }

  Future<void> saveSpace(Space space) async {
    await _settingsBox.put('$_spacePrefix${space.id}', space.toMap());
  }

  /// Removes a custom space. Built-in ids are refused: they ship in code
  /// and every session, stored fact and fallback path may point at one —
  /// a deleted built-in would silently turn those into General. Returns
  /// true only when a stored row was actually removed.
  Future<bool> deleteSpace(String id) async {
    if (id.isEmpty) return false;
    if (Space.builtIns.any((s) => s.id == id)) return false;
    final key = '$_spacePrefix$id';
    if (!_settingsBox.containsKey(key)) return false;
    await _settingsBox.delete(key);
    return true;
  }

  /// Creates and stores a custom space from the built-in template of
  /// [kind], then returns it. The row is written immediately so the
  /// space is usable from the picker right away; the editor opens on
  /// the returned object so the user can rename it and tune its
  /// policies. `saveSpace` writes the same `space_<id>` row, and
  /// `_seedSpaces` only fills built-in ids that are absent — so this
  /// row is never overwritten by a later launch.
  ///
  /// The template supplies the kind's rules, tools, memory policy,
  /// chat style and cloud policy; only the id, name and built-in flag
  /// differ, so a coding space starts with the coding tools rather than
  /// with nothing (or with everything).
  Future<Space> createSpace({SpaceKind kind = SpaceKind.general}) async {
    final template = Space.builtIns.firstWhere(
      (s) => s.kind == kind,
      orElse: () => Space.general,
    );
    final space = Space(
      id: _newCustomSpaceId(),
      name: _uniqueSpaceName(_placeholderName(kind)),
      description: template.description,
      kind: kind,
      systemCard: template.systemCard,
      allowedTools: template.allowedTools,
      memory: template.memory,
      chatStyle: template.chatStyle,
      cloud: template.cloud,
      isBuiltIn: false,
    );
    await saveSpace(space);
    return space;
  }

  /// A name for a not-yet-renamed custom space, by kind.
  static String _placeholderName(SpaceKind kind) => switch (kind) {
        SpaceKind.general => 'New space',
        SpaceKind.coding => 'New coding space',
        SpaceKind.phoneAutomation => 'New phone space',
        SpaceKind.writing => 'New writing space',
        SpaceKind.private => 'New private space',
      };

  /// [base], or `base 2`, `base 3` … when that name is already taken.
  /// Two untouched "New space" rows would be indistinguishable in the
  /// picker, so a second creation gets a number.
  String _uniqueSpaceName(String base) {
    final names = {for (final s in getSpaces()) s.name.toLowerCase()};
    if (!names.contains(base.toLowerCase())) return base;
    for (var n = 2;; n++) {
      final candidate = '$base $n';
      if (!names.contains(candidate.toLowerCase())) return candidate;
    }
  }

  /// A fresh id that no stored or built-in space uses. The timestamp
  /// keeps ids readable; the loop keeps them unique when two creations
  /// land in the same millisecond.
  String _newCustomSpaceId() {
    final taken = {for (final s in getSpaces()) s.id};
    var n = DateTime.now().millisecondsSinceEpoch;
    var id = 'custom_$n';
    while (taken.contains(id)) {
      n += 1;
      id = 'custom_$n';
    }
    return id;
  }

  // ─── Bots ────────────────────────────────────────────────
  // Stored in the settings box as plain maps, keyed `bot_<id>` —
  // the same shape as spaces, but a separate prefix and a separate
  // entity: bots are never spaces. A stored edit (a future
  // custom-bot editor) survives reseeding: only missing built-ins
  // are filled. Bots are ON by default, so there is no enable
  // toggle and no "off" state to restore.
  static const String _botPrefix = 'bot_';

  /// Seeds the built-in bots once. Idempotent: an existing row is
  /// never overwritten.
  Future<void> _seedBots() async {
    for (final bot in Bot.builtIns) {
      final key = '$_botPrefix${bot.id}';
      if (!_settingsBox.containsKey(key)) {
        await _settingsBox.put(key, bot.toMap());
      }
    }
  }

  /// Content equality for two tool lists (order-insensitive,
  /// null-safe): used to tell a stale seeded `allowedTools` from
  /// the built-in seed's current list.
  bool _sameTools(List<String>? a, List<String>? b) {
    if (a == null || b == null) return a == b;
    if (a.length != b.length) return false;
    final set = b.toSet();
    return a.every(set.contains);
  }

  /// One bot by id: the stored version when present, otherwise the
  /// built-in. Unknown ids fall back to General Bot — a deleted
  /// custom bot never leaves a session without a bot.
  ///
  /// A stored row written before skills existed has no `skillIds`
  /// key: the built-in defaults are applied on read (Chat: no
  /// skills, Phone: the phone skill), so a user who never touched
  /// skills sees exactly today's behaviour. General's default is
  /// null, which [Bot.fromMap] already gives, and a custom bot
  /// keeps null (all skills). The same read-time rule reconciles
  /// a built-in's `allowedTools` with its seed (Phone's old
  /// 19-entry list, browser tools + remember, is replaced by the
  /// seed's 10): the seed is the source of truth, users cannot
  /// edit a built-in's tools. No Hive migration is needed.
  Bot? getBot(String id) {
    final value = _settingsBox.get('$_botPrefix$id');
    if (value is Map) {
      var bot = Bot.fromMap(value);
      for (final builtIn in Bot.builtIns) {
        if (builtIn.id != id) continue;
        if (!value.containsKey('skillIds') && builtIn.skillIds != null) {
          bot = bot.copyWith(skillIds: builtIn.skillIds);
        }
        if (builtIn.allowedTools != null &&
            !_sameTools(bot.allowedTools, builtIn.allowedTools)) {
          bot = bot.copyWith(allowedTools: builtIn.allowedTools);
        }
        break;
      }
      return bot;
    }
    for (final bot in Bot.builtIns) {
      if (bot.id == id) return bot;
    }
    return null;
  }

  /// Every bot: the built-ins in their canonical order (with stored
  /// overrides applied), then any custom bot stored under the
  /// prefix, sorted by name. Custom bots created by [createBot]
  /// are listed here after the built-ins.
  List<Bot> getBots() {
    final result = <Bot>[];
    for (final builtIn in Bot.builtIns) {
      result.add(getBot(builtIn.id) ?? builtIn);
    }
    final custom = <Bot>[];
    for (final key in _settingsBox.keys) {
      if (key is! String || !key.startsWith(_botPrefix)) continue;
      final id = key.substring(_botPrefix.length);
      if (Bot.builtIns.any((b) => b.id == id)) continue;
      final value = _settingsBox.get(key);
      if (value is Map) custom.add(Bot.fromMap(value));
    }
    custom.sort((a, b) => a.name.compareTo(b.name));
    result.addAll(custom);
    return result;
  }

  /// Bumped on every bot save/delete so the Settings Bots list (an
  /// Obx on this value) rebuilds without a navigation round-trip.
  final botsVersion = 0.obs;

  /// Stores a bot (a built-in edit, or a custom bot).
  Future<void> saveBot(Bot bot) async {
    await _settingsBox.put('$_botPrefix${bot.id}', bot.toMap());
    botsVersion.value++;
  }

  /// Creates and stores a custom bot, then returns it. The row is
  /// written immediately so the bot is usable from the picker right
  /// away. A custom bot is a General-kind bot: every tool, its own
  /// bot-scoped memory, local brain by default, and the cloud only
  /// when it is not local-only. The id is stable and never reused —
  /// a deleted custom bot's id is gone for good, so a session bound
  /// to it falls back to General Bot instead of resurrecting a
  /// stranger.
  Future<Bot> createBot({
    required String name,
    String instructions = '',
    bool localOnly = false,
  }) async {
    final trimmedName = name.trim();
    final trimmedInstructions = instructions.trim();
    final firstLine =
        trimmedInstructions.split('\n').first.trim();
    final bot = Bot(
      id: _newCustomBotId(),
      name: trimmedName,
      description: firstLine.isEmpty
          ? 'Custom bot'
          : firstLine.length > 80
              ? '${firstLine.substring(0, 80)}…'
              : firstLine,
      kind: BotKind.general,
      icon: 'custom',
      systemCard: trimmedInstructions.isEmpty
          ? 'You are a helpful assistant. Answer directly and concisely.'
          : trimmedInstructions,
      allowedTools: null,
      cloud: localOnly ? BotCloudPolicy.localOnly : BotCloudPolicy.allowed,
      preferredBrain: 'local',
      isBuiltIn: false,
    );
    await saveBot(bot);
    return bot;
  }

  /// Removes a custom bot. Built-in ids are refused: they ship in code
  /// and every session, stored fact and fallback path may point at one.
  /// A deleted custom bot needs no session migration: sessions bound
  /// to it read back through [getBot], which returns null for an
  /// unknown id, and every reader falls back to General Bot
  /// (ChatController's active-bot getter and stored-bot restore both
  /// do). The last-bot pointer is reset to General when it pointed
  /// at the deleted bot, so the next new chat starts on General.
  /// Returns true only when a stored row was actually removed.
  Future<bool> deleteBot(String id) async {
    if (id.isEmpty) return false;
    if (Bot.builtIns.any((b) => b.id == id)) return false;
    final key = '$_botPrefix$id';
    if (!_settingsBox.containsKey(key)) return false;
    await _settingsBox.delete(key);
    if (_settingsBox.get(AppConstants.keyLastBotId) == id) {
      await _settingsBox.put(AppConstants.keyLastBotId, Bot.generalBotId);
    }
    botsVersion.value++;
    return true;
  }

  /// A fresh id that no stored or built-in bot uses. Eight hex chars
  /// of a uuid v4 — short enough to read, unique enough that the
  /// loop below is a formality.
  String _newCustomBotId() {
    const uuid = Uuid();
    String freshId() =>
        'bot_custom_${uuid.v4().replaceAll('-', '').substring(0, 8)}';
    final taken = {for (final b in getBots()) b.id};
    var id = freshId();
    while (taken.contains(id)) {
      id = freshId();
    }
    return id;
  }

  // ─── Skills ────────────────────────────────────────────────
  // Stored in the settings box as plain maps, keyed `skill_<id>` —
  // the same shape as bots, but a separate prefix and a separate
  // entity: skills are never bots. A stored edit survives reseeding:
  // only missing built-ins are filled.
  static const String _skillPrefix = 'skill_';

  /// Seeds the built-in skills once. Idempotent: an existing row is
  /// never overwritten.
  Future<void> _seedSkills() async {
    for (final skill in Skill.builtIns) {
      final key = '$_skillPrefix${skill.id}';
      if (!_settingsBox.containsKey(key)) {
        await _settingsBox.put(key, skill.toMap());
      }
    }
  }

  /// One skill by id: the stored version when present, otherwise the
  /// built-in. Unknown ids return null — a deleted custom skill
  /// never leaves a caller with a stale skill.
  Skill? getSkill(String id) {
    final value = _settingsBox.get('$_skillPrefix$id');
    if (value is Map) return Skill.fromMap(value);
    for (final skill in Skill.builtIns) {
      if (skill.id == id) return skill;
    }
    return null;
  }

  /// Every skill: the built-ins in their catalog order (with stored
  /// overrides applied), then any custom skill stored under the
  /// prefix, sorted by name. Custom skills created by [createSkill]
  /// are listed here after the built-ins.
  List<Skill> getSkills() {
    final result = <Skill>[];
    for (final builtIn in Skill.builtIns) {
      result.add(getSkill(builtIn.id) ?? builtIn);
    }
    final custom = <Skill>[];
    for (final key in _settingsBox.keys) {
      if (key is! String || !key.startsWith(_skillPrefix)) continue;
      final id = key.substring(_skillPrefix.length);
      if (Skill.builtIns.any((s) => s.id == id)) continue;
      final value = _settingsBox.get(key);
      if (value is Map) custom.add(Skill.fromMap(value));
    }
    custom.sort((a, b) => a.name.compareTo(b.name));
    result.addAll(custom);
    return result;
  }

  /// Bumped on every skill save/delete so a future Skills list (an
  /// Obx on this value) rebuilds without a navigation round-trip.
  final skillsVersion = 0.obs;

  /// Stores a skill (a built-in edit, or a custom skill).
  Future<void> saveSkill(Skill skill) async {
    await _settingsBox.put('$_skillPrefix${skill.id}', skill.toMap());
    skillsVersion.value++;
  }

  /// Creates and stores a custom skill, then returns it. The row is
  /// written immediately so the skill is usable right away. A custom
  /// skill names its own tools: only real registry tools survive —
  /// a typo must never ship a skill that promises a tool that does
  /// not exist. The id is stable and never reused — a deleted custom
  /// skill's id is gone for good.
  Future<Skill> createSkill({
    required String name,
    required SkillCategory category,
    String instructions = '',
    List<String> toolNames = const [],
  }) async {
    final trimmedName = name.trim();
    final trimmedInstructions = instructions.trim();
    final firstLine = trimmedInstructions.split('\n').first.trim();
    final knownTools = <String>[];
    for (final raw in toolNames) {
      final tool = raw.trim();
      if (tool.isEmpty || knownTools.contains(tool)) continue;
      if (ToolRegistry.byName(tool) == null) continue;
      knownTools.add(tool);
    }
    final skill = Skill(
      id: _newCustomSkillId(),
      name: trimmedName,
      description: firstLine.isEmpty
          ? 'Custom skill'
          : firstLine.length > 80
              ? '${firstLine.substring(0, 80)}…'
              : firstLine,
      category: category,
      systemCard: trimmedInstructions.isEmpty
          ? 'Use this skill\'s tools when the task needs them.'
          : trimmedInstructions,
      toolNames: knownTools,
      isBuiltIn: false,
    );
    await saveSkill(skill);
    return skill;
  }

  /// Removes a custom skill. Built-in ids are refused: they ship in
  /// code and every catalog entry may point at one. Returns true
  /// only when a stored row was actually removed.
  Future<bool> deleteSkill(String id) async {
    if (id.isEmpty) return false;
    if (Skill.builtIns.any((s) => s.id == id)) return false;
    final key = '$_skillPrefix$id';
    if (!_settingsBox.containsKey(key)) return false;
    await _settingsBox.delete(key);
    skillsVersion.value++;
    return true;
  }

  /// A fresh id that no stored or built-in skill uses. Eight hex
  /// chars of a uuid v4 — short enough to read, unique enough that
  /// the loop below is a formality.
  String _newCustomSkillId() {
    const uuid = Uuid();
    String freshId() =>
        'skill_custom_${uuid.v4().replaceAll('-', '').substring(0, 8)}';
    final taken = {for (final s in getSkills()) s.id};
    var id = freshId();
    while (taken.contains(id)) {
      id = freshId();
    }
    return id;
  }
}
