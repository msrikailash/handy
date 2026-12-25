// Emulator entry point: flutter run -t test/timetable_preview.dart
import 'package:flutter/material.dart';
import 'package:handy/data/app_state.dart';
import 'package:handy/logic/timetable.dart';
import 'package:handy/models/timetable_entry.dart';
import 'package:handy/screens/timetable_screen.dart';
import 'package:handy/theme.dart';

List<TimetableEntry> exampleWeek() {
  const times = [
    ('09:30', '10:20'),
    ('10:20', '11:10'),
    ('11:20', '12:10'),
    ('12:10', '13:00'),
    ('14:00', '14:50'),
    ('15:00', '15:50'),
    ('15:50', '16:30'),
  ];
  const names = [
    'Networks',
    'Statistics',
    'English',
    'Operating Systems',
    'Java Programming',
    'Java Programming',
    'Data Science',
  ];
  return [
    for (var day = 1; day <= 6; day++)
      for (var p = 1; p <= 7; p++)
        if (day == 1 ? p >= 4 && p <= 6 : p != day)
          TimetableEntry.fromMap('$day-$p', {
            'dayOfWeek': day,
            'periodNo': p,
            'subjectId': names[p - 1],
            'subjectName': names[p - 1],
            'startTime': times[p - 1].$1,
            'endTime': times[p - 1].$2,
            'timetableVersionId': 'week',
            'room': p == 4 ? 'BGB-204' : 'BGB-203',
            'block': 'Billgates Bhavan',
            'type': p == 5 || p == 6 ? 'lab' : 'lecture',
          }),
    for (final time in [('11:20', '12:10'), ('15:40', '16:20')])
      TimetableEntry.fromMap('old-${time.$1}', {
        'dayOfWeek': 1,
        'subjectId': 'retired',
        'type': 'lab',
        'startTime': time.$1,
        'endTime': time.$2,
      }),
  ];
}

AppState previewState() {
  final rows = exampleWeek();
  return AppState()
    ..loading = false
    ..entries = withCrt(
      rows,
      activeSubjects: {
        for (final row in rows)
          if (row.periodNo != null) row.subjectId,
      },
    );
}

void main() => runApp(
  AppStateScope(
    state: previewState(),
    child: MaterialApp(
      theme: handyTheme(Brightness.dark),
      home: const TimetableScreen(),
    ),
  ),
);
