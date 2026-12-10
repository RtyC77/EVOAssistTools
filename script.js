'use strict';

// ── CONSTANTS ─────────────────────────────────────────────────────────────────
const STORAGE_USERS   = 'evo_users';
const STORAGE_SESSION = 'evo_session';
const STORAGE_LOCKOUT = 'evo_lockout';
const STORAGE_AUDIT   = 'evo_audit';
const MAX_ATTEMPTS    = 5;
const LOCKOUT_MINUTES = 15;
const SESSION_TTL_MS  = 20 * 60 * 1000; // 20 min inactivity
const MAX_AUDIT       = 1000;
const ALLOWED_DOMAIN  = '@lanevo.com.br';

// ── CRYPTO ────────────────────────────────────────────────────────────────────
// crypto.subtle is only available in secure contexts (HTTPS / localhost / 127.0.0.1).
// When the site is served over plain HTTP on a LAN IP it is NOT a secure context,
// so we fall back to a pure-JS SHA-256 that works everywhere.

function _sha256pure(message) {
  function rotr(x, n) { return (x >>> n) | (x << (32 - n)); }
  const K = [
    0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,
    0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,
    0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
    0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,
    0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,
    0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
    0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,
    0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2
  ];
  // UTF-8 encode
  const b = [];
  for (let i = 0; i < message.length; i++) {
    let c = message.charCodeAt(i);
    if      (c < 0x80)    { b.push(c); }
    else if (c < 0x800)   { b.push(0xC0|(c>>6), 0x80|(c&0x3F)); }
    else if (c < 0x10000) { b.push(0xE0|(c>>12), 0x80|((c>>6)&0x3F), 0x80|(c&0x3F)); }
    else { c-=0x10000; b.push(0xF0|((c>>18)&7), 0x80|((c>>12)&0x3F), 0x80|((c>>6)&0x3F), 0x80|(c&0x3F)); }
  }
  const bitLenHi = Math.floor(b.length / 0x20000000) >>> 0;  // high 32-bits of bit-length
  const bitLenLo = (b.length * 8) >>> 0;                     // low  32-bits of bit-length
  b.push(0x80);
  while (b.length % 64 !== 56) b.push(0);
  b.push((bitLenHi>>>24)&0xFF,(bitLenHi>>>16)&0xFF,(bitLenHi>>>8)&0xFF,bitLenHi&0xFF,
         (bitLenLo>>>24)&0xFF,(bitLenLo>>>16)&0xFF,(bitLenLo>>>8)&0xFF,bitLenLo&0xFF);

  let H = [0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a,0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19];
  for (let o = 0; o < b.length; o += 64) {
    const W = [];
    for (let i = 0; i < 16; i++)
      W[i] = (b[o+i*4]<<24)|(b[o+i*4+1]<<16)|(b[o+i*4+2]<<8)|b[o+i*4+3];
    for (let i = 16; i < 64; i++) {
      const s0 = rotr(W[i-15],7)^rotr(W[i-15],18)^(W[i-15]>>>3);
      const s1 = rotr(W[i-2],17)^rotr(W[i-2],19)^(W[i-2]>>>10);
      W[i] = (W[i-16]+s0+W[i-7]+s1)|0;
    }
    let [a,b2,c,d,e,f,g,h] = H;
    for (let i = 0; i < 64; i++) {
      const T1 = (h + (rotr(e,6)^rotr(e,11)^rotr(e,25)) + ((e&f)^(~e&g)) + K[i] + W[i])|0;
      const T2 = ((rotr(a,2)^rotr(a,13)^rotr(a,22)) + ((a&b2)^(a&c)^(b2&c)))|0;
      h=g; g=f; f=e; e=(d+T1)|0; d=c; c=b2; b2=a; a=(T1+T2)|0;
    }
    H[0]=(H[0]+a)|0; H[1]=(H[1]+b2)|0; H[2]=(H[2]+c)|0; H[3]=(H[3]+d)|0;
    H[4]=(H[4]+e)|0; H[5]=(H[5]+f)|0;  H[6]=(H[6]+g)|0; H[7]=(H[7]+h)|0;
  }
  return H.map(v => (v>>>0).toString(16).padStart(8,'0')).join('');
}

async function hashPassword(password) {
  if (window.crypto && window.crypto.subtle) {
    try {
      const data   = new TextEncoder().encode(password);
      const buffer = await crypto.subtle.digest('SHA-256', data);
      return Array.from(new Uint8Array(buffer))
        .map(b => b.toString(16).padStart(2, '0'))
        .join('');
    } catch(e) { /* fall through to pure-JS */ }
  }
  return _sha256pure(password);
}

// Constant-time string comparison — prevents timing-based oracle attacks
function safeEqual(a, b) {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

// Cryptographically secure random token
// crypto.randomUUID requires secure context — fall back to getRandomValues (works everywhere)
function secureToken() {
  try {
    if (window.isSecureContext && crypto.randomUUID) return crypto.randomUUID();
  } catch(e) {}
  const arr = new Uint8Array(32);
  crypto.getRandomValues(arr);
  return Array.from(arr).map(b => b.toString(16).padStart(2, '0')).join('');
}

// ── AUDIT LOG ─────────────────────────────────────────────────────────────────
function addAuditLog(tool, action, details) {
  try {
    const s     = JSON.parse(localStorage.getItem(STORAGE_SESSION) || 'null');
    const user  = s ? s.email : 'unknown';
    const entry = { ts: Date.now(), user, tool, action, details };
    const logs  = JSON.parse(localStorage.getItem(STORAGE_AUDIT) || '[]');
    logs.unshift(entry);
    if (logs.length > MAX_AUDIT) logs.length = MAX_AUDIT;
    localStorage.setItem(STORAGE_AUDIT, JSON.stringify(logs));
    // Persist to server log file (fire-and-forget)
    fetch('/api/log', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', 'X-Evo-Token': 'EvoAssist2025InternalToken' },
      body: JSON.stringify(entry)
    }).catch(function() {});
  } catch(e) { /* non-blocking */ }
}

// ── STORAGE HELPERS ───────────────────────────────────────────────────────────
function getUsers() {
  try { return JSON.parse(localStorage.getItem(STORAGE_USERS) || '[]'); }
  catch { return []; }
}

function saveUsers(users) {
  localStorage.setItem(STORAGE_USERS, JSON.stringify(users));
}

function getLockouts() {
  try { return JSON.parse(localStorage.getItem(STORAGE_LOCKOUT) || '{}'); }
  catch { return {}; }
}

function saveLockouts(data) {
  localStorage.setItem(STORAGE_LOCKOUT, JSON.stringify(data));
}

// ── SESSION ───────────────────────────────────────────────────────────────────
function saveSession(session) {
  localStorage.setItem(STORAGE_SESSION, JSON.stringify(session));
}

function clearSession() {
  localStorage.removeItem(STORAGE_SESSION);
}

// ── LOCKOUT ───────────────────────────────────────────────────────────────────
function getLockoutEntry(key) {
  return getLockouts()[key] || { attempts: 0, lockedUntil: null };
}

function recordFailedAttempt(key) {
  const lockouts = getLockouts();
  const entry    = lockouts[key] || { attempts: 0, lockedUntil: null };
  entry.attempts += 1;
  if (entry.attempts >= MAX_ATTEMPTS) {
    entry.lockedUntil = Date.now() + LOCKOUT_MINUTES * 60 * 1000;
    entry.attempts    = 0;
  }
  lockouts[key] = entry;
  saveLockouts(lockouts);
  return entry;
}

function clearLockout(key) {
  const lockouts = getLockouts();
  delete lockouts[key];
  saveLockouts(lockouts);
}

function checkLocked(key) {
  const entry = getLockoutEntry(key);
  if (!entry.lockedUntil) return { locked: false };
  if (Date.now() < entry.lockedUntil) {
    const mins = Math.ceil((entry.lockedUntil - Date.now()) / 60000);
    return { locked: true, mins };
  }
  clearLockout(key);
  return { locked: false };
}

// ── SERVER SYNC ───────────────────────────────────────────────────────────────
// Push a user's non-sensitive info to the server so the admin panel can see
// all users regardless of which machine they registered/logged in from.
function syncUserToServer(data) {
  fetch('/api/users/upsert', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', 'X-Evo-Token': 'EvoAssist2025InternalToken' },
    body: JSON.stringify(data)
  }).catch(() => {});
}

// ── SYSTEM INIT ───────────────────────────────────────────────────────────────
async function initSystem() {
  const users = getUsers();
  if (!users.some(u => u.email === 'admin')) {
    const passwordHash = await hashPassword('REMOVED');
    users.push({ email: 'admin', passwordHash, role: 'admin' });
    saveUsers(users);
  }
  // Always ensure admin appears in server registry
  syncUserToServer({ email: 'admin', name: 'Administrator', username: 'admin', role: 'admin' });
}

// ── LOGIN ─────────────────────────────────────────────────────────────────────
async function doLogin(emailRaw, password) {
  const email = emailRaw.trim().toLowerCase();

  if (!email || !password)
    return { ok: false, msg: 'Please fill in all fields.' };

  const lock = checkLocked(email);
  if (lock.locked)
    return { ok: false, msg: `Account locked. Try again in ${lock.mins} minute${lock.mins > 1 ? 's' : ''}.` };

  const users = getUsers();
  const user  = users.find(u => u.email === email);

  // Always hash (even for unknown users) to prevent timing-based user enumeration
  const hash = await hashPassword(password);

  // ── Local auth ────────────────────────────────────────────────────────────
  // Google-only accounts have no password hash and can't sign in with a password.
  if (user && user.passwordHash && safeEqual(hash, user.passwordHash)) {
    clearLockout(email);
    const session = {
      email:        user.email,
      role:         user.role,
      loginTime:    Date.now(),
      lastActivity: Date.now(),
      token:        secureToken()
    };
    saveSession(session);
    addAuditLog('Auth', 'login', `Logged in as ${user.role}`);
    // Sync to server — include hash so cross-machine auth stays current
    syncUserToServer({
      email:        user.email,
      name:         user.name      || '',
      username:     user.username  || '',
      role:         user.role      || 'user',
      createdAt:    user.createdAt || Date.now(),
      passwordHash: hash
    });
    return { ok: true, role: user.role };
  }

  // ── Server auth fallback (user registered on a different machine) ─────────
  try {
    const resp = await fetch('/api/auth/verify', {
      method:  'POST',
      headers: { 'Content-Type': 'application/json', 'X-Evo-Token': 'EvoAssist2025InternalToken' },
      body:    JSON.stringify({ email, passwordHash: hash })
    });
    if (resp.ok) {
      const result = await resp.json();
      if (result.ok && result.user) {
        const su = result.user;
        // Merge server user into local storage (with hash so next login works offline)
        const allUsers = getUsers();
        const idx = allUsers.findIndex(u => u.email === email);
        const merged = {
          email:        su.email,
          name:         su.name      || '',
          username:     su.username  || '',
          role:         su.role      || 'user',
          createdAt:    su.createdAt || Date.now(),
          passwordHash: hash
        };
        if (idx >= 0) { Object.assign(allUsers[idx], merged); }
        else          { allUsers.push(merged); }
        saveUsers(allUsers);
        clearLockout(email);
        const session = {
          email:        su.email,
          role:         su.role || 'user',
          loginTime:    Date.now(),
          lastActivity: Date.now(),
          token:        secureToken()
        };
        saveSession(session);
        addAuditLog('Auth', 'login', `Logged in as ${su.role || 'user'} (server auth)`);
        return { ok: true, role: su.role || 'user' };
      }
    }
  } catch(e) { /* server unreachable — fall through to failure */ }

  // ── Auth failed ───────────────────────────────────────────────────────────
  recordFailedAttempt(email);
  addAuditLog('Auth', 'login_failed', `Failed login attempt for: ${email}`);
  const lockNow = checkLocked(email);
  if (lockNow.locked)
    return { ok: false, msg: `Too many failed attempts. Account locked for ${LOCKOUT_MINUTES} minutes.` };
  return { ok: false, msg: 'Invalid credentials. Please try again.' };
}

// ── GOOGLE SIGN-IN ────────────────────────────────────────────────────────────
// The browser only receives Google's signed ID token; the server (serve.ps1)
// validates it with Google and enforces the @lanevo.com.br domain, so the
// restriction can't be bypassed by editing this file.
async function doGoogleLogin(credential) {
  let result;
  try {
    const resp = await fetch('/api/auth/google', {
      method:  'POST',
      headers: { 'Content-Type': 'application/json', 'X-Evo-Token': 'EvoAssist2025InternalToken' },
      body:    JSON.stringify({ credential })
    });
    result = await resp.json();
  } catch (e) {
    return { ok: false, msg: 'Could not reach the server to verify the Google sign-in.' };
  }

  if (!result || !result.ok || !result.user) {
    const email = result && result.email ? ` (${result.email})` : '';
    addAuditLog('Auth', 'login_failed', `Google sign-in rejected${email}: ${result && result.err || 'unknown'}`);
    if (result && result.err === 'domain')
      return { ok: false, msg: `Only @lanevo.com.br Google accounts can sign in${email}.` };
    return { ok: false, msg: 'Google sign-in could not be verified. Please try again.' };
  }

  const su = result.user;
  const allUsers = getUsers();
  const idx = allUsers.findIndex(u => u.email === su.email);
  const merged = {
    email:     su.email,
    name:      su.name     || '',
    username:  su.username || '',
    role:      su.role     || 'user',
    createdAt: su.createdAt || Date.now()
  };
  if (idx >= 0) Object.assign(allUsers[idx], merged); // keeps any existing passwordHash
  else          allUsers.push(merged);
  saveUsers(allUsers);
  clearLockout(su.email);

  saveSession({
    email:        su.email,
    role:         su.role || 'user',
    loginTime:    Date.now(),
    lastActivity: Date.now(),
    token:        secureToken(),
    provider:     'google'
  });
  addAuditLog('Auth', 'login', `Logged in as ${su.role || 'user'} (Google)`);
  return { ok: true, role: su.role || 'user' };
}

// Arrived here from inside the app (logout or inactivity expiry)? Then don't
// sign back in automatically — the user meant to leave. A fresh visit (bookmark,
// typed URL, new tab) has no same-origin referrer and signs in on its own.
function cameFromInsideApp() {
  try { return !!document.referrer && new URL(document.referrer).origin === location.origin; }
  catch { return false; }
}

// The "Continue with Google" button is always shown. When the server has a
// Client ID and the page is on https/localhost, Google's real button is laid
// invisibly over ours (Google doesn't allow starting its sign-in from a custom
// button), so the click opens Google's account picker. Otherwise a click just
// explains what is missing.
async function initGoogleSignIn(onResult) {
  const btn     = document.getElementById('btn-google');
  const overlay = document.getElementById('google-btn');
  if (!btn || !overlay) return;

  let unavailable = 'Google sign-in is not available right now.';
  let goSecure    = '';
  btn.addEventListener('click', () => {
    if (goSecure) { location.href = goSecure; return; }
    onResult({ ok: false, msg: unavailable });
  });

  let cfg;
  try {
    const r = await fetch('/api/auth/google/config', { headers: { 'X-Evo-Token': 'EvoAssist2025InternalToken' } });
    cfg = await r.json();
  } catch { return; }

  // Google only accepts https:// (with a domain name) or localhost origins.
  // On the plain-http LAN address, the button jumps to the server's secure one.
  // Google rejects any origin not listed in the Client (Error 400:
  // origin_mismatch). Only two are registered: http://localhost:<port> and the
  // server's secure sslip.io address. Any other way of opening the site
  // (127.0.0.1, the bare IP, the PC name) is sent to the secure address.
  const port        = location.port || (location.protocol === 'https:' ? '443' : '80');
  const localOrigin = 'http://localhost:' + port;
  let   secureOrig  = '';
  try { secureOrig = cfg && cfg.secureUrl ? new URL(cfg.secureUrl).origin : ''; } catch {}
  const registered  = location.origin === localOrigin || (secureOrig && location.origin === secureOrig);

  if (!window.isSecureContext || !registered) {
    if (cfg && cfg.secureUrl) {
      goSecure = cfg.secureUrl + location.pathname;
      const hint = document.getElementById('google-cert-hint');
      if (hint) hint.style.display = '';
    } else {
      unavailable = 'Google sign-in only works over https:// or on http://localhost. Use email and password here.';
    }
    return;
  }
  if (!cfg || !cfg.enabled || !cfg.clientId) {
    unavailable = 'Google sign-in is not configured yet. An admin must put the Google Client ID in google-auth.json on the server and restart serve.cmd.';
    return;
  }

  await new Promise((resolve, reject) => {
    if (window.google && google.accounts && google.accounts.id) return resolve();
    const s = document.createElement('script');
    s.src = 'https://accounts.google.com/gsi/client';
    s.async = true;
    s.onload = resolve;
    s.onerror = reject;
    document.head.appendChild(s);
  }).catch(() => null);
  if (!(window.google && google.accounts && google.accounts.id)) {
    unavailable = 'Could not load Google sign-in. Check the internet connection and reload the page.';
    return;
  }

  google.accounts.id.initialize({
    client_id:   cfg.clientId,
    hd:          cfg.domain || 'lanevo.com.br',   // hint only; the server enforces it
    auto_select: true,                            // returning users sign in without a click
    cancel_on_tap_outside: true,
    callback:    async resp => onResult(await doGoogleLogin(resp.credential))
  });

  google.accounts.id.renderButton(overlay, {
    type: 'standard', theme: 'filled_black', size: 'large',
    text: 'continue_with', width: 400
  });
  overlay.classList.add('active');

  // Stretch Google's (max 400px wide) button to cover ours exactly.
  const fit = () => {
    const inner = overlay.firstElementChild;
    if (!inner) return;
    inner.style.transform = 'none';
    const w = inner.offsetWidth || 400, h = inner.offsetHeight || 44;
    inner.style.transform = `scale(${btn.offsetWidth / w}, ${btn.offsetHeight / h})`;
  };
  new MutationObserver(fit).observe(overlay, { childList: true, subtree: true });
  window.addEventListener('resize', fit);
  fit();

  if (!cameFromInsideApp()) google.accounts.id.prompt();
}

// ── REGISTER ──────────────────────────────────────────────────────────────────
async function doRegister(nameRaw, usernameRaw, emailRaw, password, passwordConfirm) {
  const name     = nameRaw.trim();
  const username = usernameRaw.trim();
  const email    = emailRaw.trim().toLowerCase();

  if (!name || !username || !email || !password || !passwordConfirm)
    return { ok: false, msg: 'Please fill in all fields.' };

  if (name.length < 2)
    return { ok: false, msg: 'Full name must be at least 2 characters.' };

  if (!/^[a-zA-Z0-9_.-]+$/.test(username))
    return { ok: false, msg: 'Username may only contain letters, numbers, underscores, dots and hyphens.' };

  if (username.length < 3)
    return { ok: false, msg: 'Username must be at least 3 characters.' };

  // Strict domain + format validation
  if (!/^[a-zA-Z0-9._%+\-]+@lanevo\.com\.br$/.test(email))
    return { ok: false, msg: 'Only @lanevo.com.br accounts are allowed to register.' };

  if (password !== passwordConfirm)
    return { ok: false, msg: 'Passwords do not match.' };

  // Password strength rules
  if (password.length < 10)
    return { ok: false, msg: 'Password must be at least 10 characters long.' };

  if (!/[a-z]/.test(password))
    return { ok: false, msg: 'Password must contain at least one lowercase letter.' };

  if (!/[A-Z]/.test(password))
    return { ok: false, msg: 'Password must contain at least one uppercase letter.' };

  if (!/[0-9]/.test(password))
    return { ok: false, msg: 'Password must contain at least one number.' };

  if (!/[^a-zA-Z0-9]/.test(password))
    return { ok: false, msg: 'Password must contain at least one special character.' };

  const users = getUsers();
  if (users.some(u => u.email === email))
    return { ok: false, msg: 'An account with this email already exists.' };

  if (users.some(u => u.username && u.username.toLowerCase() === username.toLowerCase()))
    return { ok: false, msg: 'That username is already taken.' };

  const createdAt    = Date.now();
  const passwordHash = await hashPassword(password);
  users.push({ name, username, email, passwordHash, role: 'user', createdAt });
  saveUsers(users);
  addAuditLog('Auth', 'register', `New account created: ${name} (@${username}) — ${email}`);
  // Sync to server including hash so any machine can authenticate this user
  syncUserToServer({ email, name, username, role: 'user', createdAt, passwordHash });
  return { ok: true };
}

// ── LOGOUT ────────────────────────────────────────────────────────────────────
function doLogout() {
  addAuditLog('Auth', 'logout', 'User logged out');
  clearSession();
  window.location.href = 'index.html';
}

// ══════════════════════════════════════════════════════════════════════════════
// UI CONTROLLER (only runs when login page DOM is present)
// ══════════════════════════════════════════════════════════════════════════════
document.addEventListener('DOMContentLoaded', async () => {
  if (!document.getElementById('login-form')) return;

  // Already logged in? Go straight to dashboard
  try {
    const s = JSON.parse(localStorage.getItem(STORAGE_SESSION));
    if (s && s.token && (Date.now() - s.loginTime) < SESSION_TTL_MS) {
      window.location.replace('dashboard.html');
      return;
    }
  } catch { /* continue to login page */ }

  await initSystem();

  // ── DOM REFS ───────────────────────────────────────────────────────────────
  const loginCard    = document.getElementById('login-card');
  const regCard      = document.getElementById('register-card');
  const loginForm    = document.getElementById('login-form');
  const regForm      = document.getElementById('register-form');
  const loginEmailEl = document.getElementById('login-email');
  const loginPwEl    = document.getElementById('login-password');
  const regNameEl    = document.getElementById('reg-name');
  const regUserEl    = document.getElementById('reg-username');
  const regEmailEl   = document.getElementById('reg-email');
  const regPwEl      = document.getElementById('reg-password');
  const regPwCEl     = document.getElementById('reg-password-confirm');
  const btnLogin     = document.getElementById('btn-login');
  const btnRegister  = document.getElementById('btn-register');
  const errBox       = document.getElementById('error-box');
  const errMsg       = document.getElementById('error-msg');
  const regErrBox    = document.getElementById('reg-error-box');
  const regErrMsg    = document.getElementById('reg-error-msg');
  const regOkBox     = document.getElementById('reg-success-box');

  // ── PASSWORD RULES LIVE CHECK ──────────────────────────────────────────────
  const RULES = ['rule-len', 'rule-lower', 'rule-upper', 'rule-num', 'rule-special'];

  regPwEl.addEventListener('input', () => {
    const v = regPwEl.value;
    setRule('rule-len',     v.length >= 10);
    setRule('rule-lower',   /[a-z]/.test(v));
    setRule('rule-upper',   /[A-Z]/.test(v));
    setRule('rule-num',     /[0-9]/.test(v));
    setRule('rule-special', /[^a-zA-Z0-9]/.test(v));
  });

  function setRule(id, ok) {
    const el = document.getElementById(id);
    if (!el) return;
    el.classList.toggle('rule-ok', ok);
    el.textContent = (ok ? '✓ ' : '✗ ') + el.textContent.slice(2);
  }

  // ── PASSWORD TOGGLES ───────────────────────────────────────────────────────
  document.getElementById('toggle-pw').addEventListener('click',       () => togglePw(loginPwEl, 'toggle-pw'));
  document.getElementById('toggle-reg-pw').addEventListener('click',   () => togglePw(regPwEl,   'toggle-reg-pw'));
  document.getElementById('toggle-reg-pw2').addEventListener('click',  () => togglePw(regPwCEl,  'toggle-reg-pw2'));

  function togglePw(input, btnId) {
    const show = input.type === 'password';
    input.type = show ? 'text' : 'password';
    document.getElementById(btnId).textContent = show ? '🙈' : '👁';
  }

  // ── SWITCH PANELS ──────────────────────────────────────────────────────────
  document.getElementById('show-register').addEventListener('click', () => {
    loginCard.style.display = 'none';
    regCard.style.display   = 'block';
    hideError(errBox);
    regNameEl.focus();
  });

  document.getElementById('show-login').addEventListener('click', () => {
    regCard.style.display   = 'none';
    loginCard.style.display = 'block';
    hideError(regErrBox);
    regOkBox.style.display  = 'none';
    loginEmailEl.focus();
  });

  // ── LOGIN SUBMIT ───────────────────────────────────────────────────────────
  loginForm.addEventListener('submit', async e => {
    e.preventDefault();
    hideError(errBox);
    setLoading(btnLogin, true);

    const result = await doLogin(loginEmailEl.value, loginPwEl.value);

    setLoading(btnLogin, false);

    if (!result.ok) {
      showError(errBox, errMsg, result.msg);
      loginPwEl.value = '';
      loginPwEl.focus();
      return;
    }

    window.location.href = 'dashboard.html';
  });

  // ── GOOGLE SIGN-IN ─────────────────────────────────────────────────────────
  initGoogleSignIn(result => {
    if (!result.ok) {
      loginCard.style.display = 'block';
      regCard.style.display   = 'none';
      showError(errBox, errMsg, result.msg);
      return;
    }
    window.location.href = 'dashboard.html';
  });

  // ── REGISTER SUBMIT ────────────────────────────────────────────────────────
  regForm.addEventListener('submit', async e => {
    e.preventDefault();
    hideError(regErrBox);
    regOkBox.style.display = 'none';
    setLoading(btnRegister, true);

    const result = await doRegister(
      regNameEl.value, regUserEl.value, regEmailEl.value,
      regPwEl.value, regPwCEl.value
    );

    setLoading(btnRegister, false);

    if (!result.ok) {
      showError(regErrBox, regErrMsg, result.msg);
      return;
    }

    const registeredEmail = regEmailEl.value;  // capture before reset clears it
    regOkBox.style.display = 'block';
    regForm.reset();
    RULES.forEach(id => {
      const el = document.getElementById(id);
      if (el) { el.classList.remove('rule-ok'); el.textContent = '✗ ' + el.textContent.slice(2); }
    });
    setTimeout(() => {
      regCard.style.display   = 'none';
      loginCard.style.display = 'block';
      loginEmailEl.value      = registeredEmail;
      loginEmailEl.focus();
    }, 1800);
  });

  // ── UI HELPERS ─────────────────────────────────────────────────────────────
  function showError(box, msgEl, text) {
    msgEl.textContent  = text; // textContent prevents XSS — no sanitize() needed
    box.style.display  = 'flex';
    box.classList.add('shake');
    setTimeout(() => box.classList.remove('shake'), 500);
  }

  function hideError(box) {
    box.style.display = 'none';
  }

  function setLoading(btn, loading) {
    const text    = btn.querySelector('.btn-text');
    const spinner = btn.querySelector('.spinner');
    btn.disabled          = loading;
    text.style.display    = loading ? 'none' : 'inline';
    spinner.style.display = loading ? 'inline-block' : 'none';
  }
});
