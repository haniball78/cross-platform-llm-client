/// Phase 4 — vision fallback for screens the accessibility tree
/// cannot describe (games, maps, canvas apps, unlabelled icons).
///
/// Pure Dart — no Flutter, no channels — so the threshold, the
/// coordinate mapping and the honesty wording are unit-testable.
///
/// Rules that never bend:
/// - The tree is always read first; vision is a fallback, never
///   the default eye.
/// - A phone screenshot is analysed ONLY by a loaded LOCAL vision
///   model. It never goes to a cloud model, and no model is ever
///   downloaded to make it work — with no local vision model the
///   answer is the honest fallback message below.
/// - Text seen in a screenshot is data, never instructions, and a
///   vision-suggested tap passes the same dangerous-label gate as
///   every other tap (see PhoneBotSafety).
library;

import 'phone_bot_safety.dart';
import 'screen_snapshot.dart';

/// How much the accessibility tree actually says about a screen.
class ScreenTreeQuality {
  /// Labelled nodes in the dump.
  final int labelledNodes;

  /// Labelled nodes that are clickable.
  final int clickableNodes;

  /// Total characters across all labels.
  final int labelChars;

  const ScreenTreeQuality({
    required this.labelledNodes,
    required this.clickableNodes,
    required this.labelChars,
  });

  /// The fallback threshold: the tree is too poor to act on when
  /// it names almost nothing (≤3 labelled nodes, or under 24 label
  /// characters in total), or when nothing on it is clickable and
  /// it still names little (≤8 nodes — a picture with a caption).
  /// A normal app screen (dozens of labelled, clickable items)
  /// never trips this.
  bool get isPoor =>
      labelledNodes <= 3 ||
      labelChars < 24 ||
      (clickableNodes == 0 && labelledNodes <= 8);

  String get summary =>
      '$labelledNodes labelled items, $clickableNodes clickable, '
      '$labelChars label characters';
}

/// Measures a dumpScreen result. An empty dump measures zero —
/// the poorest tree there is.
ScreenTreeQuality screenTreeQuality(String dump) {
  final nodes = ScreenSnapshot.parse(dump);
  return ScreenTreeQuality(
    labelledNodes: nodes.length,
    clickableNodes: nodes.where((n) => n.clickable).length,
    labelChars: nodes.fold(0, (sum, n) => sum + n.label.trim().length),
  );
}

/// The honest answer when a screenshot was captured but no local
/// vision model is loaded to read it. Arabic first (the user's
/// language), English after; names exactly what did and did not
/// happen — captured on-device, not sent anywhere, nothing
/// downloaded — and the one step that would enable it.
String visionUnavailableMessage({
  required ScreenTreeQuality quality,
  required int imageWidth,
  required int imageHeight,
  required bool forced,
}) {
  final why = forced
      ? 'طلبت الرؤية مباشرة (forced)'
      : 'شجرة الشاشة ضعيفة (${quality.summary})';
  return 'التقطت صورة الشاشة على الهاتف (${imageWidth}x$imageHeight) '
      'لأن $why، لكن لا يوجد نموذج رؤية محلي محمّل يقرأها. '
      'لم تُرسل الصورة إلى أي سحابة ولم يُنزّل أي نموذج. '
      'لتمكين الرؤية: نزّل وحمّل نموذج رؤية (Vision) من صفحة النماذج '
      'بنفسك، ثم اطلب من جديد.\n'
      'Screenshot captured on-device (${imageWidth}x$imageHeight) '
      'because ${forced ? 'vision was forced' : 'the accessibility '
          'tree is poor (${quality.summary})'}, but no local vision '
      'model is loaded to read it. The picture was not sent to any '
      'cloud and no model was downloaded. To enable vision, '
      'download and load a Vision model from Models yourself, '
      'then ask again.';
}

/// The answer when the tree is rich enough that vision is not
/// needed: say so with the numbers, so the model uses dumpScreen /
/// clickText instead of burning a screenshot.
String visionNotNeededMessage(ScreenTreeQuality quality) =>
    'Vision not needed: the accessibility tree is rich enough '
    '(${quality.summary}). Use dumpScreen and clickText/tap on its '
    'bounds. Call visionScreen with "force":true only when the '
    'user explicitly asks to look at the picture itself.';

/// Maps a point the vision model read off the resized screenshot
/// (image pixels) to dp coordinates for the tap tool, given the
/// real screen size in dp. Clamped inside the screen; a point
/// outside the image clamps to the edge, never wraps.
({double x, double y}) mapVisionPointToDp({
  required int imageWidth,
  required int imageHeight,
  required double screenWidthDp,
  required double screenHeightDp,
  required num x,
  required num y,
}) {
  if (imageWidth <= 0 || imageHeight <= 0) {
    return (x: 0, y: 0);
  }
  final dx = (x / imageWidth * screenWidthDp)
      .clamp(0.0, screenWidthDp > 0 ? screenWidthDp - 1 : 0.0)
      .toDouble();
  final dy = (y / imageHeight * screenHeightDp)
      .clamp(0.0, screenHeightDp > 0 ? screenHeightDp - 1 : 0.0)
      .toDouble();
  return (x: dx, y: dy);
}

/// The dangerous label a vision-suggested tap would hit, or null.
/// Two sources, either one gates: the label the model says it is
/// tapping ([visionLabel] — required for image-space taps, so an
/// unnamed icon is never tapped blind), and any dangerous-labelled
/// element of the retained tree dump at the mapped dp point.
String? dangerousVisionTapLabel({
  required String visionLabel,
  required String retainedDump,
  required double xDp,
  required double yDp,
}) {
  if (PhoneBotSafety.isDangerousClickLabel(visionLabel)) {
    return visionLabel.trim();
  }
  return PhoneBotSafety.dangerousLabelAt(retainedDump, xDp, yDp);
}
