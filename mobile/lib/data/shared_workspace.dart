import 'dart:convert';

import '../models/models.dart';
import '../models/timetable_entry.dart';

typedef Row = Map<String, dynamic>;

/// The web app stores its Firestore-shaped rows as one private JSON document.
/// Only IDs inside this document use the HandySync uid.
class SharedWorkspace {
  SharedWorkspace(this.uid, this.roll, String? json)
    : rows = json == null ? {} : jsonDecode(json) as Row {
    final p = profile;
    if (p != null &&
        (p['uid'] != uid ||
            p['rollNumber']?.toString().toUpperCase() != roll)) {
      throw StateError('Different student');
    }
    if (p == null && rows.isNotEmpty) throw StateError('Missing profile');
  }
  final String uid;
  final String roll;
  final Row rows;
  Row? get profile => rows['students/$uid'] as Row?;
  String get semester => 'self-$uid';
  String subjectId(String code) {
    final slug = code
        .toLowerCase()
        .replaceAll(RegExp('[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-|-$'), '');
    if (slug.isEmpty) throw StateError('Invalid course code');
    return '$semester-$slug';
  }

  Iterable<MapEntry<String, Row>> collection(String name) sync* {
    for (final entry in rows.entries) {
      if (entry.key.startsWith('$name/')) {
        yield MapEntry(
          entry.key.substring(name.length + 1),
          entry.value as Row,
        );
      }
    }
  }

  String encode() {
    final data = jsonEncode(rows);
    if (utf8.encode(data).length > 900000) {
      throw StateError('Workspace too large');
    }
    return data;
  }

  bool get hasAcademics => collection('attendanceSummaries').isNotEmpty;

  void publish(
    Student student,
    List<Subject> subjects,
    List<AttendanceSummary> totals,
    List<TimetableEntry> periods,
    DateTime captured, {
    bool initial = false,
    String? expectedRevision,
  }) {
    if (student.rollNumber.trim().toUpperCase() != roll) {
      throw StateError('Different student');
    }
    final prior = profile ?? {};
    if (initial && hasAcademics) return;
    final last = DateTime.tryParse(prior['updatedAt'] ?? '');
    // Device clocks can disagree. Prefer the academic revision seen before
    // starting the portal request; unrelated task edits do not change it.
    final changed = expectedRevision != null
        ? prior['updatedAt'] != expectedRevision
        : last != null && !captured.isAfter(last);
    if (!initial && changed) {
      throw StateError('Newer website snapshot');
    }
    final now =
        (last != null && !captured.isAfter(last)
                ? last.add(const Duration(milliseconds: 1))
                : captured)
            .toUtc()
            .toIso8601String();
    final byId = {for (final s in subjects) s.id: s};
    final counts = {for (final s in totals) s.subjectId: s};
    final ids = {for (final s in subjects) s.id: subjectId(s.code)};
    if (subjects.isEmpty ||
        ids.values.toSet().length != subjects.length ||
        !byId.keys.every(counts.containsKey)) {
      throw StateError('Incomplete attendance');
    }
    final previous = collection(
      'subjects',
    ).where((r) => r.value['active'] == true).map((r) => r.key);
    if (previous.any((id) => !ids.containsValue(id))) {
      throw StateError(
        'Missing subjects. Review semester changes on the website.',
      );
    }
    final version = '$semester-tt1';
    final start = collection(
      'timetableVersions',
    ).firstOrNull?.value['effectiveFrom'];
    final existing = collection(
      'timetableEntries',
    ).map((r) => r.value).toList();
    final slots = <Row>[];
    final seen = <String>{};
    for (final e in periods) {
      final s = byId[e.subjectId];
      if (!e.active ||
          s == null ||
          !seen.add('${e.dayOfWeek}-${e.startTime}')) {
        continue;
      }
      slots.add({
        'dayOfWeek': e.dayOfWeek,
        'startTime': e.startTime,
        'endTime': e.endTime,
        'subjectId': ids[s.id],
        'subjectCode': s.code,
        'subjectName': s.name,
        'facultyId': s.facultyId,
        'facultyName': e.facultyName,
        'room': e.room,
        'block': e.block,
        'type': e.type,
        'strength': e.strength,
        'opted': e.opted,
        'originalPeriodNo': e.periodNo,
      });
    }
    if (slots.isEmpty) {
      slots.addAll(existing.where((e) => ids.containsValue(e['subjectId'])));
    }
    final monday = captured.toLocal().subtract(
      Duration(days: captured.toLocal().weekday - 1),
    );
    final section = student.section.isEmpty
        ? prior['section'] ?? ''
        : student.section;
    final plan = <Row>[];
    for (final s in subjects) {
      final id = ids[s.id]!;
      final summary = counts[s.id]!;
      if (summary.attended < 0 || summary.attended > summary.held) {
        throw StateError('Invalid attendance');
      }
      final slot = slots.where((r) => r['subjectId'] == id).firstOrNull;
      final old = rows['subjects/$id'] as Row? ?? {};
      final course = {
        'code': s.code,
        'name': s.name,
        'shortName': s.shortName,
        'facultyId': s.facultyId,
        'facultyName': s.facultyName,
      };
      final attendance = {'attended': summary.attended, 'held': summary.held};
      rows['subjects/$id'] = {
        ...old,
        ...course,
        'active': true,
        'semesterId': semester,
        'department': student.department,
        'icon': old['icon'] ?? 'book',
        'targetAttendance': old['targetAttendance'] ?? s.targetAttendance,
        'createdAt': old['createdAt'] ?? now,
        'updatedAt': now,
      };
      rows['attendanceSummaries/${uid}_$id'] = {
        ...attendance,
        'studentId': uid,
        'subjectId': id,
        'source': 'collegePortal',
        'updatedAt': now,
      };
      plan.add({
        ...course,
        ...attendance,
        'room': slot?['room'],
        'block': slot?['block'],
      });
    }
    final activeSubjectIds = ids.values.toSet();
    final covered = slots.map((s) => s['subjectId'] as String).toSet();
    final complete = slots.isEmpty || covered.containsAll(activeSubjectIds);
    if (!complete) {
      throw StateError('Incomplete timetable. Keep the website schedule and retry.');
    }
    if (slots.isNotEmpty) {
      rows.removeWhere(
        (k, v) =>
            k.startsWith('timetableEntries/') ||
            k.startsWith('timetableVersions/'),
      );
      rows['timetableVersions/$version'] = {
        'semesterId': semester,
        'section': section,
        'department': student.department,
        'versionNumber': 1,
        'status': 'published',
        'effectiveFrom': start ?? monday.toIso8601String().substring(0, 10),
        'effectiveUntil': null,
        'createdAt': now,
        'publishedAt': now,
        'publishedBy': null,
      };
      for (final e in slots) {
        final day = e['dayOfWeek'] as int? ?? 1;
        final start = e['startTime'] as String? ?? '';
        final original = e['periodNo'] as int? ?? e['originalPeriodNo'] as int?;
        final finalDay = day < 1 || day > 7 ? 1 : day;
        final no = original ?? slots.indexWhere((r) =>
          r['dayOfWeek'] == finalDay && r['startTime'] == start) + 1;
        rows['timetableEntries/$version-d$finalDay-p$no'] = {
          ...e,
          'active': true,
          'periodNo': no,
          'dayOfWeek': finalDay,
          'timetableVersionId': version,
        };
      }
    }
    rows['workspace/$uid/plan'] = {
      'name': student.name,
      'branch': student.department,
      'course': student.course,
      'section': section,
      'semesterLabel': student.semesterLabel ?? prior['semesterLabel'] ?? '',
      'subjects': plan,
      'slots': slots
          .map(
            (e) => {
              ...e,
              'subjectCode': rows["subjects/${e['subjectId']}"]['code'],
            },
          )
          .toList(),
    };
    rows['students/$uid'] = {
      ...prior,
      'uid': uid,
      'id': uid,
      'rollNumber': roll,
      'name': student.name,
      'department': student.department,
      'course': student.course,
      'section': section,
      'year': student.year,
      'semesterId': semester,
      'collegeId': 'self-import',
      'semesterLabel': student.semesterLabel ?? prior['semesterLabel'],
      'admissionNo': student.admissionNo ?? prior['admissionNo'],
      'profileComplete': true,
      'email': prior['email'] ?? '',
      'createdAt': prior['createdAt'] ?? now,
      'updatedAt': now,
      if (!initial) 'portalCapturedAt': captured.toUtc().toIso8601String(),
    };
  }

  /// Import personal records the website does not already have. On first
  /// connect this seeds everything; on reconnect it only adds records created
  /// while the link was off, and never resurrects records deleted on the
  /// website (they are not in Android's local database).
  void seedPersonal(
    List<Row> tasks,
    List<Row> marks,
    Map<String, String> courses,
  ) {
    final marker = rows['workspace/$uid/android'] as Row? ?? {};
    final importedIds = <String>{};
    if (marker['importedIds'] is List) {
      importedIds.addAll((marker['importedIds'] as List).cast<String>());
    }
    final newlyImported = <String>{};
    for (final t in tasks) {
      final id = t['id'] as String?;
      if (id == null || importedIds.contains(id)) continue;
      final code = courses[t['subjectId']];
      rows.putIfAbsent(
        'tasks/$id',
        () => {
          ...t,
          'studentId': uid,
          'subjectId': code == null ? null : subjectId(code),
        },
      );
      newlyImported.add(id);
    }
    for (final m in marks) {
      final code = courses[m['subjectId']];
      if (code == null) continue;
      final subject = subjectId(code);
      final id = AttendanceMark.idFor(uid, subject, m['date'], m['startTime']);
      if (importedIds.contains(id)) continue;
      rows.putIfAbsent(
        'attendanceMarks/$id',
        () => {...m, 'id': id, 'studentId': uid, 'subjectId': subject},
      );
      newlyImported.add(id);
    }
    if (newlyImported.isNotEmpty) {
      rows['workspace/$uid/android'] = {
        'imported': true,
        'importedIds': [...importedIds, ...newlyImported],
        'lastImportedAt': DateTime.now().toUtc().toIso8601String(),
      };
    }
  }
}
