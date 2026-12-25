/// Timetable derivations — ported from src/lib/calculations/timetable.ts.
library;

import '../models/timetable_entry.dart';

extension InferredCrt on TimetableEntry {
  bool get isCrtSlot => id.startsWith('local-crt:');
  bool get isThubSlot => id.startsWith('local-thub:');
  bool get isSiSlot => id.startsWith('local-si:');
  bool get isSpecialSlot => isCrtSlot || isThubSlot || isSiSlot;
}

/// Determine the special period type based on how many days in a week
/// have consecutive free periods.
///
/// 1 day with consecutive free periods -> CRT
/// 3+ days with consecutive free periods -> THUB/SI (student can rename)
/// anything else -> null (no special periods)
String? _specialPeriodType(int daysWithConsecutiveFreePeriods) {
  switch (daysWithConsecutiveFreePeriods) {
    case 1:
      return 'CRT';
    case 3:
    case 4:
    case 5:
    case 6:
    case 7:
      return 'THUB';
    default:
      return null;
  }
}

/// Derive special periods (CRT/THUB/SI) from one published week.
/// Never persist inferred slots or use them to create attendance subjects.
///
/// CRT: 1 day with consecutive free periods in the week
/// THUB/SI: 3+ days with consecutive free periods in a week
/// Student can override names per subject via userOverrides map.
List<TimetableEntry> withCrt(List<TimetableEntry> entries, {
  Set<String>? activeSubjects,
  Map<String, String>? userOverrides, // subjectId -> custom name
}) {
  if (entries.isEmpty) return [];

  final week = entries.where((e) => e.active && !e.isSpecialSlot).toList();
  final result = [...week];

  // Group free periods by day and find consecutive runs per day.
  final dayRunLengths = <int, int>{}; // dayOfWeek -> total run length
  final dayRuns = <int, List<FreePeriod>>{}; // dayOfWeek -> list of runs

  for (final day in week.where((e) => e.type != 'break').map((e) => e.dayOfWeek).toSet()) {
    final gaps = freePeriods(week.where((e) => e.type != 'break').toList(), day);

    // Find consecutive runs of free periods.
    var i = 0;
    while (i < gaps.length) {
      final runStart = i;
      while (i + 1 < gaps.length && _areConsecutive(gaps[i], gaps[i + 1])) {
        i++;
      }
      final runLength = i - runStart + 1;
      final run = gaps.sublist(runStart, i + 1);

      dayRunLengths[day] = (dayRunLengths[day] ?? 0) + runLength;
      (dayRuns[day] ??= []).addAll(run);
      i++;
    }
  }

  // Determine special type based on how many days have consecutive free periods.
  final daysWithConsecutiveFreePeriods = dayRunLengths.length;
  final specialType = _specialPeriodType(daysWithConsecutiveFreePeriods);

  // If no special period type for this timetable version, return entries as-is.
  if (specialType == null) return entries;

  // Apply special period type to all days that have consecutive free periods.
  for (final day in dayRuns.keys) {
    final runs = dayRuns[day]!;
    final version = entries.first.timetableVersionId;
    final prefix = specialType.toLowerCase();
    final customName = userOverrides?['$day'];

    for (final slot in runs) {
      final key = 'local-$prefix:$version:$day:${slot.periodNo}';
      result.add(TimetableEntry(
        id: '$key:${slot.periodNo}',
        timetableVersionId: version,
        dayOfWeek: day,
        startTime: slot.startTime,
        endTime: slot.endTime,
        subjectId: key,
        subjectName: customName ?? specialType,
        facultyName: '',
        room: null,
        block: null,
        periodNo: slot.periodNo,
        strength: null,
        opted: null,
        type: 'activity',
        active: true,
      ));
    }
  }

  return result;
}

/// Returns true if two free periods are consecutive (same day, adjacent period numbers).
bool _areConsecutive(FreePeriod a, FreePeriod b) {
  return b.periodNo == a.periodNo + 1 &&
      _minutesBetween(a.endTime, b.startTime) >= 0 &&
      _minutesBetween(a.endTime, b.startTime) <= 15;
}

class FreePeriod {
  const FreePeriod({required this.periodNo, required this.startTime, required this.endTime});
  final int periodNo;
  final String startTime;
  final String endTime;
}

List<TimetableEntry> entriesForDay(List<TimetableEntry> entries, int dayOfWeek) {
  final today = entries.where((e) => e.active && e.dayOfWeek == dayOfWeek).toList()
    ..sort((a, b) => a.startTime.compareTo(b.startTime));
  return today;
}

/// The class you're in or heading to — the first one that hasn't ended yet.
TimetableEntry? nextEntry(List<TimetableEntry> entries, int dayOfWeek, String nowHm) {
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
    final period = entry.periodNo;
    if (period != null && !timesByPeriod.containsKey(period)) {
      timesByPeriod[period] = (start: entry.startTime, end: entry.endTime);
    }
  }

  final busy = entries
      .where((e) => e.active && e.dayOfWeek == dayOfWeek)
      .map((e) => e.periodNo)
      .toSet();

  final free = timesByPeriod.entries
      .where((e) => !busy.contains(e.key))
      .map((e) => FreePeriod(periodNo: e.key, startTime: e.value.start, endTime: e.value.end))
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
  bool get isMerged => entries.length > 1;
}

/// Groups a day's classes into blocks, merging neighbours that share a subject.
///
/// "Neighbouring" is by position in the sorted day, not by clock time: the
/// portal's periods butt up against each other but a lunch gap doesn't, and a
/// morning and afternoon session of the same subject should stay separate.
List<ClassBlock> classBlocksForDay(List<TimetableEntry> entries, int dayOfWeek) {
  final day = entriesForDay(entries, dayOfWeek);
  if (day.isEmpty) return [];

  final blocks = <ClassBlock>[];
  var current = <TimetableEntry>[day.first];

  for (final entry in day.skip(1)) {
    final previous = current.last;
    // Same subject *and* actually adjacent — the next period starts when the
    // last one ended, give or take the portal's ten-minute changeover.
    final adjacent = entry.subjectId == previous.subjectId &&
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
    return (int.tryParse(parts.first) ?? 0) * 60 + (parts.length > 1 ? int.tryParse(parts[1]) ?? 0 : 0);
  }

  return minutes(to) - minutes(from);
}
