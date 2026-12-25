import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:handy/data/app_state.dart';
import 'package:handy/screens/timetable_screen.dart';
import 'package:handy/logic/timetable.dart';
import 'package:handy/models/timetable_entry.dart';
import 'timetable_preview.dart' as preview;

TimetableEntry slot(int day, int period, {int delay = 0}) {
  final hour = period + 8 + delay;
  String time(int h) => '${h.toString().padLeft(2, '0')}:00';
  return TimetableEntry.fromMap('$day-$period', {
    'dayOfWeek': day,
    'periodNo': period,
    'subjectId': 'subject$period',
    'startTime': time(hour),
    'endTime': time(hour + 1),
    'timetableVersionId': 'week',
  });
}

void main() {
  test('a standalone unnamed row stays visible outside confirmed blocks', () {
    final extra = TimetableEntry.fromMap('unknown', {
      'dayOfWeek': 1,
      'startTime': '17:00',
      'endTime': '17:45',
      'subjectId': 'unmatched',
    });
    final week = withCrt(
      [...preview.exampleWeek(), extra],
      activeSubjects: {'Operating Systems', 'Java Programming'},
    );
    expect(entriesForDay(week, 1).last, extra);
    expect(week.where((e) => e.isCrtSlot), hasLength(3));
  });
  testWidgets(
    'Monday shows one CRT and excludes changeover from its duration',
    (tester) async {
      await tester.pumpWidget(
        AppStateScope(
          state: preview.previewState(),
          child: const MaterialApp(home: TimetableScreen()),
        ),
      );
      await tester.tap(find.text('Mon'));
      await tester.pumpAndSettle();
      expect(find.text('CRT'), findsOneWidget);
      expect(find.text('THUB'), findsNothing);
      expect(find.text('Class'), findsNothing);
      await tester.tap(find.text('CRT'));
      await tester.pumpAndSettle();
      expect(find.text('3 · 150 min total'), findsOneWidget);
    },
  );
  final grid = [for (var p = 1; p <= 4; p++) slot(2, p)];
  test(
    'Monday CRT survives isolated gaps and retired labs across the week',
    () {
      final week = preview.previewState().entries;
      expect(
        week.any((e) => e.isThubSlot || e.subjectId == 'retired'),
        isFalse,
      );
      final monday = classBlocksForDay(week, 1);
      expect(monday.map((b) => b.first.subjectName), [
        'CRT',
        'Operating Systems',
        'Java Programming',
      ]);
      expect(monday.first.periods, 3);
      expect(monday.first.startTime, '09:30');
      expect(monday.first.endTime, '12:10');
      expect(freePeriods(week, 1).single.periodNo, 7);
      for (var day = 2; day <= 6; day++) {
        expect(freePeriods(week, day).single.periodNo, day);
      }
    },
  );
  test('two qualifying days stay free; three days get one THUB block each', () {
    final two = [...grid, slot(1, 4), slot(3, 4), slot(5, 1), slot(5, 2)];
    expect(withCrt(two).any((e) => e.isSpecialSlot), isFalse);
    final three = withCrt(
      [...two, slot(4, 4)],
      userOverrides: {'4': 'Smart Interviews'},
    );
    final sessions = three.where((e) => e.isThubSlot);
    expect(sessions, hasLength(9));
    expect(sessions.map((e) => e.subjectId).toSet(), hasLength(3));
    expect(
      classBlocksForDay(three, 4).first.first.subjectName,
      'Smart Interviews',
    );
    expect(freePeriods(three, 5), hasLength(2));
  });
  test('breaks, occupied intervals and longer gaps cannot become training', () {
    for (final type in ['break', 'lab']) {
      final occupied = TimetableEntry.fromMap('current', {
        'dayOfWeek': 1,
        'startTime': '09:30',
        'endTime': '10:20',
        'subjectName': 'Current',
        'type': type,
      });
      final week = withCrt(
        [...grid, slot(1, 4), occupied],
        activeSubjects: {'subject4'},
      );
      expect(week.any((e) => e.isSpecialSlot), isFalse);
      expect(freePeriods(week, 1).single.periodNo, 3);
    }
    expect(withCrt([...grid, slot(1, 5)]).any((e) => e.isSpecialSlot), isFalse);
  });
  test(
    'an obsolete unnumbered row can overlap a gap, a current class cannot',
    () {
      final week = [
        ...grid,
        slot(1, 4),
        TimetableEntry.fromMap('legacy', {
          'dayOfWeek': 1,
          'startTime': '09:00',
          'endTime': '10:00',
          'subjectId': 'old',
        }),
      ];
      expect(
        withCrt(week, activeSubjects: {'subject4'}).where((e) => e.isCrtSlot),
        hasLength(3),
      );
      expect(
        withCrt(week, activeSubjects: {'old'}).any((e) => e.isCrtSlot),
        isFalse,
      );
    },
  );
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
    final week = withCrt([
      slot(2, 1),
      slot(2, 2),
      slot(2, 3, delay: 1),
      slot(2, 4, delay: 1),
      slot(1, 4, delay: 1),
      slot(3, 1),
      slot(3, 3, delay: 1),
    ]);
    expect(week.any((e) => e.isCrtSlot), isFalse);
  });
}
