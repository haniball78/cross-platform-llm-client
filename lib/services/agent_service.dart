import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../core/constants.dart';
import '../models/task_run.dart';
import 'agent_events.dart';
import 'agent_memory_service.dart';
import 'agent_plan.dart';
import 'app_log_service.dart';
import 'background_task_service.dart';
import 'cloud_service.dart';
import 'cluster_service.dart';
import 'context_builder.dart';
import 'guest_paths.dart';
import 'guest_tools.dart';
import 'hive_service.dart';
import 'inference_service.dart';

/// One answer from the brain, naming which model gave it.
class _BrainReply {
  /// 'local' or 'cloud'.
  final String brain;
  final String text;

  /// True when the cloud answered because the local model was missing
  /// or its reply was unusable.
  final bool escalated;

  const _BrainReply(this.brain, this.text, [this.escalated = false]);
}

/// Result of one tool loop, for the chat.
class ToolLoopResult {
  /// The model's final plain-text answer, or null when stopped early.
  final String? finalText;

  /// Visible 'used tool …' lines, in order.
  final List<String> toolUses;
  final bool stopped;
  final bool hitLimit;

  const ToolLoopResult({
    required this.finalText,
    required this.toolUses,
    required this.stopped,
    required this.hitLimit,
  });
}

/// Thrown when the accessibility service is not enabled on the phone.
class _AgentNotAvailable implements Exception {
  final String message;
  const _AgentNotAvailable(this.message);
}

/// Phone tools for the chat model, plus the brain that drives them.
///
/// The chat model — local AND cloud, both — gets two tools:
/// (1) accessibility: tap / swipe / click text / back / home / dump the
/// screen, through the `com.orailnoor.privatelm/agent` channel;
/// (2) wireless debugging: the phone's own wireless-debugging status,
/// the pairing port + code the user saved, and a shell through the
/// full adb client (SPAKE2 pairing + TLS, commands as the shell user)
/// when paired — falling back to a read-only on-device shell when not
/// paired — all through the same `com.orailnoor.privatelm/agent` channel.
///
/// The brain mode decides which model answers each tool round:
/// 'both' (default) asks the loaded local model first and escalates to
/// the cloud provider when it is missing or its reply is unusable;
/// 'local' is on-device only; 'cloud' is the cloud provider only.
/// The tools only run inside [runToolLoop], which the chat starts for
/// one user message. Nothing here runs at boot or in the background
/// by itself.
class AgentService extends GetxService {
  static const _channel = MethodChannel('com.orailnoor.privatelm/agent');

  /// Max tool rounds per user message.
  static const maxToolRounds = 20;

  /// 'both' | 'local' | 'cloud'. Default 'both'.
  final brainMode = 'both'.obs;

  /// The user can turn the phone tools off entirely.
  final toolsEnabled = true.obs;

  /// Extra guest tools (guestDownload, guestSearch). Default on.
  final extraGuestToolsEnabled = true.obs;

  /// Smart planning (plan-first + visible checklist). Default on.
  /// When off, the loop behaves exactly as before: no plan, the model
  /// calls tools freely until it answers in plain text.
  final smartPlanningEnabled = true.obs;

  /// Phase 0 — the current agent run's event log, the Inspector's data
  /// source. Kept in memory only (capped); the persisted error log
  /// stays in AppLogService. A new run clears it.
  final agentEvents = <AgentEvent>[].obs;
  final _agentEventLog = AgentEventLog();

  /// Phase 1 — context estimate of the last model call in this run,
  /// for the Inspector header. Updated by [askModel] on every round.
  final lastContextEstimateTokens = 0.obs;
  final lastContextTurns = 0.obs;

  /// Phase 3 — the active task run (only for task / background
  /// intents; plain chat leaves it null) and its step traces, for
  /// the Inspector. Kept in memory; persisted to Hive at run end.
  final activeTaskRun = Rxn<TaskRun>();
  final taskRunSteps = <StepTrace>[].obs;

  AgentMemoryService? get _memory => Get.isRegistered<AgentMemoryService>()
      ? Get.find<AgentMemoryService>()
      : null;

  BackgroundTaskService? get _bgTasks =>
      Get.isRegistered<BackgroundTaskService>()
          ? Get.find<BackgroundTaskService>()
          : null;

  /// Linux guest first-run setup: 'not_started' | 'downloading' |
  /// 'extracting' | 'installing' | 'ready' | 'ready_no_packages' |
  /// 'failed'. Persisted in Hive so setup never re-runs.
  final guestSetupState = 'not_started'.obs;
  final guestPackagesInstalled = false.obs;

  /// Setup progress 0.0–1.0 and the current status line, polled from
  /// the native setup thread. Drives the first-run screen's bar.
  final guestSetupProgress = 0.0.obs;
  final guestSetupMessage = ''.obs;

  /// The timestamped setup log is forwarded line by line to the app
  /// log (Settings → Logs) — the one place logs live. There is no
  /// separate setup-log observable on purpose: no second log store,
  /// no separate log screen.
  var _setupLogForwarded = 0;

  /// The first-run download screen is dismissed for good once the user
  /// taps "Continue without Linux". Setup stays available from the
  /// Terminal tab.
  final firstRunDismissed = false.obs;

  /// Show the first-run screen until the guest is ready or the user
  /// skips it. Also true while a setup is running or has failed, so
  /// the screen doubles as the progress / retry UI.
  bool get showFirstRun => !firstRunDismissed.value && !guestReady;

  String? _lastCloudProvider;

  @override
  void onInit() {
    super.onInit();
    final hive = Get.find<HiveService>();
    brainMode.value = hive.getSetting<String>(
          AppConstants.keyAgentBrainMode,
          defaultValue: 'both',
        ) ??
        'both';
    toolsEnabled.value = hive.getSetting<bool>(
          AppConstants.keyChatToolsEnabled,
          defaultValue: true,
        ) ??
        true;
    extraGuestToolsEnabled.value = hive.getSetting<bool>(
          AppConstants.keyExtraGuestToolsEnabled,
          defaultValue: true,
        ) ??
        true;
    smartPlanningEnabled.value = hive.getSetting<bool>(
          AppConstants.keySmartPlanningEnabled,
          defaultValue: true,
        ) ??
        true;
    guestSetupState.value = hive.getSetting<String>(
          AppConstants.keyGuestSetupState,
          defaultValue: 'not_started',
        ) ??
        'not_started';
    // A "busy" setup state (downloading / extracting / installing)
    // cannot survive a process restart: the native side always
    // starts at "not_started" with no setup running, so a busy value
    // restored from Hive is stale (seen on-device 2026-11-29: the
    // app restarted mid-extract and the Terminal tab sat on
    // "Extracting the system…" forever, no setup running, no Retry
    // button). Reset it, then pick up the native side's real state —
    // it derives it from the marker file, so an already-extracted
    // guest reports ready even after a restart.
    if (guestSetupState.value == 'downloading' ||
        guestSetupState.value == 'extracting' ||
        guestSetupState.value == 'installing') {
      guestSetupState.value = 'not_started';
    }
    unawaited(refreshGuestSetup());
    guestPackagesInstalled.value = hive.getSetting<bool>(
          AppConstants.keyGuestPackagesInstalled,
          defaultValue: false,
        ) ??
        false;
    firstRunDismissed.value =
        hive.getSetting<bool>('first_run_dismissed', defaultValue: false) ??
            false;
  }

  /// Hides the first-run screen for good. The Linux guest can still be
  /// set up later from the Terminal tab.
  Future<void> dismissFirstRun() async {
    firstRunDismissed.value = true;
    await Get.find<HiveService>()
        .setSetting('first_run_dismissed', true);
  }

  Future<void> setBrainMode(String mode) async {
    if (mode != 'both' && mode != 'local' && mode != 'cloud') return;
    brainMode.value = mode;
    await Get.find<HiveService>()
        .setSetting(AppConstants.keyAgentBrainMode, mode);
  }

  Future<void> setToolsEnabled(bool value) async {
    toolsEnabled.value = value;
    await Get.find<HiveService>()
        .setSetting(AppConstants.keyChatToolsEnabled, value);
  }

  Future<void> setExtraGuestToolsEnabled(bool value) async {
    extraGuestToolsEnabled.value = value;
    await Get.find<HiveService>()
        .setSetting(AppConstants.keyExtraGuestToolsEnabled, value);
  }

  Future<void> setSmartPlanningEnabled(bool value) async {
    smartPlanningEnabled.value = value;
    await Get.find<HiveService>()
        .setSetting(AppConstants.keySmartPlanningEnabled, value);
  }

  void toggleTools() => unawaited(setToolsEnabled(!toolsEnabled.value));

  /// Records one agent event in the run log and mirrors it to the
  /// Inspector's observable list. Never throws: observability must
  /// never break the run it observes.
  void _recordAgentEvent(AgentEvent event) {
    try {
      _agentEventLog.add(event);
      agentEvents.add(event);
      if (agentEvents.length > AppConstants.agentEventMaxEvents) {
        agentEvents.removeRange(
            0, agentEvents.length - AppConstants.agentEventMaxEvents);
      }
    } catch (_) {}
  }

  void _clearAgentEvents() {
    _agentEventLog.clear();
    agentEvents.clear();
  }

  /// Clears the Inspector's event log (Clear button). The next run
  /// refills it; the persisted app log is untouched.
  void clearAgentEvents() => _clearAgentEvents();

  /// Records (or updates, by step index) one step's trace for the
  /// active task run, and mirrors it to the Inspector's list. A
  /// retry replaces the first attempt's trace — one trace per step.
  void _recordStepTrace({
    required TaskRun taskRun,
    required int stepIndex,
    required AgentPlanStep step,
    required String tool,
    required String argsSummary,
    required String resultSummary,
    required StepTraceStatus status,
    required int durationMs,
    required int retryCount,
  }) {
    final trace = StepTrace(
      taskRunId: taskRun.id,
      stepIndex: stepIndex,
      intent: step.text,
      tool: tool,
      argsSummary: argsSummary,
      resultSummary: resultSummary,
      status: status,
      durationMs: durationMs,
      retryCount: retryCount,
    );
    final steps = List<StepTrace>.from(taskRunSteps);
    final at = steps.indexWhere((s) => s.stepIndex == stepIndex);
    if (at >= 0) {
      steps[at] = trace;
    } else {
      steps.add(trace);
    }
    steps.sort((a, b) => a.stepIndex.compareTo(b.stepIndex));
    taskRunSteps.assignAll(steps);
  }

  /// Persists a task run (with its current step traces) to Hive.
  /// Never throws: persistence must never break the run it records.
  Future<void> _persistTaskRun(TaskRun run) async {
    try {
      if (!Get.isRegistered<HiveService>()) return;
      final withSteps = run.copyWith(steps: taskRunSteps.toList());
      await Get.find<HiveService>()
          .saveTaskRun(withSteps.id, withSteps.toMap());
    } catch (_) {}
  }

  // ── Tool loop ─────────────────────────────────────────────────────

  /// Runs one user message through the model with phone tools.
  ///
  /// [history] is the chat history INCLUDING the new user turn;
  /// [lastUserText] is that turn's text. [sessionId] is the current
  /// chat session (for the live session summary); null means no
  /// summary is kept for this run. The model may answer directly
  /// or call one tool per round; each tool result is fed back as the
  /// next message. Stops after [maxToolRounds] rounds, when the model
  /// answers in plain text, or when [shouldStop] turns true. Tool uses
  /// are reported through [onToolUse] as visible 'used tool …' lines.
  ///
  /// Smart planning (on by default, off in Settings → Smart planning):
  /// on the first round the model is asked for a short plan when the
  /// request needs more than one action. With a plan, the loop works
  /// through the steps one at a time, shows a '📋 Plan:' line plus a
  /// '✓/✗ Step N' line per step, allows one corrective retry per step,
  /// and keeps only a one-line summary of each finished step in the
  /// loop's message context: the raw output of the previous step is
  /// replaced by its summary once the next step runs, so at most one
  /// raw result is ever in context — the next step often needs the
  /// last result (e.g. a screen dump before a tap). Without a usable
  /// plan the loop falls back to the free-form path, unchanged.
  ///
  /// Phase 3: the message is first classified by [IntentRouter]. Only
  /// task / background intents create a [TaskRun] (plain chat never
  /// does); the run's steps are traced as [StepTrace]s and shown in
  /// the Inspector. The plan probe accepts a strict JSON plan first
  /// and falls back to the existing PLAN: text path.
  Future<ToolLoopResult> runToolLoop({
    required List<Map<String, String>> history,
    required String lastUserText,
    required String systemPrompt,
    String? sessionId,
    void Function(String line)? onToolUse,
    bool Function()? shouldStop,
  }) async {
    final toolUses = <String>[];
    final messages = List<Map<String, String>>.from(history);
    var lastUserTurn = lastUserText;
    String? finalText;
    var stopped = false;
    var hitLimit = false;

    // Phase 0: a new run replaces the Inspector's event log.
    _clearAgentEvents();
    _recordAgentEvent(
        AgentEvent(kind: AgentEventKind.note, text: 'Agent run started'));

    // Phase 3: classify the request. Only task / background intents
    // get a tracked run; plain chat and single tool calls do not.
    final intent = IntentRouter.classify(lastUserText);
    TaskRun? taskRun;
    if (intent == AgentIntent.task ||
        intent == AgentIntent.background) {
      taskRun = TaskRun(
        id: 'tr_${DateTime.now().microsecondsSinceEpoch}',
        sessionId: sessionId ?? '',
        goal: lastUserText.trim().length > 200
            ? '${lastUserText.trim().substring(0, 200)}…'
            : lastUserText.trim(),
        mode: intent == AgentIntent.background
            ? TaskRunMode.background
            : TaskRunMode.task,
      );
      activeTaskRun.value = taskRun;
      taskRunSteps.clear();
      _recordAgentEvent(AgentEvent(
        kind: AgentEventKind.note,
        text: 'Task started (${taskRun.mode.label}): ${taskRun.goal}',
      ));
      unawaited(_persistTaskRun(taskRun));
    } else {
      // No tracked run for this message: clear the stale one so the
      // Inspector never shows a previous task as the current run.
      activeTaskRun.value = null;
      taskRunSteps.clear();
    }

    // Agent memory (Phase 2): selective retrieval — at most 7 facts
    // ranked for this request — goes through ContextBuilder. When
    // selective retrieval finds nothing, the old full-injection path
    // runs instead (the fallback stays reachable, never deleted).
    final memory = _memory;
    var effectiveSystemPrompt = systemPrompt;
    var selectedFacts = const <String>[];
    String summaryText = '';
    if (memory != null && memory.enabled.value) {
      if (memory.facts.isNotEmpty) {
        selectedFacts = await memory.selectForPrompt(lastUserText);
        if (selectedFacts.isEmpty) {
          effectiveSystemPrompt =
              '$systemPrompt\n\n${AgentMemoryStore.memorySection(memory.facts.toList())}';
        }
      }
      if (sessionId != null && sessionId.isNotEmpty) {
        summaryText = memory.summaryTextFor(sessionId);
      }
    }

    // Plan state. Null until the first round yields a usable plan.
    AgentPlan? plan;
    // Index in [messages] of the latest raw tool-result message, and
    // the one-line summary it collapses to once the next step runs.
    int? rawResultIndex;
    String? rawResultSummary;

    for (var round = 1; round <= maxToolRounds; round++) {
      if (shouldStop?.call() == true) {
        stopped = true;
        break;
      }
      // Prompt for this round: a plan probe on round 1, the current
      // step's goal in plan mode, the tool result otherwise.
      var prompt = lastUserTurn;
      if (round == 1 && smartPlanningEnabled.value && plan == null) {
        prompt = '$lastUserText\n\n$_planProbeInstruction';
      } else if (plan != null) {
        prompt =
            plan.isComplete ? _planDonePrompt(plan) : _planStepPrompt(plan);
      }
      final reply = await askModel(
        prompt: prompt,
        systemPrompt: _toolsSystemPrompt(effectiveSystemPrompt),
        history: messages,
        selectedMemory: selectedFacts,
        sessionSummary: summaryText,
      );
      if (shouldStop?.call() == true) {
        stopped = true;
        break;
      }
      if (reply.escalated) {
        final note =
            'Brain: local model unavailable or unclear — using cloud (${_cloudLabel(_lastCloudProvider)}) instead.';
        toolUses.add(note);
        onToolUse?.call(note);
        _recordAgentEvent(
            AgentEvent(kind: AgentEventKind.note, text: note));
      }
      if (reply.text.startsWith('ERROR')) {
        _logToolFailure('Agent brain error', details: _tail(reply.text, 200));
        _recordAgentEvent(AgentEvent(
          kind: AgentEventKind.error,
          text: 'Brain error',
          details: _tail(reply.text, 200),
        ));
        finalText = reply.text;
        break;
      }
      // Plan probe answer: a usable plan switches the loop to plan
      // mode; anything else falls through to the free-form handling.
      // Strict JSON first, then the existing PLAN: text path — a
      // malformed JSON plan never crashes the loop, it just falls
      // back to text.
      if (round == 1 && plan == null && smartPlanningEnabled.value) {
        final parsed = AgentPlan.tryParseJson(reply.text) ??
            AgentPlan.parse(reply.text);
        if (parsed != null) {
          plan = parsed;
          // A JSON plan carries its goal: use it for the tracked run.
          if (taskRun != null && plan.goal != null) {
            taskRun = taskRun.copyWith(goal: plan.goal!);
            activeTaskRun.value = taskRun;
          }
          final planText = plan.planLine();
          toolUses.add(planText);
          onToolUse?.call(planText);
          _recordAgentEvent(AgentEvent(
            kind: AgentEventKind.plan,
            text: 'Plan created: ${plan.steps.length} steps',
            details: planText,
          ));
          messages.add({'role': 'assistant', 'content': reply.text});
          lastUserTurn = _planStepPrompt(plan);
          // Let the screen settle before the next step.
          await Future.delayed(const Duration(milliseconds: 700));
          continue;
        }
      }
      final call = _parseToolCall(reply.text);
      if (call == null) {
        finalText = reply.text;
        break;
      }
      final name = '${call['tool'] ?? call['action'] ?? ''}';
      // Phase 0: the call itself, then its normalized result.
      final toolStartedAt = DateTime.now();
      _recordAgentEvent(AgentEvent(
        kind: AgentEventKind.tool,
        text: _describeTool(call),
        tool: name,
        round: round,
      ));
      final result = await executeTool(call);
      final toolDurationMs =
          DateTime.now().difference(toolStartedAt).inMilliseconds;
      final normalized = ResultNormalizer.normalize(result);
      _recordAgentEvent(AgentEvent(
        kind: AgentEventKind.tool,
        text: '$name: ${normalized.summary}',
        details: normalized.evidence,
        tool: name,
        round: round,
        durationMs: toolDurationMs,
        failed: !normalized.ok,
      ));
      // One log line per failed tool call. Tools that self-log their
      // own failures (guestShell/guestWrite/guestRead/guestList/
      // wirelessShell, and any native 'error:' result) are skipped
      // here so a failure is never logged twice.
      const selfLoggedTools = {
        'guestShell',
        'guestWrite',
        'guestRead',
        'guestList',
        'wirelessShell',
      };
      if (AgentPlan.looksFailed(result) &&
          !selfLoggedTools.contains(name) &&
          !result.startsWith('error:')) {
        _logToolFailure('Tool $name failed', details: _tail(result));
      }
      final line =
          '🔧 used tool [${reply.brain}${reply.brain == 'cloud' ? '/${_cloudLabel(_lastCloudProvider)}' : ''}]: ${_describeTool(call)} → $result';
      toolUses.add(line);
      onToolUse?.call(line);

      final step = plan?.current;
      if (plan != null && step != null) {
        // ── Plan mode: one tool call is one attempt at the step. ──
        final stepIndex = plan.currentIndex;
        // Phase 3: deterministic verification first (exit code, plus
        // doneWhen awareness for JSON plans). The verdict is identical
        // to looksFailed — the verifier never changes the outcome, it
        // only adds the reason.
        final verification = StepVerifier.verify(
          toolResult: result,
          doneWhen: step.doneWhen,
          toolHint: step.toolHint,
        );
        final failed = !verification.verified;
        // Phase 3: trace this step attempt for the Inspector.
        if (taskRun != null) {
          _recordStepTrace(
            taskRun: taskRun,
            stepIndex: stepIndex,
            step: step,
            tool: name,
            argsSummary: _describeTool(call),
            resultSummary: normalized.summary,
            status: failed
                ? (step.retried
                    ? StepTraceStatus.failed
                    : StepTraceStatus.doing)
                : StepTraceStatus.done,
            durationMs: toolDurationMs,
            retryCount: step.retried ? 1 : 0,
          );
        }
        if (!failed) {
          step.status = AgentPlanStepStatus.done;
          step.summary = AgentPlan.summarizeResult(result);
          final done = plan.doneLine(stepIndex);
          toolUses.add(done);
          onToolUse?.call(done);
          _recordAgentEvent(AgentEvent(
            kind: AgentEventKind.verify,
            text: 'Step ${stepIndex + 1} done: ${step.text}',
            details: verification.reason,
          ));
        } else if (!step.retried) {
          // One corrective retry, then the step is failed for good.
          // Mark it 'doing' so the next round sends the retry prompt
          // with the failure summary (and the summary line below reads
          // 'failed, retrying', not 'failed').
          step.status = AgentPlanStepStatus.doing;
          step.retried = true;
          final retryLine =
              '↻ Step ${stepIndex + 1} failed — retrying once: ${step.text}';
          toolUses.add(retryLine);
          onToolUse?.call(retryLine);
          _recordAgentEvent(AgentEvent(
            kind: AgentEventKind.verify,
            text: 'Step ${stepIndex + 1} failed — retrying: ${step.text}',
            details: verification.reason,
          ));
        } else {
          step.status = AgentPlanStepStatus.failed;
          step.summary = AgentPlan.summarizeResult(result);
          final failedLine = plan.failedLine(stepIndex);
          toolUses.add(failedLine);
          onToolUse?.call(failedLine);
          _recordAgentEvent(AgentEvent(
            kind: AgentEventKind.verify,
            text: 'Step ${stepIndex + 1} failed: ${step.text}',
            details: verification.reason,
          ));
        }
        // The previous step's raw output collapses to its summary;
        // the new raw result stays for one round (the next step may
        // need it), then collapses the same way.
        if (rawResultIndex != null && rawResultSummary != null) {
          messages[rawResultIndex] = {
            'role': 'user',
            'content': rawResultSummary,
          };
        }
        messages.add({'role': 'assistant', 'content': reply.text});
        messages.add({
          'role': 'user',
          'content': 'Tool $name result:\n$result',
        });
        rawResultIndex = messages.length - 1;
        final state = !failed
            ? 'done'
            : (step.status == AgentPlanStepStatus.doing
                ? 'failed, retrying'
                : 'failed');
        rawResultSummary =
            'Step ${stepIndex + 1} $state: ${AgentPlan.summarizeResult(result)}';
        // Next round's prompt: retry the step, move to the next one,
        // or ask for the final answer when the plan is over.
        if (failed && step.status == AgentPlanStepStatus.doing) {
          lastUserTurn = _planStepPrompt(
            plan,
            failedSummary: AgentPlan.summarizeResult(result),
          );
        } else {
          lastUserTurn =
              plan.isComplete ? _planDonePrompt(plan) : _planStepPrompt(plan);
        }
      } else {
        messages.add({'role': 'assistant', 'content': reply.text});
        lastUserTurn = 'Tool $name result:\n$result\n'
            'Continue with the instruction. When done, reply with your '
            'final answer as plain text.';
        messages.add({'role': 'user', 'content': lastUserTurn});
      }
      // Let the screen settle before the next dump.
      await Future.delayed(const Duration(milliseconds: 700));
      if (round == maxToolRounds) {
        hitLimit = true;
        finalText = reply.text;
      }
    }

    if (hitLimit) {
      _recordAgentEvent(AgentEvent(
        kind: AgentEventKind.note,
        text: 'Stopped after $maxToolRounds tool rounds',
      ));
    } else if (stopped) {
      _recordAgentEvent(AgentEvent(
        kind: AgentEventKind.note,
        text: 'Stopped by the user',
      ));
    }

    // Phase 3: finalize the tracked run (if any) and persist it.
    // Phase 2: update the live session summary from this run's
    // outcomes (delta — decisions from finished steps, open loops
    // from failed ones). Both are best-effort and never change the
    // answer the user sees.
    if (taskRun != null) {
      final finalStatus = stopped
          ? TaskRunStatus.stopped
          : (plan == null
              ? TaskRunStatus.done
              : (plan.allDone
                  ? TaskRunStatus.done
                  : TaskRunStatus.failed));
      taskRun = taskRun.copyWith(status: finalStatus);
      activeTaskRun.value = taskRun;
      await _persistTaskRun(taskRun);
    }
    if (memory != null &&
        memory.enabled.value &&
        sessionId != null &&
        sessionId.isNotEmpty) {
      final completed = plan == null
          ? const <String>[]
          : plan.steps
              .where((s) => s.status == AgentPlanStepStatus.done)
              .map((s) => s.text)
              .toList();
      final failedSteps = plan == null
          ? const <String>[]
          : plan.steps
              .where((s) => s.status == AgentPlanStepStatus.failed)
              .map((s) => s.text)
              .toList();
      try {
        await memory.updateSummary(
          sessionId: sessionId,
          recentTurns: messages,
          completedSteps: completed,
          failedSteps: failedSteps,
        );
      } catch (_) {}
    }

    return ToolLoopResult(
      finalText: finalText,
      toolUses: toolUses,
      stopped: stopped,
      hitLimit: hitLimit,
    );
  }

  /// Asks the model for a short plan on the first round, or for a
  /// direct tool call when the request needs just one action. The plan
  /// goes through the normal brain (local first, cloud on failure), so
  /// a complex plan can escalate to the cloud like any other round.
  /// Phase 3: the plan is asked for as strict JSON first (goal +
  /// steps with doneWhen + toolHint); the plain PLAN: text format
  /// stays as the fallback the loop accepts when JSON is malformed.
  static const _planProbeInstruction =
      'If this request needs more than one action, reply with ONLY a '
      'short plan — at most 5 steps, one action each — as JSON:\n'
      '{"goal": "<what to achieve>", "steps": [{"id": 1, "title": '
      '"<first action>", "doneWhen": "<how to know it worked>", '
      '"toolHint": "<tool name>"}]}\n'
      'If you cannot write JSON, use this plain format instead:\nPLAN:\n'
      '1. <first action>\n2. <second action>\n'
      'If it needs just one action, reply with the tool call directly '
      'as usual. If it needs no action at all, just answer in plain text.';

  /// Prompt for the current step: the step's goal, or a retry after a
  /// failed attempt (one retry max — the loop enforces the cap).
  /// A JSON plan's toolHint is appended as a suggestion, never an
  /// order — the model still picks the tool.
  String _planStepPrompt(AgentPlan plan, {String? failedSummary}) {
    final step = plan.current!;
    final n = plan.currentIndex + 1;
    final hint = step.toolHint != null && step.toolHint!.isNotEmpty
        ? ' Suggested tool: ${step.toolHint}.'
        : '';
    if (failedSummary != null) {
      return 'Step $n of ${plan.steps.length} ("${step.text}") — the last '
          'attempt failed: $failedSummary. Try once more with a corrected '
          'tool call.$hint';
    }
    return 'Step $n of ${plan.steps.length}: "${step.text}". Reply with '
        'exactly one JSON tool call for this step, no other text.$hint';
  }

  /// Prompt once every step is done or failed: ask for the final answer.
  String _planDonePrompt(AgentPlan plan) {
    final done =
        plan.steps.where((s) => s.status == AgentPlanStepStatus.done).length;
    return 'All ${plan.steps.length} plan steps are done ($done '
        'succeeded). Reply with your final answer as plain text.';
  }

  // ── Brain: local first, cloud on failure ──────────────────────────

  /// Answers one prompt with the brain selected by [brainMode].
  /// Local-first in 'both': when the local model is missing, or its
  /// reply tries to call a tool but the JSON is broken after one retry,
  /// the round escalates to the cloud provider.
  /// [selectedMemory] are the Phase 2 facts ranked for this run and
  /// [sessionSummary] the live session summary — both flow into the
  /// budgeted packet (ContextBuilder), never into the loop's own list.
  Future<_BrainReply> askModel({
    required String prompt,
    required String systemPrompt,
    List<Map<String, String>>? history,
    List<String> selectedMemory = const [],
    String sessionSummary = '',
  }) async {
    final mode = brainMode.value;
    // Phase 1: the model sees the budgeted packet — last N turns plus
    // only the last tool result — not the loop's full message list.
    // The loop keeps its own working list untouched; only what is
    // sent is budgeted.
    final packet = ContextBuilder.build(
      systemPrompt: systemPrompt,
      history: history ?? const [],
      selectedMemory: selectedMemory,
      sessionSummary: sessionSummary,
    );
    lastContextEstimateTokens.value = packet.estimatedTokens;
    lastContextTurns.value = packet.turnsKept;
    final budgetedSystem = packet.systemPrompt;
    final budgetedHistory = packet.turns;
    if (mode == 'cloud') {
      return _BrainReply(
          'cloud', await _askCloud(prompt, budgetedSystem, budgetedHistory));
    }
    if (_hasLocalModel) {
      final reply = await _askLocal(prompt, budgetedSystem, budgetedHistory);
      if (mode == 'local') return _BrainReply('local', reply);
      if (_looksLikeToolCall(reply) && _parseToolCall(reply) == null) {
        final retry = await _askLocal(
          '$prompt\nReply with only the JSON tool call, no other text.',
          budgetedSystem,
          budgetedHistory,
        );
        if (_parseToolCall(retry) != null) return _BrainReply('local', retry);
        final cloud = await _askCloud(prompt, budgetedSystem, budgetedHistory);
        return _BrainReply('cloud', cloud, true);
      }
      return _BrainReply('local', reply);
    }
    if (mode == 'local') {
      return const _BrainReply(
        'local',
        'ERROR: No local model loaded. Load a GGUF or LiteRT-LM model first.',
      );
    }
    final cloud = await _askCloud(prompt, budgetedSystem, budgetedHistory);
    return _BrainReply('cloud', cloud, true);
  }

  bool get _hasLocalModel {
    if (!Get.isRegistered<InferenceService>()) return false;
    return Get.find<InferenceService>().isModelLoaded.value;
  }

  /// The already-loaded local model, same path the chat uses.
  Future<String> _askLocal(
    String prompt,
    String systemPrompt,
    List<Map<String, String>>? history,
  ) {
    return Get.find<InferenceService>().generate(
      prompt: prompt,
      systemPrompt: systemPrompt,
      conversationHistory: history,
      source: 'agent',
      maxTokens: 320,
    );
  }

  /// The cloud provider: Groq when its key is saved, otherwise the
  /// provider selected in Settings. Reports plainly when no key exists.
  Future<String> _askCloud(
    String prompt,
    String systemPrompt,
    List<Map<String, String>>? history,
  ) async {
    if (!Get.isRegistered<CloudService>()) {
      return 'ERROR: Cloud service is not available on this build.';
    }
    final cloud = Get.find<CloudService>();
    final provider = cloud.agentCloudProvider;
    if (provider == null) {
      return 'ERROR: No cloud API key saved. Add a Groq key (or another '
          'provider key) in Settings → Cloud.';
    }
    _lastCloudProvider = provider;
    final prior = history ?? [];
    // _askLocal passes [prompt] directly to the model. The cloud path
    // must do the same: plan-mode prompts are not stored in [history],
    // so dropping them made cloud planning impossible. Free-form mode
    // already adds the same turn to [history] — don't duplicate it.
    final last = prior.isEmpty ? null : prior.last;
    final needsPrompt = last == null ||
        last['role'] != 'user' ||
        last['content'] != prompt;
    return cloud.sendMessageAs(
      provider,
      messages: [
        {'role': 'system', 'content': systemPrompt},
        ...prior,
        if (needsPrompt) {'role': 'user', 'content': prompt},
      ],
      maxTokens: 320,
    );
  }

  static const _cloudLabels = {
    'groq': 'Groq',
    'cerebras': 'Cerebras',
    'mistral': 'Mistral',
    'openrouter': 'OpenRouter',
    'deepseek': 'DeepSeek',
    'openai': 'OpenAI',
    'anthropic': 'Anthropic',
    'google': 'Gemini',
    'kimi': 'Kimi',
    'nvidia': 'NVIDIA',
    'custom': 'Custom',
  };

  String _cloudLabel(String? provider) =>
      _cloudLabels[provider] ?? provider ?? 'cloud';

  // ── Tool calls ────────────────────────────────────────────────────

  static const _toolsBaseSuffix = '\n\nPhone tools — you can '
      'control this phone. To use one, reply with exactly one JSON '
      'object and no other text:\n'
      '{"tool":"tap","x":120,"y":300} — tap at dp coordinates;\n'
      '{"tool":"clickText","text":"Settings"} — tap the item with this text;\n'
      '{"tool":"swipe","x1":200,"y1":600,"x2":200,"y2":200};\n'
      '{"tool":"back"}; {"tool":"home"}; {"tool":"recents"};\n'
      '{"tool":"dumpScreen"} — lists visible texts with dp bounds '
      '(* = clickable); use it first when you need to see the screen;\n'
      '{"tool":"wirelessStatus"} — wireless debugging status: on/off, '
      'Wi-Fi IP, port, pairing;\n'
      '{"tool":"wirelessShell","command":"getprop ro.build.version.sdk"} — '
      'runs one command on this phone. When paired it runs as the shell '
      'user (getprop, settings get/put, pm list/grant/revoke, dumpsys, '
      'logcat, ip, ps, input, svc, cmd, am start, uiautomator dump, '
      'screencap); when not paired it runs a read-only app shell and '
      'says so. If you need shell-user power and the status says not '
      'paired, tell the user to pair from the Server view.\n'
      'Linux guest tools — an Ubuntu system inside this app, as fake '
      'root (python3, git, nodejs when installed):\n'
      '{"tool":"guestShell","command":"ls -la","timeout":30} — runs one '
      'command in the guest bash; pipes, redirects and && work; the '
      'working directory persists across calls;\n'
      '{"tool":"guestWrite","path":"notes.md","content":"..."} — writes '
      'a file (max 100 KB per call, creates parent dirs); relative '
      'paths live under /home/agent;\n'
      '{"tool":"guestRead","path":"notes.md"} — reads a file;\n'
      '{"tool":"guestList","path":"/home/agent"} — lists a directory.\n'
      'Shared with the phone: /phone (this app\u2019s files), /sdcard '
      '(shared files), /shared (/sdcard/PrivateLM) — the guest file '
      'tools can read and write real phone files there.\n';

  static const _toolsClosingSuffix = 'Choose the tool for the job: '
      'accessibility (tap, clickText, dumpScreen) for anything on the '
      'screen, wirelessShell for phone system commands, guest tools for '
      'files and Linux commands, backgroundShell for long commands that '
      'should keep running in the background — you decide per step.\n'
      'Work one step at a time: finish the current step before starting '
      'the next. If a remembered fact already answers the request, use '
      'it instead of acting.\n'
      'Tap only on coordinates from the dump. After a tool result, '
      'continue until done, then reply with your final answer as plain text.';

  /// The tool list the model sees. Tools whose toggle is off are not
  /// listed here, and executeTool rejects their calls too.
  String _buildToolsSuffix() {
    final buffer = StringBuffer(_toolsBaseSuffix);
    final memory = _memory;
    if (memory != null && memory.enabled.value) {
      buffer.write(
        '{"tool":"remember","fact":"the user prefers dark mode"} — '
        'remember one short fact about the user for later chats;\n',
      );
    }
    if (extraGuestToolsEnabled.value) {
      buffer.write(
        '{"tool":"guestDownload","url":"https://example.com/file.zip",'
        '"path":"file.zip"} — downloads a file into the guest '
        '(max 100 MB, 60 s);\n',
      );
      buffer.write(
        '{"tool":"guestSearch","query":"TODO","path":"/home/agent"} — '
        'searches file contents in the guest (max 20 matching lines);\n',
      );
    }
    final bg = _bgTasks;
    if (bg != null && bg.enabled.value) {
      buffer.write(
        '{"tool":"backgroundShell","command":"apt-get update"} — runs a '
        'long command in the background and returns its job id at once; '
        'check it in Settings → Background tasks;\n',
      );
    }
    buffer.write(_toolsClosingSuffix);
    return buffer.toString();
  }

  String _toolsSystemPrompt(String base) => base + _buildToolsSuffix();

  bool _looksLikeToolCall(String reply) =>
      reply.contains('"tool"') || reply.contains('"action"');

  /// Extracts the first JSON object from the model reply, or null when
  /// there is no balanced `{...}` block in it. Tolerates ```json fences.
  Map<String, dynamic>? _parseToolCall(String reply) {
    var text = reply.trim();
    if (text.startsWith('```')) {
      final end = text.indexOf('```', 3);
      if (end > 3) text = text.substring(3, end).trim();
      if (text.startsWith('json')) text = text.substring(4).trim();
    }
    final start = text.indexOf('{');
    if (start < 0) return null;
    var depth = 0;
    var inString = false;
    var escaped = false;
    for (var i = start; i < text.length; i++) {
      final c = text[i];
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (c == '\\') {
          escaped = true;
        } else if (c == '"') {
          inString = false;
        }
        continue;
      }
      if (c == '"') {
        inString = true;
      } else if (c == '{') {
        depth++;
      } else if (c == '}') {
        depth--;
        if (depth == 0) {
          try {
            final decoded = jsonDecode(text.substring(start, i + 1));
            if (decoded is Map<String, dynamic>) {
              final tool = decoded['tool'] ?? decoded['action'];
              if (tool is String && tool.isNotEmpty) return decoded;
            }
          } catch (_) {
            return null;
          }
          return null;
        }
      }
    }
    return null;
  }

  /// Executes one parsed tool call and returns a short result string
  /// for the model. Never throws: failures are reported as text.
  Future<String> executeTool(Map<String, dynamic> call) async {
    final name = '${call['tool'] ?? call['action'] ?? ''}';
    try {
      switch (name) {
        case 'tap':
          final x = (call['x'] as num?)?.toDouble();
          final y = (call['y'] as num?)?.toDouble();
          if (x == null || y == null) return 'tap failed: x and y are required';
          final ok = await _callBool('agentTap', {'x': x, 'y': y});
          return ok ? 'tapped ($x, $y)' : 'tap failed';
        case 'swipe':
          final x1 = (call['x1'] as num?)?.toDouble();
          final y1 = (call['y1'] as num?)?.toDouble();
          final x2 = (call['x2'] as num?)?.toDouble();
          final y2 = (call['y2'] as num?)?.toDouble();
          if (x1 == null || y1 == null || x2 == null || y2 == null) {
            return 'swipe failed: x1, y1, x2, y2 are required';
          }
          final ok = await _callBool(
            'agentSwipe',
            {'x1': x1, 'y1': y1, 'x2': x2, 'y2': y2},
          );
          return ok ? 'swiped ($x1,$y1) → ($x2,$y2)' : 'swipe failed';
        case 'clickText':
          final text = '${call['text'] ?? ''}';
          if (text.isEmpty) return 'clickText failed: text is required';
          final ok = await _callBool('agentClickText', {'text': text});
          return ok ? 'clicked "$text"' : 'nothing matching "$text" found';
        case 'back':
          return await _callBool('agentBack') ? 'went back' : 'back failed';
        case 'home':
          return await _callBool('agentHome') ? 'went home' : 'home failed';
        case 'recents':
          return await _callBool('agentRecents')
              ? 'opened recents'
              : 'recents failed';
        case 'dumpScreen':
          final dump = await _dumpScreen();
          if (dump.isEmpty) {
            return 'Screen is empty or the accessibility service cannot read it.';
          }
          return 'Screen:\n$dump';
        case 'wirelessStatus':
          return await wirelessStatus();
        case 'wirelessShell':
          final command = '${call['command'] ?? ''}'.trim();
          if (command.isEmpty) {
            return 'wirelessShell failed: command is required';
          }
          return await wirelessShell(command);
        case 'guestShell':
          final command = '${call['command'] ?? ''}'.trim();
          if (command.isEmpty) {
            return 'guestShell failed: command is required';
          }
          final timeout = (call['timeout'] as num?)?.toInt() ?? 30;
          return await guestShell(command, timeout: timeout);
        case 'guestWrite':
          final path = '${call['path'] ?? ''}';
          final content = '${call['content'] ?? ''}';
          if (path.isEmpty) return 'guestWrite failed: path is required';
          return await guestWrite(path, content);
        case 'guestRead':
          final path = '${call['path'] ?? ''}';
          if (path.isEmpty) return 'guestRead failed: path is required';
          return await guestRead(path);
        case 'guestList':
          final path = '${call['path'] ?? ''}';
          return await guestList(path.isEmpty ? '/home/agent' : path);
        case 'remember':
          final memory = _memory;
          if (memory == null || !memory.enabled.value) {
            return 'Agent memory is off — turn it on in Settings → Agent '
                'memory.';
          }
          final fact = '${call['fact'] ?? ''}';
          if (fact.trim().isEmpty) {
            return 'remember failed: fact is required';
          }
          final saved = await memory.remember(fact);
          return saved
              ? 'Remembered: ${fact.trim()}'
              : 'remember failed: fact is empty, too long, or already '
                  'remembered';
        case 'guestDownload':
          if (!extraGuestToolsEnabled.value) {
            return 'Extra guest tools are off — turn them on in '
                'Settings → Agent.';
          }
          final url = '${call['url'] ?? ''}';
          final dlPath = '${call['path'] ?? ''}';
          if (url.isEmpty || dlPath.isEmpty) {
            return 'guestDownload failed: url and path are required';
          }
          return await guestDownload(url, dlPath);
        case 'guestSearch':
          if (!extraGuestToolsEnabled.value) {
            return 'Extra guest tools are off — turn them on in '
                'Settings → Agent.';
          }
          final query = '${call['query'] ?? ''}';
          final searchPath = '${call['path'] ?? ''}';
          if (query.isEmpty) {
            return 'guestSearch failed: query is required';
          }
          return await guestSearch(
            query,
            searchPath.isEmpty ? '/home/agent' : searchPath,
          );
        case 'backgroundShell':
          final bg = _bgTasks;
          if (bg == null || !bg.enabled.value) {
            return 'Background tasks are off — turn them on in '
                'Settings → Background tasks.';
          }
          final command = '${call['command'] ?? ''}'.trim();
          if (command.isEmpty) {
            return 'backgroundShell failed: command is required';
          }
          final jobId = await bg.enqueue(command);
          if (jobId == null) {
            return 'backgroundShell failed: the Linux guest is not set '
                'up yet — open the Terminal tab to set it up.';
          }
          return 'Background job started (id: $jobId). It keeps running '
              'while the app is in the background; see Settings → '
              'Background tasks.';
        default:
          return 'Unknown tool "$name". Available tools: tap, clickText, '
              'swipe, back, home, recents, dumpScreen, wirelessStatus, '
              'wirelessShell, guestShell, guestWrite, guestRead, guestList, '
              'remember, guestDownload, guestSearch, backgroundShell.';
      }
    } on _AgentNotAvailable catch (e) {
      return e.message;
    } catch (e) {
      return 'Tool error: $e';
    }
  }

  // ── Wireless debugging (phone-only) ───────────────────────────────

  /// Wireless-debugging status for the model: the system toggle, the
  /// Wi-Fi IP, the adb port when the system exposes one, the pairing
  /// state, and the pairing info the user saved in the Server view.
  /// When paired, wirelessShell runs through the full adb client as
  /// the shell user; when not paired it falls back to the read-only
  /// on-device shell and says so in its result.
  Future<String> wirelessStatus() async {
    final wifi = Get.isRegistered<ClusterService>()
        ? Get.find<ClusterService>().wifiAddress.value
        : null;
    final buffer = StringBuffer('Wireless debugging:\n');
    buffer.writeln('- Wi-Fi IP: ${wifi ?? 'not on Wi-Fi'}');
    var toggle = 'unknown';
    var port = '';
    var paired = false;
    var guid = '';
    try {
      final status =
          await _channel.invokeMethod<Map>('agentWirelessStatus');
      if (status != null) {
        toggle = status['wirelessDebugging'] == true ? 'ON' : 'OFF';
        port = '${status['adbTcpPort'] ?? ''}';
        paired = status['paired'] == true;
        guid = '${status['guid'] ?? ''}';
      }
    } catch (_) {}
    buffer.writeln('- Wireless debugging: $toggle');
    if (toggle == 'OFF') {
      buffer.writeln(
        '  Turn it on in Settings → Developer options → Wireless debugging.',
      );
    }
    buffer.writeln(
      '- ADB port: ${port.isEmpty ? 'not exposed by the system (wireless debugging uses a random port — enter it in the Server view)' : port}',
    );
    buffer.writeln(
      '- Paired: ${paired ? 'yes${guid.isNotEmpty ? ' (device GUID $guid)' : ''} — wirelessShell runs as the shell user' : 'no — wirelessShell runs a read-only app shell until paired'}',
    );
    buffer.writeln('- Pairing: ${wirelessPairingSummary()}');
    return buffer.toString().trim();
  }

  /// Runs one command on this phone. When paired it goes through the
  /// full adb client as the shell user; otherwise the native side
  /// falls back to the read-only app shell and labels the result.
  /// The native side enforces the allowlist and the timeout.
  Future<String> wirelessShell(String command) async {
    final hive =
        Get.isRegistered<HiveService>() ? Get.find<HiveService>() : null;
    final connectPort = int.tryParse(
          hive?.getSetting<String>(
                AppConstants.keyWirelessConnectPort,
                defaultValue: '',
              ) ??
              '',
        ) ??
        0;
    final out = await _callString('agentWirelessShell', {
      'command': command,
      'connectPort': connectPort,
    });
    if (out.isEmpty) {
      _logToolFailure('wirelessShell failed: no output',
          details: 'command: ${_short(command)}');
      return 'wirelessShell failed: no output';
    }
    if (out.startsWith('error:')) {
      _logToolFailure('wirelessShell failed',
          details: 'command: ${_short(command)}\n${_tail(out)}');
      return out;
    }
    if (out.startsWith('exit=')) {
      final code = int.tryParse(out.split('\n').first.substring(5).trim());
      if (code != null && code != 0) {
        _logToolFailure('wirelessShell failed (exit=$code)',
            details: 'command: ${_short(command)}\n${_tail(out)}');
      }
    }
    return out;
  }

  // ── Linux guest (Ubuntu under proot) ──────────────────────────────

  bool get guestReady =>
      guestSetupState.value == 'ready' ||
      guestSetupState.value == 'ready_no_packages';

  /// Starts the first-run guest setup and polls its status until it
  /// finishes or fails. The Terminal tab observes [guestSetupState].
  Future<void> startGuestSetup() async {
    if (guestReady) return;
    try {
      await _channel.invokeMethod('agentGuestSetupStart');
    } catch (_) {
      return;
    }
    await refreshGuestSetup();
    while (guestSetupState.value != 'ready' &&
        guestSetupState.value != 'ready_no_packages' &&
        guestSetupState.value != 'failed') {
      await Future.delayed(const Duration(seconds: 1));
      await refreshGuestSetup();
    }
  }

  Future<void> refreshGuestSetup() async {
    try {
      final status = await _channel
          .invokeMapMethod<String, dynamic>('agentGuestSetupStatus');
      if (status == null) return;
      final state = '${status['state'] ?? ''}';
      if (state.isNotEmpty) guestSetupState.value = state;
      guestPackagesInstalled.value = status['packagesInstalled'] == true;
      final progress = status['progress'];
      if (progress is num) guestSetupProgress.value = progress.toDouble();
      final message = status['message'];
      if (message is String && message.isNotEmpty) {
        guestSetupMessage.value = message;
      }
      final log = status['log'];
      if (log is String && log.isNotEmpty) {
        final lines =
            log.split('\n').where((l) => l.trim().isNotEmpty).toList();
        // A fresh run clears the native log, so fewer lines than
        // forwarded means: start over from the first line.
        if (lines.length < _setupLogForwarded) _setupLogForwarded = 0;
        if (Get.isRegistered<AppLogService>() &&
            lines.length > _setupLogForwarded) {
          final appLog = Get.find<AppLogService>();
          for (final line in lines.sublist(_setupLogForwarded)) {
            if (line.contains('FAILED')) {
              appLog.error(line);
            } else {
              appLog.info(line);
            }
          }
          _setupLogForwarded = lines.length;
        }
      }
      final hive =
          Get.isRegistered<HiveService>() ? Get.find<HiveService>() : null;
      if (hive != null) {
        await hive.setSetting(
            AppConstants.keyGuestSetupState, guestSetupState.value);
        await hive.setSetting(AppConstants.keyGuestPackagesInstalled,
            guestPackagesInstalled.value);
      }
    } catch (_) {}
  }

  Future<void> retryGuestPackages() async {
    try {
      await _channel.invokeMethod('agentGuestSetupRetry');
    } catch (_) {}
    await refreshGuestSetup();
  }

  Future<String> guestShell(String command, {int timeout = 30}) async {
    if (!guestReady) {
      return 'guestShell failed: the Linux guest is not set up yet — open '
          'the Terminal tab to set it up.';
    }
    final out = await _callString('agentGuestShell', {
      'command': command,
      'timeout': timeout.clamp(1, 120),
    });
    if (out.isEmpty) {
      _logToolFailure('guestShell failed: no output',
          details: 'command: ${_short(command)}');
      return 'guestShell failed: no output';
    }
    if (out.startsWith('error:')) {
      _logToolFailure('guestShell failed',
          details: 'command: ${_short(command)}\n${_tail(out)}');
      return out;
    }
    if (out.startsWith('exit=')) {
      final code = int.tryParse(out.split('\n').first.substring(5).trim());
      if (code != null && code != 0) {
        _logToolFailure('guestShell failed (exit=$code)',
            details: 'command: ${_short(command)}\n${_tail(out)}');
      }
    }
    return out;
  }

  Future<String> guestWrite(String path, String content) async {
    if (!guestReady) {
      return 'guestWrite failed: the Linux guest is not set up yet — open '
          'the Terminal tab to set it up.';
    }
    final normalized = GuestPaths.normalize(path);
    if (normalized.isEmpty) {
      return 'guestWrite failed: path escapes the guest ($path)';
    }
    if (!GuestPaths.isWriteAllowed(normalized)) {
      return 'guestWrite failed: writes are only allowed under '
          '/home/agent, /phone, /sdcard or /shared ($path)';
    }
    final out = await _callString('agentGuestWrite', {
      'path': normalized,
      'content': content,
    });
    if (out.isEmpty || out.startsWith('guestWrite failed')) {
      _logToolFailure(
        out.isEmpty ? 'guestWrite failed: no output' : out.split('\n').first,
        details: 'path: ${_short(normalized)}',
      );
    }
    return out.isEmpty ? 'guestWrite failed: no output' : out;
  }

  Future<String> guestRead(String path) async {
    if (!guestReady) {
      return 'guestRead failed: the Linux guest is not set up yet — open '
          'the Terminal tab to set it up.';
    }
    final normalized = GuestPaths.normalize(path);
    if (normalized.isEmpty) {
      return 'guestRead failed: path escapes the guest ($path)';
    }
    final out = await _callString('agentGuestRead', {'path': normalized});
    if (out.isEmpty || out.startsWith('guestRead failed')) {
      _logToolFailure(
        out.isEmpty ? 'guestRead failed: no output' : out.split('\n').first,
        details: 'path: ${_short(normalized)}',
      );
    }
    return out.isEmpty ? 'guestRead failed: no output' : out;
  }

  Future<String> guestList(String path) async {
    if (!guestReady) {
      return 'guestList failed: the Linux guest is not set up yet — open '
          'the Terminal tab to set it up.';
    }
    final normalized = GuestPaths.normalize(path);
    if (normalized.isEmpty) {
      return 'guestList failed: path escapes the guest ($path)';
    }
    final out = await _callString('agentGuestList', {'path': normalized});
    if (out.isEmpty || out.startsWith('guestList failed')) {
      _logToolFailure(
        out.isEmpty ? 'guestList failed: no output' : out.split('\n').first,
        details: 'path: ${_short(normalized)}',
      );
    }
    return out.isEmpty ? 'guestList failed: no output' : out;
  }

  /// Downloads a URL into the guest with curl (follows redirects,
  /// 60 s, 100 MB cap). The path must be writable inside the guest.
  Future<String> guestDownload(String url, String path) async {
    if (!guestReady) {
      return 'guestDownload failed: the Linux guest is not set up yet — '
          'open the Terminal tab to set it up.';
    }
    final error = GuestDownloadArgs.validate(url, path);
    if (error != null) return 'guestDownload failed: $error';
    final normalized = GuestPaths.normalize(path);
    final command = GuestDownloadArgs.buildCommand(url, normalized);
    final out = await guestShell(command, timeout: 120);
    if (out.startsWith('error:')) return out;
    return GuestDownloadArgs.parseResult(out, normalized);
  }

  /// Case-insensitive recursive search of file contents in the guest.
  Future<String> guestSearch(String query, String path) async {
    if (!guestReady) {
      return 'guestSearch failed: the Linux guest is not set up yet — '
          'open the Terminal tab to set it up.';
    }
    final error = GuestSearchArgs.validate(query, path);
    if (error != null) return 'guestSearch failed: $error';
    final normalized = GuestPaths.normalize(path);
    final command = GuestSearchArgs.buildCommand(query, normalized);
    final out = await guestShell(command, timeout: 120);
    if (out.startsWith('error:')) return out;
    final body = out.contains('\n') ? out.substring(out.indexOf('\n') + 1) : '';
    return GuestSearchArgs.formatResults(body, normalized);
  }

  /// Interrupts the running guest command (background task cancel).
  Future<void> interruptGuest() async {
    try {
      await _channel.invokeMethod('agentGuestInterrupt');
    } catch (_) {}
  }

  /// Pairs this app with the phone's own wireless debugging, using
  /// the port + 6-digit code the user typed in the Server view.
  /// Returns the result line to show the user.
  Future<String> pairWireless({
    required String port,
    required String code,
  }) async {
    final p = int.tryParse(port.trim());
    if (p == null || p < 1 || p > 65535) return 'Port must be 1–65535.';
    if (!RegExp(r'^\d{6}$').hasMatch(code.trim())) {
      return 'Pairing code must be the 6 digits shown on the phone.';
    }
    final out = await _callString('agentWirelessPair', {
      'port': p,
      'code': code.trim(),
    });
    if (out.isEmpty) {
      _logToolFailure('Wireless pairing failed: no answer from the phone.',
          details: 'port: $p');
      return 'Pairing failed: no answer from the phone.';
    }
    if (out.startsWith('error:')) {
      _logToolFailure('Wireless pairing failed',
          details: 'port: $p\n${_tail(out, 200)}');
    }
    return out;
  }

  /// The pairing port + code the user typed in the Server view, or a
  /// plain line saying none is saved yet.
  String wirelessPairingSummary() {
    final hive =
        Get.isRegistered<HiveService>() ? Get.find<HiveService>() : null;
    final port = hive?.getSetting<String>(
          AppConstants.keyWirelessPairPort,
          defaultValue: '',
        ) ??
        '';
    final code = hive?.getSetting<String>(
          AppConstants.keyWirelessPairCode,
          defaultValue: '',
        ) ??
        '';
    if (port.isEmpty || code.isEmpty) {
      return 'not saved — enter the port + 6-digit code from Developer '
          'options → Wireless debugging in the Server view';
    }
    return 'saved (port $port, code ••••••) — tap Pair to connect';
  }

  /// Saves the pairing port + 6-digit code the user typed. Returns an
  /// error string, or null on success.
  Future<String?> saveWirelessPairing({
    required String port,
    required String code,
  }) async {
    final p = int.tryParse(port.trim());
    if (p == null || p < 1 || p > 65535) return 'Port must be 1–65535.';
    if (!RegExp(r'^\d{6}$').hasMatch(code.trim())) {
      return 'Pairing code must be the 6 digits shown on the phone.';
    }
    final hive = Get.find<HiveService>();
    await hive.setSetting(AppConstants.keyWirelessPairPort, port.trim());
    await hive.setSetting(AppConstants.keyWirelessPairCode, code.trim());
    return null;
  }

  Future<void> clearWirelessPairing() async {
    final hive = Get.find<HiveService>();
    await hive.setSetting(AppConstants.keyWirelessPairPort, '');
    await hive.setSetting(AppConstants.keyWirelessPairCode, '');
    await hive.setSetting(AppConstants.keyWirelessConnectPort, '');
    try {
      await _channel.invokeMethod('agentWirelessUnpair');
    } catch (_) {}
  }

  /// Saves the connect port (the 'IP address & Port' shown in
  /// Developer options → Wireless debugging), used when discovery
  /// cannot find it. Returns an error string, or null on success.
  Future<String?> saveWirelessConnectPort(String port) async {
    final trimmed = port.trim();
    if (trimmed.isEmpty) {
      await Get.find<HiveService>()
          .setSetting(AppConstants.keyWirelessConnectPort, '');
      return null;
    }
    final p = int.tryParse(trimmed);
    if (p == null || p < 1 || p > 65535) return 'Port must be 1–65535.';
    await Get.find<HiveService>()
        .setSetting(AppConstants.keyWirelessConnectPort, trimmed);
    return null;
  }

  /// Logs one app error line. Failures are logged once, at the choke
  /// point that owns them — the guest/wireless wrappers self-log, the
  /// tool loop logs everything else — never on success, never twice
  /// per failure. Never called with a pairing code or a secret.
  void _logToolFailure(String message, {String? details}) {
    if (!Get.isRegistered<AppLogService>()) return;
    Get.find<AppLogService>().error(message, details: details);
  }

  /// First [max] chars of a command or argument, for a log line.
  String _short(String text, [int max = 100]) =>
      text.length <= max ? text : '${text.substring(0, max)}…';

  /// Last [max] chars of a tool result, for log details — tails only,
  /// never full guest output.
  String _tail(String text, [int max = 500]) =>
      text.length <= max ? text : text.substring(text.length - max);

  String _describeTool(Map<String, dynamic> call) {
    final name = '${call['tool'] ?? call['action'] ?? ''}';
    switch (name) {
      case 'tap':
        return 'tap ${call['x']},${call['y']}';
      case 'swipe':
        return 'swipe ${call['x1']},${call['y1']} → ${call['x2']},${call['y2']}';
      case 'clickText':
        return 'click "${call['text'] ?? ''}"';
      case 'back':
        return 'back';
      case 'home':
        return 'home';
      case 'recents':
        return 'recents';
      case 'dumpScreen':
        return 'dumpScreen';
      case 'wirelessStatus':
        return 'wirelessStatus';
      case 'wirelessShell':
        return 'wirelessShell "${call['command'] ?? ''}"';
      case 'guestShell':
        return 'guestShell "${call['command'] ?? ''}"';
      case 'guestWrite':
        return 'guestWrite "${call['path'] ?? ''}"';
      case 'guestRead':
        return 'guestRead "${call['path'] ?? ''}"';
      case 'guestList':
        return 'guestList "${call['path'] ?? ''}"';
      case 'remember':
        return 'remember "${call['fact'] ?? ''}"';
      case 'guestDownload':
        return 'guestDownload "${call['url'] ?? ''}" → "${call['path'] ?? ''}"';
      case 'guestSearch':
        return 'guestSearch "${call['query'] ?? ''}"';
      case 'backgroundShell':
        return 'backgroundShell "${call['command'] ?? ''}"';
      default:
        return name;
    }
  }

  // ── Hands: one channel call per action ──

  /// One channel call that returns a string (wireless tools).
  Future<String> _callString(String method,
      [Map<String, dynamic>? args]) async {
    try {
      return await _channel.invokeMethod<String>(method, args) ?? '';
    } catch (_) {
      return '';
    }
  }

  Future<bool> _callBool(String method,
      [Map<String, dynamic>? args]) async {
    try {
      return await _channel.invokeMethod<bool>(method, args) ?? false;
    } on PlatformException catch (e) {
      if (e.code == 'SERVICE_NOT_ENABLED') {
        throw const _AgentNotAvailable(
          'Accessibility service is not enabled. '
          'Enable PrivateLM in Settings → Accessibility first.',
        );
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  Future<String> _dumpScreen() async {
    try {
      return await _channel.invokeMethod<String>('agentDumpScreen') ?? '';
    } on PlatformException catch (e) {
      if (e.code == 'SERVICE_NOT_ENABLED') {
        throw const _AgentNotAvailable(
          'Accessibility service is not enabled. '
          'Enable PrivateLM in Settings → Accessibility first.',
        );
      }
      return '';
    } catch (_) {
      return '';
    }
  }
}
