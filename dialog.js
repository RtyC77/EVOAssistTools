'use strict';

/* ════════════════════════════════════════════════════════════════════════════
   EVO ASSIST — in-page dialogs
   ────────────────────────────────────────────────────────────────────────────
   Replaces the browser's alert() / confirm() / prompt() boxes ("localhost:8080
   says…") with a Zodiac-style modal that belongs to the site.

     await evoAlert(message, opts)            → undefined, once closed
     await evoConfirm(message, opts)          → true (confirmed) / false
     await evoPrompt(message, value, opts)    → string, or null if cancelled

   opts (all optional): title, ok, cancel, danger (red confirm button),
   password (prompt input hides what is typed), kind ('error'|'warning'|'success'|'info').

   Without opts the wording is derived from the message: the first sentence
   becomes the title and the confirm button is named after the action
   ("Delete", "Send", …) so no dialog ever ends in a bare "OK / Cancel".
   Styles live in ui.css. Dialogs queue: a second one waits for the first.
   ════════════════════════════════════════════════════════════════════════════ */
(function () {
  var dlg = null, els = {}, chain = Promise.resolve(), seq = 0;

  var ICONS = {
    error:   '<path d="M12 2a10 10 0 1 0 0 20 10 10 0 0 0 0-20Zm3.5 12.1-1.4 1.4L12 13.4l-2.1 2.1-1.4-1.4 2.1-2.1-2.1-2.1 1.4-1.4 2.1 2.1 2.1-2.1 1.4 1.4-2.1 2.1 2.1 2.1Z"/>',
    warning: '<path d="M1 21h22L12 2 1 21Zm12-3h-2v-2h2v2Zm0-4h-2v-4h2v4Z"/>',
    success: '<path d="M12 2a10 10 0 1 0 0 20 10 10 0 0 0 0-20Zm-2 15-5-5 1.4-1.4 3.6 3.6 7.6-7.6L19 8l-9 9Z"/>',
    info:    '<path d="M12 2a10 10 0 1 0 0 20 10 10 0 0 0 0-20Zm1 15h-2v-6h2v6Zm0-8h-2V7h2v2Z"/>',
    confirm: '<path d="M12 2a10 10 0 1 0 0 20 10 10 0 0 0 0-20Zm1 17h-2v-2h2v2Zm2.1-7.8-.9.9C13.5 12.9 13 13.5 13 15h-2v-.5c0-1.1.5-2.1 1.2-2.8l1.2-1.3c.4-.4.6-.9.6-1.4a2 2 0 0 0-4 0H8a4 4 0 0 1 8 0c0 .9-.4 1.7-.9 2.2Z"/>',
    key:     '<path d="M12.6 10A6 6 0 1 0 12.6 14H17v4h4v-4h2v-4H12.6ZM7 14a2 2 0 1 1 0-4 2 2 0 0 1 0 4Z"/>'
  };
  var BTN_ICONS = {
    ok:     '<path d="M9 16.2 4.8 12l-1.4 1.4L9 19 21 7l-1.4-1.4L9 16.2Z"/>',
    cancel: '<path d="M19 6.4 17.6 5 12 10.6 6.4 5 5 6.4 10.6 12 5 17.6 6.4 19l5.6-5.6 5.6 5.6 1.4-1.4-5.6-5.6L19 6.4Z"/>',
    danger: '<path d="M6 19a2 2 0 0 0 2 2h8a2 2 0 0 0 2-2V7H6v12ZM19 4h-3.5l-1-1h-5l-1 1H5v2h14V4Z"/>'
  };
  function svg(p) { return '<svg viewBox="0 0 24 24" aria-hidden="true" focusable="false">' + p + '</svg>'; }

  function build() {
    if (dlg) return;
    dlg = document.createElement('dialog');
    dlg.className = 'zd-dialog';
    dlg.setAttribute('aria-labelledby', 'zd-dialog-title');
    dlg.setAttribute('aria-describedby', 'zd-dialog-msg');
    dlg.innerHTML =
      '<form method="dialog" class="zd-dialog-form">' +
        '<div class="zd-dialog-head"><span class="zd-dialog-icon"></span><h2 id="zd-dialog-title"></h2></div>' +
        '<div class="zd-dialog-body">' +
          '<p id="zd-dialog-msg" class="zd-dialog-msg"></p>' +
          '<label class="zd-dialog-field" hidden><span class="zd-dialog-label"></span>' +
            '<input class="zd-dialog-input" autocomplete="off" spellcheck="false"></label>' +
        '</div>' +
        '<div class="zd-dialog-foot">' +
          '<button type="submit" value="ok" class="zd-btn zd-btn-primary zd-dialog-ok"></button>' +
          '<button type="submit" value="cancel" formnovalidate class="zd-btn zd-btn-warning zd-dialog-cancel"></button>' +
        '</div>' +
      '</form>';
    document.body.appendChild(dlg);
    els = {
      icon: dlg.querySelector('.zd-dialog-icon'), title: dlg.querySelector('h2'),
      msg: dlg.querySelector('.zd-dialog-msg'), field: dlg.querySelector('.zd-dialog-field'),
      label: dlg.querySelector('.zd-dialog-label'), input: dlg.querySelector('input'),
      ok: dlg.querySelector('.zd-dialog-ok'), cancel: dlg.querySelector('.zd-dialog-cancel')
    };
  }

  // "Delete "x"? This cannot be undone." → title 'Delete "x"?', body 'This cannot be undone.'
  function split(text) {
    text = String(text == null ? '' : text).trim();
    var m = text.match(/^([^\n]{1,90}?[?:.!])(\s+|$)([\s\S]*)$/);
    if (m && m[3].trim()) return { title: m[1], body: m[3].trim() };
    if (text.length <= 90 && text.indexOf('\n') < 0) return { title: text, body: '' };
    return { title: '', body: text };
  }

  // The confirm button says what will happen
  var ACTIONS = [
    [/\b(permanently delete|delete)\b/i, 'Delete', true],
    [/\bremove\b/i, 'Remove', true],
    [/\bclear\b/i, 'Clear', true],
    [/\bdiscard\b/i, 'Discard changes', true],
    [/\b(replace|overwrite|refresh)\b/i, 'Replace', true],
    [/\bsend\b/i, 'Send', false],
    [/\bapply/i, 'Apply', false]
  ];

  function open(kind, message, value, o) {
    build();
    o = o || {};
    var id = ++seq;
    var parts = split(message);
    var isConfirm = kind === 'confirm', isPrompt = kind === 'prompt', isAlert = kind === 'alert';
    var tone = o.kind;
    if (!tone && isAlert) {
      var t = String(message);
      tone = /^\s*✓/.test(t) ? 'success'
           : /^\s*⚠/.test(t) ? 'warning'
           : /(could not|couldn't|failed|error|denied|unable)/i.test(t) ? 'error' : 'info';
    }
    var act = null;
    if (isConfirm) for (var i = 0; i < ACTIONS.length; i++) if (ACTIONS[i][0].test(parts.title || message)) { act = ACTIONS[i]; break; }
    var danger = o.danger != null ? o.danger : !!(act && act[2]);

    var defaultTitle = isPrompt ? (o.password ? 'Password required' : 'Please enter a value')
                     : isConfirm ? 'Please confirm'
                     : ({ error: 'Something went wrong', warning: 'Please check', success: 'Done', info: 'Notice' })[tone];
    var title = o.title || (isPrompt ? defaultTitle : (parts.title || defaultTitle)).replace(/^\s*[✓⚠]\s*/, '');
    var body  = o.title ? String(message) : (isPrompt ? '' : parts.body);

    els.title.textContent = title;
    els.msg.textContent = body;
    els.msg.hidden = !body;
    els.icon.className = 'zd-dialog-icon zd-tone-' + (isPrompt ? 'info' : isConfirm ? (danger ? 'danger' : 'info') : tone);
    els.icon.innerHTML = svg(ICONS[isPrompt ? (o.password ? 'key' : 'info') : isConfirm ? (danger ? 'warning' : 'confirm') : tone]);

    els.field.hidden = !isPrompt;
    els.label.textContent = isPrompt ? String(message).trim() : '';
    els.input.type = o.password ? 'password' : 'text';
    els.input.value = isPrompt && value != null ? String(value) : '';

    var okText = o.ok || (isAlert ? 'OK' : isPrompt ? 'Continue' : (act ? act[1] : 'Continue'));
    els.ok.className = 'zd-btn zd-dialog-ok ' + (danger ? 'zd-btn-danger' : 'zd-btn-primary');
    els.ok.innerHTML = svg(danger ? BTN_ICONS.danger : BTN_ICONS.ok) + '<span></span>';
    els.ok.lastChild.textContent = okText;
    els.cancel.hidden = isAlert;
    els.cancel.innerHTML = svg(BTN_ICONS.cancel) + '<span></span>';
    els.cancel.lastChild.textContent = o.cancel || 'Cancel';
    dlg.className = 'zd-dialog zd-dialog-' + kind;

    return new Promise(function (resolve) {
      dlg.returnValue = '';
      function done() {
        dlg.removeEventListener('close', done);
        if (id !== seq) return;
        var ok = dlg.returnValue === 'ok';
        resolve(isConfirm ? ok : isPrompt ? (ok ? els.input.value : null) : undefined);
      }
      dlg.addEventListener('close', done);
      dlg.showModal();
      // Destructive actions start on Cancel, so Enter never deletes by accident
      (isPrompt ? els.input : (isConfirm && danger) ? els.cancel : els.ok).focus();
      if (isPrompt) els.input.select();
    });
  }

  function enqueue(kind, message, value, o) {
    var p = chain.then(function () { return open(kind, message, value, o); });
    chain = p.catch(function () {});
    return p;
  }

  window.evoAlert   = function (message, o) { return enqueue('alert', message, null, o); };
  window.evoConfirm = function (message, o) { return enqueue('confirm', message, null, o); };
  window.evoPrompt  = function (message, value, o) {
    if (value && typeof value === 'object') { o = value; value = ''; }
    return enqueue('prompt', message, value, o);
  };
})();
