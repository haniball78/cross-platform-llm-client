class ChatSession {
  final String id;
  final String title;
  final DateTime createdAt;
  final DateTime updatedAt;
  final String? lastMessage;

  /// The space this chat ran in (Phase 4). A session is bound to exactly
  /// one space: switching spaces never reinterprets existing history,
  /// it starts a new chat instead. Null on sessions created before
  /// spaces existed — they are read as General.
  final String? spaceId;

  /// The bot this chat talks to. A session is bound to exactly one
  /// bot, the same rule as spaces: switching bots never reinterprets
  /// existing history, it starts a new chat instead. Null on
  /// sessions created before bots existed — they are read as
  /// General Bot.
  final String? botId;

  /// Who answers in this chat: 'bot' (the local model, default) or
  /// 'opencode' (direct opencode in the guest, no local model).
  /// Null on older sessions reads as 'bot'.
  final String? chatMode;

  /// The opencode session this chat continues, once opencode has
  /// created one. Null until the first direct reply lands.
  final String? opencodeSessionId;

  ChatSession({
    required this.id,
    String? title,
    DateTime? createdAt,
    DateTime? updatedAt,
    this.lastMessage,
    this.spaceId,
    this.botId,
    this.chatMode,
    this.opencodeSessionId,
  })  : title = title ?? 'New Chat',
        createdAt = createdAt ?? DateTime.now(),
        updatedAt = updatedAt ?? DateTime.now();

  Map<String, dynamic> toMap() => {
        'id': id,
        'title': title,
        'createdAt': createdAt.toIso8601String(),
        'updatedAt': updatedAt.toIso8601String(),
        'lastMessage': lastMessage,
        'spaceId': spaceId,
        'botId': botId,
        'chatMode': chatMode,
        'opencodeSessionId': opencodeSessionId,
      };

  factory ChatSession.fromMap(Map<dynamic, dynamic> map) => ChatSession(
        id: map['id'] ?? '',
        title: map['title'] ?? 'New Chat',
        createdAt: DateTime.tryParse(map['createdAt'] ?? '') ?? DateTime.now(),
        updatedAt: DateTime.tryParse(map['updatedAt'] ?? '') ?? DateTime.now(),
        lastMessage: map['lastMessage'],
        spaceId:
            map['spaceId'] is String && (map['spaceId'] as String).isNotEmpty
                ? map['spaceId'] as String
                : null,
        botId: map['botId'] is String && (map['botId'] as String).isNotEmpty
            ? map['botId'] as String
            : null,
        chatMode: map['chatMode'] == 'opencode' ? 'opencode' : null,
        opencodeSessionId: map['opencodeSessionId'] is String &&
                (map['opencodeSessionId'] as String).isNotEmpty
            ? map['opencodeSessionId'] as String
            : null,
      );

  ChatSession copyWith({
    String? title,
    DateTime? updatedAt,
    String? lastMessage,
    String? spaceId,
    String? botId,
    String? chatMode,
    String? opencodeSessionId,
  }) =>
      ChatSession(
        id: id,
        title: title ?? this.title,
        createdAt: createdAt,
        updatedAt: updatedAt ?? DateTime.now(),
        lastMessage: lastMessage ?? this.lastMessage,
        spaceId: spaceId ?? this.spaceId,
        botId: botId ?? this.botId,
        chatMode: chatMode ?? this.chatMode,
        opencodeSessionId: opencodeSessionId ?? this.opencodeSessionId,
      );
}
