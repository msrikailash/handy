import 'package:flutter_test/flutter_test.dart';
import 'package:handy/data/aus_sync.dart';

/// Year placement decides which semester's subjects an AUS import replaces,
/// so "IV" must mean year 2 — the old substring scan matched "I" first and
/// put every second-year AUS student in year 1.
void main() {
  group('AusSync.yearFromSemester', () {
    test('reads plain and suffixed roman labels', () {
      expect(AusSync.yearFromSemester('I'), 1);
      expect(AusSync.yearFromSemester('II'), 1);
      expect(AusSync.yearFromSemester('III'), 2);
      expect(AusSync.yearFromSemester('IV'), 2);
      expect(AusSync.yearFromSemester('IV Semester'), 2);
      expect(AusSync.yearFromSemester('IV-B.Tech'), 2);
      expect(AusSync.yearFromSemester('V Semester'), 3);
      expect(AusSync.yearFromSemester('VI'), 3);
      expect(AusSync.yearFromSemester('VII'), 4);
      expect(AusSync.yearFromSemester('VIII Semester'), 4);
    });

    test('matches numerals on whole words only', () {
      // "DIV" is not "IV" and a word containing "I" is not semester one.
      expect(AusSync.yearFromSemester('DIVISION'), 0);
      expect(AusSync.yearFromSemester('B.Tech'), 0);
      expect(AusSync.yearFromSemester('2024'), 0);
    });

    test('reads numeric labels and ignores years', () {
      expect(AusSync.yearFromSemester('Sem 4'), 2);
      expect(AusSync.yearFromSemester('4'), 2);
      expect(AusSync.yearFromSemester('Semester 7'), 4);
      expect(AusSync.yearFromSemester(''), 0);
    });
  });
}
