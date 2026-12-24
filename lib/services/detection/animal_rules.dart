/// Pure detection rules (no Flutter imports, so they can be unit tested).
library;

import 'dart:math';

/// Four-legged classes that the bundled COCO model can report and that the app
/// alerts on. COCO has no goat, donkey or pig class.
const animalTypes = <String>{
  'cat',
  'dog',
  'cow',
  'horse',
  'sheep',
  'bear',
  'elephant',
};

/// Intersection over union of two boxes (0 = apart, 1 = identical).
double overlap(Rectangle<double> a, Rectangle<double> b) {
  final shared = a.intersection(b);
  if (shared == null) return 0;
  final i = shared.width * shared.height;
  final union = a.width * a.height + b.width * b.height - i;
  return union <= 0 ? 0 : i / union;
}

/// Decides when a visible animal deserves a new alert. Each animal type is
/// tracked on its own, so a dog never blocks the alert for a cow.
class AnimalAlertGate {
  static const confirmFrames = 2; // consecutive frames before the first alert
  static const goneAfter = Duration(seconds: 15); // absence that re-arms
  static const reminder = Duration(minutes: 5); // while it stays in view

  final _hits = <String, int>{};
  final _lastSeen = <String, DateTime>{};
  final _lastAlert = <String, DateTime>{};

  /// Call once per analyzed frame. Returns the types to alert on now.
  Set<String> update(Set<String> seen, DateTime now) {
    _hits.removeWhere((type, _) => !seen.contains(type));
    final due = <String>{};
    for (final type in seen) {
      final hits = _hits[type] = (_hits[type] ?? 0) + 1;
      final last = _lastSeen[type];
      if (last != null && now.difference(last) >= goneAfter) {
        _lastAlert.remove(type);
      }
      _lastSeen[type] = now;
      if (hits < confirmFrames) continue;
      final alerted = _lastAlert[type];
      if (alerted == null || now.difference(alerted) >= reminder) {
        _lastAlert[type] = now;
        due.add(type);
      }
    }
    return due;
  }

  void reset() {
    _hits.clear();
    _lastSeen.clear();
    _lastAlert.clear();
  }
}

String capitalize(String s) =>
    s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';

/// Text for the status chip on the live view.
String detectionSummary({
  required bool humanOn,
  required bool animalOn,
  required bool humanSeen,
  required Set<String> animals,
}) {
  if (!humanOn && !animalOn) return 'Detection is OFF';
  final seen = <String>[
    if (humanOn && humanSeen) 'person',
    if (animalOn) ...animals,
  ];
  if (seen.isEmpty) {
    if (humanOn && animalOn) return 'No human or animal detected';
    return humanOn ? 'No human detected' : 'No animal detected';
  }
  if (seen.length == 1 && seen.first == 'person') return 'Human detected';
  final names = seen.length == 1
      ? seen.first
      : '${seen.sublist(0, seen.length - 1).join(', ')} and ${seen.last}';
  return '${capitalize(names)} detected';
}
