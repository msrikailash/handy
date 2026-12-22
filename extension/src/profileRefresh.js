// Runs on the portal pages while a manual Sync is waiting for fresh
// attendance. The helper tab is opened on StudentProfile.aspx, but we cannot
// rely on the page's own ready handler to call ShowStudentProfileNew (it can
// be skipped, blocked, or redirected), so this script makes the same
// same-origin request directly and hands the response to HandyParser.
//
// Only runs when background.js has set `handy:refreshProfilePending`, so a
// page the student opened themselves stays completely passive.
(() => {
  const REFRESH_FLAG = "handy:refreshProfilePending";
  const PROFILE_PATTERN = /studentprofile\.aspx/i;
  const SIGNED_OUT_PATTERN = /default\.aspx/i;

  chrome.storage.local.get(REFRESH_FLAG).then(({ [REFRESH_FLAG]: pending }) => {
    if (!pending) return;

    // An unauthenticated request to StudentProfile.aspx redirects to
    // Default.aspx?ReturnUrl=...StudentProfile... - fail now rather than
    // making the popup sit through the full timeout.
    if (SIGNED_OUT_PATTERN.test(window.location.pathname) && /StudentProfile/i.test(window.location.href)) {
      reportFailure("signed_out");
      return;
    }

    if (!PROFILE_PATTERN.test(window.location.pathname)) return;

    // Give the page's own script a moment to fire its request first; if it
    // does, background.js closes this tab before the delay finishes.
    setTimeout(attempt, 1200);
  });

  function readRollNumber() {
    const input =
      document.querySelector("#ctl00_CapPlaceHolder_txtRollNo") ??
      document.querySelector('input[id$="txtRollNo"]');
    return input?.value?.trim() || "";
  }

  function readToken() {
    // StudentProfile.aspx embeds the per-page token as `var _tkn = '...'`
    // and passes it to callWebMethod; fall back to the AuthToken cookie.
    const scripts = Array.from(document.scripts)
      .map((script) => script.textContent || "")
      .join("\n");
    const embedded = scripts.match(/var\s+_tkn\s*=\s*['"]([^'"]+)['"]/);
    if (embedded?.[1]) return embedded[1];

    const cookie = document.cookie.match(/(?:^|;\s*)(?:AuthToken|authtoken)=([^;]+)/);
    return cookie ? decodeURIComponent(cookie[1]) : "";
  }

  async function attempt() {
    const { [REFRESH_FLAG]: pending } = await chrome.storage.local.get(REFRESH_FLAG);
    if (!pending) return; // The page's own request already produced a capture.

    const rollNo = readRollNumber();
    if (!rollNo) {
      reportFailure("missing_roll_number");
      return;
    }

    const token = readToken();
    const url = new URL("studentprofile.aspx/ShowStudentProfileNew", window.location.href).href;
    const headers = {
      "Content-Type": "application/json; charset=UTF-8",
      "X-Requested-With": "XMLHttpRequest",
      Accept: "application/json, text/javascript, */*",
    };
    if (token) headers["X-Auth-Token"] = token;

    try {
      const response = await fetch(url, {
        method: "POST",
        credentials: "include",
        headers,
        body: JSON.stringify({ RollNo: rollNo, isImageDisplay: false }),
      });
      if (!response.ok) {
        reportFailure(`http_${response.status}`);
        return;
      }

      const body = await response.text();
      const snapshot = self.HandyParser?.parseProfileResponse(body, url, new Date().toISOString());
      if (!snapshot?.rollNumber) {
        reportFailure("parse_failed");
        return;
      }

      await chrome.storage.local.set({ [REFRESH_FLAG]: false });
      await chrome.runtime.sendMessage({ type: "CAPTURE_SNAPSHOT", snapshot }).catch(() => {});
    } catch {
      reportFailure("network_error");
    }
  }

  function reportFailure(reason) {
    chrome.storage.local.set({ [REFRESH_FLAG]: false }).catch(() => {});
    chrome.runtime.sendMessage({ type: "PROFILE_REFRESH_FAILED", reason }).catch(() => {});
  }
})();
