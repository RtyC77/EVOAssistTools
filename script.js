'use strict';

// ── CONSTANTS ─────────────────────────────────────────────────────────────────
const STORAGE_USERS   = 'evo_users';
const STORAGE_SESSION = 'evo_session';
const STORAGE_LOCKOUT = 'evo_lockout';
const STORAGE_AUDIT   = 'evo_audit';
const MAX_ATTEMPTS    = 5;
const LOCKOUT_MINUTES = 15;
const SESSION_TTL_MS  = 24 * 60 * 60 * 1000; // 24 h
const MAX_AUDIT       = 1000;
const ALLOWED_DOMAIN  = '@lanevo.com.br';

// ── CRYPTO ────────────────────────────────────────────────────────────────────
async function hashPassword(password) {
  const data   = new TextEncoder().encode(password);
  const buffer = await crypto.subtle.digest('SHA-256', data);
  return Array.from(new Uint8Array(buffer))
    .map(b => b.toString(16).padStart(2, '0'))
    .join('');
}

// Constant-time string comparison — prevents timing-based oracle attacks
function safeEqual(a, b) {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

// Cryptographically secure random token (no Math.random fallback)
function secureToken() {
  if (crypto.randomUUID) return crypto.randomUUID();
  const arr = new Uint8Array(32);
  crypto.getRandomValues(arr);
  return Array.from(arr).map(b => b.toString(16).padStart(2, '0')).join('');
}

// ── AUDIT LOG ─────────────────────────────────────────────────────────────────
function addAuditLog(tool, action, details) {
  try {
    const s    = JSON.parse(localStorage.getItem(STORAGE_SESSION) || 'null');
    const user = s ? s.email : 'unknown';
    const logs = JSON.parse(localStorage.getItem(STORAGE_AUDIT) || '[]');
    logs.unshift({ ts: Date.now(), user, tool, action, details });
    if (logs.length > MAX_AUDIT) logs.length = MAX_AUDIT;
    localStorage.setItem(STORAGE_AUDIT, JSON.stringify(logs));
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

// ── SYSTEM INIT ───────────────────────────────────────────────────────────────
async function initSystem() {
  const users = getUsers();
  if (!users.some(u => u.email === 'admin')) {
    const passwordHash = await hashPassword('REMOVED');
    users.push({ email: 'admin', passwordHash, role: 'admin' });
    saveUsers(users);
  }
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

  if (!user || !safeEqual(hash, user.passwordHash)) {
    recordFailedAttempt(email);
    addAuditLog('Auth', 'login_failed', `Failed login attempt for: ${email}`);
    const lockNow = checkLocked(email);
    if (lockNow.locked)
      return { ok: false, msg: `Too many failed attempts. Account locked for ${LOCKOUT_MINUTES} minutes.` };
    return { ok: false, msg: 'Invalid credentials. Please try again.' };
  }

  clearLockout(email);
  const session = {
    email:     user.email,
    role:      user.role,
    loginTime: Date.now(),
    token:     secureToken()
  };
  saveSession(session);
  addAuditLog('Auth', 'login', `Logged in as ${user.role}`);
  return { ok: true, role: user.role };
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

  const passwordHash = await hashPassword(password);
  users.push({ name, username, email, passwordHash, role: 'user', createdAt: Date.now() });
  saveUsers(users);
  addAuditLog('Auth', 'register', `New account created: ${name} (@${username}) — ${email}`);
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
    regEmailEl.focus();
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

    regOkBox.style.display = 'block';
    regForm.reset();
    RULES.forEach(id => {
      const el = document.getElementById(id);
      if (el) { el.classList.remove('rule-ok'); el.textContent = '✗ ' + el.textContent.slice(2); }
    });
    setTimeout(() => {
      regCard.style.display   = 'none';
      loginCard.style.display = 'block';
      loginEmailEl.value      = regEmailEl.value;
      loginEmailEl.focus();
      regEmailEl.value        = '';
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
