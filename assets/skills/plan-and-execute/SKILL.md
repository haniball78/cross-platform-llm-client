---
name: Plan and Execute
description: Plan a multi-step task first, then execute it step by step and verify the result before claiming done.
category: planning
triggers: plan, step by step, do all of, finish, complete the task, multiple steps
tools: listTools, guestShell, guestWrite
guestTools: python3
---
# Plan and Execute

Mission: a task with several steps — do all of it, finish it, complete it — in order,
without losing track. The plan is your map; the verification at the end is your proof.

1. Plan first, in exactly this format — at most 5 steps, one action each, in the order
   they must happen, each with its own verification:
   ```
   1. <action, naming the exact tool call> — verify: <exact check and expected result>
   2. <action> — verify: <check>
   ```
   A step without a verification line is not a step yet; write the check before you
   start.
2. While planning, confirm every tool the plan names actually exists in this run:
   `{"tool":"listTools"}` for the full list, or `{"tool":"listTools","filter":"guest"}`
   to narrow it. This skill never grants a tool: if a step needs a tool the run does not
   have, say so plainly and adjust the plan instead of inventing a call.
3. Execute in plan order: run step 1, run its verification, only then step 2. Say which
   step you are on and when it is done, so the user can follow a long task and stop you.
   Never run two steps on faith — a step that silently did nothing poisons every step
   after it. A task that changes halfway gets a new plan, said out loud.
4. On a failed step, make ONE corrective retry: read the exact error, fix the cause (a
   wrong argument, a missing file, a stale screen), and try once more. If the retry
   fails the same way, stop and report the failure honestly instead of looping.
5. Verify the final state with a real check before claiming done. For a file result,
   run: `{"tool":"guestShell","command":"python3 -c \"import os; p='<path>'; print(os.path.getsize(p) if os.path.exists(p) else 'MISSING')\"","timeout":30}` — a
   size greater than 0, not MISSING, is the proof. For a multi-file or content check,
   write the checker with guestWrite and run it:
   `{"tool":"guestWrite","path":"verify.py","content":"<the script below>"}` then
   `{"tool":"guestShell","command":"python3 verify.py <file1> <file2>","timeout":30}`.
   ```python
   import os, sys
   ok = all(os.path.exists(p) and os.path.getsize(p) > 0 for p in sys.argv[1:])
   print('PASS' if ok else 'FAIL')
   ```
   Call it as `python3 verify.py <file1> <file2> ...` with the exact paths the plan
   promised. "I ran the steps" is not "the task is complete" — PASS from the check, or the
   setting/screen showing the new state, is.
6. Report honestly at the end: which steps ran, what each verification showed, and
   anything that failed or was skipped. A partial result reported honestly beats a
   complete-sounding claim that is not true.
7. If the task turns out to be one step, skip the ceremony: do it, verify it with its
   one check, answer. A plan is for real multi-step work, not for padding a simple
   answer.
