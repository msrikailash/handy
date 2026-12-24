// Pushes a captured college-portal snapshot into the student's own HandySync
// account (handysync.vercel.app), so the website shows the same attendance and
// timetable without anyone copying a file.
//
// The website keeps each student's whole workspace in one Firestore document,
// `workspaces/{uid}`, whose `data` field is a JSON string of `{ "path/id": row }`
// (see handy-original-site/src/local/store.ts). The extension writes the same
// document the website itself would write: it reads the current workspace,
// swaps in the freshly-imported profile, subjects, attendance summaries,
// timetable and daily records, and writes it back — keeping the student's tasks,
// leaves, plan and settings untouched.
//
// Auth is the student's own HandySync account: roll number + the password they
// chose on the site (roll -> `${roll}@handysync.app`, same scheme as the web
// app's src/services/firebase/auth.ts). Only a refresh token is kept here; the
// password is used once to sign in and is never stored.
import {
  buildDailyAttendanceDocs,
  buildImportDocs,
  buildTimetableDocs,
  selfImportSemesterId,
  selfTimetableVersionId,
} from "./snapshotMapping.js";

/** Public web config of the HandySync site — not a secret, same as its bundle. */
export const HANDYSYNC_CONFIG = {
  apiKey: "AIzaSyDyyaTFWuKAEEXFcbIZqkAGs1r_3UHCUY0",
  projectId: "handysync-app",
  emailDomain: "handysync.app",
  siteUrl: "https://handysync.vercel.app",
};

/** Per-roll links: { [rollNumber]: { rollNumber, uid, email, refreshToken, lastSyncAt, lastError } } */
export const HANDYSYNC_ACCOUNTS_KEY = "handy:handysyncAccounts";

/** Mirrors rollNumberToEmail() in handy-original-site/src/services/firebase/auth.ts. */
export function handysyncEmailForRoll(rollNumber) {
  return `${String(rollNumber).trim().toLowerCase()}@${HANDYSYNC_CONFIG.emailDomain}`;
}

export class HandysyncError extends Error {
  constructor(code, message) {
    super(message ?? code);
    this.code = code;
  }
}

/** Firebase's verbose auth error strings -> something a student can act on. */
function describeAuthError(rawMessage) {
  const code = String(rawMessage ?? "");
  if (
    code === "EMAIL_NOT_FOUND" ||
    code === "INVALID_PASSWORD" ||
    code === "INVALID_LOGIN_CREDENTIALS" ||
    code === "INVALID_EMAIL"
  ) {
    return new HandysyncError(
      "handysync/invalid-credentials",
      "That roll number and password don't match a HandySync account. Create the account on handysync.vercel.app first.",
    );
  }
  if (code === "TOO_MANY_ATTEMPTS_TRY_LATER") {
    return new HandysyncError("handysync/too-many-attempts", "Too many attempts. Wait a minute and try again.");
  }
  if (code === "USER_DISABLED") {
    return new HandysyncError("handysync/user-disabled", "This HandySync account is disabled.");
  }
  return new HandysyncError("handysync/auth-failed", code || "Could not sign in to HandySync.");
}

/** Pure: merge a snapshot's documents into an existing workspace state object. */
export function mergeSnapshotIntoWorkspace(state, uid, rollNumber, snapshot, now) {
  const next = { ...(state && typeof state === "object" ? state : {}) };
  const semesterId = selfImportSemesterId(uid);
  const attendance = snapshot?.attendance?.subjects ?? [];

  // Remember what the current timetable version's effective date was before
  // any pruning — a re-sync keeps the date the timetable was first seen.
  const timetable = snapshot?.timetable ?? null;
  const timetableVersionId = timetable ? selfTimetableVersionId(uid, timetable.ttNo) : null;
  const priorEffectiveFrom = timetableVersionId
    ? next[`timetableVersions/${timetableVersionId}`]?.effectiveFrom
    : undefined;

  // Retire/remove the previous self-import rows so subjects dropped from the
  // portal (or a superseded timetable version) do not linger under new data.
  // Timetable rows are only removed when a replacement timetable is being
  // written — an attendance-only sync must not erase a saved schedule.
  const removedSubjectIds = new Set();
  const removedVersionIds = new Set();
  const hasReplacementTimetable =
    timetable && timetable.slots && timetable.slots.length > 0;
  for (const key of Object.keys(next)) {
    const row = next[key];
    if (key.startsWith("subjects/") && row?.semesterId === semesterId) {
      removedSubjectIds.add(key.slice("subjects/".length));
      delete next[key];
    } else if (
      hasReplacementTimetable &&
      key.startsWith("timetableVersions/") &&
      row?.semesterId === semesterId
    ) {
      removedVersionIds.add(key.slice("timetableVersions/".length));
      delete next[key];
    }
  }
  for (const key of Object.keys(next)) {
    const row = next[key];
    if (key.startsWith("attendanceSummaries/") && removedSubjectIds.has(row?.subjectId)) {
      delete next[key];
    }
  }
  if (hasReplacementTimetable) {
    for (const key of Object.keys(next)) {
      const row = next[key];
      if (key.startsWith("timetableEntries/") && removedVersionIds.has(row?.timetableVersionId)) {
        delete next[key];
      }
    }
  }

  const existingStudent = next[`students/${uid}`] ?? {};
  const { studentUpdate, subjects, summaries } = buildImportDocs(uid, snapshot, now);
  next[`students/${uid}`] = {
    ...existingStudent,
    ...studentUpdate,
    id: uid,
    uid,
    rollNumber,
    email: existingStudent.email ?? "",
    createdAt: existingStudent.createdAt ?? now,
  };

  for (const subject of subjects) {
    next[`subjects/${subject.id}`] = { ...subject.doc, id: subject.id };
  }
  for (const summary of summaries) {
    next[`attendanceSummaries/${summary.id}`] = { ...summary.doc, id: summary.id };
  }

  if (timetable) {
    const { version, entries } = buildTimetableDocs(uid, timetable, {
      department: snapshot.branch ?? "",
      effectiveFrom: priorEffectiveFrom ?? String(now).slice(0, 10),
      now,
    });
    next[`timetableVersions/${version.id}`] = { ...version.doc, id: version.id };
    for (const entry of entries) {
      next[`timetableEntries/${entry.id}`] = { ...entry.doc, id: entry.id };
    }
  }

  for (const record of buildDailyAttendanceDocs(uid, snapshot, now)) {
    next[`attendance/${record.id}`] = { ...record };
  }

  // Keep the website editor's plan in sync so opening it after an extension
  // sync shows current attendance and timetable instead of stale data.
  const summaryBySubject = {};
  for (const summary of summaries) {
    summaryBySubject[summary.doc.subjectId] = summary.doc;
  }
  const entryBySubject = {};
  for (const entry of entries) {
    entryBySubject[entry.doc.subjectId] = entry.doc;
  }
  const planSubjects = subjects.map((s) => {
    const summary = summaryBySubject[s.id] ?? {};
    const entry = entryBySubject[s.id] ?? {};
    return {
      name: s.doc.name,
      code: s.doc.code,
      attended: summary.attended ?? 0,
      held: summary.held ?? 0,
      room: entry.room ?? null,
      block: entry.block ?? null,
      shortName: s.doc.shortName ?? null,
      facultyName: s.doc.facultyName ?? null,
      facultyId: s.doc.facultyId ?? null,
    };
  });
  const planSlots = (timetable?.slots ?? []).map((s) => ({
    subjectCode: s.subjectCode ?? s.code ?? "",
    dayOfWeek: s.dayOfWeek ?? 0,
    startTime: s.startTime ?? "",
    endTime: s.endTime ?? "",
    type: s.type ?? "lecture",
  }));
  next[`workspace/${uid}/plan`] = {
    name: snapshot.studentName ?? existingStudent?.name ?? "",
    branch: snapshot.branch ?? "",
    course: snapshot.course ?? "",
    section: snapshot.timetable?.name ?? existingStudent?.section ?? "",
    semesterLabel: snapshot.semesterLabel ?? "",
    subjects: planSubjects,
    slots: planSlots,
  };

  return next;
}

// ---------------------------------------------------------------------------
// Firebase REST plumbing (identity toolkit + Firestore). Everything below is
// thin; the behaviour worth testing is mergeSnapshotIntoWorkspace above.
// ---------------------------------------------------------------------------

async function readAccounts() {
  const { [HANDYSYNC_ACCOUNTS_KEY]: accounts = {} } = await chrome.storage.local.get(HANDYSYNC_ACCOUNTS_KEY);
  return accounts && typeof accounts === "object" ? accounts : {};
}

async function writeAccounts(accounts) {
  await chrome.storage.local.set({ [HANDYSYNC_ACCOUNTS_KEY]: accounts });
}

export async function getHandysyncLink(rollNumber) {
  if (!rollNumber) return null;
  const accounts = await readAccounts();
  return accounts[rollNumber] ?? null;
}

/** Signs in with the student's HandySync password once; stores only the refresh token. */
export async function linkHandysyncAccount(rollNumber, password) {
  const roll = String(rollNumber ?? "").trim().toUpperCase();
  if (!roll) throw new HandysyncError("handysync/missing-roll", "Enter your roll number.");
  if (!password) throw new HandysyncError("handysync/missing-password", "Enter your HandySync password.");

  const email = handysyncEmailForRoll(roll);
  let response;
  try {
    response = await fetch(
      `https://identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=${HANDYSYNC_CONFIG.apiKey}`,
      {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ email, password, returnSecureToken: true }),
      },
    );
  } catch {
    throw new HandysyncError("handysync/network", "No connection to HandySync. Check your internet and try again.");
  }
  const payload = await response.json().catch(() => ({}));
  if (!response.ok || !payload.idToken || !payload.localId) {
    const raw = payload?.error?.message ?? `HTTP_${response.status}`;
    throw describeAuthError(String(raw).split(" : ")[0]);
  }

  const accounts = await readAccounts();
  accounts[roll] = {
    rollNumber: roll,
    uid: payload.localId,
    email,
    refreshToken: payload.refreshToken,
    idToken: payload.idToken,
    idTokenExpiresAt: Date.now() + (Number(payload.expiresIn) || 3600) * 1000 - 60_000,
    lastSyncAt: accounts[roll]?.lastSyncAt ?? null,
    lastError: accounts[roll]?.lastError ?? null,
  };
  await writeAccounts(accounts);
  return publicAccount(accounts[roll]);
}

export async function unlinkHandysyncAccount(rollNumber) {
  if (!rollNumber) return;
  const accounts = await readAccounts();
  delete accounts[rollNumber];
  await writeAccounts(accounts);
}

function publicAccount(account) {
  return {
    rollNumber: account.rollNumber,
    uid: account.uid,
    email: account.email,
    lastSyncAt: account.lastSyncAt ?? null,
    lastError: account.lastError ?? null,
    siteUrl: HANDYSYNC_CONFIG.siteUrl,
  };
}

export async function getHandysyncStatus(rollNumber) {
  const account = await getHandysyncLink(rollNumber);
  if (!account) {
    return {
      linked: false,
      rollNumber: rollNumber ?? null,
      siteUrl: HANDYSYNC_CONFIG.siteUrl,
    };
  }
  return { linked: true, ...publicAccount(account) };
}

async function updateAccount(rollNumber, patch) {
  const accounts = await readAccounts();
  if (!accounts[rollNumber]) return;
  accounts[rollNumber] = { ...accounts[rollNumber], ...patch };
  await writeAccounts(accounts);
}

async function idTokenFor(account) {
  if (account.idToken && account.idTokenExpiresAt > Date.now()) return account.idToken;
  let response;
  try {
    response = await fetch(`https://securetoken.googleapis.com/v1/token?key=${HANDYSYNC_CONFIG.apiKey}`, {
      method: "POST",
      headers: { "Content-Type": "application/x-www-form-urlencoded" },
      body: `grant_type=refresh_token&refresh_token=${encodeURIComponent(account.refreshToken)}`,
    });
  } catch {
    throw new HandysyncError("handysync/network", "No connection to HandySync. Check your internet and try again.");
  }
  const payload = await response.json().catch(() => ({}));
  if (!response.ok || !payload.id_token) {
    // Refresh token revoked or from a deleted account — the student has to
    // link again with their password.
    throw new HandysyncError(
      "handysync/needs-relink",
      "Your HandySync login expired. Re-enter your HandySync password to reconnect.",
    );
  }
  await updateAccount(account.rollNumber, {
    idToken: payload.id_token,
    refreshToken: payload.refresh_token ?? account.refreshToken,
    idTokenExpiresAt: Date.now() + (Number(payload.expires_in) || 3600) * 1000 - 60_000,
  });
  return payload.id_token;
}

function workspaceEndpoint(uid) {
  return `https://firestore.googleapis.com/v1/projects/${HANDYSYNC_CONFIG.projectId}/databases/(default)/documents/workspaces/${encodeURIComponent(uid)}`;
}

async function fetchWorkspace(uid, idToken) {
  const response = await fetch(workspaceEndpoint(uid), {
    headers: { Authorization: `Bearer ${idToken}` },
  });
  if (response.status === 404) return { json: null, updateTime: null };
  if (!response.ok) {
    throw new HandysyncError(
      "handysync/read-failed",
      response.status === 403
        ? "HandySync refused the read. Reload the extension and try again."
        : `Could not read your HandySync data (${response.status}).`,
    );
  }
  const body = await response.json().catch(() => ({}));
  return {
    json: body?.fields?.data?.stringValue ?? null,
    updateTime: body?.updateTime ?? null,
  };
}

const MAX_WORKSPACE_BYTES = 900_000;

async function pushWorkspace(uid, idToken, json, expectedUpdateTime) {
  const bytes = new Blob([json]).size;
  if (bytes > MAX_WORKSPACE_BYTES) {
    throw new HandysyncError(
      "handysync/too-large",
      "Your HandySync workspace is too large to update from the extension.",
    );
  }
  let lastError;
  for (let attempt = 0; attempt < 3; attempt++) {
    const url =
      workspaceEndpoint(uid) +
      (expectedUpdateTime
        ? `?currentDocument.updateTime=${encodeURIComponent(expectedUpdateTime)}`
        : "");
    const response = await fetch(url, {
      method: "PATCH",
      headers: {
        Authorization: `Bearer ${idToken}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({ fields: { data: { stringValue: json } } }),
    });
    if (response.ok) return response;
    if (response.status === 409) {
      // Conflict: the website wrote between our read and write. Re-read and
      // let the caller re-merge before retrying.
      lastError = new HandysyncError("handysync/conflict", "Workspace changed while saving.");
      continue;
    }
    throw new HandysyncError(
      "handysync/write-failed",
      `Could not save to HandySync (${response.status}).`,
    );
  }
  throw lastError;
}

/**
 * Pushes the snapshot into the linked HandySync account for its roll number.
 * Returns null when this roll number has no HandySync link (nothing to do).
 */
export async function syncSnapshotToHandysync(snapshot) {
  const rollNumber = snapshot?.rollNumber;
  if (!rollNumber) return null;
  const account = await getHandysyncLink(rollNumber);
  if (!account) return null;

  try {
    const idToken = await idTokenFor(account);
    const now = new Date().toISOString();

    // Never replay a capture older than what the website already has.
    const prior = await getHandysyncLink(rollNumber);
    const capturedAt =
      snapshot?.attendance?.capturedAt ??
      snapshot?.timetable?.capturedAt ??
      now;
    if (prior?.lastSyncAt && capturedAt <= prior.lastSyncAt) {
      throw new HandysyncError(
        "handysync/stale-capture",
        "This capture is older than the last synced data and was not applied.",
      );
    }

    let attempt = 0;
    let state = {};
    let updateTime = null;
    for (;;) {
      attempt++;
      const fetched = await fetchWorkspace(account.uid, idToken);
      updateTime = fetched.updateTime;
      if (fetched.json) {
        try {
          state = JSON.parse(fetched.json);
        } catch {
          // Do not overwrite a workspace the extension cannot parse.
          throw new HandysyncError(
            "handysync/unreadable-workspace",
            "Your HandySync workspace could not be read and was not overwritten.",
          );
        }
      } else {
        state = {};
      }
      const next = mergeSnapshotIntoWorkspace(
        state,
        account.uid,
        rollNumber,
        snapshot,
        now,
      );
      const json = JSON.stringify(next);
      try {
        await pushWorkspace(account.uid, idToken, json, updateTime);
        break;
      } catch (error) {
        if (
          error instanceof HandysyncError &&
          error.code === "handysync/conflict" &&
          attempt < 3
        ) {
          continue; // re-read and re-merge
        }
        throw error;
      }
    }
    await updateAccount(rollNumber, {
      lastSyncAt: capturedAt,
      lastError: null,
    });
    return {
      uid: account.uid,
      subjectCount: snapshot.attendance?.subjects?.length ?? 0,
      slotCount: snapshot.timetable?.slots?.length ?? 0,
    };
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error);
    await updateAccount(rollNumber, { lastError: message });
    throw error;
  }
}
