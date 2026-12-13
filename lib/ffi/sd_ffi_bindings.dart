import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

// ---------------------------------------------------------------------------
// Enums (must match stable-diffusion.h)
// ignore_for_file: constant_identifier_names
// ---------------------------------------------------------------------------

enum QuantizationType {
  f32, // 0  - full precision float32
  f16, // 1  - half precision (default)
  q4_0, // 2  - 4-bit, fastest, smallest
  q4_1, // 3  - 4-bit, slightly better quality
  q5_0, // 6  - 5-bit
  q5_1, // 7  - 5-bit, better quality
  q8_0, // 8  - 8-bit, good balance of speed/quality
  q8_1, // 9  - 8-bit
  q2_k, // 10 - 2-bit K-quant, smallest
  q3_k, // 11 - 3-bit K-quant
  q4_k, // 12 - 4-bit K-quant, recommended for quality
  q5_k, // 13 - 5-bit K-quant
  q6_k, // 14 - 6-bit K-quant, near-lossless
  q8_k, // 15 - 8-bit K-quant
  // SD_TYPE_COUNT (41): no type override — tensors keep the types stored
  // in the file. Appended last so saved preference indices never shift.
  native,
}

/// The quantization that must actually be used for [modelPath], whatever
/// preference is saved.
///
/// A GGUF image model is already quantized in the file; forcing any
/// other weight type makes sd.cpp convert every tensor at load.
/// Forcing FP16 on a q4_0 SDXL file expanded 2.6 GB of weights to
/// ~6.8 GB of FP16 in RAM and Android's low-memory killer closed this
/// app and most others (device-proven 2026-12-12). GGUF therefore
/// always loads native. Safetensors keeps the saved preference (FP16
/// is the proven path for SD 1.5 checkpoints).
QuantizationType effectiveImageQuantization(
  String modelPath,
  QuantizationType saved,
) {
  if (modelPath.toLowerCase().endsWith('.gguf')) {
    return QuantizationType.native;
  }
  return saved;
}

extension QuantizationTypeExtension on QuantizationType {
  String get displayName {
    switch (this) {
      case QuantizationType.f32:
        return 'FP32';
      case QuantizationType.f16:
        return 'FP16';
      case QuantizationType.q4_0:
        return 'Q4_0 (fastest)';
      case QuantizationType.q4_1:
        return 'Q4_1';
      case QuantizationType.q5_0:
        return 'Q5_0';
      case QuantizationType.q5_1:
        return 'Q5_1';
      case QuantizationType.q8_0:
        return 'Q8_0 (balanced)';
      case QuantizationType.q8_1:
        return 'Q8_1';
      case QuantizationType.q2_k:
        return 'Q2_K (smallest)';
      case QuantizationType.q3_k:
        return 'Q3_K';
      case QuantizationType.q4_k:
        return 'Q4_K (recommended)';
      case QuantizationType.q5_k:
        return 'Q5_K';
      case QuantizationType.q6_k:
        return 'Q6_K (near-lossless)';
      case QuantizationType.q8_k:
        return 'Q8_K';
      case QuantizationType.native:
        return 'Native (file format)';
    }
  }

  int get nativeValue {
    switch (this) {
      case QuantizationType.f32:
        return 0;
      case QuantizationType.f16:
        return 1;
      case QuantizationType.q4_0:
        return 2;
      case QuantizationType.q4_1:
        return 3;
      case QuantizationType.q5_0:
        return 6;
      case QuantizationType.q5_1:
        return 7;
      case QuantizationType.q8_0:
        return 8;
      case QuantizationType.q8_1:
        return 9;
      case QuantizationType.q2_k:
        return 10;
      case QuantizationType.q3_k:
        return 11;
      case QuantizationType.q4_k:
        return 12;
      case QuantizationType.q5_k:
        return 13;
      case QuantizationType.q6_k:
        return 14;
      case QuantizationType.q8_k:
        return 15;
      case QuantizationType.native:
        // SD_TYPE_COUNT in stable-diffusion.h: "no override, keep the
        // tensor types stored in the file".
        return 41;
    }
  }
}

enum Backend {
  cpu,
  vulkan,
  opencl,
  metal,
}

extension BackendExtension on Backend {
  String get displayName {
    switch (this) {
      case Backend.cpu:
        return 'CPU';
      case Backend.vulkan:
        return 'Vulkan (GPU)';
      case Backend.opencl:
        return 'OpenCL (GPU)';
      case Backend.metal:
        return 'Apple NPU';
    }
  }

  String get libraryName {
    switch (this) {
      case Backend.cpu:
        return 'libsd_jni.so';
      case Backend.vulkan:
        return 'libsd_jni_vulkan.so';
      case Backend.opencl:
        return 'libsd_jni_opencl.so';
      case Backend.metal:
        return 'libsd_metal.dylib';
    }
  }

  /// Checks if the backend's native library file is present in the APK.
  /// This does a lightweight existence check without fully loading the library.
  bool get isAvailable {
    if (this == Backend.cpu) return true;
    if (!Platform.isAndroid) return false;
    try {
      // Try to open the library — if it fails, the .so isn't bundled
      DynamicLibrary.open(libraryName);
      // Don't keep it open here; just verify it exists
      // (DynamicLibrary doesn't have a close() method in Dart FFI)
      return true;
    } catch (e) {
      return false;
    }
  }
}

enum SampleMethod {
  euler,
  eulerA,
  heun,
  dpm2,
  dpmpp2sA,
  dpmpp2m,
  dpmpp2mv2,
  ipndm,
  ipndmV,
  lcm,
  ddimTrailing,
  tcd,
  resMultistep,
  res2s,
  erSde,
}

enum Schedule {
  discrete,
  karras,
  exponential,
  ays,
  gits,
  sgmUniform,
  simple,
  smoothstep,
  klOptimal,
  lcm,
  bongTangent,
}

// ---------------------------------------------------------------------------
// Native typedefs
// ---------------------------------------------------------------------------

typedef ProgressCallbackNative = Void Function(
    Int32 step, Int32 steps, Float time);
typedef LogCallbackNative = Void Function(Int32 level, Pointer<Utf8> text);

typedef SdFfiSetProgressCallbackNative = Void Function(
    Pointer<NativeFunction<ProgressCallbackNative>> cb);
typedef SdFfiSetProgressCallback = void Function(
    Pointer<NativeFunction<ProgressCallbackNative>> cb);

typedef SdFfiSetLogCallbackNative = Void Function(
    Pointer<NativeFunction<LogCallbackNative>> cb);
typedef SdFfiSetLogCallback = void Function(
    Pointer<NativeFunction<LogCallbackNative>> cb);

typedef SdFfiInitNative = Pointer<Void> Function(
  Pointer<Utf8> modelPath,
  Int32 nThreads,
  Bool flashAttn,
  Bool vaeTiling,
  Pointer<Utf8> taesdPath,
  Int32 wtype,
  Int32 backend,
);
typedef SdFfiInit = Pointer<Void> Function(
  Pointer<Utf8> modelPath,
  int nThreads,
  bool flashAttn,
  bool vaeTiling,
  Pointer<Utf8> taesdPath,
  int wtype,
  int backend,
);

// Extended init exposing full sd_ctx_params_t fields
typedef SdFfiInitExNative = Pointer<Void> Function(
  Pointer<Utf8> modelPath,
  Int32 nThreads,
  Bool flashAttn,
  Bool vaeTiling,
  Pointer<Utf8> taesdPath,
  Pointer<Utf8> vaePath,
  Pointer<Utf8> clipLPath,
  Int32 wtype,
  Int32 backend,
  Bool offloadParamsToCpu,
  Bool enableMmap,
  Bool keepVaeOnCpu,
  Float maxVram,
  Bool freeParamsImmediately,
);
typedef SdFfiInitEx = Pointer<Void> Function(
  Pointer<Utf8> modelPath,
  int nThreads,
  bool flashAttn,
  bool vaeTiling,
  Pointer<Utf8> taesdPath,
  Pointer<Utf8> vaePath,
  Pointer<Utf8> clipLPath,
  int wtype,
  int backend,
  bool offloadParamsToCpu,
  bool enableMmap,
  bool keepVaeOnCpu,
  double maxVram,
  bool freeParamsImmediately,
);

typedef SdFfiFreeNative = Void Function(Pointer<Void> ctx);
typedef SdFfiFree = void Function(Pointer<Void> ctx);

typedef SdFfiGenerateNative = Pointer<Uint8> Function(
  Pointer<Void> ctx,
  Pointer<Utf8> prompt,
  Pointer<Utf8> negativePrompt,
  Int32 width,
  Int32 height,
  Int32 steps,
  Int64 seed,
  Float cfgScale,
  Int32 sampleMethod,
  Int32 schedule,
  Bool vaeTiling,
  Pointer<IntPtr> outSize,
);
typedef SdFfiGenerate = Pointer<Uint8> Function(
  Pointer<Void> ctx,
  Pointer<Utf8> prompt,
  Pointer<Utf8> negativePrompt,
  int width,
  int height,
  int steps,
  int seed,
  double cfgScale,
  int sampleMethod,
  int schedule,
  bool vaeTiling,
  Pointer<IntPtr> outSize,
);

/// img2img/inpaint: init image as RGBA bytes (initWidth x initHeight
/// x 4; the wrapper converts to the 3 channels sd.cpp's VAE encoder
/// expects), optional single-channel mask (255 = regenerate,
/// 0 = keep; nullptr = regenerate everywhere), denoising strength.
typedef SdFfiGenerateImg2ImgNative = Pointer<Uint8> Function(
  Pointer<Void> ctx,
  Pointer<Utf8> prompt,
  Pointer<Utf8> negativePrompt,
  Int32 width,
  Int32 height,
  Int32 steps,
  Int64 seed,
  Float cfgScale,
  Int32 sampleMethod,
  Int32 schedule,
  Bool vaeTiling,
  Pointer<Uint8> initRgba,
  Int32 initWidth,
  Int32 initHeight,
  Pointer<Uint8> mask,
  Int32 maskWidth,
  Int32 maskHeight,
  Float strength,
  Pointer<IntPtr> outSize,
);
typedef SdFfiGenerateImg2Img = Pointer<Uint8> Function(
  Pointer<Void> ctx,
  Pointer<Utf8> prompt,
  Pointer<Utf8> negativePrompt,
  int width,
  int height,
  int steps,
  int seed,
  double cfgScale,
  int sampleMethod,
  int schedule,
  bool vaeTiling,
  Pointer<Uint8> initRgba,
  int initWidth,
  int initHeight,
  Pointer<Uint8> mask,
  int maskWidth,
  int maskHeight,
  double strength,
  Pointer<IntPtr> outSize,
);

typedef SdFfiGetCoresNative = Int32 Function();
typedef SdFfiGetCores = int Function();

typedef SdFfiSetVaeDecodeOnlyNative = Void Function(Bool decodeOnly);
typedef SdFfiSetVaeDecodeOnly = void Function(bool decodeOnly);
typedef SdFfiJobNative = Void Function(Int64 jobId);
typedef SdFfiJob = void Function(int jobId);
typedef SdFfiCancelRequestedNative = Bool Function(Int64 jobId);
typedef SdFfiCancelRequested = bool Function(int jobId);

// ---------------------------------------------------------------------------
// Global isolate communication
// ---------------------------------------------------------------------------

SendPort? _globalSendPort;

void _staticProgressCallback(int step, int steps, double time) {
  _globalSendPort?.send({
    'type': 'progress',
    'step': step,
    'steps': steps,
    'time': time,
  });
}

/// Last native error-looking log line in THIS isolate, so a null
/// generation result can carry its real cause (e.g. an OpenCL
/// compute-buffer allocation failure) instead of a generic message.
/// The service's CPU-fallback decision reads it via the result error.
String? sdLastNativeError;

void sdClearLastNativeError() => sdLastNativeError = null;

void _staticLogCallback(int level, Pointer<Utf8> text) {
  final message = text.toDartString();
  final lower = message.toLowerCase();
  if (level >= 2 ||
      lower.contains('failed to allocate') ||
      lower.contains('alloc') && lower.contains('fail') ||
      lower.contains('cancelled')) {
    sdLastNativeError = message.trim();
  }
  _globalSendPort?.send({
    'type': 'log',
    'level': level,
    'message': message,
  });
}

// ---------------------------------------------------------------------------
// FFI Bindings singleton
// ---------------------------------------------------------------------------

class SdFfiBindings {
  static DynamicLibrary? _lib;
  static String _currentBackendLib = '';

  /// Returns the backend whose library is currently loaded,
  /// or [Backend.cpu] if nothing is loaded yet.
  static Backend get loadedBackend {
    if (_currentBackendLib.isEmpty) return Backend.cpu;
    return Backend.values.firstWhere(
      (b) => b.libraryName == _currentBackendLib,
      orElse: () => Backend.cpu,
    );
  }

  static late SdFfiSetProgressCallback setProgressCallback;
  static late SdFfiSetLogCallback setLogCallback;
  static late SdFfiInit init;
  static late SdFfiInitEx initEx;
  static late SdFfiFree freeCtx;
  static late SdFfiGenerate generate;

  /// img2img (face-fix refine) is OPTIONAL: a native library without
  /// sd_ffi_generate_img2img must degrade the face-fix pass only,
  /// never image load/generation. An eager lookup here broke every
  /// image load on 2026-12-12 when stale prebuilt libraries shipped
  /// without the symbol. Null = unavailable on the loaded backend.
  static SdFfiGenerateImg2Img? generateImg2Img;
  static bool get hasImg2Img => generateImg2Img != null;

  /// Optional newer exports, looked up lazily like img2img: a library
  /// without them degrades to decode-only contexts and no native
  /// cancel, never to a broken load.
  static SdFfiSetVaeDecodeOnly? setVaeDecodeOnly;
  static SdFfiJob? beginGeneration;
  static SdFfiJob? requestCancelJob;
  static SdFfiCancelRequested? cancelRequested;
  static bool get hasCancel =>
      beginGeneration != null && requestCancelJob != null;
  static late SdFfiGetCores getCores;

  static Pointer<NativeFunction<ProgressCallbackNative>>? _progressPtr;
  static Pointer<NativeFunction<LogCallbackNative>>? _logPtr;

  /// Initialize FFI bindings for a specific backend.
  /// Call this before using any other functions.
  static void initialize([Backend backend = Backend.cpu]) {
    if (Platform.isAndroid) {
      final libName = backend.libraryName;
      if (_lib != null && _currentBackendLib == libName) return;

      print('[SdFfiBindings] Loading backend library: $libName');
      try {
        _lib = DynamicLibrary.open(libName);
        _currentBackendLib = libName;
        print('[SdFfiBindings] Loaded: $libName');
      } catch (e) {
        print('[SdFfiBindings] Failed to load $libName: $e');
        rethrow;
      }
    } else {
      throw UnsupportedError('SdFfiBindings only supports Android');
    }

    _lookupFunctions();
  }

  static void _lookupFunctions() {
    if (_lib == null) {
      throw StateError('FFI library not loaded. Call initialize() first.');
    }

    setProgressCallback = _lib!.lookupFunction<SdFfiSetProgressCallbackNative,
        SdFfiSetProgressCallback>('sd_ffi_set_progress_callback');

    setLogCallback = _lib!
        .lookupFunction<SdFfiSetLogCallbackNative, SdFfiSetLogCallback>(
            'sd_ffi_set_log_callback');

    init = _lib!.lookupFunction<SdFfiInitNative, SdFfiInit>('sd_ffi_init');
    initEx =
        _lib!.lookupFunction<SdFfiInitExNative, SdFfiInitEx>('sd_ffi_init_ex');
    // Ensure the backend library is actually available; if not, mark it unavailable
    if (_currentBackendLib != Backend.cpu.libraryName) {
      final backend =
          Backend.values.firstWhere((b) => b.libraryName == _currentBackendLib);
      print('[SdFfiBindings] Backend ${backend.displayName} loaded');
    }

    freeCtx = _lib!.lookupFunction<SdFfiFreeNative, SdFfiFree>('sd_ffi_free');

    generate = _lib!
        .lookupFunction<SdFfiGenerateNative, SdFfiGenerate>('sd_ffi_generate');

    try {
      generateImg2Img = _lib!
          .lookupFunction<SdFfiGenerateImg2ImgNative, SdFfiGenerateImg2Img>(
              'sd_ffi_generate_img2img');
    } catch (e) {
      // Degrade face-fix only; txt2img load/generation must proceed.
      generateImg2Img = null;
      print('[SdFfiBindings] WARNING: $_currentBackendLib has no '
          'sd_ffi_generate_img2img ($e) — face-fix refine disabled '
          'on this backend, image generation unaffected');
    }

    getCores = _lib!
        .lookupFunction<SdFfiGetCoresNative, SdFfiGetCores>('sd_ffi_get_cores');

    try {
      setVaeDecodeOnly = _lib!
          .lookupFunction<SdFfiSetVaeDecodeOnlyNative, SdFfiSetVaeDecodeOnly>(
              'sd_ffi_set_vae_decode_only');
      beginGeneration = _lib!
          .lookupFunction<SdFfiJobNative, SdFfiJob>('sd_ffi_begin_generation');
      requestCancelJob = _lib!
          .lookupFunction<SdFfiJobNative, SdFfiJob>('sd_ffi_request_cancel');
      cancelRequested = _lib!
          .lookupFunction<SdFfiCancelRequestedNative, SdFfiCancelRequested>(
              'sd_ffi_cancel_requested');
    } catch (e) {
      setVaeDecodeOnly = null;
      beginGeneration = null;
      requestCancelJob = null;
      cancelRequested = null;
      print('[SdFfiBindings] WARNING: $_currentBackendLib lacks '
          'cancel/vae-decode-only exports ($e) — decode-only context, '
          'no native cancel on this backend');
    }
  }

  static void setupCallbacks(SendPort sendPort) {
    _globalSendPort = sendPort;

    _progressPtr ??=
        Pointer.fromFunction<ProgressCallbackNative>(_staticProgressCallback);
    _logPtr ??= Pointer.fromFunction<LogCallbackNative>(_staticLogCallback);

    setProgressCallback(_progressPtr!);
    setLogCallback(_logPtr!);
  }

  /// Request native cancellation of [jobId] from ANY isolate.
  ///
  /// The generation isolate is blocked inside the synchronous FFI
  /// call and cannot receive a cancel message, so the main isolate
  /// opens the same backend library (same process, same globals)
  /// and sets the native atomic directly.
  static bool requestCancel(Backend backend, int jobId) {
    if (!Platform.isAndroid || jobId == 0) return false;
    try {
      final lib = DynamicLibrary.open(backend.libraryName);
      final fn =
          lib.lookupFunction<SdFfiJobNative, SdFfiJob>('sd_ffi_request_cancel');
      fn(jobId);
      return true;
    } catch (e) {
      print('[SdFfiBindings] requestCancel unavailable: $e');
      return false;
    }
  }

  /// Request cancellation in EVERY backend library. Each backend
  /// .so carries its own copy of the native cancel flag, and the
  /// generation isolate's library can differ from the processor's
  /// recorded backend across an encode-capable/CPU-fallback reload,
  /// so cancelling only one library can set the flag in a copy
  /// nobody is checking (2026-12-13 dead Cancel). Returns how many
  /// libraries accepted the request.
  static int requestCancelAllBackends(int jobId) {
    if (!Platform.isAndroid || jobId == 0) return 0;
    var sent = 0;
    for (final backend in const [
      Backend.cpu,
      Backend.vulkan,
      Backend.opencl,
    ]) {
      if (requestCancel(backend, jobId)) sent++;
    }
    return sent;
  }

  /// Read back whether [backend]'s library recorded a cancel for
  /// [jobId]. Lets the caller log proof the flag landed instead of
  /// assuming the tap worked.
  static bool cancelRequestedFor(Backend backend, int jobId) {
    if (!Platform.isAndroid || jobId == 0) return false;
    try {
      final lib = DynamicLibrary.open(backend.libraryName);
      final fn = lib.lookupFunction<SdFfiCancelRequestedNative,
          SdFfiCancelRequested>('sd_ffi_cancel_requested');
      return fn(jobId);
    } catch (e) {
      print('[SdFfiBindings] cancelRequestedFor unavailable: $e');
      return false;
    }
  }

  static void clearCallbacks() {
    setProgressCallback(Pointer.fromAddress(0));
    setLogCallback(Pointer.fromAddress(0));
    _globalSendPort = null;
  }
}
