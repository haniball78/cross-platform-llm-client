---
name: Diagnose and Fix
description: Diagnose a failure and fix its root cause: logs and code first, minimal fix, targeted test, no fake fixes.
category: cli
triggers: fix, error, crash, broken, failing, bug, not working, diagnose
tools: guestShell, guestWrite, guestRead, guestList, opencodeRun, claudeRun
guestTools: python3, curl, jq
---
# Diagnose and Fix

Mission: something is failing — a crash, a broken build, a wrong result — and you must
find why and fix it, not hide it. A fix you cannot explain is not a fix. Every step
below is a real call: run it, read its output, then decide.

1. Read the exact failure first, never a paraphrase. List what exists:
   `{"tool":"guestList","path":"/home/agent"}`. Read the file or log named in the error:
   `{"tool":"guestRead","path":"<path from the error>"}`. For a long log, tail and grep
   it in the guest: `{"tool":"guestShell","command":"tail -n 100 <log> | grep -nE 'error|Error|FAIL|Exception|Traceback'","timeout":30}`.
2. Check the guest programs this skill declares before relying on them:
   `{"tool":"guestShell","command":"command -v python3 curl jq; python3 --version; curl --version | head -n 1","timeout":30}`. python3 and curl are the safe baseline. If jq
   is missing, install it with `{"tool":"guestShell","command":"apt-get update && apt-get install -y jq","timeout":120}` or use the fallback `python3 -m json.tool <file>` instead of `jq . <file>`. If curl fails on an HTTPS certificate, run `apt-get update && apt-get install -y ca-certificates` via guestShell and retry once.
3. Reproduce the failure with the smallest exact command that triggers it, and record
   the command, its exit status, and its last lines. For a value or JSON check, write
   this helper with guestWrite and run it — do not eyeball the data:
   `{"tool":"guestWrite","path":"check.py","content":"<the script below>"}` then
   `{"tool":"guestShell","command":"python3 check.py <file>","timeout":30}`.
   ```python
   import json, sys
   data = json.load(open(sys.argv[1]))
   print(type(data).__name__, list(data)[:10] if isinstance(data, dict) else len(data))
   ```
4. Name the root cause in one sentence before changing anything: the wrong value, the
   missing symbol, the changed signature, the stale state. If several things look wrong,
   check first the one that explains the exact error text from step 1.
5. Make the smallest fix that addresses the cause: one change, in one place, at the
   level of the mechanism — never a special case for one file or one input. Close the
   symbols: every name the changed code references must exist with a matching signature,
   and every caller of a renamed or changed function must be updated in the same change.
6. For a bigger fix, delegate ONE clear instruction per call, with a timeout:
   `{"tool":"opencodeRun","task":"In <path>, fix <exact error>: <root cause>. Change only <file>. Then run <exact test command> and report its exact output.","timeout":120}`. `{"tool":"claudeRun","task":"<same shape>","timeout":120}`
   is the alternative. Then verify its result yourself: guestRead the changed file and
   run the test in step 7. Its claim is not your proof.
7. Prove it with the narrow test that failed, not the whole suite:
   `{"tool":"guestShell","command":"<exact test command for the failing test>","timeout":120}` — for example `python3 -m pytest <test_file> -q` for a Python
   project. Report the exact pass/fail count from the output. A green build is never
   proof until the failing test itself passes.
8. Never fake a fix: no swallowing the error, no empty catch that hides it, no test
   changed to expect the wrong result, no "fixed" without running anything. If you
   cannot reproduce it, say so with the command you ran.
9. If a fix fails twice the same way, stop and report the failure as a limit — the same
   error, the same evidence — instead of trying the same change again.
