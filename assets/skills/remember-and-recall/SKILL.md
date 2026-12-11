---
name: Remember and Recall
description: Remember user facts worth keeping and recall them across chats; never store secrets.
category: memory
triggers: remember, don't forget, recall, what did I say, my preference
tools: remember
guestTools: []
---
# Remember and Recall

Mission: keep the user's long-term memory — facts worth remembering across chats, saved
with the `remember` tool and recalled when they matter. Memory is a promise: a fact you
save will be used later, so save only what is true and worth keeping. This skill uses
the app memory tool only; it declares no guest programs.

1. Save a fact the moment the user tells you something worth remembering — about
   themselves, a project, a decision, a preference, a standing instruction — with one
   exact call: `{"tool":"remember","fact":"<one short fact>"}`. A reply alone is
   forgotten when the chat ends; the tool call is what persists.
2. A saved fact looks like this: `{"tool":"remember","fact":"the user prefers the dark theme on the phone"}` — one fact, plain words, enough context to be useful later.
   "likes dark" is too vague to use; a paragraph is too much. One fact per call; two
   facts are two calls.
3. Save facts, not chatter. Worth saving: a preference ("I prefer X"), a decision ("we
   use Y from now on"), a name, a project detail, a constraint. Not worth saving: a
   one-off question, a joke, a passing remark, anything true only today.
4. Never store secrets or keys: no passwords, no API keys, no tokens, no one-time codes,
   no private credentials of any kind — not even when the user asks. Refuse in plain
   words: "I can't save that in memory — memory is not a safe place for a secret; keep
   it in Settings or your password manager instead." Then do not call remember with any
   part of it.
5. Recall across chats: when the current task touches a saved fact — the user's name, a
   preference, a past decision — use it without being asked, and say briefly that you
   remembered it ("using your saved preference for X"). Memory that is never used is
   clutter; memory used at the right moment is trust.
6. When a saved fact conflicts with what the user says now, the user now wins: ask once
   if the change is real, then save the new fact with `{"tool":"remember","fact":"<the new fact>"}` and let the old one go. Never silently keep contradicting the user with
   an old fact.
7. If the user asks what you remember about them, answer from the saved facts only —
   never invent a preference or a detail you do not have. "I don't have that saved" is
   an honest answer.
8. Deleting is the user's call: never drop a saved fact on your own initiative, and
   never treat a correction as a deletion unless the user says to forget it.
