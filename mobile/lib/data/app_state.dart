import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:home_widget/home_widget.dart';

import '../logic/attendance.dart';
import '../logic/campus.dart';
import '../logic/planning.dart';
import '../logic/timetable.dart';
import '../main.dart';
import '../models/models.dart';
import '../models/hub_attendance.dart';
import '../models/timetable_entry.dart';
import 'widget_publish.dart';
import 'handysync.dart';
import 'shared_workspace.dart';
import '../logic/attendance_marks.dart';

/// Everything the three tabs read, loaded once.
///
/// Deliberately a plain ChangeNotifier rather than a state-management package:
/// there is one screen's worth of state here, and a dependency would earn its
/// place only once there's more.
class AppState extends ChangeNotifier {
  Student? student;
  List<Subject> subjects = [];
  List<AttendanceSummary> summaries = [];
  List<TimetableEntry> entries = [];

  List<Task> tasks = [];
  List<AttendanceMark> marks = [];

  /// The college's own rules. Starts at the fallback so every screen has a
  /// number to render before the document arrives, and is replaced by the real
  /// one on the first load.
  CollegeConfig config = CollegeConfig.fallback;

  /// CodeForge sessions, as Maya last reported them.
  ///
  /// Held here rather than fetched by the card that shows it, so that opening
  /// Today does not start a network call every time: the figure is the same
  /// one the breakdown screen reads, and it is fetched once on startup like
  /// everything else on this screen.
  ///
  /// Null means "not asked yet" and is distinct from a result whose `linked`
  /// is false, which means "asked, and this student has not connected one".
  /// Conflating the two is how the card came to show "Not linked" to a student
  /// who *was* linked, for the several seconds the request takes.
  HubAttendanceResult? codeForge;

  /// Whether that request is in flight.
  ///
  /// Its own flag rather than inferred from `codeForge == null`, because a
  /// refresh has a result in hand and is fetching another — and during that,
  /// the honest thing is to keep showing the figure while saying it is being
  /// checked, not to blank the card.
  bool codeForgeLoading = false;

  /// Unopened notifications, for the badge. A notification nobody can see is
  /// a notification nobody reads.
  int unreadNotifications = 0;

  bool loading = true;
  String? error;

  StreamSubscription<Student?>? _studentSub;
  StreamSubscription<List<Task>>? _tasksSub;
  StreamSubscription<List<AttendanceMark>>? _marksSub;
  StreamSubscription<int>? _unreadSub;
  StreamSubscription<SharedWorkspace>? _webSub;
  Student? _collegeStudent;
  bool get websiteLinked => handySync.linked(_loadedUid);
  String? websiteError;
  String? websiteCapture;

  void _watchWeb(String uid) {
    unawaited(_webSub?.cancel());
    _webSub = handySync
        .watch(uid)
        .listen(
          (workspace) {
            try {
              _applyWeb(uid, workspace);
            } catch (_) {
              websiteError = 'Could not read the shared workspace.';
              loading = false;
              notifyListeners();
            }
          },
          onError: (Object _) {
            if (uid != _loadedUid) return;
            websiteError =
                'Website unavailable. Check your connection or reconnect.';
            loading = false;
            notifyListeners();
          },
        );
  }

  void _applyWeb(String uid, SharedWorkspace w) {
    final base = _collegeStudent;
    if (!handySync.linked(uid) ||
        base == null ||
        base.id != uid ||
        !w.hasAcademics) {
      return;
    }
    final sharedSubjects = [
      for (final e in w.collection('subjects'))
        if (e.value['active'] == true)
          Subject.fromMap(e.key, {...e.value, 'portalCode': e.value['code']}),
    ];
    final sharedTotals = activeSummaries(sharedSubjects, [
      for (final e in w.collection('attendanceSummaries'))
        if (e.value['studentId'] == w.uid) AttendanceSummary.fromMap(e.value),
    ]);
    if (sharedSubjects.isEmpty ||
        sharedTotals.length != sharedSubjects.length) {
      throw StateError('Incomplete record');
    }
    final sharedEntries = withCrt([
      for (final e in w.collection('timetableEntries'))
        if (e.value['active'] == true) TimetableEntry.fromMap(e.key, e.value),
    ], activeSubjects: sharedSubjects.map((s) => s.id).toSet());
    final sharedTasks = [
      for (final e in w.collection('tasks'))
        if (e.value['studentId'] == w.uid) Task.fromMap(e.key, e.value),
    ]..sort((a, b) => a.dueDate.compareTo(b.dueDate));
    final sharedMarks = dedupeMarks([
      for (final e in w.collection('attendanceMarks'))
        if (e.value['studentId'] == w.uid)
          AttendanceMark.fromMap(e.key, e.value),
    ]);
    student = Student.fromMap(uid, {
      ...w.profile!,
      'photoUrl': base.photoUrl,
      'semesterId': base.semesterId,
      'collegeId': base.collegeId,
    });
    subjects = sharedSubjects;
    summaries = sharedTotals;
    entries = sharedEntries;
    tasks = sharedTasks;
    marks = sharedMarks;
    websiteCapture = w.profile?['portalCapturedAt'] as String?;
    websiteError = null;
    loading = false;
    notifyListeners();
    unawaited(_afterDataChanged().catchError((_) {}));
  }

  Future<void> connectWebsite(String password) async {
    final s = _collegeStudent;
    if (s == null || s.id != repository.currentUid) {
      throw StateError('Profile not ready');
    }
    final roll = s.rollNumber.trim().toUpperCase();
    final courses = List<Subject>.of(subjects);
    final totals = List<AttendanceSummary>.of(summaries);
    await handySync.connect(s.id, roll, password);
    try {
      final personal = await Future.wait([
        repository.personalRows('tasks'),
        repository.personalRows('attendanceMarks'),
      ]);
      final rawEntries = await repository.timetableEntries(s.semesterId);
      final workspace = await handySync.change(s.id, (w) {
        w.publish(
          s,
          courses,
          totals,
          rawEntries,
          DateTime.tryParse(s.updatedAt ?? '') ?? DateTime.now(),
          initial: true,
        );
        w.seedPersonal(personal.first, personal.last, {
          for (final c in courses) c.id: c.code,
        });
      });
      _applyWeb(s.id, workspace);
      _watchWeb(s.id);
    } catch (_) {
      await handySync.disconnect();
      rethrow;
    }
  }

  /// On reconnect, import any Android tasks or marks created while the link
  /// was off. Records already in the shared workspace are skipped; records
  /// deleted on the website are not resurrected because they are not in
  /// Android's local database.
  Future<void> _reconcilePersonalRecords(String uid) async {
    if (!websiteLinked) return;
    final s = _collegeStudent;
    if (s == null) return;
    final personal = await Future.wait([
      repository.personalRows('tasks'),
      repository.personalRows('attendanceMarks'),
    ]);
    final courses = {for (final c in subjects) c.id: c.code};
    await handySync.change(s.id, (w) {
      w.seedPersonal(personal.first, personal.last, courses);
    });
  }

  Future<void> disconnectWebsite() async {
    await _webSub?.cancel();
    await handySync.disconnect();
    _loadedUid = null;
    await load();
  }

  Future<String> publishCollege(
    DateTime started, {
    required bool aus,
    String? revision,
  }) async {
    final base = _collegeStudent;
    if (base == null || !websiteLinked) return 'Website not connected.';
    try {
      final s = await repository.watchStudent().first;
      if (s == null || s.id != base.id || s.rollNumber != base.rollNumber) {
        throw StateError('Account changed');
      }
      final records = await Future.wait([
        repository.subjects(s.semesterId),
        repository.summaries(),
        repository.timetableEntries(s.semesterId),
      ]);
      final courses = records[0] as List<Subject>;
      final totals = activeSummaries(
        courses,
        records[1] as List<AttendanceSummary>,
      );
      var periods = records[2] as List<TimetableEntry>;
      if (aus) {
        final fresh = ausSync.latestCapture;
        if (fresh == null ||
            fresh.totalAttended !=
                totals.fold<int>(0, (n, r) => n + r.attended) ||
            fresh.totalHeld != totals.fold<int>(0, (n, r) => n + r.held)) {
          throw StateError('Incomplete capture');
        }
        final slots = fresh.timetable?.slots ?? [];
        periods = periods
            .where(
              (e) => slots.any(
                (slot) =>
                    slot.dayOfWeek == e.dayOfWeek &&
                    slot.startTime == e.startTime &&
                    slot.periodNo == e.periodNo,
              ),
            )
            .toList();
      }
      final captured = aus ? ausSync.capturedAt ?? started : started;
      final w = await handySync.change(
        s.id,
        (w) => w.publish(
          s,
          courses,
          totals,
          periods,
          captured,
          expectedRevision: revision,
        ),
      );
      _applyWeb(s.id, w);
      return 'App and website synced · ${overallPercent?.toStringAsFixed(2)}%';
    } catch (_) {
      websiteError =
          'College refreshed, but the website could not update. Check the connection and subject list, then retry.';
      notifyListeners();
      return websiteError!;
    }
  }

  /// Which account the fields above belong to. Changed when a different
  /// student signs in, so the previous student's numbers are not shown while
  /// the new one's snapshot is on its way.
  String? _loadedUid;

  Map<String, Subject> get subjectsById => {for (final s in subjects) s.id: s};

  /// What this subject has to reach: its own target when it has been given
  /// one, else the college's minimum. Mirrors subjectService.ts, which resolves
  /// it the same way for the web.
  double targetFor(Subject? subject) =>
      subject?.targetAttendance ?? config.minimumAttendancePercentage;

  /// The college minimum, which is what every "are you safe" line is measured
  /// against when a subject has no target of its own.
  double get target => config.minimumAttendancePercentage;

  /// Overall attendance across every subject — the number on the Today screen.
  double? get overallPercent {
    final attended = summaries.fold<int>(0, (sum, s) => sum + s.attended);
    final held = summaries.fold<int>(0, (sum, s) => sum + s.held);
    return roundPercentage(calculateAttendance(attended, held));
  }

  /// The same figure carried forward by what the student has marked since the
  /// last sync. Falls back to the portal's own number when nothing is marked.
  ProjectedAttendance get overallProjected => projectAttendance(
    attended: summaries.fold<int>(0, (sum, s) => sum + s.attended),
    held: summaries.fold<int>(0, (sum, s) => sum + s.held),
    marks: marks,
    since: lastSyncedOn,
  );

  ProjectedAttendance projectedFor(String subjectId) {
    final summary = summaries
        .where((s) => s.subjectId == subjectId)
        .firstOrNull;
    return projectAttendance(
      attended: summary?.attended ?? 0,
      held: summary?.held ?? 0,
      marks: marks.where((m) => m.subjectId == subjectId).toList(),
      since: lastSyncedOn,
    );
  }

  /// The mark for one class on one day, if there is one.
  AttendanceMark? markFor(String subjectId, DateTime date, String startTime) {
    final day = date.toIso8601String().substring(0, 10);
    return marks
        .where(
          (m) =>
              m.subjectId == subjectId &&
              m.date == day &&
              m.startTime == startTime,
        )
        .firstOrNull;
  }

  /// yyyy-MM-dd the portal figures were last written, so marks the portal has
  /// already counted are not counted twice.
  String? get lastSyncedOn {
    final at = student?.updatedAt;
    return (at != null && at.length >= 10) ? at.substring(0, 10) : null;
  }

  List<TimetableEntry> get todaysClasses =>
      entriesForDay(entries, DateTime.now().weekday % 7);

  TimetableEntry? get nextClass {
    final now = DateTime.now();
    final hhmm =
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
    return nextEntry(entries, now.weekday % 7, hhmm);
  }

  Future<void> load() async {
    final uid = repository.currentUid;
    await _webSub?.cancel();
    if (uid != _loadedUid) {
      _collegeStudent = null;
      websiteError = null;
      websiteCapture = null;
      _loadedUid = uid;
      student = null;
      subjects = [];
      summaries = [];
      entries = [];
      tasks = [];
      marks = [];
      config = CollegeConfig.fallback;
      codeForge = null;
      unreadNotifications = 0;
      loading = true;
      error = null;
      notifyListeners();
    }
    try {
      // Cancelled first: load() is called on every HomeShell mount, and
      // without this each one stacked another pair of listeners on the same
      // documents — every subsequent snapshot then ran the whole refresh
      // chain once per stale subscription.
      await _studentSub?.cancel();
      await _tasksSub?.cancel();
      await _marksSub?.cancel();
      await _unreadSub?.cancel();

      _studentSub = repository.watchStudent().listen((s) async {
        if (uid == null || uid != repository.currentUid || s?.id != uid) return;
        _collegeStudent = s;
        student ??= s;
        try {
          if (s != null && s.semesterId.isNotEmpty) {
            if (await handySync.restore(
              uid,
              s.rollNumber.trim().toUpperCase(),
            )) {
              if (uid != repository.currentUid) return;
              _watchWeb(uid);
              await _reconcilePersonalRecords(uid);
              loading = false;
              notifyListeners();
              try {
                final college = await repository.collegeConfig(s.collegeId);
                if (uid == repository.currentUid) {
                  config = college;
                  notifyListeners();
                }
              } catch (_) {
                // A missing legacy college document must not hide shared attendance.
              }
              return;
            }
            student = s;
            // Subjects, summaries and the timetable all hang off the student's
            // semester, so they can't be fetched until it arrives.
            final results = await Future.wait([
              repository.subjects(s.semesterId),
              repository.summaries(),
              repository.timetableEntries(s.semesterId),
              repository.collegeConfig(s.collegeId),
            ]);
            if (uid != repository.currentUid || websiteLinked) return;
            subjects = results[0] as List<Subject>;
            summaries = activeSummaries(
              subjects,
              results[1] as List<AttendanceSummary>,
            );
            entries = withCrt(
              results[2] as List<TimetableEntry>,
              activeSubjects: subjectsById.keys.toSet(),
            );
            config = results[3] as CollegeConfig;
            await _afterDataChanged();
            unawaited(loadCodeForge());
          }
        } catch (e) {
          websiteError =
              'Unable to load the full academic record. Check your network and retry.';
        }
        loading = false;
        notifyListeners();
      });

      _tasksSub = repository.watchTasks().listen((t) async {
        if (websiteLinked || uid != repository.currentUid) return;
        tasks = t;
        await _afterDataChanged();
        notifyListeners();
      });

      _marksSub = repository.watchMarks().listen((m) {
        if (websiteLinked || uid != repository.currentUid) return;
        marks = m;
        notifyListeners();
      });

      _unreadSub = repository.watchUnreadNotifications().listen((count) {
        unreadNotifications = count;
        notifyListeners();
      });
    } catch (e) {
      error = e.toString();
      loading = false;
      notifyListeners();
    }
  }

  /// Re-fetches everything and completes when it has.
  ///
  /// Pull-to-refresh needs a Future that finishes when the work does. It used
  /// to call load(), which only attaches stream listeners — so it returned
  /// immediately, the spinner snapped away, and nothing had actually been
  /// re-read. Worse, it attached a *second* set of listeners each time.
  ///
  /// The student document and tasks are already live over snapshots; what
  /// genuinely needs pulling is the rest, which is fetched once and does not
  /// change under us.
  Future<String>? _refreshing;
  bool get syncing => _refreshing != null;

  Future<String> refresh() {
    final pending = _refreshing;
    if (pending != null) return pending;
    final task = _refresh().whenComplete(() {
      _refreshing = null;
      notifyListeners();
    });
    _refreshing = task;
    notifyListeners();
    return task;
  }

  Future<String> _refresh() async {
    final s = student;
    if (s == null || s.semesterId.isEmpty) {
      return 'Your profile is still loading.';
    }

    // Only automatic sync is throttled. Always reload web imports even if
    // the phone cannot renew its college session.
    final aus =
        detectCampus(s.rollNumber) == Campus.aus ||
        await ausSync.savedRoll == s.rollNumber;
    final started = DateTime.now().toUtc();
    final synced = aus
        ? await ausSync.resync(rollNumber: s.rollNumber)
        : await portalAuth.resync();

    if (student?.rollNumber != s.rollNumber) return 'Account changed.';
    if (websiteLinked) {
      if (synced) {
        return publishCollege(started, aus: aus, revision: s.updatedAt);
      }
      try {
        final w = await handySync.change(s.id, (_) {});
        _applyWeb(s.id, w);
        return 'Portal unavailable. Loaded saved HandySync data.';
      } catch (_) {
        return 'Portal and website unavailable. Showing saved attendance.';
      }
    }
    final results = await Future.wait([
      repository.subjects(s.semesterId),
      repository.summaries(),
      repository.timetableEntries(s.semesterId),
      repository.collegeConfig(s.collegeId),
    ]);
    if (student?.rollNumber != s.rollNumber) return 'Account changed.';
    subjects = results[0] as List<Subject>;
    summaries = activeSummaries(
      subjects,
      results[1] as List<AttendanceSummary>,
    );
    entries = withCrt(
      results[2] as List<TimetableEntry>,
      activeSubjects: subjectsById.keys.toSet(),
    );
    config = results[3] as CollegeConfig;

    await _afterDataChanged();
    notifyListeners();
    if (!synced) {
      final reason = aus ? ausSync.refreshError : null;
      return '${reason ?? 'Portal refresh unavailable.'} Showing saved attendance.';
    }
    return 'Attendance synced · ${overallPercent?.toStringAsFixed(2) ?? '—'}%';
  }

  /// Fetches CodeForge attendance, if this student has any to fetch.
  ///
  /// Gated on the timetable carrying a Technical Hour — the same test the web
  /// makes before rendering its card. Asking for a student whose course has no
  /// such period is a request that can only ever come back empty.
  ///
  /// Never throws. It is one card on a screen full of other things, and a
  /// second college system being down is not a reason for Today to fail.
  Future<void> loadCodeForge() async {
    if (!entries.any((e) => e.type == 'technical')) return;
    codeForgeLoading = true;
    notifyListeners();
    try {
      codeForge = await hub.attendance();
    } catch (_) {
      // Left as it was: a stale figure with a date on it beats an empty card,
      // and the breakdown screen is where a failure is worth reporting.
    }
    codeForgeLoading = false;
    notifyListeners();

    // The home-screen tile too, and from here rather than from publishWidgetData
    // — that runs with everything else out of Firestore, and this figure arrives
    // separately and can fail separately.
    final nextSession = daysToAttend(
      classes: 1,
      entries: entries,
      from: DateTime.now(),
      type: 'technical',
    )?.on;
    await publishCodeForge(
      result: codeForge,
      next: nextSession == null ? null : shortWhen(nextSession),
    );
  }

  /// Rebuilds the reminder schedule from the current data and preferences.
  ///
  /// Changing a lead time has to reach what is already queued: reminders are
  /// scheduled weeks ahead, so without this a new setting would only take
  /// effect the next time the data happened to change.
  Future<void> rescheduleReminders() => reminders.reschedule(
    entries: entries,
    tasks: tasks,
    subjectsById: subjectsById,
    classes: settings.remindClasses,
    deadlines: settings.remindDeadlines,
    classLeadMinutes: settings.classLeadMinutes,
    deadlineLeadDays: settings.deadlineLeadDays,
  );

  /// Reminders and the home-screen widgets both derive from the same data, so
  /// they're refreshed together whenever any of it changes.
  Future<void> _afterDataChanged() async {
    // Nothing to remind anyone about with no timetable and no deadlines. The
    // widgets are a different question, and this guard used to answer it the
    // same way: a student at a college that publishes no timetable has empty
    // entries permanently, so if they were also keeping no deadlines their
    // attendance tile was never republished at all.
    if (entries.isNotEmpty || tasks.isNotEmpty) {
      await reminders.reschedule(
        entries: entries,
        tasks: tasks,
        subjectsById: subjectsById,
        classes: settings.remindClasses,
        deadlines: settings.remindDeadlines,
        classLeadMinutes: settings.classLeadMinutes,
        deadlineLeadDays: settings.deadlineLeadDays,
      );
    }
    await pushToWidget();
  }

  /// Publishes everything the home-screen widgets render.
  ///
  /// The values themselves are written by publishWidgetData, which the
  /// background isolate calls too — the two paths write the same keys or the
  /// widget refreshed by a push disagrees with the one refreshed by a launch.
  /// What is added here is the half only a running app knows: the student's
  /// appearance and layout choices, which live in settings and change nowhere
  /// else.
  Future<void> pushToWidget() async {
    Future<void> put(String key, String value) =>
        HomeWidget.saveWidgetData<String>(key, value);

    // Appearance and content preferences, so the launcher-side providers can
    // honour them without reading the app's theme.
    await put('widgetStyle', settings.widgetStyle.name);
    await put('widgetShowFaculty', settings.widgetShowFaculty ? '1' : '0');
    await put('widgetRows', '${settings.widgetRows}');
    await put('widgetFont', settings.widgetFont.key);
    await put('widgetTextColour', settings.widgetTextColour);
    await put(
      'overviewBlocks',
      settings.widgetBlocks.map((b) => b.name).join(','),
    );

    await publishWidgetData(
      entries: entries,
      subjectsById: subjectsById,
      summaries: summaries,
      tasks: tasks,
    );
  }

  @override
  void dispose() {
    _webSub?.cancel();
    _marksSub?.cancel();
    _unreadSub?.cancel();
    _studentSub?.cancel();
    _tasksSub?.cancel();
    super.dispose();
  }
}

/// Plain InheritedNotifier so the tabs can read state without a package.
class AppStateScope extends InheritedNotifier<AppState> {
  const AppStateScope({
    super.key,
    required AppState state,
    required super.child,
  }) : super(notifier: state);

  static AppState of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppStateScope>()!.notifier!;
}
