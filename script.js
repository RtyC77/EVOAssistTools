'use strict';

// ── CONSTANTS ─────────────────────────────────────────────────────────────────
const STORAGE_USERS   = 'evo_users';
const STORAGE_SESSION = 'evo_session';
const STORAGE_LOCKOUT = 'evo_lockout';
const MAX_ATTEMPTS    = 5;
const LOCKOUT_MINUTES = 15;
const SESSION_TTL_MS  = 24 * 60 * 60 * 1000; // 24 h
const ALLOWED_DOMAIN  = '@lanevo.com.br';

// ── CRYPTO ────────────────────────────────────────────────────────────────────
async function hashPassword(password) {
  const data   = new TextEncoder().encode(password);
  const buffer = await crypto.subtle.digest('SHA-256', data);
  return Array.from(new Uint8Array(buffer))
    .map(b => b.toString(16).padStart(2, '0'))
    .join('');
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

  if (!user) {
    recordFailedAttempt(email);
    return { ok: false, msg: 'Invalid credentials. Please try again.' };
  }

  const hash = await hashPassword(password);
  if (hash !== user.passwordHash) {
    const entry    = recordFailedAttempt(email);
    const left     = MAX_ATTEMPTS - entry.attempts;
    const lockNow  = checkLocked(email);
    if (lockNow.locked)
      return { ok: false, msg: `Too many failed attempts. Account locked for ${LOCKOUT_MINUTES} minutes.` };
    return { ok: false, msg: `Invalid credentials. ${left > 0 ? left + ' attempt' + (left > 1 ? 's' : '') + ' remaining.' : ''}` };
  }

  clearLockout(email);
  saveSession({
    email: user.email,
    role:  user.role,
    loginTime: Date.now(),
    token: (crypto.randomUUID ? crypto.randomUUID() : Math.random().toString(36).slice(2) + Date.now().toString(36))
  });
  return { ok: true, role: user.role };
}

// ── REGISTER ──────────────────────────────────────────────────────────────────
async function doRegister(emailRaw, password) {
  const email = emailRaw.trim().toLowerCase();

  if (!email || !password)
    return { ok: false, msg: 'Please fill in all fields.' };

  if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email))
    return { ok: false, msg: 'Please enter a valid email address.' };

  if (!email.endsWith(ALLOWED_DOMAIN))
    return { ok: false, msg: `Only ${ALLOWED_DOMAIN} accounts are allowed to register.` };

  if (password.length < 8)
    return { ok: false, msg: 'Password must be at least 8 characters long.' };

  if (!/[0-9]/.test(password))
    return { ok: false, msg: 'Password must contain at least one number.' };

  if (!/[A-Z]/.test(password))
    return { ok: false, msg: 'Password must contain at least one uppercase letter.' };

  const users = getUsers();
  if (users.some(u => u.email === email))
    return { ok: false, msg: 'An account with this email already exists.' };

  const passwordHash = await hashPassword(password);
  users.push({ email, passwordHash, role: 'user' });
  saveUsers(users);
  return { ok: true };
}

// ── SANITIZE INPUT ────────────────────────────────────────────────────────────
function sanitize(str) {
  return String(str).replace(/[<>"'&]/g, c => ({'<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;','&':'&amp;'}[c]));
}

// ══════════════════════════════════════════════════════════════════════════════
// UI CONTROLLER (only runs when login page DOM is present)
// ══════════════════════════════════════════════════════════════════════════════
document.addEventListener('DOMContentLoaded', async () => {
  if (!document.getElementById('login-form')) return;

  // Check if already logged in — skip to dashboard
  try {
    const s = JSON.parse(localStorage.getItem(STORAGE_SESSION));
    if (s && s.token && (Date.now() - s.loginTime) < SESSION_TTL_MS) {
      window.location.replace('dashboard.html');
      return;
    }
  } catch { /* continue to login */ }

  await initSystem();

  // ── DOM REFS ───────────────────────────────────────────────────────────────
  const loginCard    = document.getElementById('login-card');
  const regCard      = document.getElementById('register-card');
  const loginForm    = document.getElementById('login-form');
  const regForm      = document.getElementById('register-form');
  const loginEmailEl = document.getElementById('login-email');
  const loginPwEl    = document.getElementById('login-password');
  const regEmailEl   = document.getElementById('reg-email');
  const regPwEl      = document.getElementById('reg-password');
  const btnLogin     = document.getElementById('btn-login');
  const btnRegister  = document.getElementById('btn-register');
  const errBox       = document.getElementById('error-box');
  const errMsg       = document.getElementById('error-msg');
  const regErrBox    = document.getElementById('reg-error-box');
  const regErrMsg    = document.getElementById('reg-error-msg');
  const regOkBox     = document.getElementById('reg-success-box');

  // ── PASSWORD RULES LIVE CHECK ──────────────────────────────────────────────
  regPwEl.addEventListener('input', () => {
    const val = regPwEl.value;
    setRule('rule-len',   val.length >= 8);
    setRule('rule-num',   /[0-9]/.test(val));
    setRule('rule-upper', /[A-Z]/.test(val));
  });

  function setRule(id, ok) {
    const el = document.getElementById(id);
    if (!el) return;
    el.classList.toggle('rule-ok', ok);
    el.textContent = (ok ? '✓ ' : '✗ ') + el.textContent.slice(2);
  }

  // ── PASSWORD TOGGLES ───────────────────────────────────────────────────────
  document.getElementById('toggle-pw').addEventListener('click', () => togglePw(loginPwEl, 'toggle-pw'));
  document.getElementById('toggle-reg-pw').addEventListener('click', () => togglePw(regPwEl, 'toggle-reg-pw'));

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

    const result = await doRegister(regEmailEl.value, regPwEl.value);

    setLoading(btnRegister, false);

    if (!result.ok) {
      showError(regErrBox, regErrMsg, result.msg);
      return;
    }

    regOkBox.style.display = 'block';
    regForm.reset();
    ['rule-len', 'rule-num', 'rule-upper'].forEach(id => {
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
    msgEl.textContent  = sanitize(text);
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
    btn.disabled         = loading;
    text.style.display   = loading ? 'none' : 'inline';
    spinner.style.display = loading ? 'inline-block' : 'none';
  }
});
