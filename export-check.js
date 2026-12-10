/* ════════════════════════════════════════════════════════════════════════════
   EXPORT CHECK — pre-export validation for the Theme Builder
   ────────────────────────────────────────────────────────────────────────────
   Pure engine: rules, runner and result structure. It knows nothing about the
   editor's globals or the DOM of the page — theme-builder.html builds a plain
   MODEL of what is about to be exported and hands it to ExportCheck.run().
   That keeps every rule testable on its own (see tests/export-check.test.html).

   Nothing here writes to the model. Rules only read objects, layers and assets;
   the only thing produced is a list of issues plus the PNGs rendered on the way
   (so the export can reuse them instead of rendering the same screens twice).

   MODEL (built by the page):
     {
       canvasW, canvasH,                 // 1080 × 1920
       languages: ['EN', …],             // the enabled languages = export scope
       steps: [{ id, name }],            // the 13 screens, in flow order
       screens: [{
         lang, stepIdx, stepId, stepName,
         included,                       // false → not written to the ZIP (manifest: file null)
         layers: [{ id, name, visible, opacity, objects: [...] }]
       }],
       assets: { id: { src, name, img } },
       zipAvailable: bool,
       env: {
         renderScreen(screen) → canvas   // the exact renderer the ZIP uses
         textLines(o) → string[]         // the editor's own line wrapping
         textFont(o) → css font          // the editor's own font string
         knownFonts: ['Arial', …],       // the editor's font menu
         fontStack(name) → css stack,
         objName(o), objKind(o)          // display name / kind label
       }
     }

   LIMITS (what is deliberately NOT checked, because the editor can't tell):
     • Rotation / scale: the editor has none — x/y/w/h are the final geometry.
     • "Background only" is reported only for a single solid colour. A gradient
       or painted background is one raster, indistinguishable from artwork.
     • Pencil/shape strokes are pixels in a 1080×1920 layer, so they can never
       be outside the canvas and are not bounds-checked.
     • Text inside a text box cannot be clipped (the box height follows the
       content); only a too-long single word and the screen edge can cut it.
     • Button labels are never clipped either — the canvas squeezes them —
       so they are measured as a compression ratio, not as "cut".
     • Fonts are system fonts; "installed" is detected by measuring glyphs.
═══════════════════════════════════════════════════════════════════════════ */
(function (global) {
  'use strict';

  /* ── CONFIG — every threshold lives here, not in the rules ─────────────── */
  const CONFIG = {
    boundsTolerancePx: 1,              // sub-pixel rounding never counts as "outside"
    imageUpscale: { info: 1.5, warning: 2.0 },   // effective scale vs. the original pixels
    textOverflowTolerancePx: 2,        // a line may exceed its box by this much before it counts
    buttonTextMinScale: 0.9,           // canvas squeezes labels that don't fit; below 90% it is visible, so we warn
    imageLoadTimeoutMs: 5000,          // an image still not decoded after this is "not loaded"
    fontProbe: 'mmmmmmmmmmlli1WWQ@#%',  // glyph mix that differs between almost all fonts
  };

  const SEVERITY_ORDER = { error: 0, warning: 1, info: 2 };

  /* ── RESULT STRUCTURE ──────────────────────────────────────────────────── */
  let _seq = 0;
  // One issue = one finding. Fields mirror ExportValidationIssue from the spec,
  // plus what the modal needs to jump to the problem (stepIdx, layerId).
  function makeIssue(f) {
    return {
      id:          'v' + (++_seq),
      code:        f.code,
      severity:    f.severity,          // 'error' | 'warning' | 'info'
      emphasis:    !!f.emphasis,        // a warning that deserves more attention
      screenId:    f.screen ? f.screen.stepId  : f.screenId,
      stepIdx:     f.screen ? f.screen.stepIdx : f.stepIdx,
      screenName:  f.screen ? f.screen.stepName : f.screenName,
      language:    f.screen ? f.screen.lang    : f.language,
      elementId:   f.element ? f.element.id : undefined,
      elementName: f.elementName,
      layerId:     f.layer ? f.layer.id : undefined,
      message:     f.message,
      details:     f.details,
      fix:         f.fix,
    };
  }

  /* ── HELPERS ───────────────────────────────────────────────────────────── */
  const visibleLayers = screen => screen.layers.filter(l => l.visible !== false && (l.opacity === undefined || l.opacity > 0));
  const isVisibleObj  = o => o.alpha === undefined || o.alpha > 0;

  // Every object that will actually be painted into the PNG, with its layer.
  // Hidden layers and fully transparent objects are not exported, so they are
  // never reported (this is the editor's notion of "not exportable").
  function exportedObjects(screen) {
    const out = [];
    visibleLayers(screen).forEach(l => (l.objects || []).forEach(o => { if (isVisibleObj(o)) out.push({ o, layer: l }); }));
    return out;
  }

  function describe(o, layer, env) {
    const name = env && env.objName ? env.objName(o) : (o.name || o.text || o.kind || 'object');
    const kind = env && env.objKind ? env.objKind(o) : (o.kind || 'object');
    return `${kind} “${String(name).slice(0, 40)}”` + (layer ? ` (layer “${layer.name}”)` : '');
  }

  // Measuring needs a 2D context but never touches the page's canvases
  let _mctx = null;
  function measure(font, text) {
    if (!_mctx) _mctx = document.createElement('canvas').getContext('2d');
    _mctx.font = font;
    return _mctx.measureText(text).width;
  }

  // Axis-aligned box of what the object paints, in document pixels. The editor
  // has no rotation or scale transform — x/y/w/h ARE the final geometry — so
  // the transformed bounds are this box, widened by strokes and text ink.
  function paintedBox(o, env) {
    let x0 = Math.min(o.x, o.x + o.w), x1 = Math.max(o.x, o.x + o.w);
    let y0 = Math.min(o.y, o.y + o.h), y1 = Math.max(o.y, o.y + o.h);
    const kind = o.kind || 'button';
    if (kind === 'rect' && !o.filled) {                 // stroke is centred on the edge
      const hw = Math.max(1, o.lineWidth || 2) / 2;
      x0 -= hw; y0 -= hw; x1 += hw; y1 += hw;
    }
    if (kind === 'button' && o.border) {
      const hw = (o.borderW || 4) / 2;
      x0 -= hw; y0 -= hw; x1 += hw; y1 += hw;
    }
    if (kind === 'button' && o.text && o.fsize > o.h) { // label taller than its button
      const extra = (o.fsize - o.h) / 2;
      y0 -= extra; y1 += extra;
    }
    if (kind === 'text' && env && env.textLines) {
      const ink = textInk(o, env);
      x0 = Math.min(x0, ink.x0); x1 = Math.max(x1, ink.x1);
      y0 = Math.min(y0, ink.y0); y1 = Math.max(y1, ink.y1);
    }
    return { x0, y0, x1, y1 };
  }

  // Where the glyphs of a text object really land, using the editor's own
  // wrapping and the real font metrics (not a character count).
  const TEXT_LH = 1.22;               // fallback; the page passes its own TEXT_LH as env.lineHeight
  function textInk(o, env) {
    const lines = env.textLines(o);
    const font  = env.textFont(o);
    const align = o.align || 'left';
    const ax = align === 'center' ? o.x + o.w / 2 : align === 'right' ? o.x + o.w : o.x;
    let x0 = Infinity, x1 = -Infinity, widest = 0;
    lines.forEach(ln => {
      const w = ln ? measure(font, ln) : 0;
      widest = Math.max(widest, w);
      const lx = align === 'center' ? ax - w / 2 : align === 'right' ? ax - w : ax;
      x0 = Math.min(x0, lx); x1 = Math.max(x1, lx + w);
    });
    if (!isFinite(x0)) { x0 = o.x; x1 = o.x; }
    return { x0, x1, y0: o.y, y1: o.y + lines.length * o.fsize * (env.lineHeight || TEXT_LH), lines, widest };
  }

  function sidesText(ov) {
    const parts = [];
    if (ov.left)   parts.push(`left edge by ${ov.left} px`);
    if (ov.right)  parts.push(`right edge by ${ov.right} px`);
    if (ov.top)    parts.push(`top edge by ${ov.top} px`);
    if (ov.bottom) parts.push(`bottom edge by ${ov.bottom} px`);
    return parts.length > 1 ? parts.slice(0, -1).join(', ') + ' and the ' + parts[parts.length - 1] : parts[0];
  }

  /* ── RULE: output dimensions ───────────────────────────────────────────── */
  // `out` is what the renderer actually produced: the canvas size and the size
  // written in the PNG header. The editor zoom never reaches either.
  function validateOutputDimensions(screen, model, out) {
    const W = model.canvasW, H = model.canvasH, issues = [];
    if (out.canvasW !== W || out.canvasH !== H) {
      issues.push(makeIssue({ code: 'OUTPUT_SIZE', severity: 'error', screen,
        message: `The rendered screen is ${out.canvasW} × ${out.canvasH} px instead of ${W} × ${H} px.`,
        fix: 'This is an internal rendering problem — reload the editor and try again.' }));
    } else if (out.pngW !== W || out.pngH !== H) {
      issues.push(makeIssue({ code: 'OUTPUT_SIZE', severity: 'error', screen,
        message: `The PNG file is ${out.pngW} × ${out.pngH} px instead of ${W} × ${H} px.`,
        fix: 'This is an internal rendering problem — reload the editor and try again.' }));
    }
    return issues;
  }

  /* ── RULE: screen content ──────────────────────────────────────────────── */
  // `rendered` is the canvas the PNG was made from (optional; without it only
  // the data-based check runs).
  function validateScreenContent(screen, model, rendered) {
    if (!screen.included) {
      return [makeIssue({ code: 'SCREEN_EMPTY', severity: 'warning', screen,
        message: 'This screen has no content and will not be included in the ZIP.',
        details: 'The manifest lists it with no file. The kiosk keeps its own image for this screen.',
        fix: 'Draw on the screen or apply a theme — or ignore this if the screen is not used.' })];
    }
    if (exportedObjects(screen).length || !rendered) return [];
    const colour = uniformColour(rendered);
    if (!colour) return [];               // raster artwork, not a plain background
    if (colour === '#000000') {
      return [makeIssue({ code: 'SCREEN_BLANK', severity: 'warning', screen,
        message: 'This screen exports as a plain black image — nothing visible has been drawn on it.',
        details: 'Black is the colour of an untouched screen, so this is often unintended. Hidden layers are not exported.',
        fix: 'Check that the right layers are visible, or ignore this if a black screen is intended.' })];
    }
    return [makeIssue({ code: 'SCREEN_BACKGROUND_ONLY', severity: 'info', screen,
      message: `Only a solid background (${colour}) — no text, buttons or images.`,
      fix: 'Nothing to fix if this is intended.' })];
  }

  // Hex colour when every pixel is identical, else null. Reads the canvas once.
  function uniformColour(cv) {
    const c = cv.getContext('2d', { willReadFrequently: true });
    const d = c.getImageData(0, 0, cv.width, cv.height).data;
    const px = new Uint32Array(d.buffer);
    const first = px[0];
    for (let i = 1; i < px.length; i++) if (px[i] !== first) return null;
    return '#' + [d[0], d[1], d[2]].map(v => v.toString(16).padStart(2, '0')).join('');
  }

  /* ── RULE: elements outside the canvas ─────────────────────────────────── */
  function validateScreenBounds(screen, model) {
    const W = model.canvasW, H = model.canvasH, tol = CONFIG.boundsTolerancePx, env = model.env;
    const issues = [];
    exportedObjects(screen).forEach(({ o, layer }) => {
      const b = paintedBox(o, env);
      if (b.x1 - b.x0 <= 0 || b.y1 - b.y0 <= 0) return;
      const who = describe(o, layer, env);
      const isText = o.kind === 'text';
      if (b.x1 <= tol || b.x0 >= W - tol || b.y1 <= tol || b.y0 >= H - tol) {
        issues.push(makeIssue({ code: 'OUT_OF_BOUNDS_FULL', severity: 'warning', emphasis: true, screen, element: o, layer,
          elementName: env.objName ? env.objName(o) : undefined,
          message: `${cap(who)} is completely outside the screen and will not appear in the PNG.`,
          details: `Its box runs from (${Math.round(b.x0)}, ${Math.round(b.y0)}) to (${Math.round(b.x1)}, ${Math.round(b.y1)}); the screen is ${W} × ${H}.`,
          fix: 'Move it back onto the screen, delete it, or hide its layer if it is not needed.' }));
        return;
      }
      const ov = {
        left:   b.x0 < -tol    ? Math.round(-b.x0)    : 0,
        right:  b.x1 > W + tol ? Math.round(b.x1 - W) : 0,
        top:    b.y0 < -tol    ? Math.round(-b.y0)    : 0,
        bottom: b.y1 > H + tol ? Math.round(b.y1 - H) : 0,
      };
      if (!ov.left && !ov.right && !ov.top && !ov.bottom) return;
      issues.push(makeIssue({ code: isText ? 'TEXT_CUT_BY_CANVAS' : 'OUT_OF_BOUNDS_PARTIAL', severity: 'warning', screen, element: o, layer,
        elementName: env.objName ? env.objName(o) : undefined,
        message: `${cap(who)} goes past the ${sidesText(ov)}` + (isText ? ' — its text will be cut off.' : '.'),
        details: 'The part outside the 1080 × 1920 screen is cropped from the PNG.',
        fix: 'Move or resize it inside the screen — or ignore this if the crop is intentional.' }));
    });
    return issues;
  }

  /* ── RULE: image resolution ────────────────────────────────────────────── */
  function isVectorAsset(a) {
    return /^data:image\/svg\+xml/i.test(a.src || '') || /\.svg$/i.test(a.name || '');
  }
  function validateImageResolution(screen, model) {
    const issues = [], env = model.env, th = CONFIG.imageUpscale;
    exportedObjects(screen).forEach(({ o, layer }) => {
      if (o.kind !== 'image') return;
      const a = model.assets[o.asset];
      if (!a || !a.img || !a.img.naturalWidth) return;        // reported by the resource rule
      if (isVectorAsset(a)) return;                           // vectors scale without loss
      const nw = a.img.naturalWidth, nh = a.img.naturalHeight;
      const scale = Math.max(Math.abs(o.w) / nw, Math.abs(o.h) / nh);
      if (scale <= th.info) return;
      const pct = Math.round(scale * 100);
      const warn = scale > th.warning;
      issues.push(makeIssue({ code: warn ? 'IMAGE_UPSCALED' : 'IMAGE_UPSCALED_MINOR', severity: warn ? 'warning' : 'info',
        screen, element: o, layer, elementName: env.objName ? env.objName(o) : undefined,
        message: `${cap(describe(o, layer, env))} is enlarged to ${pct}% of its original size` +
                 (warn ? ' and will probably look blurry.' : ' and may look slightly soft.'),
        details: `Original ${nw} × ${nh} px, drawn at ${Math.round(Math.abs(o.w))} × ${Math.round(Math.abs(o.h))} px.`,
        fix: `Use an image of at least ${Math.round(Math.abs(o.w))} × ${Math.round(Math.abs(o.h))} px (Replace image) or make it smaller.` }));
    });
    return issues;
  }

  /* ── RULE: text overflow ───────────────────────────────────────────────── */
  // Text objects wrap at the box width, so the only way a line can leave its
  // box is a single word wider than the box. Button/label text is drawn with a
  // maxWidth, which the canvas honours by squeezing the glyphs horizontally —
  // never by clipping — so that is measured as a compression ratio instead.
  // Text cut off by the screen edge is the bounds rule's job (TEXT_CUT_BY_CANVAS).
  function validateTextOverflow(screen, model) {
    const issues = [], env = model.env;
    exportedObjects(screen).forEach(({ o, layer }) => {
      const kind = o.kind || 'button';
      if (kind === 'text' && o.text && env.textLines) {
        const ink = textInk(o, env);
        const over = Math.round(ink.widest - o.w);
        if (over > CONFIG.textOverflowTolerancePx) {
          issues.push(makeIssue({ code: 'TEXT_OVERFLOW_BOX', severity: 'warning', screen, element: o, layer,
            elementName: env.objName ? env.objName(o) : undefined,
            message: `${cap(describe(o, layer, env))} has a word wider than its text box (by ${over} px), so it spills out of the box.`,
            details: 'Lines only break at spaces; a single long word cannot wrap.',
            fix: 'Widen the text box, lower the font size or shorten the word.' }));
        }
      }
      if (kind === 'button' && o.text) {
        const avail = (o.align === 'left' || o.align === 'right') ? o.w : o.w - 30;   // mirrors drawButtonObj
        const font  = `${o.fweight} ${o.fsize}px Arial`;
        const need  = measure(font, o.text);
        const ratio = avail > 0 ? avail / need : 0;
        if (ratio < CONFIG.buttonTextMinScale) {
          issues.push(makeIssue({ code: 'BUTTON_TEXT_SQUEEZED', severity: 'warning', screen, element: o, layer,
            elementName: env.objName ? env.objName(o) : undefined,
            message: `The text of ${describe(o, layer, env)} does not fit and is squeezed to ${Math.max(0, Math.round(ratio * 100))}% of its normal width.`,
            details: `Needs ${Math.round(need)} px, has ${Math.round(Math.max(0, avail))} px.`,
            fix: 'Make the button wider, lower the font size or shorten the text.' }));
        }
        if (o.fsize > o.h) {
          issues.push(makeIssue({ code: 'BUTTON_TEXT_TALLER', severity: 'warning', screen, element: o, layer,
            elementName: env.objName ? env.objName(o) : undefined,
            message: `The text of ${describe(o, layer, env)} (${o.fsize} px) is taller than the button (${Math.round(o.h)} px).`,
            fix: 'Make the button taller or lower the font size.' }));
        }
      }
    });
    return issues;
  }

  /* ── RULE: resources (images + fonts) ──────────────────────────────────── */
  // Async: an image that is still decoding gets a chance to finish.
  const _fontCache = {};
  function fontInstalled(name) {
    if (name in _fontCache) return _fontCache[name];
    const p = CONFIG.fontProbe;
    const ok = ['monospace', 'serif', 'sans-serif'].some(base =>
      measure(`72px ${base}`, p) !== measure(`72px "${name}", ${base}`, p));
    return (_fontCache[name] = ok);
  }

  function waitImage(img) {
    if (img.complete) return Promise.resolve(img.naturalWidth > 0 ? 'ok' : 'invalid');
    return Promise.race([
      img.decode().then(() => img.naturalWidth > 0 ? 'ok' : 'invalid', () => 'invalid'),
      new Promise(res => setTimeout(() => res('timeout'), CONFIG.imageLoadTimeoutMs)),
    ]);
  }

  async function validateExportResources(model, screens) {
    const issues = [], env = model.env, status = {};
    const fontsSeen = {};                  // lang/step/font → first element, count
    for (const screen of screens) {
      if (!screen.included) continue;
      for (const { o, layer } of exportedObjects(screen)) {
        const kind = o.kind || 'button';
        if (kind === 'image') {
          const a = model.assets[o.asset];
          const who = cap(describe(o, layer, env));
          if (!a || !a.img) {
            issues.push(makeIssue({ code: 'IMAGE_MISSING', severity: 'error', screen, element: o, layer,
              elementName: env.objName ? env.objName(o) : undefined,
              message: `${who} points to an image file that is not available.`,
              details: 'The PNG would be generated without it.',
              fix: 'Select it and use Replace image, or delete it.' }));
            continue;
          }
          const st = status[o.asset] || (status[o.asset] = await waitImage(a.img));
          if (st !== 'ok') {
            issues.push(makeIssue({ code: st === 'timeout' ? 'IMAGE_NOT_LOADED' : 'IMAGE_INVALID', severity: 'error', screen, element: o, layer,
              elementName: env.objName ? env.objName(o) : undefined,
              message: st === 'timeout' ? `${who} has not finished loading.` : `${who} is not a valid image file and cannot be drawn.`,
              details: 'The PNG would be generated without it.',
              fix: st === 'timeout' ? 'Wait a moment and choose Check again.' : 'Select it and use Replace image with a PNG, JPG or SVG file.' }));
          }
        }
        const fontName = kind === 'text' ? (o.font || 'Arial') : (kind === 'button' && o.text ? 'Arial' : null);
        if (!fontName) continue;
        const key = screen.lang + '/' + screen.stepId + '/' + fontName;
        if (fontsSeen[key]) { fontsSeen[key].count++; continue; }
        const known = kind !== 'text' || (env.knownFonts || []).includes(fontName);
        const installed = known && fontInstalled(fontName);
        if (known && installed) { fontsSeen[key] = { count: 1, ok: true }; continue; }
        fontsSeen[key] = { count: 1, ok: false, issue: makeIssue({
          code: known ? 'FONT_FALLBACK' : 'FONT_UNKNOWN', severity: 'warning', screen, element: o, layer,
          elementName: env.objName ? env.objName(o) : undefined,
          message: known ? `The font “${fontName}” is not installed on this computer, so a fallback font will be used.`
                         : `The font “${fontName}” is not one the editor knows; it will be drawn in Arial.`,
          details: `Fallback stack: ${env.fontStack ? env.fontStack(fontName) : 'sans-serif'}. Sizes and line breaks may differ from what you expect.`,
          fix: 'Select the text and choose a font from the list that is installed here.' }) };
      }
    }
    Object.values(fontsSeen).forEach(f => {
      if (f.ok) return;
      if (f.count > 1) f.issue.message += ` (${f.count} elements on this screen)`;
      issues.push(f.issue);
    });
    if (!model.zipAvailable) {
      issues.push(makeIssue({ code: 'ZIP_LIBRARY_MISSING', severity: 'error',
        message: 'The ZIP library (JSZip) did not load, so the ZIP cannot be created.',
        details: 'It is loaded from cdnjs.cloudflare.com when the page opens.',
        fix: 'Check the internet connection and reload the page — your work is saved in this browser.' }));
    }
    return issues;
  }

  /* ── RULE: export files integrity ──────────────────────────────────────── */
  // The file names are the existing convention (sacoa-theme/<LANG>/<stepId>.png)
  // and are only CHECKED here, never changed.
  const FILE_RE = /^[A-Z]{2}\/[a-z0-9]+(?:-[a-z0-9]+)*\.png$/;
  function exportFileName(screen) { return `${screen.lang}/${screen.stepId}.png`; }

  function validateExportFiles(model, outputs) {
    const issues = [], seen = {};
    if (!model.languages.length) {
      issues.push(makeIssue({ code: 'NO_LANGUAGE', severity: 'error',
        message: 'No language is enabled for the export.', fix: 'Enable at least one language under Languages.' }));
    }
    const ids = model.steps.map(s => s.id);
    if (new Set(ids).size !== ids.length) {
      issues.push(makeIssue({ code: 'SCREEN_ID_CONFLICT', severity: 'error',
        message: 'Two screens share the same id, so their PNG files would overwrite each other.' }));
    }
    const included = model.screens.filter(s => s.included);
    if (!included.length) {
      issues.push(makeIssue({ code: 'NOTHING_TO_EXPORT', severity: 'error',
        message: 'No screens have been created yet — the ZIP would contain no images.',
        fix: 'Draw on at least one screen or apply a theme.' }));
    }
    included.forEach(screen => {
      const name = exportFileName(screen);
      if (!FILE_RE.test(name)) {
        issues.push(makeIssue({ code: 'FILE_NAME_INVALID', severity: 'error', screen,
          message: `The file name “${name}” does not follow the export convention.` }));
      }
      if (seen[name]) {
        issues.push(makeIssue({ code: 'FILE_NAME_CONFLICT', severity: 'error', screen,
          message: `Two screens would be written to the same file “${name}”.` }));
      }
      seen[name] = true;
      const out = outputs[screen.lang + '/' + screen.stepId];
      if (out && !out.error && !(out.blob && out.blob.size > 0)) {
        issues.push(makeIssue({ code: 'PNG_MISSING', severity: 'error', screen,
          message: `The PNG for this screen was not produced (${name}).`,
          fix: 'Choose Check again. If it persists, reload the editor.' }));
      }
    });
    return issues;
  }

  /* ── PNG helpers ───────────────────────────────────────────────────────── */
  // toDataURL, not toBlob: it is the encoder the ZIP export has always used (so
  // the bytes are identical), and toBlob was measured ~15× slower here (≈1 s vs
  // 67 ms per 1080×1920 screen) because Chrome schedules its encode in idle time.
  async function canvasToPng(cv) {
    const url = cv.toDataURL('image/png');
    const comma = url.indexOf(',');
    if (!/^data:image\/png;base64,/.test(url) || comma < 0 || url.length - comma < 10) {
      throw new Error('The browser returned no PNG data');
    }
    const bin = atob(url.slice(comma + 1)), u8 = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i++) u8[i] = bin.charCodeAt(i);
    return new Blob([u8], { type: 'image/png' });
  }
  // Width/height straight from the PNG header (IHDR), i.e. the real file size.
  async function readPngSize(blob) {
    const buf = new DataView(await blob.slice(0, 24).arrayBuffer());
    const sig = [137, 80, 78, 71, 13, 10, 26, 10];
    if (buf.byteLength < 24 || sig.some((v, i) => buf.getUint8(i) !== v)) throw new Error('Not a PNG file');
    return { w: buf.getUint32(16), h: buf.getUint32(20) };
  }

  // Several unused screens in one language become ONE warning that names them
  // all (13 identical cards would bury the issues that matter). "Go to screen"
  // then opens the first of them.
  function groupEmptyScreens(issues) {
    const byLang = {};
    issues.forEach(i => { if (i.code === 'SCREEN_EMPTY') (byLang[i.language] = byLang[i.language] || []).push(i); });
    const drop = new Set(), add = [];
    Object.values(byLang).forEach(list => {
      if (list.length < 2) return;
      list.forEach(i => drop.add(i));
      const first = list[0];
      add.push(makeIssue({ code: 'SCREEN_EMPTY', severity: 'warning', language: first.language,
        stepIdx: first.stepIdx, screenId: first.screenId, screenName: first.screenName,
        message: `${list.length} screens have no content and will not be included in the ZIP.`,
        details: list.map(i => `${i.stepIdx + 1}. ${i.screenName}`).join(' · '),
        fix: 'Draw on these screens or apply a theme — or ignore this if they are not used. The kiosk keeps its own images for them.' }));
    });
    return issues.filter(i => !drop.has(i)).concat(add);
  }

  /* ── RUNNER ────────────────────────────────────────────────────────────── */
  const nextTick = () => new Promise(r => setTimeout(r, 0));
  function cap(s) { return s ? s.charAt(0).toUpperCase() + s.slice(1) : s; }

  // Runs every rule over the model. Never throws for a problem in the PROJECT
  // (those become issues); a crash in the checker itself is returned as
  // report.failure so the page can tell the two apart.
  async function run(model, opts) {
    opts = opts || {};
    const progress  = opts.onProgress  || (() => {});
    const cancelled = opts.isCancelled || (() => false);
    const t0 = performance.now();
    const report = { issues: [], outputs: {}, stats: { screens: model.screens.length, included: 0, rendered: 0, verified: 0 },
                     languages: model.languages.slice(), cancelled: false, failure: null };
    try {
      progress({ phase: 'resources', done: 0, total: model.screens.length });
      report.issues.push(...await validateExportResources(model, model.screens));

      let done = 0;
      for (const screen of model.screens) {
        if (cancelled()) { report.cancelled = true; return report; }
        progress({ phase: 'screens', done, total: model.screens.length, screen });
        if (screen.included) {
          report.stats.included++;
          let rendered = null;
          const key = screen.lang + '/' + screen.stepId;
          try {
            rendered = model.env.renderScreen(screen);
            const blob = await canvasToPng(rendered);
            const size = await readPngSize(blob);
            report.outputs[key] = { blob, w: size.w, h: size.h };
            report.stats.rendered++;
            const dim = validateOutputDimensions(screen, model,
              { canvasW: rendered.width, canvasH: rendered.height, pngW: size.w, pngH: size.h });
            report.issues.push(...dim);
            if (!dim.length) report.stats.verified++;
          } catch (err) {
            report.outputs[key] = { error: err };
            report.issues.push(makeIssue({ code: 'RENDER_FAILED', severity: 'error', screen,
              message: 'This screen could not be rendered to a PNG.',
              details: String(err && err.message || err),
              fix: 'Choose Check again. If it persists, reload the editor — your work is saved.' }));
          }
          report.issues.push(...validateScreenContent(screen, model, rendered));
          report.issues.push(...validateScreenBounds(screen, model));
          report.issues.push(...validateImageResolution(screen, model));
          report.issues.push(...validateTextOverflow(screen, model));
        } else {
          report.issues.push(...validateScreenContent(screen, model, null));
        }
        done++;
        await nextTick();                // keep the page (and the progress bar) responsive
      }
      report.issues.push(...validateExportFiles(model, report.outputs));
      report.issues = groupEmptyScreens(report.issues);
    } catch (err) {
      report.failure = err;
    }
    report.issues.sort((a, b) =>
      (SEVERITY_ORDER[a.severity] - SEVERITY_ORDER[b.severity]) ||
      ((b.emphasis ? 1 : 0) - (a.emphasis ? 1 : 0)) ||
      (model.languages.indexOf(a.language) - model.languages.indexOf(b.language)) ||
      ((a.stepIdx ?? -1) - (b.stepIdx ?? -1)));
    report.counts = {
      error:   report.issues.filter(i => i.severity === 'error').length,
      warning: report.issues.filter(i => i.severity === 'warning').length,
      info:    report.issues.filter(i => i.severity === 'info').length,
    };
    report.durationMs = Math.round(performance.now() - t0);
    return report;
  }

  global.ExportCheck = {
    CONFIG, run, makeIssue,
    validateOutputDimensions, validateScreenContent, validateScreenBounds,
    validateImageResolution, validateTextOverflow, validateExportResources, validateExportFiles,
    // exposed for tests / the page
    paintedBox, textInk, uniformColour, readPngSize, canvasToPng, fontInstalled, exportFileName, exportedObjects,
  };
})(window);
