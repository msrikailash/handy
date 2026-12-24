// Service worker. Stores already-normalized captures (built by parser.js in
// the content script), pushes them into the student's own Handy/Firebase
// account (cloudSync.js), and answers three message channels:
//   - chrome.runtime.onMessage from capture.isolated.js / autoTimetable.js on
//     info.aec.edu.in.
//   - chrome.runtime.onMessage from the popup (status, manual re-sync).
//   - chrome.runtime.onMessageExternal from the Handy web app's own origin
//     (allow-listed in manifest.json's externally_connectable — no other site
//     can reach this).
//
// There is no opt-in step anywhere: seeing a roll number is enough to create
// that student's account and sync it (see account.js).
//
// Loaded as an ES module ("type": "module" in manifest.json) so it can import
// the modules below; the content scripts remain plain non-module scripts.
import { ACCOUNT_PASSWORD, ACCOUNT_STATE, forgetAccount, getAccount, setPassword } from "./account.js";
import {
  ATTENDANCE_CHANGES_KEY,
  appendAttendanceChanges,
  diffAttendanceSnapshots,
  isWithinRetention,
  pruneAttendanceChanges,
} from "./attendanceHistory.js";
import { syncSnapshotToCloud } from "./cloudSync.js";
import {
  getHandysyncLink,
  getHandysyncStatus,
  linkHandysyncAccount,
  syncSnapshotToHandysync,
  unlinkHandysyncAccount,
} from "./handysyncSync.js";
import { checkForUpdate, dismissUpdate, getStoredUpdate } from "./updateCheck.js";

/** How often to ask appUpdates whether a newer extension build exists. */
const UPDATE_CHECK_ALARM = "handy-update-check";
const UPDATE_CHECK_PERIOD_MINUTES = 12 * 60;

const SNAPSHOT_KEY = "handy:lastSnapshot";
const HISTORY_KEY = "handy:history";
// Deliberately a new key. The old one held a single bare timetable object
// shared across every student; reading that as a roll-number map would give
// every student a timetable keyed by "timetables", "slots" and "name". A new
// key retires the old data outright, which is the right outcome — that value
// was already wrong for everyone but the first student to use the browser.
const TIMETABLE_KEY = "handy:timetablesByRoll";
const AUTO_TIMETABLE_KEY = "handy:autoTimetablePending";
const PROFILE_REFRESH_KEY = "handy:refreshProfilePending";
const MAX_HISTORY = 20;

const TIMETABLE_PAGE_URL = "https://info.aec.edu.in/aus/Academics/studenttimetableoption.aspx";
/**
 * The profile page normally calls ShowStudentProfileNew on load; capture.main.js
 * observes that, and profileRefresh.js calls the same endpoint directly if the
 * page's own script doesn't fire.
 */
const PROFILE_PAGE_URL = "https://info.aec.edu.in/aus/Academics/StudentProfile.aspx?scrid=17";
/** Give the helper tab this long to produce a timetable before leaving it to the student. */
const AUTO_TIMETABLE_TIMEOUT_MS = 30_000;
/** Manual Sync waits only a short while for the timetable before syncing attendance alone. */
const TIMETABLE_REFRESH_TIMEOUT_MS = 10_000;
/** How long a manual Sync waits for the portal to return a fresh profile capture. */
const PROFILE_REFRESH_TIMEOUT_MS = 15_000;

/** Tab this extension opened by itself, so it can close it again once it's done its job. */
let helperTabId = null;
/** Resolves a manual Sync's wait for the fresh timetable capture. */
let timetableWait = null;
/** Profile tab opened by a manual Sync to fetch live attendance, plus whoever is waiting on it. */
let profileTabId = null;
let profileRefresh = null;

chrome.runtime.onMessage.addListener((message, sender, sendResponse) => {
  if (message?.type === "CAPTURE_SNAPSHOT" && message.snapshot) {
    handleProfileCapture(message.snapshot, sender?.tab?.id)
      .then(sendResponse)
      .catch((error) => sendResponse({ ok: false, error: String(error?.message ?? error) }));
    return true; // keep the message channel open for the async response
  }

  if (message?.type === "CAPTURE_TIMETABLE" && message.timetable) {
    handleTimetableCapture(message.timetable)
      .then(sendResponse)
      .catch((error) => sendResponse({ ok: false, error: String(error?.message ?? error) }));
    return true;
  }

  // profileRefresh.js couldn't reach the portal (signed out, redirect, network
  // error). Stop waiting immediately and fall back to the stored snapshot.
  if (message?.type === "PROFILE_REFRESH_FAILED") {
    settleProfileRefresh(null);
    sendResponse({ ok: true });
    return false;
  }

  handlePopupMessage(message).then(sendResponse);
  return true;
});

chrome.runtime.onMessageExternal.addListener((message, sender, sendResponse) => {
  handleExternalMessage(message).then(sendResponse);
  return true;
});

// A sync that failed while offline shouldn't wait for the student to visit the
// portal again — retry once the browser comes back up.
chrome.runtime.onStartup.addListener(() => {
  retryPendingSync().catch((error) => console.warn("[Handy] startup retry failed:", error));
  checkForUpdate().catch(() => {});
});

// The alarm is what keeps checking while the browser stays open for days —
// onStartup alone would mean a machine nobody restarts never learns about a
// release. Re-created on every install/update rather than assumed to survive
// one, since Chrome does drop alarms in some upgrade paths.
chrome.runtime.onInstalled.addListener(() => {
  chrome.alarms.create(UPDATE_CHECK_ALARM, { periodInMinutes: UPDATE_CHECK_PERIOD_MINUTES });
  checkForUpdate().catch(() => {});
});

chrome.alarms.onAlarm.addListener((alarm) => {
  if (alarm.name === UPDATE_CHECK_ALARM) checkForUpdate().catch(() => {});
});

// If the student closes a helper tab by hand, stop treating it as in flight
// and release anyone waiting on it instead of hanging until the timeout.
chrome.tabs.onRemoved.addListener((tabId) => {
  if (tabId === helperTabId) {
    helperTabId = null;
    chrome.storage.local.set({ [AUTO_TIMETABLE_KEY]: false }).catch(() => {});
    settleTimetableWait(false);
  }
  if (tabId === profileTabId) settleProfileRefresh(null);
});

async function handleProfileCapture(snapshot, senderTabId = null) {
  const isManualRefresh =
    Boolean(profileRefresh) && (profileTabId === null || senderTabId === profileTabId);
  // The page's own script and profileRefresh.js can both report the same
  // manual Sync. Only the first capture drives the refresh (and opens the
  // timetable tab); the duplicate must not settle the waiter early.
  if (isManualRefresh && profileRefresh.captureAccepted) {
    return { ok: true, duplicate: true };
  }
  if (isManualRefresh) profileRefresh.captureAccepted = true;

  await storeSnapshot(snapshot);

  // A manual Sync must refresh the timetable too: keeping the first
  // timetable ever captured left the old semester's classes, subjects and
  // faculty frozen while attendance moved on. Wait for it here so the
  // merged snapshot is synced in one go.
  let timetableRefreshed = false;
  if (isManualRefresh) {
    timetableRefreshed = await ensureTimetableCaptured(snapshot.rollNumber, {
      force: true,
      wait: true,
    });
  }

  const result = await syncNow();

  // On an ordinary page visit (not a manual Sync), kick off the first-time
  // timetable capture in the background; its own handler re-syncs once it
  // arrives.
  if (!isManualRefresh) {
    await ensureTimetableCaptured(snapshot.rollNumber);
  }

  // A manual Sync from the popup opened this tab and is waiting for the
  // fresh capture; hand it the result and close the helper tab. profileTabId
  // can still be null if the capture arrives before tabs.create resolves.
  if (profileRefresh && (profileTabId === null || senderTabId === profileTabId)) {
    settleProfileRefresh(result);
  }
  return { ok: true, ...result, timetableRefreshed };
}

async function handleTimetableCapture(timetable) {
  // Filed against whoever's profile is currently loaded. The auto-capture
  // opens the timetable page moments after the profile page in the same
  // session, so that is the student it belongs to.
  const { [SNAPSHOT_KEY]: profile = null } = await chrome.storage.local.get(SNAPSHOT_KEY);
  await setTimetableFor(profile?.rollNumber, timetable);
  await chrome.storage.local.set({ [AUTO_TIMETABLE_KEY]: false });
  await closeHelperTab();

  // A manual Sync is waiting on this capture and will sync the merged
  // attendance + timetable snapshot itself, so don't write the same data twice.
  if (timetableWait) {
    settleTimetableWait(true);
    return { ok: true, deferred: true };
  }

  // The timetable is only writable attached to a profile capture (it needs
  // the student's identity and branch), so re-sync the merged snapshot.
  const snapshot = await getStoredSnapshot();
  const result = snapshot ? await syncNow() : { ok: false, error: "no_snapshot" };
  return { ok: true, ...result };
}

async function storeSnapshot(snapshot) {
  const {
    [SNAPSHOT_KEY]: previous = null,
    [ATTENDANCE_CHANGES_KEY]: changesByRoll = {},
  } = await chrome.storage.local.get([SNAPSHOT_KEY, ATTENDANCE_CHANGES_KEY]);

  // Compare before overwriting: the previous capture is the baseline for the
  // local attendance-change log. Different students or a repeated capture of
  // the same profile do not produce changes.
  const now = Date.now();
  const changes =
    previous?.rollNumber &&
    previous.rollNumber === snapshot.rollNumber &&
    previous.capturedAt !== snapshot.capturedAt
      ? diffAttendanceSnapshots(previous, snapshot, new Date(now).toISOString())
      : [];
  const nextChanges = changes.length
    ? appendAttendanceChanges(changesByRoll, snapshot.rollNumber, changes, now)
    : pruneAttendanceChanges(changesByRoll, now);

  await chrome.storage.local.set({
    [SNAPSHOT_KEY]: snapshot,
    [ATTENDANCE_CHANGES_KEY]: nextChanges,
  });

  const { [HISTORY_KEY]: history = [] } = await chrome.storage.local.get(HISTORY_KEY);
  const next = [snapshot, ...history.filter((entry) => entry.capturedAt !== snapshot.capturedAt)].slice(
    0,
    MAX_HISTORY,
  );
  await chrome.storage.local.set({ [HISTORY_KEY]: next });
}

/**
 * The profile capture with the timetable capture attached. The two come from
 * different pages and arrive at different times, so they're stored separately
 * and merged here — every consumer (sync, popup, the web app) wants them as
 * one snapshot, and `timetable` is simply absent until that page is visited.
 */
async function getStoredSnapshot() {
  const { [SNAPSHOT_KEY]: snapshot = null } = await chrome.storage.local.get(SNAPSHOT_KEY);
  if (!snapshot) return null;

  const timetable = await getTimetableFor(snapshot.rollNumber);
  return timetable ? { ...snapshot, timetable } : snapshot;
}

/**
 * Timetables, kept per roll number.
 *
 * This was a single slot shared by every student the browser had ever seen,
 * and on a shared machine that is not a cache — it is a data leak. The second
 * student to sign in inherited the first one's timetable: their own profile,
 * somebody else's classes, written to their account and shown on their phone.
 * Two students in the same section can differ by an elective, so the result
 * was not even obviously wrong.
 *
 * It also silently disabled the auto-capture, because the "have I got a
 * timetable" check answered yes using someone else's.
 */
async function getTimetableFor(rollNumber) {
  if (!rollNumber) return null;
  const { [TIMETABLE_KEY]: byRoll = {} } = await chrome.storage.local.get(TIMETABLE_KEY);
  return byRoll[rollNumber] ?? null;
}

async function setTimetableFor(rollNumber, timetable) {
  if (!rollNumber) return;
  const { [TIMETABLE_KEY]: byRoll = {} } = await chrome.storage.local.get(TIMETABLE_KEY);
  byRoll[rollNumber] = timetable;
  await chrome.storage.local.set({ [TIMETABLE_KEY]: byRoll });
}

async function syncNow() {
  const snapshot = await getStoredSnapshot();
  if (!snapshot?.rollNumber) {
    await setBadge("!", "#f59e0b", 0);
    return { ok: false, error: "no_roll_number" };
  }

  // Original Handy account (handy.vijayaapardhu.dev).
  let handyResult = null;
  let handyError = null;
  try {
    handyResult = await syncSnapshotToCloud(snapshot);
  } catch (error) {
    handyError = error;
    console.warn("[Handy] cloud sync failed:", error);
  }

  // HandySync website account (handysync.vercel.app) — only when this roll
  // number has been linked from the popup; otherwise a silent no-op.
  let handysync = null;
  try {
    const result = await syncSnapshotToHandysync(snapshot);
    if (result) handysync = { ok: true, ...result };
  } catch (error) {
    handysync = { ok: false, error: error?.message ?? String(error), code: error?.code ?? null };
    console.warn("[Handy] HandySync website sync failed:", error);
  }

  const handysyncFailed = handysync?.ok === false;
  const handysyncOk = handysync?.ok === true;

  if (handyResult) {
    await setBadge(handysyncFailed ? "!" : "✓", handysyncFailed ? "#f59e0b" : "#16a34a");
    return { ok: true, ...handyResult, handysync };
  }
  if (handysyncOk) {
    // The website was updated even though the original Handy account wasn't.
    await setBadge("✓", "#16a34a");
    return {
      ok: true,
      uid: handysync.uid,
      subjectCount: handysync.subjectCount,
      slotCount: handysync.slotCount,
      handysync,
      handyUnavailable: true,
    };
  }
  await setBadge("!", "#dc2626", 0);
  return {
    ok: false,
    error: handyError?.code ?? handyError?.message ?? handysync?.error ?? "sync_failed",
    handysync,
  };
}

async function retryPendingSync() {
  const snapshot = await getStoredSnapshot();
  if (!snapshot?.rollNumber) return;
  const account = await getAccount(snapshot.rollNumber);
  if (account?.lastError) await syncNow();
}

/**
 * Opens the portal's timetable page in a background tab and lets
 * autoTimetable.js pick a timetable there. The flag is what authorises that
 * script to click anything — without it, it stays passive on pages the
 * student opened themselves.
 */
async function ensureTimetableCaptured(rollNumber, { force = false, wait = false } = {}) {
  if (!rollNumber) return false;
  // Asked about *this* student, not about whether any timetable exists at all.
  // The old global check meant the first student to use the browser was the
  // only one it ever fetched a timetable for.
  if (!force && (await getTimetableFor(rollNumber))) return false;
  if (helperTabId !== null) {
    // A manual refresh supersedes any older stale helper tab; an ordinary
    // capture still leaves the one attempt alone.
    if (!force) return false;
    await closeHelperTab();
  }

  await chrome.storage.local.set({ [AUTO_TIMETABLE_KEY]: true });

  let resolveWait = null;
  const waitPromise = wait
    ? new Promise((resolve) => {
        resolveWait = resolve;
        timetableWait = resolve;
      })
    : null;

  let tab;
  try {
    tab = await chrome.tabs.create({ url: TIMETABLE_PAGE_URL, active: false });
  } catch (error) {
    await chrome.storage.local.set({ [AUTO_TIMETABLE_KEY]: false });
    if (resolveWait) {
      timetableWait = null;
      resolveWait(false);
    }
    return false;
  }
  helperTabId = tab.id;

  // If the page never yields a timetable (layout changed, session expired),
  // stop tracking. A first-time capture leaves the tab open so the student can
  // finish by hand; a short-lived manual refresh closes its helper instead.
  setTimeout(
    async () => {
      if (helperTabId === tab.id) {
        console.warn("[Handy] timetable auto-capture timed out");
        helperTabId = null;
        await chrome.storage.local.set({ [AUTO_TIMETABLE_KEY]: false });
        settleTimetableWait(false);
        if (force) chrome.tabs.remove(tab.id).catch(() => {});
      }
    },
    force ? TIMETABLE_REFRESH_TIMEOUT_MS : AUTO_TIMETABLE_TIMEOUT_MS,
  );

  if (wait) return await waitPromise;
  return true;
}

function settleTimetableWait(value) {
  if (!timetableWait) return;
  const resolve = timetableWait;
  timetableWait = null;
  resolve(value);
}

async function closeHelperTab() {
  if (helperTabId === null) return;
  const tabId = helperTabId;
  helperTabId = null;
  try {
    await chrome.tabs.remove(tabId);
  } catch {
    // Already closed by the student — nothing to do.
  }
}

/**
 * Opens the Student Profile page in a background tab so the portal's own
 * request is observed and captured fresh.
 *
 * Syncing the stored snapshot alone only re-uploads the last capture, which
 * looks successful while the attendance on screen never moves. This is what
 * makes the popup's Sync button actually pull current figures.
 *
 * Resolves with the capture's sync result, or null when the portal never
 * answered (signed out, offline, page changed) — the caller then falls back to
 * pushing the stored snapshot and tells the student fresh data was not read.
 */
function requestFreshProfileCapture() {
  if (profileRefresh) return profileRefresh.promise;

  let resolve;
  const promise = new Promise((done) => {
    resolve = done;
  });
  const timer = setTimeout(() => settleProfileRefresh(null), PROFILE_REFRESH_TIMEOUT_MS);
  profileRefresh = { promise, resolve, timer };
  chrome.storage.local.set({ [PROFILE_REFRESH_KEY]: true }).catch(() => {});

  chrome.tabs
    .create({ url: PROFILE_PAGE_URL, active: false })
    .then(async (tab) => {
      if (!profileRefresh) {
        // Already timed out while the tab was opening.
        await chrome.tabs.remove(tab.id).catch(() => {});
        return;
      }
      profileTabId = tab.id;
    })
    .catch(() => settleProfileRefresh(null));

  return promise;
}

function settleProfileRefresh(result) {
  if (!profileRefresh) return;
  const current = profileRefresh;
  profileRefresh = null;
  clearTimeout(current.timer);
  chrome.storage.local.set({ [PROFILE_REFRESH_KEY]: false }).catch(() => {});

  const tabId = profileTabId;
  profileTabId = null;
  if (tabId !== null) chrome.tabs.remove(tabId).catch(() => {});

  current.resolve(result);
}

/** Everything the popup renders, in one round trip. */
async function buildStatus() {
  const snapshot = await getStoredSnapshot();
  const rollNumber = snapshot?.rollNumber ?? null;
  const account = rollNumber ? await getAccount(rollNumber) : null;
  const { [ATTENDANCE_CHANGES_KEY]: changesByRoll = {} } =
    await chrome.storage.local.get(ATTENDANCE_CHANGES_KEY);
  const now = Date.now();
  const attendanceChanges = rollNumber
    ? (changesByRoll[rollNumber] ?? [])
        .filter((change) => isWithinRetention(change, now))
        .slice(0, 20)
    : [];

  return {
    ok: true,
    snapshot,
    attendanceChanges,
    handysync: await getHandysyncStatus(rollNumber),
    password: ACCOUNT_PASSWORD,
    account: account
      ? {
          rollNumber: account.rollNumber,
          state: account.state ?? null,
          lastSyncAt: account.lastSyncAt ?? null,
          lastError: account.lastError ?? null,
        }
      : null,
    // Read from storage, not a live Firestore check — the alarm and startup
    // hook already keep this fresh, so opening the popup stays instant
    // instead of paying for a round trip every time.
    update: await getStoredUpdate(),
  };
}

async function handlePopupMessage(message) {
  switch (message?.type) {
    case "DISMISS_UPDATE":
      await dismissUpdate();
      return buildStatus();

    case "GET_STATUS":
      return buildStatus();

    /**
     * Links the HandySync website account for the captured roll number.
     * The password is used once to obtain a refresh token and is never
     * stored. On success the stored snapshot is pushed to the website right
     * away so the student does not have to wait for another capture.
     */
    case "LINK_HANDYSYNC": {
      const snapshot = await getStoredSnapshot();
      const rollNumber = String(message.rollNumber ?? snapshot?.rollNumber ?? "").trim().toUpperCase();
      if (!rollNumber) return { ...(await buildStatus()), handysyncResult: { ok: false, error: "Capture your profile first." } };
      if (snapshot?.rollNumber && rollNumber !== String(snapshot.rollNumber).trim().toUpperCase()) {
        return {
          ...(await buildStatus()),
          handysyncResult: { ok: false, error: "That roll number does not match the captured profile." },
        };
      }
      try {
        await linkHandysyncAccount(rollNumber, message.password);
      } catch (error) {
        return {
          ...(await buildStatus()),
          handysyncResult: { ok: false, error: error?.message ?? String(error) },
        };
      }
      const syncResult = snapshot ? await syncNow() : null;
      return {
        ...(await buildStatus()),
        handysyncResult: {
          ok: syncResult ? Boolean(syncResult.handysync?.ok || syncResult.ok) : true,
          error: syncResult?.handysync?.ok === false ? syncResult.handysync.error : undefined,
        },
      };
    }

    case "UNLINK_HANDYSYNC": {
      const snapshot = await getStoredSnapshot();
      const rollNumber = String(snapshot?.rollNumber ?? message.rollNumber ?? "").trim().toUpperCase();
      if (rollNumber) await unlinkHandysyncAccount(rollNumber);
      return buildStatus();
    }

    case "SYNC_NOW": {
      // Try to read fresh data from the portal first; only push the stored
      // snapshot if the portal didn't answer within the timeout.
      const captured = await requestFreshProfileCapture();
      let result = captured;
      if (!captured) {
        result = await syncNow();
        const snapshot = await getStoredSnapshot();
        await ensureTimetableCaptured(snapshot?.rollNumber);
      }
      return {
        ...(await buildStatus()),
        syncResult: result,
        refreshed: Boolean(captured),
      };
    }

    case "RESET": {
      const snapshot = await getStoredSnapshot();
      if (snapshot?.rollNumber) await forgetAccount(snapshot.rollNumber);
      await chrome.storage.local.remove([
        SNAPSHOT_KEY,
        HISTORY_KEY,
        TIMETABLE_KEY,
        ATTENDANCE_CHANGES_KEY,
        AUTO_TIMETABLE_KEY,
        PROFILE_REFRESH_KEY,
        // The retired global slot, cleared on reset so an old install stops
        // carrying one student's timetable around.
        "handy:lastTimetable",
      ]);
      await setBadge("", "#000000", 0);
      return buildStatus();
    }

    default:
      return { ok: false, error: "unknown_message_type" };
  }
}

async function handleExternalMessage(message) {
  switch (message?.type) {
    case "PING":
      return { ok: true, version: chrome.runtime.getManifest().version };

    case "GET_LATEST_SNAPSHOT":
      return { ok: true, snapshot: await getStoredSnapshot() };

    /** Lets Handy's "Sync now" ask the extension to pull fresh portal data. */
    case "REFRESH_SNAPSHOT": {
      const result = await requestFreshProfileCapture();
      return { ok: true, refreshed: Boolean(result), snapshot: await getStoredSnapshot() };
    }

    /** HandySync website's "Sync campus" uses the same fresh-capture contract. */
    case "SYNC_CAMPUS": {
      const result = await requestFreshProfileCapture();
      return { ok: true, refreshed: Boolean(result), snapshot: await getStoredSnapshot() };
    }

    /**
     * Lets Handy offer "continue as <roll number>" instead of a login form.
     * Only the origins in manifest.json's externally_connectable can send
     * this — Chrome enforces that, not us.
     */
    case "GET_ACCOUNT": {
      const snapshot = await getStoredSnapshot();
      if (!snapshot?.rollNumber) return { ok: true, account: null };
      const account = await getAccount(snapshot.rollNumber);
      if (!account?.uid || account.state === ACCOUNT_STATE.needsPassword) {
        return { ok: true, account: null };
      }
      return {
        ok: true,
        account: {
          rollNumber: account.rollNumber,
          password: account.password ?? ACCOUNT_PASSWORD,
        },
      };
    }

    /**
     * Keeps syncing alive without ever asking the student for a password.
     *
     * Accounts are created with a shared default, so the stored credential
     * only goes stale if the student changes their password in Handy — and at
     * that exact moment the web app knows the new one, so it pushes it here
     * (on a successful sign-in, and right after a password change). Sync
     * resumes on its own; the popup has no password input at all.
     *
     * `setPassword` verifies by signing in before storing, so a bogus push
     * can't overwrite a working credential, and only the allow-listed Handy
     * origins can send this at all (Chrome enforces externally_connectable).
     */
    case "SET_PASSWORD": {
      if (!message.rollNumber || !message.password) return { ok: false, error: "missing_fields" };
      try {
        await setPassword(message.rollNumber, message.password);
      } catch (error) {
        return { ok: false, error: error?.code ?? "sign_in_failed" };
      }
      // Push whatever is waiting locally now that we can authenticate again.
      const snapshot = await getStoredSnapshot();
      if (snapshot) await syncNow();
      return { ok: true };
    }

    case "CLEAR_SNAPSHOT":
      await chrome.storage.local.remove([SNAPSHOT_KEY, HISTORY_KEY, TIMETABLE_KEY, ATTENDANCE_CHANGES_KEY]);
      return { ok: true };

    default:
      return { ok: false, error: "unknown_message_type" };
  }
}

/** `holdMs: 0` leaves the badge up until the next sync — used for states the student should see. */
async function setBadge(text, color, holdMs = 4000) {
  await chrome.action.setBadgeText({ text });
  if (text) await chrome.action.setBadgeBackgroundColor({ color });
  if (holdMs > 0) setTimeout(() => chrome.action.setBadgeText({ text: "" }), holdMs);
}
