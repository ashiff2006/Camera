import 'dart:ui';

/// One detected person or animal. [rect] is normalized (0..1) to the upright frame.
class DetectionBox {
  const DetectionBox({
    required this.rect,
    required this.label,
    required this.score,
    this.animal,
  });

  final Rect rect;
  final String label;
  final double score;

  /// Animal type such as 'dog', or null for a person or face.
  final String? animal;
}