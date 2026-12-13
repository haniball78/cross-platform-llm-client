import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../core/constants.dart';

/// ADetailer-style face-fix second pass for local image generation.
///
/// After the base image renders, faces are detected, each face region
/// is cropped with margin, upscaled, refined with a low-strength
/// img2img pass, and pasted back with feathered blending. This is the
/// standard fix for SD 1.5's deformed faces at portrait sizes: the
/// face gets a whole 512px canvas instead of the ~100px it occupies
/// in the full frame.
///
/// Failure contract: ANY failure (no face, detector error, crop or
/// refine error, memory-gate refusal, cancellation) returns the
/// ORIGINAL image untouched. Face fix must never break generation.

/// Dedicated prompt for the refine pass only. The user's prompt is
/// never replaced for the base generation; the crop is mostly face,
/// so a face-quality prompt is what the refine model needs to hear.
const String faceFixPrompt =
    'detailed face, sharp facial features, symmetrical eyes, '
    'natural skin texture, photorealistic portrait';

/// Most faces refined per image. Each face costs a full extra
/// img2img generation on the phone CPU/GPU, so the cap is a time
/// budget as much as a sanity limit. Largest faces go first.
const int faceFixMaxFaces = 4;

/// Short side the crop is scaled to before refining (SD 1.5's native
/// scale). SDXL loads stay under the 384px guard instead.
const int faceFixTargetShortSide = 512;
const int faceFixSdxlMaxSide = 384;
const int faceFixMaxLongSide = 768;

/// Axis-aligned face rectangle in image pixels.
class FaceBox {
  final double left;
  final double top;
  final double width;
  final double height;

  const FaceBox({
    required this.left,
    required this.top,
    required this.width,
    required this.height,
  });

  double get right => left + width;
  double get bottom => top + height;
  double get area => width * height;

  @override
  String toString() =>
      'FaceBox(${left.toStringAsFixed(0)},${top.toStringAsFixed(0)} '
      '${width.toStringAsFixed(0)}x${height.toStringAsFixed(0)})';
}

/// Detector port so unit tests fake detection and the real ML Kit
/// implementation stays a thin adapter (face_detector_mlkit.dart).
abstract interface class FaceDetectorPort {
  Future<List<FaceBox>> detect(img.Image image);
}

/// One refine request handed to the img2img backend.
class FaceRefineRequest {
  /// RGBA bytes of the upscaled crop ([width] x [height] x 4).
  final Uint8List initRgba;
  final int width;
  final int height;

  /// Single-channel inpaint mask, [width] x [height] bytes:
  /// 255 = regenerate, 0 = keep (sd.cpp rounds it to binary).
  /// Elliptical over the face so crop borders stay anchored.
  final Uint8List mask;
  final double strength;
  final String prompt;
  final String negativePrompt;

  const FaceRefineRequest({
    required this.initRgba,
    required this.width,
    required this.height,
    required this.mask,
    required this.strength,
    required this.prompt,
    required this.negativePrompt,
  });
}

/// Refines one crop; returns the refined image at the SAME dimensions
/// as the request, or null on failure.
typedef FaceRefinePort = Future<img.Image?> Function(FaceRefineRequest request);

/// User-adjustable face-fix settings. These are user settings, not
/// model-preset values: applying a model preset must never overwrite
/// them, and edits survive restart and model change.
class FaceFixSettings {
  final bool enabled;

  /// img2img denoising strength, 0.1-0.8. ~0.4 repairs features
  /// without changing identity/composition.
  final double strength;

  /// Crop expansion factor around the face box, 1.2-2.5.
  /// 1.75 gives ADetailer-like context (hairline, jaw, some neck).
  final double margin;

  const FaceFixSettings({
    this.enabled = AppConstants.defaultImageFaceFixEnabled,
    this.strength = AppConstants.defaultImageFaceFixStrength,
    this.margin = AppConstants.defaultImageFaceFixMargin,
  });

  FaceFixSettings get normalized => FaceFixSettings(
        enabled: enabled,
        strength: strength
            .clamp(AppConstants.minImageFaceFixStrength,
                AppConstants.maxImageFaceFixStrength)
            .toDouble(),
        margin: margin
            .clamp(AppConstants.minImageFaceFixMargin,
                AppConstants.maxImageFaceFixMargin)
            .toDouble(),
      );

  FaceFixSettings copyWith({bool? enabled, double? strength, double? margin}) {
    return FaceFixSettings(
      enabled: enabled ?? this.enabled,
      strength: strength ?? this.strength,
      margin: margin ?? this.margin,
    ).normalized;
  }

  @override
  bool operator ==(Object other) =>
      other is FaceFixSettings &&
      other.enabled == enabled &&
      other.strength == strength &&
      other.margin == margin;

  @override
  int get hashCode => Object.hash(enabled, strength, margin);
}

/// Integer crop rectangle inside the image.
class FaceCropRect {
  final int x;
  final int y;
  final int width;
  final int height;

  const FaceCropRect(this.x, this.y, this.width, this.height);

  @override
  bool operator ==(Object other) =>
      other is FaceCropRect &&
      other.x == x &&
      other.y == y &&
      other.width == width &&
      other.height == height;

  @override
  int get hashCode => Object.hash(x, y, width, height);

  @override
  String toString() => 'FaceCropRect($x,$y ${width}x$height)';
}

/// Expand [face] by [margin] around its centre, clamped to the image.
/// A face at the edge gets an asymmetric crop rather than padding:
/// padding would invent pixels the refine then has to explain.
FaceCropRect faceCropRect(
  FaceBox face, {
  required int imageWidth,
  required int imageHeight,
  required double margin,
}) {
  final cx = face.left + face.width / 2;
  final cy = face.top + face.height / 2;
  final w = face.width * margin;
  final h = face.height * margin;
  final left = (cx - w / 2).floor().clamp(0, imageWidth - 1);
  final top = (cy - h / 2).floor().clamp(0, imageHeight - 1);
  final right = (cx + w / 2).ceil().clamp(left + 1, imageWidth);
  final bottom = (cy + h / 2).ceil().clamp(top + 1, imageHeight);
  return FaceCropRect(left, top, right - left, bottom - top);
}

/// Dimensions the crop is scaled to for refining: short side at
/// [faceFixTargetShortSide], long side capped, multiples of 64 —
/// the native pipeline pads output width to a multiple of 64, so
/// requesting one makes returned size == requested size. For SDXL
/// the 384px guard wins outright: neither
/// side exceeds it, even if that means downscaling the crop.
({int width, int height}) faceRefineSize(
  int cropWidth,
  int cropHeight, {
  required bool isSdxl,
  int? maxSide,
}) {
  int mult64(num v) => math.max(64, (v / 64).round() * 64);
  if (isSdxl) {
    final longest = math.max(cropWidth, cropHeight);
    if (longest <= faceFixSdxlMaxSide) {
      return (width: mult64(cropWidth), height: mult64(cropHeight));
    }
    final scale = faceFixSdxlMaxSide / longest;
    return (
      width: math.min(faceFixSdxlMaxSide, mult64(cropWidth * scale)),
      height: math.min(faceFixSdxlMaxSide, mult64(cropHeight * scale)),
    );
  }
  final short = math.min(cropWidth, cropHeight);
  var scale = faceFixTargetShortSide / short;
  // Backend cap (OpenCL: proven 512px longest side) wins over the
  // generic long-side cap, exactly like the base-generation guard.
  final longCap = maxSide == null
      ? faceFixMaxLongSide
      : math.min(faceFixMaxLongSide, maxSide);
  final longAfter = math.max(cropWidth, cropHeight) * scale;
  if (longAfter > longCap) {
    scale *= longCap / longAfter;
  }
  return (
    width: math.min(longCap, mult64(cropWidth * scale)),
    height: math.min(longCap, mult64(cropHeight * scale)),
  );
}

/// Elliptical inpaint mask over the face inside a refine-sized crop.
/// [faceInCrop] is the face box mapped into crop coordinates, then
/// scaled by ([scaleX], [scaleY]) into refine coordinates.
Uint8List faceEllipseMask({
  required int width,
  required int height,
  required FaceBox faceInCrop,
  required double scaleX,
  required double scaleY,
}) {
  final mask = Uint8List(width * height);
  // Slightly larger than the detected box so the whole face (ears,
  // jawline) is inside the regenerate region.
  final cx = (faceInCrop.left + faceInCrop.width / 2) * scaleX;
  final cy = (faceInCrop.top + faceInCrop.height / 2) * scaleY;
  final rx = math.max(1.0, faceInCrop.width * scaleX * 0.62);
  final ry = math.max(1.0, faceInCrop.height * scaleY * 0.62);
  for (var y = 0; y < height; y++) {
    final dy = (y - cy) / ry;
    for (var x = 0; x < width; x++) {
      final dx = (x - cx) / rx;
      if (dx * dx + dy * dy <= 1.0) mask[y * width + x] = 255;
    }
  }
  return mask;
}

/// Paste [refined] (already resized to the crop size) into [base] at
/// [rect] with a feathered alpha ramp at the edges, so there is no
/// hard rectangle seam. Mutates and returns [base].
img.Image pasteFeathered(img.Image base, img.Image refined, FaceCropRect rect) {
  final feather = math.max(
    1,
    math.min(32, (math.min(rect.width, rect.height) * 0.12).round()),
  );
  double ramp(int distanceToEdge) {
    if (distanceToEdge >= feather) return 1.0;
    final t = distanceToEdge / feather;
    // Smoothstep: zero slope at both ends, no visible banding line.
    return t * t * (3 - 2 * t);
  }

  for (var y = 0; y < rect.height; y++) {
    final alphaY = ramp(math.min(y, rect.height - 1 - y));
    for (var x = 0; x < rect.width; x++) {
      final alpha = alphaY * ramp(math.min(x, rect.width - 1 - x));
      if (alpha <= 0) continue;
      final dst = base.getPixel(rect.x + x, rect.y + y);
      final src = refined.getPixel(x, y);
      base.setPixelRgb(
        rect.x + x,
        rect.y + y,
        (src.r * alpha + dst.r * (1 - alpha)).round(),
        (src.g * alpha + dst.g * (1 - alpha)).round(),
        (src.b * alpha + dst.b * (1 - alpha)).round(),
      );
    }
  }
  return base;
}

/// Run the face-fix pass over [original].
///
/// Faces are processed sequentially, largest first, each cropped from
/// the latest composite — so overlapping crops refine on top of the
/// previous face's result instead of fighting over stale pixels.
/// Detection runs once on the original (re-detecting after each face
/// would cost time and could chase its own output; the refine output
/// is never recursively face-fixed).
Future<img.Image> runFaceFix({
  required img.Image original,
  required FaceFixSettings settings,
  required FaceDetectorPort detector,
  required FaceRefinePort refine,
  required String negativePrompt,
  required bool isSdxl,
  int? maxRefineSide,
  Future<bool> Function(int width, int height)? memoryGateAllows,
  bool Function()? isCancelled,
  void Function(String message)? log,
}) async {
  void say(String m) => log?.call(m);
  final cfg = settings.normalized;
  if (!cfg.enabled) {
    say('Face fix off — skipping');
    return original;
  }
  try {
    say('Face fix: detecting faces…');
    final detected = await detector.detect(original);
    final faces = detected
        .where((f) => f.width >= 16 && f.height >= 16)
        .toList()
      ..sort((a, b) => b.area.compareTo(a.area));
    if (faces.isEmpty) {
      say('Face fix: no face found — keeping original');
      return original;
    }
    final queue = faces.take(faceFixMaxFaces).toList();
    say('Face fix: ${faces.length} face(s) found, refining '
        '${queue.length} (strength ${cfg.strength.toStringAsFixed(2)}, '
        'margin ${cfg.margin.toStringAsFixed(2)})');

    // Work on a copy; the original stays pristine for fallback.
    var composite = img.Image.from(original);
    for (var i = 0; i < queue.length; i++) {
      if (isCancelled?.call() ?? false) {
        say('Face fix cancelled — keeping original');
        return original;
      }
      final face = queue[i];
      final rect = faceCropRect(
        face,
        imageWidth: original.width,
        imageHeight: original.height,
        margin: cfg.margin,
      );
      final crop = img.copyCrop(
        composite,
        x: rect.x,
        y: rect.y,
        width: rect.width,
        height: rect.height,
      );
      final size = faceRefineSize(rect.width, rect.height,
          isSdxl: isSdxl, maxSide: maxRefineSide);
      // Re-check memory per face at the actual refine size: a phone
      // that survived the base generation (and face 1) must not be
      // tipped into LMK by face 2.
      if (memoryGateAllows != null &&
          !await memoryGateAllows(size.width, size.height)) {
        say('Face fix skipped: memory gate refused refine '
            '${size.width}x${size.height}');
        return original;
      }
      final upscaled = (size.width == rect.width && size.height == rect.height)
          ? crop
          : img.copyResize(
              crop,
              width: size.width,
              height: size.height,
              interpolation: img.Interpolation.cubic,
            );
      final faceInCrop = FaceBox(
        left: face.left - rect.x,
        top: face.top - rect.y,
        width: face.width,
        height: face.height,
      );
      final mask = faceEllipseMask(
        width: size.width,
        height: size.height,
        faceInCrop: faceInCrop,
        scaleX: size.width / rect.width,
        scaleY: size.height / rect.height,
      );
      say('Face fix: refining face ${i + 1}/${queue.length} '
          'crop ${rect.width}x${rect.height} -> ${size.width}x${size.height}');
      final refined = await refine(FaceRefineRequest(
        initRgba: upscaled.getBytes(order: img.ChannelOrder.rgba),
        width: size.width,
        height: size.height,
        mask: mask,
        strength: cfg.strength,
        prompt: faceFixPrompt,
        negativePrompt: negativePrompt,
      ));
      if (refined == null ||
          refined.width != size.width ||
          refined.height != size.height) {
        say('Face fix: refine failed for face ${i + 1} — keeping original');
        return original;
      }
      final backToCrop =
          (size.width == rect.width && size.height == rect.height)
              ? refined
              : img.copyResize(
                  refined,
                  width: rect.width,
                  height: rect.height,
                  interpolation: img.Interpolation.cubic,
                );
      composite = pasteFeathered(composite, backToCrop, rect);
    }
    say('Face fix: done (${queue.length} face(s) refined)');
    return composite;
  } catch (e) {
    say('Face fix failed ($e) — keeping original');
    return original;
  }
}
