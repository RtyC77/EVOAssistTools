'use strict';

/* ════════════════════════════════════════════════════════════════════════════
   EVO ASSIST — shared UX layer
   ────────────────────────────────────────────────────────────────────────────
   Two jobs, both additive:

   1. RESPONSIVENESS. The editors were fixed-width desktop layouts — below
      roughly 900px the side panels squeezed the work area until it was
      unusable. Each panel is tagged as a drawer and gets a toggle in that
      page's top bar; the CSS in theme.css decides when drawer behaviour
      actually kicks in, so desktop is untouched.

   2. ENTRANCE MOTION. Applies the stagger/fade utilities to the lists and
      grids that are built at load time.

   Everything here is defensive: if a selector is missing the feature is
   skipped rather than throwing, so a page can be restructured without
   breaking this file.
   ════════════════════════════════════════════════════════════════════════════ */

(function () {

  // Per-page layout map. Panels are given in the order the buttons should
  // appear. `side` picks which edge the drawer slides in from.
  var LAYOUTS = {
    'backend-editor.html': {
      bar: '#topbar',
      panels: [
        { sel: '#left-panel',  side: 'left',  icon: '🗂', label: 'Companies' },
        { sel: '#right-panel', side: 'right', icon: '⚙', label: 'Sections' }
      ]
    },
    'editor.html': {
      bar: '#header',
      panels: [
        { sel: '#sidebar',    side: 'left',  icon: '🗂', label: 'Screens' },
        { sel: '#prop-panel', side: 'right', icon: '⚙', label: 'Properties' }
      ]
    },
    'services-editor.html': {
      bar: '#topbar',
      panels: [
        { sel: '#sidebar', side: 'left', icon: '🗂', label: 'Files' }
      ]
    },
    'theme-builder.html': {
      bar: '#header',
      panels: [
        { sel: '#toolbar',     side: 'left',  icon: '🧰', label: 'Tools' },
        { sel: '#right-panel', side: 'right', icon: '⚙', label: 'Options' }
      ]
    }
  };

  function pageKey() {
    var p = location.pathname.split('/').pop();
    return p || 'index.html';
  }

  var openPanels = [];
  var backdrop   = null;

  function closeAll() {
    openPanels.forEach(function (el) { el.classList.remove('evo-drawer-open'); });
    openPanels = [];
    if (backdrop) { backdrop.remove(); backdrop = null; }
    document.querySelectorAll('.evo-drawer-btn[aria-expanded="true"]')
      .forEach(function (b) { b.setAttribute('aria-expanded', 'false'); });
  }

  function ensureBackdrop() {
    if (backdrop) return;
    backdrop = document.createElement('div');
    backdrop.className = 'evo-drawer-backdrop';
    backdrop.addEventListener('click', closeAll);
    document.body.appendChild(backdrop);
  }

  function toggle(panel, btn) {
    var isOpen = panel.classList.contains('evo-drawer-open');
    closeAll();                       // only one drawer at a time on a phone
    if (isOpen) return;
    panel.classList.add('evo-drawer-open');
    openPanels.push(panel);
    btn.setAttribute('aria-expanded', 'true');
    ensureBackdrop();
  }

  function setupDrawers() {
    var cfg = LAYOUTS[pageKey()];
    if (!cfg) return;

    var bar = document.querySelector(cfg.bar);
    if (!bar) return;

    // The drawer sits below the page's own top bar, whatever height that is
    var h = Math.round(bar.getBoundingClientRect().height) || 52;
    document.documentElement.style.setProperty('--drawer-top', h + 'px');

    var made = 0;
    cfg.panels.forEach(function (p) {
      var panel = document.querySelector(p.sel);
      if (!panel) return;

      panel.classList.add('evo-drawer');
      if (p.side === 'right') panel.classList.add('evo-drawer-right');

      var btn = document.createElement('button');
      btn.type = 'button';
      btn.className = 'evo-drawer-btn';
      btn.innerHTML = p.icon;
      btn.title = 'Show ' + p.label;
      btn.setAttribute('aria-label', 'Show ' + p.label);
      btn.setAttribute('aria-expanded', 'false');
      btn.addEventListener('click', function (e) {
        e.stopPropagation();
        toggle(panel, btn);
      });

      // Left-edge panels get their button at the start of the bar, right-edge
      // ones at the end, so the control sits on the side it opens from.
      if (p.side === 'left') bar.insertBefore(btn, bar.firstChild);
      else bar.appendChild(btn);
      made++;
    });

    if (!made) return;

    document.addEventListener('keydown', function (e) {
      if (e.key === 'Escape' && openPanels.length) closeAll();
    });
    // Coming back to a wide viewport must not leave a drawer latched open
    window.addEventListener('resize', function () {
      if (window.innerWidth > 900 && openPanels.length) closeAll();
    });
  }

  /* ── Entrance motion ──────────────────────────────────────────────────── */
  function setupMotion() {
    var key = pageKey();

    if (key === 'dashboard.html') {
      document.querySelectorAll('.tools-grid').forEach(function (g) {
        g.classList.add('evo-stagger');
      });
      var hdr = document.querySelector('header');
      if (hdr) hdr.classList.add('evo-in-fade');
    }

    if (key === 'index.html' || key === '') {
      document.querySelectorAll('.card').forEach(function (c) {
        c.classList.add('evo-pop');
      });
      var logo = document.querySelector('.logo');
      if (logo) logo.classList.add('evo-in');
    }
  }

  function init() {
    try { setupDrawers(); } catch (e) { /* layout changed — skip, never block the page */ }
    try { setupMotion();  } catch (e) { }
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', init);
  } else {
    init();
  }
})();

/* ════════════════════════════════════════════════════════════════════════════
   BACKGROUND PARTICLES
   Same effect as the Sacoa Central home: small glowing dots that rise through
   the full viewport height and fade out. The layer sits behind all content
   (z-index -1), so it shows wherever a page leaves its background exposed
   and never intercepts a click. Skipped for reduced-motion users.
   ════════════════════════════════════════════════════════════════════════════ */
(function () {
  var COUNT = 28;

  function build() {
    if (document.getElementById('evo-particles')) return;
    try {
      if (window.matchMedia('(prefers-reduced-motion: reduce)').matches) return;
    } catch (e) {}
    var layer = document.createElement('div');
    layer.id = 'evo-particles';
    layer.setAttribute('aria-hidden', 'true');
    for (var i = 0; i < COUNT; i++) {
      var p = document.createElement('span');
      p.className = 'evo-particle';
      p.style.left = (Math.random() * 100).toFixed(1) + '%';
      p.style.animationDelay = (-Math.random() * 12).toFixed(2) + 's';
      p.style.animationDuration = (6 + Math.random() * 6).toFixed(2) + 's';
      layer.appendChild(p);
    }
    document.body.insertBefore(layer, document.body.firstChild);
  }

  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', build);
  else build();
})();
