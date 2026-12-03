/// Cloud escalation policy (Phase 6): the pure, unit-testable decision
/// of when one agent round goes to the cloud instead of the local
/// model. No model, no network, no settings access here — the caller
/// gathers the signals and this class only decides.
///
/// The routing is: local-first, cloud only on one of the four
/// conditions below. There is no cost/billing tracking: no provider
/// in this app exposes a billing API, so nothing is invented here.
///
/// Privacy: Strict mode does NOT block escalation — it redacts. The
/// redaction happens at the cloud boundary ([AgentService._askCloud]
/// runs [redactSecrets] over the prompt and the history when Strict
/// is on), so a secret never leaves the phone even when a round
/// escalates. "Never escalate sensitive content in Strict" is
/// satisfied by masking, not by refusing the round.
library;

enum CloudEscalationReason {
  /// Stay local (or the brain mode already decided the route).
  none,

  /// The local model produced a broken tool call twice (one local
  /// retry already spent). Only when a cloud provider key is saved:
  /// without one there is no cloud to escalate to, and escalating
  /// would only store a misleading "using cloud" note for a call
  /// that never happened.
  jsonFailure,

  /// Task mode, round 1: the local model tried to write a plan but
  /// produced nothing usable, even after one simpler retry. Only
  /// when a cloud provider exists; otherwise the loop falls through
  /// to its free-form behaviour.
  complexPlan,

  /// The budgeted packet no longer fits the loaded local model's
  /// context window. Only when the window size is actually known
  /// (a model is loaded and reported it) and a cloud provider
  /// exists; an unknown window never escalates (fail-safe: local).
  contextWindow,

  /// The user asked for the cloud explicitly (brain mode 'cloud').
  explicitRequest,
}

class CloudEscalationDecision {
  final bool escalate;
  final CloudEscalationReason reason;

  const CloudEscalationDecision(this.escalate,
      [this.reason = CloudEscalationReason.none]);
}

class CloudEscalationPolicy {
  /// A packet larger than this fraction of the loaded local model's
  /// context window escalates to the cloud. The remaining ~20% is
  /// headroom for the reply itself.
  static const double contextWindowThreshold = 0.8;

  /// Decides whether this round escalates to the cloud.
  ///
  /// [brainMode] is 'both' | 'local' | 'cloud'. 'local' never
  /// escalates, for any reason — on-device only means on-device
  /// only. [hasLocalModel] is whether a local model is loaded.
  /// [hasCloudProvider] is whether a cloud provider key is saved.
  /// [localJsonFailedTwice] is true after a broken tool call plus
  /// one failed local retry. [planProbeFailed] is true when the
  /// round-1 plan probe produced no usable plan after one simpler
  /// local retry. [estimatedTokens] is the budgeted packet's token
  /// estimate for this round; [localContextSize] is the loaded
  /// local model's context window in tokens, or null when unknown.
  static CloudEscalationDecision decide({
    required String brainMode,
    required bool hasLocalModel,
    required bool hasCloudProvider,
    required bool localJsonFailedTwice,
    required bool planProbeFailed,
    required int estimatedTokens,
    required int? localContextSize,
  }) {
    // Explicit user request: brain mode 'cloud' always goes cloud.
    if (brainMode == 'cloud') {
      return const CloudEscalationDecision(
          true, CloudEscalationReason.explicitRequest);
    }
    // Local-only mode never escalates, for any reason.
    if (brainMode == 'local' || !hasLocalModel) {
      return const CloudEscalationDecision(false);
    }
    // A broken tool call twice: escalate — but only when a cloud
    // provider key is saved. Without one there is no cloud to
    // escalate to: the cloud call would only return "no key saved",
    // and the loop would store a misleading "using cloud" note for
    // a call that never happened (live proof 2026-12-03: the note
    // fired mid-run while the local model was producing tokens).
    // With no provider the loop keeps the local reply, and the
    // cut-off safety net handles a truncated tool call.
    if (localJsonFailedTwice && hasCloudProvider) {
      return const CloudEscalationDecision(
          true, CloudEscalationReason.jsonFailure);
    }
    // A failed plan probe escalates only when a provider exists;
    // without one the loop falls through to free-form.
    if (planProbeFailed && hasCloudProvider) {
      return const CloudEscalationDecision(
          true, CloudEscalationReason.complexPlan);
    }
    // A packet that no longer fits the local window escalates only
    // when the window size is known and a provider exists. An
    // unknown window (no model loaded, size missing) never
    // escalates — fail-safe is local.
    if (localContextSize != null &&
        localContextSize > 0 &&
        hasCloudProvider &&
        estimatedTokens >
            (localContextSize * contextWindowThreshold).floor()) {
      return const CloudEscalationDecision(
          true, CloudEscalationReason.contextWindow);
    }
    return const CloudEscalationDecision(false);
  }
}
