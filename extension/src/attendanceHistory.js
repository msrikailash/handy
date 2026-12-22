// Local attendance-change log, stored entirely in chrome.storage.local.
//
// The student's snapshots already live in this browser, so diffs between the
// previous and the new capture can be kept here without any Firestore write,
// server route or rules deployment. The popup shows the most recent ones.
export const ATTENDANCE_CHANGES_KEY = "handy:attendanceChangesByRoll";
export const ATTENDANCE_CHANGE_RETENTION_DAYS = 7;
export const ATTENDANCE_CHANGE_RETENTION_MS =
  ATTENDANCE_CHANGE_RETENTION_DAYS * 24 * 60 * 60 * 1000;
// Safety cap only - the 1-week window is the real retention rule.
export const MAX_CHANGES_PER_ROLL = 500;

function toMillis(now) {
  if (typeof now === "number") return now;
  const parsed = Date.parse(now);
  return Number.isFinite(parsed) ? parsed : Date.now();
}

function changeTimestamp(change) {
  const stamp = Date.parse(change?.capturedAt ?? change?.recordedAt ?? "");
  return Number.isFinite(stamp) ? stamp : null;
}

/** A change stays in the local log for one week from its capture time. */
export function isWithinRetention(change, now = Date.now()) {
  const stamp = changeTimestamp(change);
  if (stamp === null) return false;
  return toMillis(now) - stamp <= ATTENDANCE_CHANGE_RETENTION_MS;
}

/** Drops rows older than the 1-week window and empty roll buckets. */
export function pruneAttendanceChanges(byRoll, now = Date.now()) {
  const next = {};
  for (const [rollNumber, changes] of Object.entries(byRoll ?? {})) {
    const kept = (Array.isArray(changes) ? changes : [])
      .filter((change) => isWithinRetention(change, now))
      .slice(0, MAX_CHANGES_PER_ROLL);
    if (kept.length) next[rollNumber] = kept;
  }
  return next;
}

function subjectKey(subject) {
  return String(subject?.code || subject?.name || subject?.slNo || "");
}

function count(value) {
  const n = Number(value);
  return Number.isFinite(n) ? n : 0;
}

/**
 * Rows for subjects whose attended/held totals moved between two captures.
 *
 * A subject that wasn't in the previous capture is a baseline, not a change,
 * so it produces no row. The same rule as the Firestore mapping keeps a new
 * semester's first sync quiet while still recording every later movement.
 */
export function diffAttendanceSnapshots(previous, current, recordedAt = new Date().toISOString()) {
  if (!previous || !current) return [];

  const before = new Map();
  for (const subject of previous.attendance?.subjects ?? []) {
    before.set(subjectKey(subject), subject);
  }

  const changes = [];
  for (const subject of current.attendance?.subjects ?? []) {
    const prior = before.get(subjectKey(subject));
    if (!prior) continue;

    const previousAttended = count(prior.attended);
    const previousHeld = count(prior.held);
    const attended = count(subject.attended);
    const held = count(subject.held);
    if (previousAttended === attended && previousHeld === held) continue;

    const rollNumber = current.rollNumber ?? previous.rollNumber ?? "";
    const code = String(subject.code ?? prior.code ?? "");
    const capturedAt = current.capturedAt ?? recordedAt;
    const id = [
      rollNumber,
      subjectKey(subject),
      `${previousAttended}-${previousHeld}`,
      `${attended}-${held}`,
      capturedAt,
    ]
      .join("_")
      .replace(/[^a-zA-Z0-9_-]+/g, "-");

    changes.push({
      id,
      rollNumber,
      subjectCode: code,
      subjectName: String(subject.name ?? prior.name ?? ""),
      previousAttended,
      previousHeld,
      attended,
      held,
      deltaAttended: attended - previousAttended,
      deltaHeld: held - previousHeld,
      source: "collegePortal",
      capturedAt,
      recordedAt,
    });
  }

  return changes;
}

/** Prepends new rows for one roll number, keeping only the last week. */
export function appendAttendanceChanges(byRoll, rollNumber, changes, now = Date.now()) {
  const next = pruneAttendanceChanges(byRoll, now);
  if (!rollNumber || !changes?.length) return next;

  const existing = Array.isArray(next[rollNumber]) ? next[rollNumber] : [];
  const seen = new Set(existing.map((change) => change.id));
  const fresh = changes.filter(
    (change) => !seen.has(change.id) && isWithinRetention(change, now),
  );
  if (!fresh.length) return next;

  next[rollNumber] = [...fresh, ...existing].slice(0, MAX_CHANGES_PER_ROLL);
  return next;
}
