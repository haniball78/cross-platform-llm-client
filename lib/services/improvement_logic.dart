/// Pure logic for the 2026-12-18 improvement batch: cloud fallback
/// chain, local usage counting, chat search/export, local-model
/// sorting and settings search. No Flutter, no GetX, no Hive — the
/// services/views own persistence and rendering, this file owns the
/// decisions, so every rule is unit-testable on its own.
library;

// ── Cloud fallback chain ─────────────────────────────────────────

/// Canonical provider order. The fallback chain the user orders in
/// the Cloud tab starts from this list (configured providers only);
/// Stability is image-only and never joins a chat fallback chain.
const List<String> kCloudProviderOrder = [
  'openrouter',
  'openai',
  'anthropic',
  'google',
  'kimi',
  'deepseek',
  'groq',
  'cerebras',
  'mistral',
  'nvidia',
  'custom',
];

const Map<String, String> kCloudProviderLabels = {
  'openrouter': 'OpenRouter',
  'openai': 'OpenAI',
  'anthropic': 'Anthropic',
  'google': 'Gemini',
  'kimi': 'Kimi',
  'deepseek': 'DeepSeek',
  'groq': 'Groq',
  'cerebras': 'Cerebras',
  'mistral': 'Mistral',
  'nvidia': 'NVIDIA NIM',
  'custom': 'Custom API',
  'stability': 'Stability AI',
};

String cloudProviderLabel(String provider) =>
    kCloudProviderLabels[provider] ?? provider;

/// Normalizes a stored/user-ordered fallback list: known chat
/// providers only, no duplicates, order preserved. When [stored] is
/// null (never ordered), the canonical order is the starting point.
List<String> normalizeFallbackOrder(List<dynamic>? stored) {
  final source = stored ?? kCloudProviderOrder;
  final seen = <String>{};
  final out = <String>[];
  for (final entry in source) {
    final id = '$entry'.trim();
    if (!kCloudProviderOrder.contains(id)) continue;
    if (!seen.add(id)) continue;
    out.add(id);
  }
  return out;
}

/// The providers to try for one request, in order: [primary] first,
/// then the user's ordered chain, keeping only providers that are
/// configured (key saved) and dropping duplicates. When fallback is
/// disabled the chain is just the primary — exactly the old
/// behaviour.
List<String> fallbackChain({
  required String primary,
  required List<String> ordered,
  required bool enabled,
  required bool Function(String provider) isConfigured,
}) {
  if (!enabled) return [primary];
  final seen = <String>{primary};
  return [
    primary,
    for (final id in ordered)
      if (seen.add(id) && isConfigured(id)) id,
  ];
}

/// Moves [provider] one step in [ordered] ([delta] -1 up, +1 down).
/// Out-of-range moves return the list unchanged.
List<String> moveInFallbackOrder(
    List<String> ordered, String provider, int delta) {
  final list = [...ordered];
  final i = list.indexOf(provider);
  if (i < 0) return list;
  final j = i + delta;
  if (j < 0 || j >= list.length) return list;
  list[i] = list[j];
  list[j] = provider;
  return list;
}

/// Whether a failed cloud reply should fall through to the next
/// provider: rate limit (429), provider outage (5xx), timeout or a
/// connection failure. Bad requests and bad keys (400/401/403) do
/// NOT fall through — the next provider would get the same broken
/// request, and a wrong key is the user's to fix, not to hide.
bool shouldFallbackOnError(String reply) {
  if (!reply.startsWith('ERROR')) return false;
  final lower = reply.toLowerCase();
  if (lower.contains('returned 429') ||
      lower.contains('rate limit') ||
      lower.contains('rate-limited')) {
    return true;
  }
  for (final code in ['500', '502', '503', '504', '529']) {
    if (lower.contains('returned $code')) return true;
  }
  if (lower.contains("didn't respond in time") ||
      lower.contains('timed out') ||
      lower.contains('timeout')) {
    return true;
  }
  if (lower.contains('socketexception') ||
      lower.contains('connection failed') ||
      lower.contains('connection refused') ||
      lower.contains('connection reset') ||
      lower.contains('failed host lookup') ||
      lower.contains('network is unreachable')) {
    return true;
  }
  return false;
}

// ── Local usage counter ──────────────────────────────────────────

/// One provider+model usage row. Counts only — never cost: the app
/// does not know the user's pricing, so it never claims money.
class CloudUsageEntry {
  final String provider;
  final String model;
  final int requests;
  final int succeeded;
  final int failed;
  final int tokensIn;
  final int tokensOut;

  /// True when any token count in this row was estimated from text
  /// length because the provider did not report usage.
  final bool estimated;
  final DateTime? lastAt;

  const CloudUsageEntry({
    required this.provider,
    required this.model,
    this.requests = 0,
    this.succeeded = 0,
    this.failed = 0,
    this.tokensIn = 0,
    this.tokensOut = 0,
    this.estimated = false,
    this.lastAt,
  });

  String get key => '$provider|$model';
  int get tokensTotal => tokensIn + tokensOut;

  CloudUsageEntry record({
    required bool ok,
    required int tokensIn,
    required int tokensOut,
    required bool estimated,
    DateTime? at,
  }) =>
      CloudUsageEntry(
        provider: provider,
        model: model,
        requests: requests + 1,
        succeeded: succeeded + (ok ? 1 : 0),
        failed: failed + (ok ? 0 : 1),
        tokensIn: this.tokensIn + tokensIn,
        tokensOut: this.tokensOut + tokensOut,
        estimated: this.estimated || estimated,
        lastAt: at ?? DateTime.now(),
      );

  Map<String, dynamic> toMap() => {
        'provider': provider,
        'model': model,
        'requests': requests,
        'succeeded': succeeded,
        'failed': failed,
        'tokensIn': tokensIn,
        'tokensOut': tokensOut,
        'estimated': estimated,
        'lastAt': lastAt?.toIso8601String(),
      };

  factory CloudUsageEntry.fromMap(Map<dynamic, dynamic> map) => CloudUsageEntry(
        provider: '${map['provider'] ?? ''}',
        model: '${map['model'] ?? ''}',
        requests: (map['requests'] as num?)?.toInt() ?? 0,
        succeeded: (map['succeeded'] as num?)?.toInt() ?? 0,
        failed: (map['failed'] as num?)?.toInt() ?? 0,
        tokensIn: (map['tokensIn'] as num?)?.toInt() ?? 0,
        tokensOut: (map['tokensOut'] as num?)?.toInt() ?? 0,
        estimated: map['estimated'] == true,
        lastAt: DateTime.tryParse('${map['lastAt'] ?? ''}'),
      );
}

/// Rough token estimate when a provider reports no usage:
/// ~4 characters per token, at least 1 for non-empty text.
int estimateTokens(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return 0;
  return (trimmed.length / 4).ceil().clamp(1, 1 << 30);
}

/// Records one request into a usage table (key → entry), returning
/// the new table. Pure: persistence is the caller's job.
Map<String, CloudUsageEntry> recordUsage(
  Map<String, CloudUsageEntry> table, {
  required String provider,
  required String model,
  required bool ok,
  int? tokensIn,
  int? tokensOut,
  String promptText = '',
  String replyText = '',
  DateTime? at,
}) {
  final estimated = tokensIn == null || tokensOut == null;
  final entry = (table['$provider|$model'] ??
          CloudUsageEntry(provider: provider, model: model))
      .record(
    ok: ok,
    tokensIn: tokensIn ?? estimateTokens(promptText),
    tokensOut: tokensOut ?? estimateTokens(replyText),
    estimated: estimated,
    at: at,
  );
  return {...table, entry.key: entry};
}

/// Usage rows for display: most requests first, then most tokens.
List<CloudUsageEntry> sortedUsage(Map<String, CloudUsageEntry> table) {
  final rows = table.values.toList();
  rows.sort((a, b) {
    final byRequests = b.requests.compareTo(a.requests);
    if (byRequests != 0) return byRequests;
    return b.tokensTotal.compareTo(a.tokensTotal);
  });
  return rows;
}

// ── Chat search + export ─────────────────────────────────────────

/// Case-insensitive substring search over chat titles and message
/// bodies. [messagesByChat] maps chat id → message texts. Returns
/// matching chat ids, most recently updated first (the caller's
/// [chatIdsNewestFirst] order is preserved).
List<String> searchChats({
  required String query,
  required List<String> chatIdsNewestFirst,
  required Map<String, String> titles,
  required Map<String, List<String>> messagesByChat,
}) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return [...chatIdsNewestFirst];
  return [
    for (final id in chatIdsNewestFirst)
      if ((titles[id] ?? '').toLowerCase().contains(q) ||
          (messagesByChat[id] ?? const [])
              .any((m) => m.toLowerCase().contains(q)))
        id,
  ];
}

/// Indices of messages in one conversation matching [query].
List<int> searchMessageIndices(List<String> contents, String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return const [];
  return [
    for (var i = 0; i < contents.length; i++)
      if (contents[i].toLowerCase().contains(q)) i,
  ];
}

/// A short snippet around the first match of [query] in [text],
/// for search result rows. Ellipses mark trimmed ends.
String searchSnippet(String text, String query, {int radius = 42}) {
  final flat = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return flat;
  final at = flat.toLowerCase().indexOf(q);
  if (at < 0) return flat;
  final start = (at - radius).clamp(0, flat.length);
  final end = (at + q.length + radius).clamp(0, flat.length);
  return '${start > 0 ? '…' : ''}${flat.substring(start, end)}'
      '${end < flat.length ? '…' : ''}';
}

/// One conversation as plain text for export/share. Roles are
/// labelled, timestamps kept, image/file attachments named (their
/// bytes are not text and are never inlined).
String exportConversationText({
  required String title,
  required List<
          ({
            String role,
            String content,
            DateTime timestamp,
            String? sourceLabel,
            String? attachmentName,
          })>
      messages,
}) {
  final buffer = StringBuffer()
    ..writeln(title.trim().isEmpty ? 'MindLoca chat' : title.trim())
    ..writeln('Exported from MindLoca')
    ..writeln();
  for (final m in messages) {
    final who = switch (m.role) {
      'user' => 'You',
      'assistant' => 'MindLoca',
      'system' => 'System',
      _ => m.role,
    };
    final stamp = m.timestamp.toIso8601String().replaceFirst('T', ' ');
    final source =
        (m.sourceLabel ?? '').trim().isEmpty ? '' : ' · ${m.sourceLabel}';
    buffer.writeln('[$stamp] $who$source');
    if (m.content.trim().isNotEmpty) buffer.writeln(m.content.trim());
    if ((m.attachmentName ?? '').trim().isNotEmpty) {
      buffer.writeln('[Attachment: ${m.attachmentName}]');
    }
    buffer.writeln();
  }
  return buffer.toString().trimRight();
}

// ── Local model sorting ──────────────────────────────────────────

enum LocalModelSort { size, lastUsed, name }

extension LocalModelSortCycle on LocalModelSort {
  LocalModelSort get next => switch (this) {
        LocalModelSort.size => LocalModelSort.lastUsed,
        LocalModelSort.lastUsed => LocalModelSort.name,
        LocalModelSort.name => LocalModelSort.size,
      };

  String get label => switch (this) {
        LocalModelSort.size => 'By size',
        LocalModelSort.lastUsed => 'Last used',
        LocalModelSort.name => 'By name',
      };

  static LocalModelSort fromName(String? name) {
    for (final v in LocalModelSort.values) {
      if (v.name == name) return v;
    }
    return LocalModelSort.size;
  }
}

/// Sorts model filenames by [sort]. [bytesOf] returns known size
/// (0 = unknown, sorts last by size); [lastUsedOf] returns the last
/// load time or null (never used sorts last); [nameOf] the display
/// name. Downloaded-first grouping is the caller's job.
List<String> sortModelFilenames(
  List<String> filenames, {
  required LocalModelSort sort,
  required int Function(String filename) bytesOf,
  required DateTime? Function(String filename) lastUsedOf,
  required String Function(String filename) nameOf,
}) {
  final list = [...filenames];
  int byName(String a, String b) =>
      nameOf(a).toLowerCase().compareTo(nameOf(b).toLowerCase());
  list.sort((a, b) {
    switch (sort) {
      case LocalModelSort.size:
        final aBytes = bytesOf(a);
        final bBytes = bytesOf(b);
        if (aBytes > 0 && bBytes > 0 && aBytes != bBytes) {
          return aBytes.compareTo(bBytes);
        }
        if ((aBytes > 0) != (bBytes > 0)) return aBytes > 0 ? -1 : 1;
        return byName(a, b);
      case LocalModelSort.lastUsed:
        final aAt = lastUsedOf(a);
        final bAt = lastUsedOf(b);
        if (aAt != null && bAt != null && aAt != bAt) {
          return bAt.compareTo(aAt);
        }
        if ((aAt != null) != (bAt != null)) return aAt != null ? -1 : 1;
        return byName(a, b);
      case LocalModelSort.name:
        return byName(a, b);
    }
  });
  return list;
}

// ── Settings search ──────────────────────────────────────────────

/// One searchable settings entry: a row the user can jump to.
class SettingsSearchEntry {
  final String id;
  final String title;
  final String subtitle;

  /// Extra match words (Arabic + English synonyms).
  final String keywords;
  const SettingsSearchEntry({
    required this.id,
    required this.title,
    this.subtitle = '',
    this.keywords = '',
  });
}

/// Filters settings entries by [query] over title/subtitle/keywords,
/// case-insensitive. Empty query returns everything.
List<SettingsSearchEntry> searchSettings(
    List<SettingsSearchEntry> entries, String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return [...entries];
  return [
    for (final e in entries)
      if (e.title.toLowerCase().contains(q) ||
          e.subtitle.toLowerCase().contains(q) ||
          e.keywords.toLowerCase().contains(q))
        e,
  ];
}
