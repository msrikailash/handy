import { describe, expect, it } from "vitest";
import {
  appendAttendanceChanges,
  ATTENDANCE_CHANGE_RETENTION_MS,
  diffAttendanceSnapshots,
  isWithinRetention,
  MAX_CHANGES_PER_ROLL,
  pruneAttendanceChanges,
} from "../src/attendanceHistory.js";

const NOW = Date.parse("2026-12-22T12:00:00Z");

function snapshot(capturedAt, subjects) {
  return {
    rollNumber: "26B21CS058",
    capturedAt,
    attendance: { subjects },
  };
}

describe("diffAttendanceSnapshots", () => {
  it("treats subjects missing from the previous capture as a baseline", () => {
    const current = snapshot("2026-12-22T10:00:00Z", [
      { code: "CS101", name: "Maths", attended: 10, held: 12 },
    ]);

    expect(diffAttendanceSnapshots(snapshot("2026-12-21T10:00:00Z", []), current)).toEqual([]);
  });

  it("records only subjects whose attended or held totals moved", () => {
    const previous = snapshot("2026-12-21T10:00:00Z", [
      { code: "CS101", name: "Maths", attended: 10, held: 12 },
      { code: "CS102", name: "Physics", attended: 8, held: 10 },
    ]);
    const current = snapshot("2026-12-22T10:00:00Z", [
      { code: "CS101", name: "Maths", attended: 11, held: 13 },
      { code: "CS102", name: "Physics", attended: 8, held: 10 },
    ]);

    const changes = diffAttendanceSnapshots(previous, current, "2026-12-22T10:01:00Z");
    expect(changes).toHaveLength(1);
    expect(changes[0]).toMatchObject({
      subjectCode: "CS101",
      subjectName: "Maths",
      previousAttended: 10,
      previousHeld: 12,
      attended: 11,
      held: 13,
      deltaAttended: 1,
      deltaHeld: 1,
      capturedAt: "2026-12-22T10:00:00Z",
      recordedAt: "2026-12-22T10:01:00Z",
    });
  });
});

describe("appendAttendanceChanges", () => {
  it("keeps logs isolated per roll number and newest first", () => {
    const change = (id, capturedAt) => ({ id, capturedAt });
    const first = appendAttendanceChanges({}, "A", [change("a1", "2026-12-21T12:00:00Z")], NOW);
    const second = appendAttendanceChanges(first, "A", [change("a2", "2026-12-22T12:00:00Z")], NOW);
    const third = appendAttendanceChanges(second, "B", [change("b1", "2026-12-22T12:00:00Z")], NOW);

    expect(third.A.map((item) => item.id)).toEqual(["a2", "a1"]);
    expect(third.B.map((item) => item.id)).toEqual(["b1"]);
  });

  it("does not duplicate an already-recorded change", () => {
    const change = { id: "same", capturedAt: "2026-12-22T12:00:00Z" };
    const once = appendAttendanceChanges({}, "A", [change], NOW);
    expect(appendAttendanceChanges(once, "A", [change], NOW).A).toHaveLength(1);
  });

  it("keeps changes for one week and drops older ones", () => {
    const recent = { id: "recent", capturedAt: new Date(NOW - ATTENDANCE_CHANGE_RETENTION_MS).toISOString() };
    const expired = {
      id: "expired",
      capturedAt: new Date(NOW - ATTENDANCE_CHANGE_RETENTION_MS - 1).toISOString(),
    };
    expect(isWithinRetention(recent, NOW)).toBe(true);
    expect(isWithinRetention(expired, NOW)).toBe(false);

    const result = pruneAttendanceChanges({ A: [recent, expired], B: [expired] }, NOW);
    expect(result).toEqual({ A: [recent] });
  });

  it("caps the local history per roll number", () => {
    const many = Array.from({ length: MAX_CHANGES_PER_ROLL + 5 }, (_, index) => ({
      id: `c${index}`,
      capturedAt: "2026-12-22T12:00:00Z",
    }));
    const result = appendAttendanceChanges({}, "A", many, NOW);
    expect(result.A).toHaveLength(MAX_CHANGES_PER_ROLL);
    expect(result.A[0].id).toBe(`c${MAX_CHANGES_PER_ROLL + 4}`);
  });
});
