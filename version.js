'use strict';

// ── EVO ASSIST — Version stamp ───────────────────────────────────────────────
// Single source of truth for the version shown in every page's corner badge.
// Bump EVO_VERSION and EVO_BUILD here when you publish a change; no other file
// needs editing. The badge exists so anyone reporting a problem can say which
// build they were on, and so a stale browser cache is obvious at a glance.
//
//   MAJOR — a tool is added or reworked end to end
//   MINOR — a new feature inside an existing tool
//   PATCH — fixes and small adjustments
// ─────────────────────────────────────────────────────────────────────────────

var EVO_VERSION = '2.1.0';
var EVO_BUILD   = '2026-09-04';

(function () {
  // Exposed for scripts and for reading in devtools: document.documentElement.dataset.evoVersion
  window.EVO_VERSION = EVO_VERSION;
  window.EVO_BUILD   = EVO_BUILD;

  function inject() {
    if (document.getElementById('evo-version-badge')) return;
    var el = document.createElement('span');
    el.id = 'evo-version-badge';
    el.textContent = 'v' + EVO_VERSION;
    // pointer-events:none guarantees the badge can never swallow a click on the
    // tools underneath it, whatever the page layout does in that corner.
    el.setAttribute('style', [
      'position:fixed', 'right:8px', 'bottom:6px', 'z-index:2147483000',
      'font-family:ui-monospace,SFMono-Regular,Menlo,Consolas,monospace',
      'font-size:10px', 'line-height:1', 'letter-spacing:0.5px',
      'color:#4a6080', 'opacity:0.75',
      'padding:3px 6px', 'border-radius:5px',
      'background:rgba(10,15,30,0.72)', 'border:1px solid rgba(30,45,69,0.9)',
      'pointer-events:none', 'user-select:none'
    ].join(';'));
    document.body.appendChild(el);
    document.documentElement.setAttribute('data-evo-version', EVO_VERSION);
    document.documentElement.setAttribute('data-evo-build', EVO_BUILD);
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', inject);
  } else {
    inject();
  }
})();
