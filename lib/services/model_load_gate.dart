/// Pre-load memory gate shared by every local model load path.
///
/// Why this exists (device-proven 2026-12-12): loading a quantized SDXL
/// GGUF image model expanded its weights to FP16 in RAM (~6.8 GB from a
/// 2.6 GB file), exhausted swap, and Android's low-memory killer closed
/// MindLoca and most other apps. The weight-type fix stops that
/// expansion; this gate is the second line of defence for EVERY model
/// class (image GGUF/safetensors, text GGUF, LiteRT-LM): estimate the
/// resident bytes a load will need, compare against measured available
/// RAM (MemAvailable — swap is never counted as capacity, because swap
/// exhaustion is what caused the system-wide kill cascade), and refuse
/// with an honest message instead of letting LMK decide.
library;

const int _mb = 1024 * 1024;

/// Extra headroom kept between the estimate and measured available RAM,
/// so a load that merely "fits on paper" cannot tip the phone into
/// LMK reclaim of other apps.
const int loadGateMarginBytes = 384 * _mb;

/// Outcome of a gate check. [allowed] is true when the load may proceed
/// (including when memory could not be measured — the load sheet has
/// already warned the user in that case, and blocking on an unknown
/// would break proven loads).
class LoadGateDecision {
  final bool allowed;
  final int estimatedBytes;
  final int availableBytes;

  const LoadGateDecision({
    required this.allowed,
    required this.estimatedBytes,
    required this.availableBytes,
  });

  String get estimatedLabel => _formatGb(estimatedBytes);
  String get availableLabel => _formatGb(availableBytes);

  static String _formatGb(int bytes) =>
      '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
}

/// Decide whether [estimatedBytes] may load given [availableBytes] of
/// measured available RAM (0 or negative = unmeasured, allow).
LoadGateDecision evaluateLoadGate({
  required int estimatedBytes,
  required int availableBytes,
}) {
  if (availableBytes <= 0 || estimatedBytes <= 0) {
    return LoadGateDecision(
      allowed: true,
      estimatedBytes: estimatedBytes,
      availableBytes: availableBytes,
    );
  }
  return LoadGateDecision(
    allowed: estimatedBytes + loadGateMarginBytes <= availableBytes,
    estimatedBytes: estimatedBytes,
    availableBytes: availableBytes,
  );
}

/// Estimated resident bytes for an image model load.
///
/// [expansionFactor] is destination-weight bytes per file byte for the
/// weight type that will actually be used: 1.0 when tensors keep their
/// file types (GGUF native, FP16 safetensors loaded as FP16), 2.0 when
/// an FP16 file would be expanded to FP32. Quantizing down never needs
/// more than the file size, so callers pass at most the true factor.
///
/// The reserve covers compute/activation buffers and allocator slack at
/// the app's generation sizes: SDXL at its 384px cap, SD 1.5 at the
/// 512x768 portrait preset (2.7x the pixels of the old 384px square,
/// so its reserve rises to match).
int estimateImageLoadBytes({
  required int fileBytes,
  required double expansionFactor,
  required bool isSdxl,
}) {
  final weights = (fileBytes * expansionFactor).round();
  const reserve = 900 * _mb;
  return weights + reserve;
}

/// Estimated resident bytes for a LiteRT-LM load. Weights are
/// memory-mapped by the runtime, but the GPU delegate copies them, so
/// budget the full file plus runtime/KV reserve.
int estimateLiteRtLoadBytes({required int fileBytes}) => fileBytes + 400 * _mb;

/// Fallback estimate for a text GGUF whose header could not be parsed
/// (the header-based estimate in gguf_metadata.dart is preferred: it
/// adds the real KV cache for the configured context).
int estimateTextGgufFallbackBytes({required int fileBytes}) =>
    (fileBytes * 1.25).round() + 400 * _mb;
