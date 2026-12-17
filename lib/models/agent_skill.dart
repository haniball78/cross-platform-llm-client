/// Agent skills (Part B): named instruction packs the agent loads
/// for a run when the task matches them.
///
/// A skill is NOT a tool bundle: a tool bundle is a set of tools
/// plus a short card, and it narrows the run's tool universe. A
/// skill is only instructions — how to do a kind of work well —
/// selected by matching the task text, and it NEVER widens the
/// tool universe: a skill that names a tool the run does not have
/// changes nothing about which tools exist (the bot / space /
/// tool-bundle policy stays authoritative).
///
/// Built-ins ship as `assets/skills/<slug>/SKILL.md` files and are
/// parsed at startup ([SkillLoader]); customs live in Hive.
/// Persistence is plain maps (HiveService), hence [AgentSkill.toMap]
/// / [fromMap].
library;

/// The category an agent skill belongs to. `name` stays the stable
/// key; `label` is the English display name, `labelAr` the Arabic
/// one. Deliberately separate from [ToolCategory]: tool bundles
/// have five categories of their own, skills have seven — the two
/// taxonomies answer different questions (what tools exist vs what
/// kind of work this is).
enum AgentSkillCategory { phone, browser, files, memory, cli, media, planning }

extension AgentSkillCategoryLabel on AgentSkillCategory {
  String get label => name;

  String get labelAr => switch (this) {
        AgentSkillCategory.phone => 'الهاتف',
        AgentSkillCategory.browser => 'المتصفح',
        AgentSkillCategory.files => 'الملفات',
        AgentSkillCategory.memory => 'الذاكرة',
        AgentSkillCategory.cli => 'أدوات سطر الأوامر',
        AgentSkillCategory.media => 'الوسائط',
        AgentSkillCategory.planning => 'التخطيط',
      };

  /// Strict: an unknown name is a [FormatException], never a silent
  /// fallback to a wrong category — a skill filed under the wrong
  /// category would be selected for the wrong tasks.
  static AgentSkillCategory fromName(String? name) {
    for (final v in AgentSkillCategory.values) {
      if (v.name == name) return v;
    }
    throw FormatException('Unknown agent skill category: $name');
  }

  /// Lenient probe for callers that must not throw (the AI-classify
  /// suggestion parser): null when the name is not a category.
  static AgentSkillCategory? tryFromName(String? name) {
    for (final v in AgentSkillCategory.values) {
      if (v.name == name) return v;
    }
    return null;
  }
}

/// One agent skill: a named instruction pack with trigger words.
///
/// [allowedTools] is advisory only — the names of real registry
/// tools this skill's instructions refer to, so the sheet can show
/// them. It grants nothing: the engine never adds a tool to a run
/// because a selected skill names it.
///
/// [guestTools] declares the real programs the skill's executable
/// steps invoke inside the Ubuntu guest (python3, curl, jq, ...),
/// reached through `guestShell`. It is a declaration, not an
/// installer: the instructions themselves say how to install a
/// missing program or what the fallback is.
class AgentSkill {
  /// Stable ids for the built-ins: `agent_skill_<slug>`.
  static const String diagnoseAndFixSkillId = 'agent_skill_diagnose-and-fix';
  static const String researchAndAnswerSkillId = 'agent_skill_research-and-answer';
  static const String phoneTaskSkillId = 'agent_skill_phone-task';
  static const String planAndExecuteSkillId = 'agent_skill_plan-and-execute';
  static const String createImageSkillId = 'agent_skill_create-image';
  static const String rememberAndRecallSkillId = 'agent_skill_remember-and-recall';

  /// The six built-in ids, in catalog order. The store refuses to
  /// delete these even when the asset cache is empty.
  static const List<String> builtInIds = [
    diagnoseAndFixSkillId,
    researchAndAnswerSkillId,
    phoneTaskSkillId,
    planAndExecuteSkillId,
    createImageSkillId,
    rememberAndRecallSkillId,
  ];

  /// The asset slug for each built-in id (`diagnose-and-fix`, ...).
  /// The loader discovers files from the asset manifest and falls
  /// back to this list when the manifest is unavailable.
  static const List<String> builtInSlugs = [
    'diagnose-and-fix',
    'research-and-answer',
    'phone-task',
    'plan-and-execute',
    'create-image',
    'remember-and-recall',
  ];

  /// Stable id — stored in Hive. Built-ins: `agent_skill_<slug>`.
  /// Customs: `agent_skill_custom_<8 hex>`.
  final String id;

  /// Display name ("Diagnose and Fix").
  final String name;

  /// One line for the picker and Settings.
  final String description;

  final AgentSkillCategory category;

  /// Words and short phrases that select this skill: the engine
  /// matches the task text against them (case-insensitive).
  final List<String> triggers;

  /// The instruction body: the markdown body of the SKILL.md file
  /// for a built-in, the typed instructions for a custom. Appended
  /// to the run's system prompt as a skill block when selected.
  final String instructions;

  /// Registry tool names this skill's instructions refer to.
  /// Advisory only — never widens the run's tool universe.
  final List<String> allowedTools;

  /// Programs this skill's executable steps invoke in the Ubuntu
  /// guest via `guestShell` (e.g. `python3`, `curl`). Empty when
  /// the skill runs through app tools or chat only. Declared in
  /// the SKILL.md `guestTools:` frontmatter line for built-ins.
  final List<String> guestTools;

  /// A disabled skill is listed but never selected by the engine.
  final bool enabled;

  /// Order inside its category list (and across the page): lower
  /// sorts first; ties break by name. Built-ins ship 0–5 in
  /// catalog order; customs take max + 1 at creation.
  final int sortOrder;

  /// Built-ins ship in the app bundle; user-created skills are false.
  final bool isBuiltIn;

  /// Phase 5: a saved routine — a named phone TASK stored on the
  /// skills system (one-word [name], task text in [instructions]).
  /// A routine is never selected as an instruction pack; running
  /// it by name expands to its task and goes through the same
  /// agent loop and brakes as typing the task. False for every
  /// ordinary skill, including all rows stored before routines.
  final bool isRoutine;

  const AgentSkill({
    required this.id,
    required this.name,
    required this.description,
    required this.category,
    this.triggers = const [],
    required this.instructions,
    this.allowedTools = const [],
    this.guestTools = const [],
    this.enabled = true,
    this.sortOrder = 0,
    this.isBuiltIn = true,
    this.isRoutine = false,
  });

  /// True when [toolName] is one of this skill's advisory tools.
  bool allowsTool(String toolName) => allowedTools.contains(toolName);

  /// The block the engine appends to the run's system prompt when
  /// this skill is selected: the skill name plus its instructions,
  /// the guest programs its executable steps rely on (when it
  /// declares any), plus the standing rule that a skill never
  /// grants tools — the model must use only the tools the run
  /// already has.
  String get promptBlock =>
      'Skill: $name.\n$instructions\n'
      '${guestTools.isEmpty ? '' : 'Guest tools this skill uses '
          'via guestShell: ${guestTools.join(', ')}.\n'}'
      'Use only the tools already available to this run; a skill '
      'never grants a new tool.';

  AgentSkill copyWith({
    String? name,
    String? description,
    AgentSkillCategory? category,
    List<String>? triggers,
    String? instructions,
    List<String>? allowedTools,
    List<String>? guestTools,
    bool? enabled,
    int? sortOrder,
    bool? isRoutine,
  }) =>
      AgentSkill(
        id: id,
        name: name ?? this.name,
        description: description ?? this.description,
        category: category ?? this.category,
        triggers: triggers ?? this.triggers,
        instructions: instructions ?? this.instructions,
        allowedTools: allowedTools ?? this.allowedTools,
        guestTools: guestTools ?? this.guestTools,
        enabled: enabled ?? this.enabled,
        sortOrder: sortOrder ?? this.sortOrder,
        isBuiltIn: isBuiltIn,
        isRoutine: isRoutine ?? this.isRoutine,
      );

  Map<String, dynamic> toMap() => {
        'id': id,
        'name': name,
        'description': description,
        'category': category.name,
        'triggers': triggers,
        'instructions': instructions,
        'allowedTools': allowedTools,
        'guestTools': guestTools,
        'enabled': enabled,
        'sortOrder': sortOrder,
        'isBuiltIn': isBuiltIn,
        'isRoutine': isRoutine,
      };

  factory AgentSkill.fromMap(Map<dynamic, dynamic> map) {
    return AgentSkill(
      id: '${map['id'] ?? ''}',
      name: '${map['name'] ?? ''}',
      description: '${map['description'] ?? ''}',
      category: AgentSkillCategoryLabel.fromName(map['category'] as String?),
      triggers: (map['triggers'] as List?)
              ?.map((t) => '$t')
              .where((t) => t.isNotEmpty)
              .toList() ??
          const [],
      instructions: '${map['instructions'] ?? ''}',
      allowedTools: (map['allowedTools'] as List?)
              ?.map((t) => '$t')
              .where((t) => t.isNotEmpty)
              .toList() ??
          const [],
      // Backward compatible: a stored map written before Part C
      // has no guestTools key and must read as an empty list, so
      // existing stored overrides survive.
      guestTools: (map['guestTools'] as List?)
              ?.map((t) => '$t')
              .where((t) => t.isNotEmpty)
              .toList() ??
          const [],
      enabled: map['enabled'] != false,
      sortOrder: switch (map['sortOrder']) {
        int v => v,
        _ => 0,
      },
      isBuiltIn: map['isBuiltIn'] != false,
      // Backward compatible: rows stored before routines have no
      // isRoutine key and read as ordinary skills.
      isRoutine: map['isRoutine'] == true,
    );
  }
}
