'use strict';

// ── EVO ASSIST — Session Inactivity Guard ─────────────────────────────────────
// Loaded by every protected page.  Tracks user activity, shows a countdown
// warning 2 minutes before the 20-minute inactivity deadline, and redirects
// to index.html?expired=1 when the session times out.
// ─────────────────────────────────────────────────────────────────────────────

(function () {
  var STORAGE_SESSION   = 'evo_session';
  var INACTIVITY_MS     = 20 * 60 * 1000;  // 20 min → expire
  var WARNING_MS        = 18 * 60 * 1000;  // 18 min → show warning (2 min left)
  var CHECK_INTERVAL    = 30 * 1000;       // inactivity poll every 30 s
  var THROTTLE_MS       = 10 * 1000;       // write to localStorage at most every 10 s

  var lastWrite     = 0;
  var warningEl     = null;
  var cdInterval    = null;

  // ── Session helpers ─────────────────────────────────────────────────────────
  function getSession() {
    try { return JSON.parse(localStorage.getItem(STORAGE_SESSION) || 'null'); }
    catch (e) { return null; }
  }

  function saveSession(s) {
    try { localStorage.setItem(STORAGE_SESSION, JSON.stringify(s)); }
    catch (e) {}
  }

  function endSession() {
    try { localStorage.removeItem(STORAGE_SESSION); } catch (e) {}
    location.replace('index.html?expired=1');
  }

  // ── Activity tracking ───────────────────────────────────────────────────────
  function onActivity() {
    var now = Date.now();
    if (now - lastWrite < THROTTLE_MS) return;
    lastWrite = now;

    var s = getSession();
    if (!s || !s.token) { endSession(); return; }
    s.lastActivity = now;
    saveSession(s);

    // User is active — dismiss the warning if it was visible
    if (warningEl) hideWarning();
  }

  // Force-stamp immediately (bypass throttle), used by "Stay logged in" click
  function stampNow() {
    lastWrite = 0;
    onActivity();
  }

  ['mousemove', 'mousedown', 'keydown', 'scroll', 'touchstart', 'click'].forEach(function (evt) {
    document.addEventListener(evt, onActivity, { passive: true });
  });

  // ── Warning banner ──────────────────────────────────────────────────────────
  function buildWarning() {
    var el = document.createElement('div');
    el.id = 'evo-session-warning';
    el.setAttribute('style', [
      'position:fixed', 'top:0', 'left:0', 'right:0', 'z-index:2147483647',
      'background:#92400e', 'color:#fff',
      'font-size:13px', 'font-family:system-ui,sans-serif',
      'padding:10px 20px',
      'display:flex', 'align-items:center', 'justify-content:center', 'gap:12px',
      'box-shadow:0 2px 10px rgba(0,0,0,0.45)'
    ].join(';'));

    el.innerHTML =
      '<span>⚠&nbsp; Your session will expire in ' +
      '<strong id="evo-countdown">2:00</strong>' +
      ' due to inactivity.</span>' +
      '<button id="evo-stay-btn" style="' +
        'background:#fff;color:#92400e;border:none;border-radius:6px;' +
        'padding:5px 14px;font-size:13px;font-weight:700;cursor:pointer;' +
        'white-space:nowrap;flex-shrink:0' +
      '">Stay logged in</button>';

    document.body.appendChild(el);

    document.getElementById('evo-stay-btn').addEventListener('click', function () {
      stampNow();
    });

    return el;
  }

  function showWarning() {
    if (warningEl) return;
    warningEl = buildWarning();

    // Tick every second to update the countdown
    cdInterval = setInterval(function () {
      var s = getSession();
      if (!s || !s.token) { endSession(); return; }

      var idle      = Date.now() - (s.lastActivity || s.loginTime);
      var remaining = INACTIVITY_MS - idle;

      if (remaining <= 0) {
        clearInterval(cdInterval);
        cdInterval = null;
        endSession();
        return;
      }

      var mins = Math.floor(remaining / 60000);
      var secs = Math.floor((remaining % 60000) / 1000);
      var el   = document.getElementById('evo-countdown');
      if (el) el.textContent = mins + ':' + (secs < 10 ? '0' : '') + secs;
    }, 1000);
  }

  function hideWarning() {
    if (cdInterval) { clearInterval(cdInterval); cdInterval = null; }
    if (warningEl)  { warningEl.remove(); warningEl = null; }
  }

  // ── Periodic inactivity check ───────────────────────────────────────────────
  function checkInactivity() {
    var s = getSession();
    if (!s || !s.token) { endSession(); return; }

    var idle = Date.now() - (s.lastActivity || s.loginTime);

    if (idle >= INACTIVITY_MS) {
      endSession();
    } else if (idle >= WARNING_MS) {
      showWarning();
    } else {
      if (warningEl) hideWarning();
    }
  }

  setInterval(checkInactivity, CHECK_INTERVAL);

  // Run one initial check once DOM is ready
  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', checkInactivity);
  } else {
    checkInactivity();
  }

})();
