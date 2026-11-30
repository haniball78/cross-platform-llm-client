/// Layered agent memory (Phase 2): structured facts + selective
/// retrieval + live per-session summaries.
///
/// Pure Dart — no Flutter, no GetX, no Hive — so it is unit-testable
/// on its own, like agent_plan.dart. AgentMemoryService owns the
/// Hive-backed lists; this file holds the value types and the pure
/// helpers (migration, selection, summary building).
///
/// Migration rule (§D in the plan): existing facts are plain strings
/// (max 50, max 200 chars). They are preserved LOSSLESSLY — every
/// stored string becomes a MemoryFact with sensible defaults
/// (type=preference, scope=global, importance=medium). Nothing is
/// ever dropped by the migration itself.
library;

import '../core/redact.dart';

/// What kind of fact this is. Used for ranking and for the Settings
/// display; the `remember` tool stores preference by default.
enum MemoryFactType { profile, preference, project, constraint }

extension MemoryFactTypeLabel on MemoryFactType {
  String get label => name;

  static MemoryFactType fromName(String? name) {
    for (final v in MemoryFactType.values) {
      if (v.name == name) return v;
    }
    return MemoryFactType.preference;
  }
}

/// Which scope a fact belongs to. Global facts are used everywhere;
/// space/session facts only inside their scope (session scope is
/// reserved for future use — today everything is global).
enum MemoryFactScope { global, space, session }

extension MemoryFactScopeLabel on MemoryFactScope {
  String get label => name;

  static MemoryFactScope fromName(String? name) {
    for (final v in MemoryFactScope.values) {
      if (v.name == name) return v;
    }
    return MemoryFactScope.global;
  }
}

/// How much a fact matters. High-importance facts outrank low ones
/// in selective retrieval even without a keyword match.
enum MemoryFactImportance { low, medium, high }

extension MemoryFactImportanceLabel on MemoryFactImportance {
  String get label => name;

  /// Ranking weight: high outranks medium outranks low.
  int get score => switch (this) {
        MemoryFactImportance.high => 3,
        MemoryFactImportance.medium => 2,
        MemoryFactImportance.low => 1,
      };

  static MemoryFactImportance fromName(String? name) {
    for (final v in MemoryFactImportance.values) {
      if (v.name == name) return v;
    }
    return MemoryFactImportance.medium;
  }
}

/// One remembered fact, structured.
class MemoryFact {
  /// Stable id (milliseconds since epoch at creation).
  final String id;

  /// The fact text (secret-masked, max 200 chars).
  final String text;

  final MemoryFactType type;
  final MemoryFactScope scope;
  final MemoryFactImportance importance;

  /// Last time this fact was selected for a prompt (or created).
  /// Drives the recency bonus in selective retrieval.
  final DateTime lastUsedAt;

  MemoryFact({
    required this.id,
    required this.text,
    this.type = MemoryFactType.preference,
    this.scope = MemoryFactScope.global,
    this.importance = MemoryFactImportance.medium,
    DateTime? lastUsedAt,
  }) : lastUsedAt = lastUsedAt ?? DateTime.now();

  /// A legacy plain-string fact becomes a structured one with
  /// defaults. Nothing is dropped: the text is kept verbatim.
  factory MemoryFact.fromLegacy(String text, {String? id}) {
    return MemoryFact(
      id: id ?? 'mf_${DateTime.now().microsecondsSinceEpoch}',
      text: text,
    );
  }

  Map<String, dynamic> toMap() => {
        'id': id,
        'text': text,
        'type': type.name,
        'scope': scope.name,
        'importance': importance.name,
        'lastUsedAt': lastUsedAt.toIso8601String(),
      };

  factory MemoryFact.fromMap(Map<dynamic, dynamic> map) {
    return MemoryFact(
      id: '${map['id'] ?? 'mf_${DateTime.now().microsecondsSinceEpoch}'}',
      text: '${map['text'] ?? ''}',
      type: MemoryFactTypeLabel.fromName(map['type'] as String?),
      scope: MemoryFactScopeLabel.fromName(map['scope'] as String?),
      importance:
          MemoryFactImportanceLabel.fromName(map['importance'] as String?),
      lastUsedAt: DateTime.tryParse('${map['lastUsedAt'] ?? ''}') ??
          DateTime.now(),
    );
  }

  MemoryFact copyWith({
    String? text,
    MemoryFactType? type,
    MemoryFactScope? scope,
    MemoryFactImportance? importance,
    DateTime? lastUsedAt,
  }) =>
      MemoryFact(
        id: id,
        text: text ?? this.text,
        type: type ?? this.type,
        scope: scope ?? this.scope,
        importance: importance ?? this.importance,
        lastUsedAt: lastUsedAt ?? this.lastUsedAt,
      );

  MemoryFact touched() => copyWith(lastUsedAt: DateTime.now());
}

/// Pure helpers over structured fact lists.
class MemoryFactStore {
  /// Max facts kept; the oldest drops off when the cap is reached.
  static const int maxFacts = 50;

  /// Max characters per fact.
  static const int maxFactLength = 200;

  /// Max facts returned by selective retrieval.
  static const int maxSelected = 7;

  /// Migrates a stored value to structured facts. Accepts the legacy
  /// format (List<String>), the new format (List<Map>), a mix of both,
  /// null, or anything else (→ empty). Every stored string survives.
  static List<MemoryFact> migrate(List<dynamic>? stored) {
    if (stored == null) return [];
    final out = <MemoryFact>[];
    for (final item in stored) {
      if (item is String) {
        if (item.trim().isEmpty) continue;
        out.add(MemoryFact.fromLegacy(item));
      } else if (item is Map) {
        final fact = MemoryFact.fromMap(item);
        if (fact.text.trim().isEmpty) continue;
        out.add(fact);
      }
    }
    while (out.length > maxFacts) {
      out.removeAt(0);
    }
    return out;
  }

  /// Adds [fact] and returns the new list, or the list unchanged when
  /// the fact is empty, too long, or already stored
  /// (case-insensitive). The stored copy is secret-masked.
  static List<MemoryFact> addFact(
    List<MemoryFact> facts,
    String fact, {
    MemoryFactType type = MemoryFactType.preference,
    MemoryFactScope scope = MemoryFactScope.global,
    MemoryFactImportance importance = MemoryFactImportance.medium,
  }) {
    final clean = redactSecrets(fact.trim());
    if (clean.isEmpty || clean.length > maxFactLength) return facts;
    final lower = clean.toLowerCase();
    if (facts.any((f) => f.text.toLowerCase() == lower)) return facts;
    final next = List<MemoryFact>.from(facts)
      ..add(MemoryFact(
        id: 'mf_${DateTime.now().microsecondsSinceEpoch}',
        text: clean,
        type: type,
        scope: scope,
        importance: importance,
      ));
    while (next.length > maxFacts) {
      next.removeAt(0);
    }
    return next;
  }

  /// Removes the fact at [index], or returns the list unchanged.
  static List<MemoryFact> removeAt(List<MemoryFact> facts, int index) {
    if (index < 0 || index >= facts.length) return facts;
    final next = List<MemoryFact>.from(facts)..removeAt(index);
    return next;
  }

  /// Plain texts, in order — for the legacy string list, the
  /// fallback injection, and the Settings display.
  static List<String> toStringList(List<MemoryFact> facts) =>
      facts.map((f) => f.text).toList();

  /// Selective retrieval: at most [max] facts, ranked by scope +
  /// recency + importance + keyword match against [query].
  ///
  /// Ranking: importance score (high 3 / medium 2 / low 1) +
  /// recency bonus (used in the last 7 days +1, last 30 days +0.5) +
  /// +2 per distinct query word (length ≥ 3) found in the fact text.
  /// Facts with no keyword match still rank — by importance and
  /// recency — so selection never comes back empty while facts exist.
  /// [scope] filters to global facts plus facts of that scope; null
  /// means no filtering.
  static List<MemoryFact> selectFacts(
    List<MemoryFact> facts,
    String query, {
    int max = maxSelected,
    MemoryFactScope? scope,
  }) {
    if (facts.isEmpty || max <= 0) return [];
    final now = DateTime.now();
    final words = query
        .toLowerCase()
        .split(RegExp(r'[^a-z0-9\u0600-\u06FF]+'))
        .where((w) => w.length >= 3)
        .toSet();
    final scored = <({MemoryFact fact, double score, int index})>[];
    for (var i = 0; i < facts.length; i++) {
      final fact = facts[i];
      if (scope != null &&
          fact.scope != MemoryFactScope.global &&
          fact.scope != scope) {
        continue;
      }
      var score = fact.importance.score.toDouble();
      final age = now.difference(fact.lastUsedAt);
      if (age.inDays < 7) {
        score += 1;
      } else if (age.inDays < 30) {
        score += 0.5;
      }
      final lower = fact.text.toLowerCase();
      for (final word in words) {
        if (lower.contains(word)) score += 2;
      }
      scored.add((fact: fact, score: score, index: i));
    }
    scored.sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      if (byScore != 0) return byScore;
      final byRecency =
          b.fact.lastUsedAt.compareTo(a.fact.lastUsedAt);
      if (byRecency != 0) return byRecency;
      return a.index.compareTo(b.index);
    });
    return scored.take(max).map((s) => s.fact).toList();
  }

  /// Marks the facts with [ids] as just used (refreshes lastUsedAt).
  /// Returns a new list; the input is untouched.
  static List<MemoryFact> touch(List<MemoryFact> facts, Set<String> ids) {
    if (ids.isEmpty) return facts;
    return facts
        .map((f) => ids.contains(f.id) ? f.touched() : f)
        .toList();
  }
}

// ── Session summary ─────────────────────────────────────────────────

/// A live, per-session summary (Phase 2): one paragraph plus the
/// decisions made and the questions left open in this session.
/// Built incrementally (delta) from recent turns and plan outcomes —
/// never from the full history, and never by a model call.
class SessionSummary {
  final String sessionId;

  /// One short paragraph: what this session is about.
  final String shortSummary;

  /// Decisions made (plan steps that finished), oldest first.
  final List<String> decisions;

  /// Open loops (plan steps that failed), oldest first.
  final List<String> openLoops;

  /// Entities mentioned (capitalized / quoted words from the user).
  final List<String> entities;

  final DateTime updatedAt;

  /// Approximate tokens in the rendered summary (chars / 4).
  final int tokenEstimate;

  const SessionSummary({
    required this.sessionId,
    this.shortSummary = '',
    this.decisions = const [],
    this.openLoops = const [],
    this.entities = const [],
    required this.updatedAt,
    this.tokenEstimate = 0,
  });

  factory SessionSummary.empty(String sessionId) => SessionSummary(
        sessionId: sessionId,
        updatedAt: DateTime.now(),
      );

  bool get isEmpty =>
      shortSummary.isEmpty &&
      decisions.isEmpty &&
      openLoops.isEmpty &&
      entities.isEmpty;

  Map<String, dynamic> toMap() => {
        'sessionId': sessionId,
        'shortSummary': shortSummary,
        'decisions': decisions,
        'openLoops': openLoops,
        'entities': entities,
        'updatedAt': updatedAt.toIso8601String(),
        'tokenEstimate': tokenEstimate,
      };

  factory SessionSummary.fromMap(Map<dynamic, dynamic> map) {
    return SessionSummary(
      sessionId: '${map['sessionId'] ?? ''}',
      shortSummary: '${map['shortSummary'] ?? ''}',
      decisions: (map['decisions'] as List?)
              ?.map((e) => '$e')
              .toList() ??
          const [],
      openLoops: (map['openLoops'] as List?)
              ?.map((e) => '$e')
              .toList() ??
          const [],
      entities: (map['entities'] as List?)
              ?.map((e) => '$e')
              .toList() ??
          const [],
      updatedAt:
          DateTime.tryParse('${map['updatedAt'] ?? ''}') ?? DateTime.now(),
      tokenEstimate: (map['tokenEstimate'] as num?)?.toInt() ?? 0,
    );
  }

  /// One paragraph for the prompt: the summary plus decisions and
  /// open loops. '' when there is nothing to say.
  String render() {
    if (isEmpty) return '';
    final buffer = StringBuffer(shortSummary);
    if (decisions.isNotEmpty) {
      if (buffer.isNotEmpty) buffer.write(' ');
      buffer.write('Decisions: ${decisions.join('; ')}.');
    }
    if (openLoops.isNotEmpty) {
      if (buffer.isNotEmpty) buffer.write(' ');
      buffer.write('Still open: ${openLoops.join('; ')}.');
    }
    return buffer.toString().trim();
  }
}

/// Pure delta builder for [SessionSummary].
class SessionSummaryBuilder {
  static const int maxSummaryChars = 300;
  static const int maxDecisions = 5;
  static const int maxOpenLoops = 5;
  static const int maxEntities = 8;
  static const int maxTurnsForSummary = 6;

  /// Updates [current] (or starts a fresh one) from the most recent
  /// turns and the plan outcomes of the run that just ended.
  /// [recentTurns] are the loop's working messages (user + assistant).
  /// Completed steps become decisions; failed steps become open loops
  /// (and leave openLoops once they complete). Entities come from the
  /// user's own words. Nothing is ever rebuilt from the full history.
  static SessionSummary update(
    SessionSummary? current, {
    required String sessionId,
    required List<Map<String, String>> recentTurns,
    List<String> completedSteps = const [],
    List<String> failedSteps = const [],
  }) {
    final previous = current ?? SessionSummary.empty(sessionId);

    // Short summary: first lines of the last few turns, joined.
    final lines = <String>[];
    final tail = recentTurns.length > maxTurnsForSummary
        ? recentTurns.sublist(
            recentTurns.length - maxTurnsForSummary)
        : recentTurns;
    for (final turn in tail) {
      final content = (turn['content'] ?? '').trim();
      if (content.isEmpty) continue;
      // Tool-result turns are noise for a summary.
      if (content.startsWith('Tool ') && content.contains('result:')) {
        continue;
      }
      final first = content.split('\n').first.trim();
      if (first.isEmpty) continue;
      lines.add(first);
    }
    var short = lines.join(' / ');
    if (short.length > maxSummaryChars) {
      short = '${short.substring(0, maxSummaryChars)}…';
    }
    if (short.isEmpty) short = previous.shortSummary;

    // Decisions: completed steps, oldest first, capped.
    final decisions = List<String>.from(previous.decisions);
    for (final step in completedSteps) {
      final clean = step.trim();
      if (clean.isEmpty || decisions.contains(clean)) continue;
      decisions.add(clean);
    }
    while (decisions.length > maxDecisions) {
      decisions.removeAt(0);
    }

    // Open loops: failed steps, minus any that later completed.
    final openLoops = List<String>.from(previous.openLoops);
    for (final step in failedSteps) {
      final clean = step.trim();
      if (clean.isEmpty || openLoops.contains(clean)) continue;
      openLoops.add(clean);
    }
    openLoops.removeWhere((loop) => decisions.contains(loop));
    while (openLoops.length > maxOpenLoops) {
      openLoops.removeAt(0);
    }

    // Entities: capitalized or quoted words (length ≥ 4) from the
    // user's turns, in order of appearance, capped.
    final entities = List<String>.from(previous.entities);
    final entityPattern = RegExp(r'"([^"]{4,})"|\b([A-Z][a-z]{3,})\b');
    for (final turn in tail) {
      if (turn['role'] != 'user') continue;
      final content = turn['content'] ?? '';
      for (final match in entityPattern.allMatches(content)) {
        final entity = (match.group(1) ?? match.group(2) ?? '').trim();
        if (entity.isEmpty || entities.contains(entity)) continue;
        entities.add(entity);
      }
    }
    while (entities.length > maxEntities) {
      entities.removeAt(0);
    }

    final rendered = SessionSummary(
      sessionId: sessionId,
      shortSummary: short,
      decisions: decisions,
      openLoops: openLoops,
      entities: entities,
      updatedAt: DateTime.now(),
    ).render();
    return SessionSummary(
      sessionId: sessionId,
      shortSummary: short,
      decisions: decisions,
      openLoops: openLoops,
      entities: entities,
      updatedAt: DateTime.now(),
      tokenEstimate: (rendered.length / 4).ceil(),
    );
  }
}
