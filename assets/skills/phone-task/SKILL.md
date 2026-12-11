---
name: Complete a Phone Task
description: Complete a task on this phone safely: read the screen first, act in small steps, verify the end state.
category: phone
triggers: open, tap, on my phone, send a message, turn on, install, check my phone
tools: dumpScreen, tap, clickText, swipe, back, home, recents, wirelessShell, wirelessStatus
guestTools: []
---
# Complete a Phone Task

Mission: finish the user's task on this phone — open an app, send a message, change a
setting, check something — safely and visibly. The phone is the user's own device: every
touch is visible to them, and a wrong tap can delete, send, or change something real.
This skill uses app phone tools only; it declares no guest programs.

1. Always read the screen first: `{"tool":"dumpScreen"}`. It lists visible texts with dp
   bounds [left,top,right,bottom] (* = clickable). Never tap blind: a tap at coordinates
   you guessed is a tap on something you have not seen. If the dump is stale or empty,
   dump again instead of proceeding.
2. Never tap while the user is using the phone. If the dump shows the user mid-task —
   typing, a call, a video playing — stop and say so instead of taking over. The user
   can always take the phone back.
3. Act in small steps: name each action in one short line before you take it, do ONE
   thing, then `{"tool":"dumpScreen"}` again and check the result before the next step.
   Never a burst of taps.
4. Prefer text over coordinates: `{"tool":"clickText","text":"<exact text from the dump>"}` — text matching survives layout shifts that break raw coordinates. Use tap
   only for icons and unlabeled controls, at the CENTER of the target's bounds from the
   latest dump, x=(left+right)/2, y=(top+bottom)/2: `{"tool":"tap","x":<center x>,"y":<center y>}`.
5. Scroll with a swipe — swiping up scrolls the content down to see more below:
   `{"tool":"swipe","x1":200,"y1":600,"x2":200,"y2":200}` (swap y1/y2 to scroll back
   up), then dump again. Leave a screen with `{"tool":"back"}`. `{"tool":"home"}` only
   when the task is finished or the app is stuck; `{"tool":"recents"}` never to close
   apps the user did not ask you to close.
6. For shell work on the phone, check the link first: `{"tool":"wirelessStatus"}`
   (wireless debugging on/off, Wi-Fi IP, port, pairing). Then run one command per call,
   for example `{"tool":"wirelessShell","command":"getprop ro.build.version.sdk"}`,
   `{"tool":"wirelessShell","command":"settings get system screen_brightness"}`, or
   `{"tool":"wirelessShell","command":"pm list packages | grep <name>"}`. When a shell
   call fails, report the pairing state from wirelessStatus honestly instead of retrying
   forever.
7. Never do anything destructive — delete, send, pay, change a setting the user did not
   name — without asking first. When in doubt, ask.
8. Verify the end state before claiming done: `{"tool":"dumpScreen"}` on the final
   screen and confirm the task actually landed (the message is sent, the setting shows
   the new value, the app is open). For a setting changed by shell, read it back with
   the matching `settings get` command. A tap that did nothing is a task not finished.
9. If a step fails twice the same way, stop and report the exact failure — what you
   tried, what the screen showed — instead of repeating it. A repeated failure is
   information, not progress.
