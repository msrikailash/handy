/// Timetable derivations — ported from src/lib/calculations/timetable.ts.
library;

import '../models/timetable_entry.dart';

extension InferredCrt on TimetableEntry {
  bool get isCrtSlot => id.startsWith('local-crt:');
  bool get isThubSlot => id.startsWith('local-thub:');
  bool get isSiSlot => id.startsWith('local-si:');
  bool get isSpecialSlot => isCrtSlot || isThubSlot || isSiSlot;
}

/// Count teaching days with a complete three-period gap. Leave ambiguous
/// two-day schedules and longer stretches of free time unclassified.
List<TimetableEntry> withCrt(
  List<TimetableEntry> entries, {
  Set<String>? activeSubjects,
  Map<String, String>? userOverrides, // weekday -> custom name
}) {
  final week = entries.where((e) => e.active && !e.isSpecialSlot).toList();
  // Old imports left unnumbered rows with retired subject IDs alongside
  // the current numbered timetable. Preserve any identifiable class.
  final unresolved = week
      .where(
        (e) =>
            activeSubjects != null &&
            activeSubjects.isNotEmpty &&
            e.periodNo == null &&
            e.type != 'break' &&
            e.subjectName.trim().isEmpty &&
            e.subjectCode.trim().isEmpty &&
            !activeSubjects.contains(e.subjectId),
      )
      .toList();
  week.removeWhere(unresolved.contains);
  final runs = <int, List<List<FreePeriod>>>{};
  final days = week
      .where((e) => e.type != 'break' && e.periodNo != null)
      .map((e) => e.dayOfWeek)
      .toSet();
  for (final day in days) {
    final gaps = freePeriods(week, day);
    final classes = entriesForDay(week, day);
    for (var start = 0; start < gaps.length;) {
      var end = start + 1;
      while (end < gaps.length && _areConsecutive(gaps[end - 1], gaps[end])) {
        end++;
      }
      if (end - start == 3 &&
          !classes.any(
            (e) => _overlaps(e, gaps[start].startTime, gaps[end - 1].endTime),
          ) &&
          !unresolved.any(
            (e) =>
                e.dayOfWeek == day &&
                _overlaps(e, gaps[start].startTime, gaps[end - 1].endTime) &&
                (e.startTime.compareTo(gaps[start].startTime) < 0 ||
                    e.endTime.compareTo(gaps[end - 1].endTime) > 0),
          )) {
        (runs[day] ??= []).add(gaps.sublist(start, end));
      }
      start = end;
    }
  }
  // Only hide obsolete rows where a numbered class or a confirmed block
  // replaces them. A standalone unknown class may still be genuine.
  final inferred = runs.length == 1 || runs.length >= 3;
  for (final row in unresolved) {
    final replaced =
        week.any(
          (e) =>
              e.dayOfWeek == row.dayOfWeek &&
              e.periodNo != null &&
              e.type != 'break' &&
              _overlaps(row, e.startTime, e.endTime),
        ) ||
        (inferred &&
            (runs[row.dayOfWeek]?.any(
                  (run) =>
                      _overlaps(row, run.first.startTime, run.last.endTime),
                ) ??
                false));
    if (!replaced) week.add(row);
  }
  if (!inferred) return week;
  final specialType = runs.length == 1 ? 'CRT' : 'THUB';
  final result = [...week];
  for (final day in runs.keys) {
    final version = week
        .firstWhere((e) => e.dayOfWeek == day)
        .timetableVersionId;
    for (final run in runs[day]!) {
      // One subject ID per block for merging and reminder deduplication.
      final key =
          'local-${specialType.toLowerCase()}:$version:$day:${run.first.periodNo}';
      for (final slot in run) {
        result.add(
          TimetableEntry(
            id: '$key:${slot.periodNo}',
            timetableVersionId: version,
            dayOfWeek: day,
            startTime: slot.startTime,
            endTime: slot.endTime,
            subjectId: key,
            subjectName: userOverrides?['$day'] ?? specialType,
            facultyName: '',
            room: null,
            block: null,
            periodNo: slot.periodNo,
            strength: null,
            opted: null,
            type: 'activity',
            active: true,
          ),
        );
      }
    }
  }

  return result;
}

bool _overlaps(TimetableEntry e, String start, String end) =>
    e.startTime.compareTo(end) < 0 && e.endTime.compareTo(start) > 0;

/// Returns true if two free periods are consecutive (same day, adjacent period numbers).
bool _areConsecutive(FreePeriod a, FreePeriod b) {
  return b.periodNo == a.periodNo + 1 &&
      _minutesBetween(a.endTime, b.startTime) >= 0 &&
      _minutesBetween(a.endTime, b.startTime) <= 15;
}

class FreePeriod {
  const FreePeriod({
    required this.periodNo,
    required this.startTime,
    required this.endTime,
  });
  final int periodNo;
  final String startTime;
  final String endTime;
}

List<TimetableEntry> entriesForDay(
  List<TimetableEntry> entries,
  int dayOfWeek,
) {
  final today =
      entries.where((e) => e.active && e.dayOfWeek == dayOfWeek).toList()
        ..sort((a, b) => a.startTime.compareTo(b.startTime));
  return today;
}

/// The class you're in or heading to — the first one that hasn't ended yet.
TimetableEntry? nextEntry(
  List<TimetableEntry> entries,
  int dayOfWeek,
  String nowHm,
) {
  for (final entry in entriesForDay(entries, dayOfWeek)) {
    if (entry.endTime.compareTo(nowHm) >= 0) return entry;
  }
  return null;
}

/// Periods in the week's grid with no class on [dayOfWeek].
///
/// The portal sends rows only for periods actually taught, so a missing row is
/// a free period. Times are recovered from the same period on another day,
/// since a period keeps its slot all week.
List<FreePeriod> freePeriods(List<TimetableEntry> entries, int dayOfWeek) {
  final timesByPeriod = <int, ({String start, String end})>{};
  for (final entry in entries) {
    if (!entry.active || entry.type == 'break') continue;
    final period = entry.periodNo;
    if (period != null && !timesByPeriod.containsKey(period)) {
      timesByPeriod[period] = (start: entry.startTime, end: entry.endTime);
    }
  }

  final busy = entriesForDay(entries, dayOfWeek);

  final free =
      timesByPeriod.entries
          .where(
            (e) => !busy.any(
              (row) =>
                  row.periodNo == e.key ||
                  _overlaps(row, e.value.start, e.value.end),
            ),
          )
          .map(
            (e) => FreePeriod(
              periodNo: e.key,
              startTime: e.value.start,
              endTime: e.value.end,
            ),
          )
          .toList()
        ..sort((a, b) => a.startTime.compareTo(b.startTime));
  return free;
}

/// A run of consecutive periods of the same subject, shown as one block.
///
/// The portal models a three-hour lab as three separate period rows. Listing
/// them separately is technically faithful and practically useless — a student
/// reading "Technical Hour" three times in a row has to work out for
/// themselves that it's one long session.
class ClassBlock {
  const ClassBlock({required this.entries});

  final List<TimetableEntry> entries;

  TimetableEntry get first => entries.first;
  String get startTime => entries.first.startTime;
  String get endTime => entries.last.endTime;
  int get periods => entries.length;
  int get teachingMinutes => entries.fold<int>(
    0,
    (total, entry) => total + _minutesBetween(entry.startTime, entry.endTime),
  );
  bool get isMerged => entries.length > 1;
}

/// Groups a day's classes into blocks, merging neighbours that share a subject.
///
/// "Neighbouring" is by position in the sorted day, not by clock time: the
/// portal's periods butt up against each other but a lunch gap doesn't, and a
/// morning and afternoon session of the same subject should stay separate.
List<ClassBlock> classBlocksForDay(
  List<TimetableEntry> entries,
  int dayOfWeek,
) {
  final day = entriesForDay(entries, dayOfWeek);
  if (day.isEmpty) return [];

  final blocks = <ClassBlock>[];
  var current = <TimetableEntry>[day.first];

  for (final entry in day.skip(1)) {
    final previous = current.last;
    // Same subject *and* actually adjacent — the next period starts when the
    // last one ended, give or take the portal's ten-minute changeover.
    final adjacent =
        entry.subjectId == previous.subjectId &&
        _minutesBetween(previous.endTime, entry.startTime) <= 15;

    if (adjacent) {
      current.add(entry);
    } else {
      blocks.add(ClassBlock(entries: current));
      current = [entry];
    }
  }
  blocks.add(ClassBlock(entries: current));
  return blocks;
}

int _minutesBetween(String from, String to) {
  int minutes(String hhmm) {
    final parts = hhmm.split(':');
    return (int.tryParse(parts.first) ?? 0) * 60 +
        (parts.length > 1 ? int.tryParse(parts[1]) ?? 0 : 0);
  }

  return minutes(to) - minutes(from);
}
