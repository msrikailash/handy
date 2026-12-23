import 'package:flutter_test/flutter_test.dart';
import 'package:handy/logic/timetable.dart';
import 'package:handy/models/timetable_entry.dart';

TimetableEntry slot(int day, int period, {int delay = 0}) {
  final hour = period + 8 + delay;
  String time(int h) => '${h.toString().padLeft(2, '0')}:00';
  return TimetableEntry.fromMap('$day-$period', {
    'dayOfWeek': day, 'periodNo': period, 'subjectId': 'subject$period',
    'startTime': time(hour), 'endTime': time(hour + 1),
    'timetableVersionId': 'week',
  });
}

void main() {
  final grid = [for (var p = 1; p <= 4; p++) slot(2, p)];
  test('an obsolete unnumbered row can overlap a gap, a current class cannot', () {
    final week = [...grid, slot(1, 4), TimetableEntry.fromMap('legacy', {
      'dayOfWeek': 1, 'startTime': '09:00', 'endTime': '10:00', 'subjectId': 'old',
    })];
    expect(withCrt(week, activeSubjects: {'subject4'}).where((e) => e.isCrtSlot), hasLength(3));
    expect(withCrt(week, activeSubjects: {'old'}).any((e) => e.isCrtSlot), isFalse);
  });
  test('Monday starts with a single CRT block; recomputing is safe', () {
    final week = withCrt(withCrt([...grid, slot(1, 4)]));
    final block = classBlocksForDay(week, 1).first;
    expect(block.first.subjectName, 'CRT');
    expect(block.periods, 3);
    expect(freePeriods(week, 1), isEmpty);
    expect(entriesForDay(week, 0), isEmpty);
  });
  test('another student has a different day and time', () {
    final week = withCrt([...grid, slot(5, 1)]);
    expect(classBlocksForDay(week, 5).last.first.periodNo, 2);
    expect(week.where((e) => e.isCrtSlot).map((e) => e.dayOfWeek), [5, 5, 5]);
  });
  test('short gaps and lunch never form a session', () {
    final week = withCrt([slot(2, 1), slot(2, 2), slot(2, 3, delay: 1),
      slot(2, 4, delay: 1), slot(1, 4, delay: 1), slot(3, 1), slot(3, 3, delay: 1)]);
    expect(week.any((e) => e.isCrtSlot), isFalse);
  });
}
