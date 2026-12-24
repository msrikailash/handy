import 'package:flutter_test/flutter_test.dart';
import 'package:handy/data/shared_workspace.dart';
import 'package:handy/models/models.dart';
import 'package:handy/models/timetable_entry.dart';

void main() {
  const owner = 'web';
  const student = Student(
    id: 'mobile',
    rollNumber: 'TEST01',
    name: 'Example',
    course: 'B.Tech',
    department: 'CSE',
    year: 2,
    section: 'A',
    semesterId: 'self-mobile',
    collegeId: 'self-import',
    photoUrl: null,
    profileComplete: true,
  );
  const course = Subject(
    id: 'mobile-subject',
    code: 'CS-101',
    name: 'Algorithms',
    shortName: 'Algo',
    facultyName: 'Professor',
  );
  const total = AttendanceSummary(
    subjectId: 'mobile-subject',
    attended: 6,
    held: 10,
  );
  final period = TimetableEntry.fromMap('period', {
    'dayOfWeek': 1,
    'startTime': '09:30',
    'endTime': '10:20',
    'room': '204',
    'subjectId': course.id,
  });
  final now = DateTime.utc(2026, 12, 24);
  late SharedWorkspace w;
  setUp(() {
    w = SharedWorkspace(owner, student.rollNumber, null);
    w.publish(student, [course], [total], [period], now);
  });
  test('web IDs match the planner, summaries and timetable', () {
    final restored = SharedWorkspace(owner, student.rollNumber, w.encode());
    expect(restored.collection('subjects').single.key, 'self-web-cs-101');
    expect(
      restored.collection('attendanceSummaries').single.key,
      'web_self-web-cs-101',
    );
    expect(
      restored.collection('timetableEntries').single.value['subjectId'],
      'self-web-cs-101',
    );
    expect(
      restored.rows['workspace/web/plan']['subjects'].first['attended'],
      6,
    );
    expect(restored.profile?['portalCapturedAt'], now.toIso8601String());
  });
  test('first link keeps existing web data, absent schedule keeps rooms', () {
    final later = now.add(const Duration(hours: 1));
    w.publish(student, [], [], [], later, initial: true);
    expect(w.profile?['updatedAt'], now.toIso8601String());
    w.publish(student, [course], [total], [], later);
    expect(w.collection('timetableEntries').single.value['room'], '204');
    expect(
      w.rows['workspace/web/plan']['slots'].first['subjectCode'],
      'CS-101',
    );
  });
  test('no cross-account reads or stale or incomplete imports', () {
    final saved = w.encode();
    expect(
      () => SharedWorkspace('other', student.rollNumber, saved),
      throwsStateError,
    );
    expect(() => SharedWorkspace(owner, 'OTHER', saved), throwsStateError);
    expect(
      () => w.publish(student, [course], [total], [], now),
      throwsStateError,
    );
    expect(
      () => w.publish(
        student,
        [course],
        [],
        [],
        now.add(const Duration(days: 1)),
      ),
      throwsStateError,
    );
    expect(w.encode(), saved);
  });
  test('clock skew is safe when the academic revision still matches', () {
    final revision = w.profile!['updatedAt'];
    w.publish(
      student,
      [course],
      [total],
      [],
      now.subtract(const Duration(seconds: 3)),
      expectedRevision: revision,
    );
    expect(w.profile!['updatedAt'], isNot(revision));
    expect(
      () => w.publish(
        student,
        [course],
        [total],
        [],
        now.add(const Duration(hours: 1)),
        expectedRevision: revision,
      ),
      throwsStateError,
    );
  });
  test(
    'one-time personal migration remaps subjects and respects deletions',
    () {
      void migrate() => w.seedPersonal(
        [
          {'id': 'one', 'subjectId': course.id, 'title': 'Review'},
        ],
        [
          {
            'subjectId': course.id,
            'date': '2026-12-24',
            'startTime': '09:30',
            'status': 'present',
          },
        ],
        {course.id: course.code},
      );
      migrate();
      expect(w.rows['tasks/one']['subjectId'], 'self-web-cs-101');
      expect(
        w.collection('attendanceMarks').single.key,
        'web_self-web-cs-101_2026-12-24_09:30',
      );
      w.rows.remove('tasks/one');
      migrate();
      expect(w.collection('tasks'), isEmpty);
      w.publish(student, [course], [total], [
        period,
      ], now.add(const Duration(days: 1)));
      expect(w.collection('attendanceMarks'), hasLength(1));
    },
  );
}
