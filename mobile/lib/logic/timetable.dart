/// Timetable derivations — ported from src/lib/calculations/timetable.ts.
library;

import '../models/timetable_entry.dart';

extension InferredCrt on TimetableEntry {
  bool get isCrtSlot => id.startsWith('local-crt:');
  bool get isThubSlot => id.startsWith('local-thub:');
  bool get isSiSlot => id.startsWith('local-si:');
  bool get isSpecialSlot => isCrtSlot || isThubSlot || isSiSlot;
}

/// Extract the timetable version number (ttNo) from timetableVersionId.
/// Format: self-{uid}-tt{ttNo}
int? _timetableVersionNumber(String timetableVersionId) {
  final match = RegExp(r'-tt(\d+)$').firstMatch(timetableVersionId);
  if (match == null) return null;
  return int.tryParse(match.group(1)!);
}

/// Determine the special period type based on timetable version number.
/// tt-1,2,3 -> CRT
/// tt-4 -> THUB
/// tt-5 -> SI (Smart Interviews)
/// anything else -> null (no special periods)
String? _specialPeriodType(int? ttNo) {
  switch (ttNo) {
    case 1:
    case 2:
    case 3:
      return 'CRT';
    case 4:
      return 'THUB';
    case 5:
      return 'SI';
    default:
      return null;
  }
}

/// Derive special periods (CRT/THUB/SI) from one published week.
/// Never persist inferred slots or use them to create attendance subjects.
///
/// CRT (tt-1,2,3): Three consecutive free periods become one CRT block.
/// THUB (tt-4): Three consecutive free periods become one THUB block.
/// SI (tt-5): Three consecutive free periods become one SI (Smart Interview) block.
/// Other timetable versions: no special periods.
List<TimetableEntry> withCrt(List<TimetableEntry> entries, {Set<String>? activeSubjects}) {
  if (entries.isEmpty) return [];

  // Determine the timetable type from the timetableVersionId.
  final ttNo = _timetableVersionNumber(entries.first.timetableVersionId);
  final specialType = _specialPeriodType(ttNo);

  // If no special period type for this timetable version, return entries as-is.
  if (specialType == null) return entries;

  final week = entries.where((e) => e.active && !e.isSpecialSlot).toList();
  final result = [...week];

  for (final day in week.where((e) => e.type != 'break').map((e) => e.dayOfWeek).toSet()) {
    final classes = entriesForDay(week, day);
    final gaps = freePeriods(week.where((e) => e.type != 'break').toList(), day);
    for (var i = 0; i + 2 < gaps.length; i++) {
      final triple = gaps.sublist(i, i + 3);
      bool adjacent(FreePeriod a, FreePeriod b) {
        final interval = _minutesBetween(a.endTime, b.startTime);
        return b.periodNo == a.periodNo + 1 && interval >= 0 && interval <= 15;
      }
      if (!adjacent(triple[0], triple[1]) || !adjacent(triple[1], triple[2])) continue;
      final overlaps = classes.where((e) =>
          e.startTime.compareTo(triple.last.endTime) < 0 &&
          e.endTime.compareTo(triple.first.startTime) > 0).toList();
      // Some retired rows survive with a stale subject ID and no period
      // number. Only ignore these inside a confirmed three-period gap.
      if (overlaps.any((e) => e.type == 'break' ||
          (e.subjectId.isNotEmpty && (activeSubjects == null || activeSubjects.isEmpty ||
              activeSubjects.contains(e.subjectId))) ||
          e.subjectName.isNotEmpty || e.subjectCode.isNotEmpty || e.periodNo != null ||
          e.startTime.compareTo(triple.first.startTime) < 0 ||
          e.endTime.compareTo(triple.last.endTime) > 0)) {
        continue;
      }
      result.removeWhere(overlaps.contains);
      final version = classes.first.timetableVersionId;
      final prefix = specialType.toLowerCase();
      final key = 'local-$prefix:$version:$day:${triple.first.periodNo}';
      for (final slot in triple) {
        result.add(TimetableEntry(
          id: '$key:${slot.periodNo}', timetableVersionId: version, dayOfWeek: day,
          startTime: slot.startTime, endTime: slot.endTime, subjectId: key,
          subjectName: specialType, facultyName: '', room: null, block: null,
          periodNo: slot.periodNo, strength: null, opted: null, type: 'activity', active: true,
        ));
      }
      i += 2;
    }
  }
  return result;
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
