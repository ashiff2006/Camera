import 'dart:math';

import 'package:aura_care/services/detection/animal_rules.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final t0 = DateTime(2026);
  DateTime at(int seconds) => t0.add(Duration(seconds: seconds));

  test('alerts once, after two consecutive frames', () {
    final gate = AnimalAlertGate();
    expect(gate.update({'dog'}, at(0)), <String>{});
    expect(gate.update({'dog'}, at(1)), {'dog'});
    for (var s = 2; s < 200; s++) {
      expect(gate.update({'dog'}, at(s)), <String>{});
    }
  });

  test('a new animal type alerts while another stays', () {
    final gate = AnimalAlertGate();
    gate.update({'dog'}, at(0));
    gate.update({'dog'}, at(1));
    gate.update({'dog', 'cow'}, at(2));
    expect(gate.update({'dog', 'cow'}, at(3)), {'cow'});
  });

  test('an animal that leaves and returns alerts again', () {
    final gate = AnimalAlertGate();
    gate.update({'cat'}, at(0));
    gate.update({'cat'}, at(1));
    gate.update({}, at(2));
    gate.update({'cat'}, at(30));
    expect(gate.update({'cat'}, at(31)), {'cat'});
  });

  test('reminds after five minutes in view', () {
    final gate = AnimalAlertGate();
    var alerts = 0;
    for (var s = 0; s <= 302; s++) {
      alerts += gate.update({'cow'}, at(s)).length;
    }
    expect(alerts, 2);
  });

  test('overlap', () {
    const a = Rectangle<double>(0, 0, 0.5, 0.5);
    expect(overlap(a, a), 1.0);
    expect(overlap(a, const Rectangle<double>(0.6, 0.6, 0.2, 0.2)), 0.0);
  });

  test('status text', () {
    String text(bool h, bool a, bool seen, Set<String> animals) =>
        detectionSummary(
          humanOn: h,
          animalOn: a,
          humanSeen: seen,
          animals: animals,
        );
    expect(text(false, false, false, {}), 'Detection is OFF');
    expect(text(true, true, false, {}), 'No human or animal detected');
    expect(text(true, false, true, {'dog'}), 'Human detected');
    expect(text(false, true, true, {'dog'}), 'Dog detected');
    expect(text(true, true, true, {'dog'}), 'Person and dog detected');
    expect(text(true, false, false, {'cat'}), 'No human detected');
  });
}
