'use strict';

// ── EVO ASSIST — Page handoff ─────────────────────────────────────────────────
// The dashboard collects what a tool needs (a kiosk layout, an .ini + images, a
// folder handle) in a modal, then opens the tool page. Those values cannot ride
// in a URL — Files, Blobs and FileSystemDirectoryHandles only survive through
// IndexedDB — so they are parked here under a key and the tool page takes them
// once on load. take() deletes the entry, so nothing lingers after it is used.
// ─────────────────────────────────────────────────────────────────────────────

window.EvoHandoff = (function () {
  var DB = 'evo-handoff', STORE = 'h';

  function open() {
    return new Promise(function (resolve, reject) {
      var req = indexedDB.open(DB, 1);
      req.onupgradeneeded = function () { req.result.createObjectStore(STORE); };
      req.onsuccess = function () { resolve(req.result); };
      req.onerror = function () { reject(req.error); };
    });
  }

  function run(mode, fn) {
    return open().then(function (db) {
      return new Promise(function (resolve, reject) {
        var tx = db.transaction(STORE, mode);
        var out = fn(tx.objectStore(STORE));
        tx.oncomplete = function () { db.close(); resolve(out && out.result); };
        tx.onerror = function () { db.close(); reject(tx.error); };
      });
    });
  }

  return {
    put: function (key, value) {
      return run('readwrite', function (s) { s.put({ value: value, ts: Date.now() }, key); });
    },
    // Returns the value (or null) and removes it. Entries older than 10 minutes
    // are treated as stale and ignored.
    take: function (key) {
      return run('readwrite', function (s) {
        var req = s.get(key);
        req.onsuccess = function () { s.delete(key); };
        return req;
      }).then(function (rec) {
        if (!rec || Date.now() - rec.ts > 10 * 60 * 1000) return null;
        return rec.value;
      }).catch(function () { return null; });
    }
  };
})();
