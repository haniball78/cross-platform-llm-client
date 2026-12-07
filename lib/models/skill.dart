/// Skills (Slice 1): named tool bundles a bot or a run can load.
///
/// A skill is a named, categorised bundle of real tools — one
/// capability (phone control, the browser, files, memory, the CLI
/// coders) with a short instructions card. The point is organisation:
/// the engine loads only the skills a run needs instead of the whole
/// tool list, so a run stays small and the model sees only the tools
/// relevant to it. This slice is the value model only: the built-in
/// catalog, Hive storage, and the tests. There is no picker, no
/// engine wiring, and nothing consumes a skill yet — the next slice
/// does that.
///
/// Tool names are the real registry names ([ToolRegistry.all]); a
/// test asserts every catalog entry only names tools that exist, so
/// the two can never drift. `listTools` belongs to no skill: it is
/// always on, the entry point to the catalog.
///
/// Pure Dart — no Flutter, no GetX, no Hive — so it is unit-testable
/// on its own, like bot.dart and space.dart. Persistence is plain
/// maps (HiveService), hence [Skill.toMap]/[fromMap].
library;

/// The category a skill belongs to. `name` stays the stable key;
/// `label` is the English display name, `labelAr` the Arabic one.
enum SkillCategory { phone, browser, files, memory, cli }

extension SkillCategoryLabel on SkillCategory {
  String get label => name;

  String get labelAr => switch (this) {
        SkillCategory.phone => 'الهاتف',
        SkillCategory.browser => 'المتصفح',
        SkillCategory.files => 'الملفات',
        SkillCategory.memory => 'الذاكرة',
        SkillCategory.cli => 'أدوات سطر الأوامر',
      };

  static SkillCategory fromName(String? name) {
    for (final v in SkillCategory.values) {
      if (v.name == name) return v;
    }
    return SkillCategory.phone;
  }
}

/// One skill: a named bundle of tools with an instructions card.
class Skill {
  /// Stable ids for the built-ins.
  static const String phoneSkillId = 'skill_phone';
  static const String browserSkillId = 'skill_browser';
  static const String filesSkillId = 'skill_files';
  static const String memorySkillId = 'skill_memory';
  static const String cliSkillId = 'skill_cli';

  /// Stable id — stored in Hive, never shown to the model as a key.
  /// Built-ins: skill_phone / skill_browser / skill_files /
  /// skill_memory / skill_cli. Customs: skill_custom_<8 hex>.
  final String id;

  /// Display name ("Phone Control").
  final String name;

  /// One line for the picker and Settings.
  final String description;

  final SkillCategory category;

  /// Short, user-editable instructions prepended to the agent prompt
  /// when this skill is loaded. Kept to a couple of sentences:
  /// small local models pay for every token.
  final String systemCard;

  /// The tools this skill provides, by [ToolRegistry] name. An
  /// empty list means the skill provides nothing yet (a custom
  /// skill created without tools). `listTools` is never listed:
  /// it is always on and belongs to no skill.
  final List<String> toolNames;

  /// Built-ins are shipped in code; user-created skills are false.
  final bool isBuiltIn;

  /// A disabled skill is listed but never loaded by the engine.
  /// True by default; the toggle is a later slice, the field rides
  /// along from day one so stored rows never need migrating.
  final bool enabled;

  const Skill({
    required this.id,
    required this.name,
    required this.description,
    required this.category,
    required this.systemCard,
    required this.toolNames,
    this.isBuiltIn = true,
    this.enabled = true,
  });

  /// True when [toolName] is one of this skill's tools. Unknown
  /// tools are not provided by default — the registry, not the
  /// skill, decides whether a name is real.
  bool allowsTool(String toolName) => toolNames.contains(toolName);

  /// One line naming the skill's tools, for the Inspector and tests.
  String get toolPolicyLine => 'Tools: ${toolNames.join(', ')}';

  /// The small block a context builder can prepend when this skill
  /// is loaded: the skill name plus its instructions. No tool dump
  /// — tools reach the model through `listTools` only.
  String get promptCard => 'Use the $name skill.\n$systemCard';

  Skill copyWith({
    String? name,
    String? description,
    SkillCategory? category,
    String? systemCard,
    List<String>? toolNames,
    bool? enabled,
  }) =>
      Skill(
        id: id,
        name: name ?? this.name,
        description: description ?? this.description,
        category: category ?? this.category,
        systemCard: systemCard ?? this.systemCard,
        toolNames: toolNames ?? this.toolNames,
        isBuiltIn: isBuiltIn,
        enabled: enabled ?? this.enabled,
      );

  Map<String, dynamic> toMap() => {
        'id': id,
        'name': name,
        'description': description,
        'category': category.name,
        'systemCard': systemCard,
        'toolNames': toolNames,
        'isBuiltIn': isBuiltIn,
        'enabled': enabled,
      };

  factory Skill.fromMap(Map<dynamic, dynamic> map) {
    return Skill(
      id: '${map['id'] ?? ''}',
      name: '${map['name'] ?? ''}',
      description: '${map['description'] ?? ''}',
      category: SkillCategoryLabel.fromName(map['category'] as String?),
      systemCard: '${map['systemCard'] ?? ''}',
      toolNames: (map['toolNames'] as List?)
              ?.map((t) => '$t')
              .where((t) => t.isNotEmpty)
              .toList() ??
          const [],
      isBuiltIn: map['isBuiltIn'] != false,
      enabled: map['enabled'] != false,
    );
  }

  /// The five built-in skills, one per category. Each list is
  /// explicit: a new skill must say exactly which tools it provides,
  /// never "everything". Together they cover every registry tool
  /// exactly once, except `listTools`, which belongs to no skill.
  static const List<Skill> builtIns = [
    // Phone Control — accessibility + wireless. The tools that act
    // on this Android phone.
    Skill(
      id: phoneSkillId,
      name: 'Phone Control',
      description: 'Control this phone: taps, screens, wireless adb.',
      category: SkillCategory.phone,
      systemCard: 'You control this Android phone: read the screen '
          'before acting, never tap while the user is using the phone, '
          'and name each action you take.',
      toolNames: [
        'now',
        'tap',
        'clickText',
        'swipe',
        'back',
        'home',
        'recents',
        'dumpScreen',
        'wirelessStatus',
        'wirelessShell',
      ],
    ),

    // Browser — the in-app browser plus web search and download.
    Skill(
      id: browserSkillId,
      name: 'Browser',
      description: 'Browse the web in the in-app browser.',
      category: SkillCategory.browser,
      systemCard: 'You browse the web in the in-app browser. Read the '
          'page dump before clicking, use the text dump first and a '
          'screenshot only when the dump has no usable element.',
      toolNames: [
        'guestBrowserNavigate',
        'guestBrowserClick',
        'guestBrowserType',
        'guestBrowserScroll',
        'guestBrowserDump',
        'guestBrowserBack',
        'guestBrowserForward',
        'guestBrowserScreenshot',
        'guestSearch',
        'guestDownload',
      ],
    ),

    // Files & Linux — the guest shell, files, and background jobs.
    Skill(
      id: filesSkillId,
      name: 'Files & Linux',
      description: 'Read, write and run files in the Linux guest.',
      category: SkillCategory.files,
      systemCard: 'You work with files in the Linux guest. Read a file '
          'before changing it, prefer small checkable changes, and use '
          'background commands only for long runs.',
      toolNames: [
        'guestShell',
        'guestWrite',
        'guestRead',
        'guestList',
        'guestShare',
        'guestWriteDocx',
        'backgroundShell',
      ],
    ),

    // Memory — the one fact-keeping tool.
    Skill(
      id: memorySkillId,
      name: 'Memory',
      description: 'Remember facts for later chats.',
      category: SkillCategory.memory,
      systemCard: 'When the user tells you a fact worth remembering — '
          'about themselves, a project, a decision, a preference — '
          'save it with the memory tool instead of only replying to it.',
      toolNames: ['remember'],
    ),

    // CLI Coders — the two headless coding CLIs in the guest.
    Skill(
      id: cliSkillId,
      name: 'CLI Coders',
      description: 'Run coding tasks with opencode and Claude Code.',
      category: SkillCategory.cli,
      systemCard: 'You run coding tasks through the CLI coders in the '
          'Linux guest. One instruction per call, and pass a timeout '
          'in seconds for a long task.',
      toolNames: ['opencodeRun', 'claudeRun'],
    ),
  ];

  /// The built-in skills grouped by category, in catalog order.
  static Map<SkillCategory, List<Skill>> get skillsByCategory {
    final map = <SkillCategory, List<Skill>>{
      for (final c in SkillCategory.values) c: [],
    };
    for (final skill in builtIns) {
      map[skill.category]!.add(skill);
    }
    return map;
  }

  /// The built-in skill with [id], or null when no built-in has it.
  /// Custom skills live in HiveService, not here — and unlike a bot
  /// or a space, a skill has no meaningful default, so an unknown id
  /// is null, never a fallback.
  static Skill? byId(String? id) {
    for (final s in builtIns) {
      if (s.id == id) return s;
    }
    return null;
  }

  /// The union of tool names for the built-in skills named by [ids],
  /// in catalog order, each tool once. Unknown ids are ignored:
  /// custom skills are resolved through HiveService.getSkills() in a
  /// later slice, when the engine starts loading skills.
  static List<String> toolsForSkillIds(Iterable<String> ids) {
    final wanted = ids.toSet();
    final result = <String>[];
    for (final skill in builtIns) {
      if (!wanted.contains(skill.id)) continue;
      for (final tool in skill.toolNames) {
        if (!result.contains(tool)) result.add(tool);
      }
    }
    return result;
  }
}
