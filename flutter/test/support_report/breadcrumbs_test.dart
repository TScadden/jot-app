import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/support_report/breadcrumbs.dart';
import 'package:tabs_lab/src/data/support_report/report_vocab.dart';

void main() {
  test('breadcrumbs_cap_20_and_15min', () {
    var nowMs = 1000000;
    final buffer = Breadcrumbs(monotonicMs: () => nowMs);

    // Add an entry that will be older than 15 minutes (901 s) at snapshot time.
    buffer.add(Crumb.screenHome, ok: true);

    // Advance 10 minutes (600 s), then add 25 entries spaced 10 s apart.
    nowMs += 600 * 1000;
    for (var i = 0; i < 25; i++) {
      nowMs += 10 * 1000;
      buffer.add(Crumb.habitToggle, ok: i.isEven);
    }

    // Advance another 100 s so the very first entry is > 900 s old,
    // while the newest 20 entries are all within 15 minutes.
    nowMs += 100 * 1000;

    final snap = buffer.snapshot();
    expect(snap.length, equals(20));
    for (final entry in snap) {
      expect(entry.offsetSeconds, inInclusiveRange(0, 900));
    }

    // Advance 16 minutes -> all entries expire out of the 15-minute window.
    nowMs += 16 * 60 * 1000;
    expect(buffer.snapshot(), isEmpty);

    // Sign-out clears the buffer immediately.
    buffer.add(Crumb.screenHabits, ok: true);
    expect(buffer.snapshot().length, equals(1));
    buffer.clear();
    expect(buffer.snapshot(), isEmpty);
  });

  test('breadcrumb_order', () {
    var nowMs = 500000;
    final buffer = Breadcrumbs(monotonicMs: () => nowMs);

    buffer.add(Crumb.screenHabits, ok: true);
    nowMs += 23 * 1000;
    buffer.add(Crumb.habitCreate, ok: true);
    nowMs += 59 * 1000;
    buffer.add(Crumb.habitToggle, ok: true);
    nowMs += 11 * 1000;
    buffer.add(Crumb.apiHabitLog, ok: true);
    nowMs += 1 * 1000;
    buffer.add(Crumb.apiEntryWrite, ok: false);

    final snap = buffer.snapshot();
    expect(snap.map((e) => e.action).toList(), equals([
      Crumb.screenHabits,
      Crumb.habitCreate,
      Crumb.habitToggle,
      Crumb.apiHabitLog,
      Crumb.apiEntryWrite,
    ]));
    expect(snap.map((e) => e.offsetSeconds).toList(), equals([94, 71, 12, 1, 0]));
    expect(snap.map((e) => e.ok).toList(), equals([true, true, true, true, false]));
  });
}
