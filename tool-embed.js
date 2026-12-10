/* Tool pages opened inside the dashboard's tool window (page.html?embed=1).
   - Links back to the menu (dashboard.html) close the window instead of loading the
     dashboard inside it.
   - Tells the dashboard once the page has loaded, so the window shows a finished page.
   On its own (not in a frame, or without ?embed) this file does nothing. */
(function () {
  var embedded = window.parent !== window && /[?&]embed(=|&|$)/.test(location.search);
  if (!embedded) return;
  document.documentElement.classList.add('evo-embedded');
  function close() { parent.postMessage({ type: 'evo-tool-close' }, location.origin); }
  document.addEventListener('click', function (e) {
    var a = e.target.closest && e.target.closest('a[href]');
    if (!a) return;
    var href = a.getAttribute('href');
    if (href === 'dashboard.html' || /\/dashboard\.html$/.test(href)) { e.preventDefault(); close(); }
  }, true);
  window.addEventListener('load', function () {
    parent.postMessage({ type: 'evo-tool-ready' }, location.origin);
  });
})();
