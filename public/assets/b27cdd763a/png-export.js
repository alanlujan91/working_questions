/* Shared canonical PNG export for Working Macro (briefings, questions, releases, and Data Visualization Lab).
 * Produces a 2x retina social-ready PNG: 1200px wide (or natural/wider when needed),
 * Newsreader display title, Jost subtitle/legend/caption, 1px footer rule,
 * left-aligned source caption (stripping trailing Mike Konczal attribution),
 * and right-aligned "Mike Konczal" mark in Deep Teal Newsreader.
 * Zero external network calls. */
(function (global) {
  "use strict";

  var fontCssCache = {};

  function tok(name, fallback) {
    if (!global.document || !global.getComputedStyle) return fallback;
    var v = global.getComputedStyle(global.document.documentElement).getPropertyValue(name).trim();
    return v || fallback;
  }

  function stripAttribution(caption) {
    return String(caption || "")
      .replace(/(?:^|\s+)(?:Calculations by\s+)?Mike Konczal\.?\s*$/i, "")
      .replace(/\s*[·|]\s*$/, "")
      .trim();
  }

  function embeddedFontCss(fontFamily) {
    var primary = String(fontFamily || tok("--chart-font", "'Jost', Arial, sans-serif")).split(",")[0].replace(/["']/g, "").trim();
    var display = String(tok("--display", "'Newsreader', Georgia, serif")).split(",")[0].replace(/["']/g, "").trim();
    var key = primary + "|" + display;
    if (fontCssCache[key]) return fontCssCache[key];

    var wanted = {};
    if (primary) wanted[primary] = true;
    if (display) wanted[display] = true;

    var jobs = [];
    if (global.document && global.document.styleSheets) {
      Array.prototype.forEach.call(global.document.styleSheets, function (sheet) {
        var rules;
        try { rules = sheet.cssRules; } catch (e) { return; }
        Array.prototype.forEach.call(rules || [], function (r) {
          if (r.type !== 5) return;
          var fam = r.style.getPropertyValue("font-family").replace(/["']/g, "").trim();
          if (!wanted[fam]) return;
          var m = /url\(["']?([^"')]+)["']?\)/.exec(r.style.getPropertyValue("src"));
          if (!m) return;
          var url = new URL(m[1], sheet.href || global.document.baseURI).href;
          var weight = r.style.getPropertyValue("font-weight") || "400";
          jobs.push(
            fetch(url).then(function (res) { return res.blob(); }).then(function (blob) {
              return new Promise(function (ok) {
                var fr = new FileReader();
                fr.onload = function () {
                  ok("@font-face{font-family:'" + fam + "';font-weight:" + weight + ";src:url(" + fr.result + ")}");
                };
                fr.readAsDataURL(blob);
              });
            }).catch(function () { return ""; })
          );
        });
      });
    }
    fontCssCache[key] = Promise.all(jobs).then(function (parts) { return parts.join(""); });
    return fontCssCache[key];
  }

  function inlineSvgStyles(liveSvg, cloneSvg, fallbackFont) {
    if (!liveSvg || !liveSvg.isConnected || !global.getComputedStyle) return;
    var sel = "text, line, path, rect, circle, polyline, polygon";
    var srcNodes = liveSvg.querySelectorAll(sel);
    var dstNodes = cloneSvg.querySelectorAll(sel);
    if (srcNodes.length !== dstNodes.length) return;
    var props = ["fill", "fill-opacity", "stroke", "stroke-width", "stroke-dasharray", "stroke-opacity", "opacity", "font-size", "font-weight", "paint-order", "text-anchor"];
    for (var i = 0; i < srcNodes.length; i++) {
      var src = srcNodes[i], dst = dstNodes[i];
      var st = global.getComputedStyle(src);
      for (var j = 0; j < props.length; j++) {
        var val = st.getPropertyValue(props[j]);
        if (val) dst.style.setProperty(props[j], val);
      }
      if (src.tagName && src.tagName.toLowerCase() === "text") {
        var ff = st.getPropertyValue("font-family");
        dst.style.fontFamily = ff || fallbackFont;
      }
    }
  }

  function wrapLines(ctx, text, maxWidth) {
    var words = String(text || "").split(/\s+/).filter(Boolean);
    var lines = [], cur = "";
    words.forEach(function (wd) {
      var t = cur ? cur + " " + wd : wd;
      if (ctx.measureText(t).width > maxWidth && cur) {
        lines.push(cur);
        cur = wd;
      } else {
        cur = t;
      }
    });
    if (cur) lines.push(cur);
    return lines;
  }

  function parseSvgDims(svgNode, fallbackW, fallbackH) {
    var w = +svgNode.getAttribute("width") || 0;
    var h = +svgNode.getAttribute("height") || 0;
    var vb = (svgNode.getAttribute("viewBox") || "").trim().split(/[\s,]+/).map(Number);
    if (vb.length === 4 && vb[2] > 0 && vb[3] > 0) {
      if (!w) w = vb[2];
      if (!h) h = vb[3];
    }
    if ((!w || !h) && svgNode.getBoundingClientRect) {
      var rc = svgNode.getBoundingClientRect();
      if (!w && rc.width > 0) w = rc.width;
      if (!h && rc.height > 0) h = rc.height;
    }
    return { width: w || fallbackW || 900, height: h || fallbackH || 420 };
  }

  function el(tag, attrs, children) {
    var e = global.document.createElement(tag);
    Object.keys(attrs || {}).forEach(function (k) {
      if (k === "text") e.textContent = attrs[k];
      else if (k === "class") e.className = attrs[k];
      else e.setAttribute(k, attrs[k]);
    });
    (children || []).forEach(function (c) { e.appendChild(c); });
    return e;
  }

  function openTitleDialog(opts) {
    opts = opts || {};
    var doc = global.document;
    var saved = null;
    if (opts.specId) {
      var overrides = doc.getElementById("png-titles");
      if (overrides) {
        try { saved = JSON.parse(overrides.textContent)[opts.specId]; } catch (e) {}
      }
    }
    var defaultTitle = saved || opts.defaultTitle || "";
    var input = el("input", { type: "text" });
    input.value = defaultTitle;
    var cancel = el("button", { type: "button", text: "Cancel" });
    var submit = el("button", { type: "submit", text: "Download PNG" });
    var form = el("form", {}, [
      el("label", { text: "PNG title" }, [input]),
      el("div", { class: "title-actions" }, [cancel, submit])
    ]);
    var dialog = el("dialog", { class: "title-dialog", "aria-label": "Download PNG" }, [form]);
    doc.body.append(dialog);

    if (doc.documentElement.classList.contains("embedded") && opts.triggerBtn && opts.triggerBtn.getBoundingClientRect) {
      var rect = opts.triggerBtn.getBoundingClientRect();
      var viewH = Math.max(global.innerHeight || doc.documentElement.clientHeight || 0, 300);
      var topPx = Math.max(24, Math.min(viewH - 220, Math.round(rect.top - 140)));
      dialog.style.margin = "0 auto";
      dialog.style.top = topPx + "px";
      dialog.style.bottom = "auto";
    }

    dialog.showModal();
    input.focus();
    input.select();
    if (doc.documentElement.classList.contains("embedded") && dialog.scrollIntoView) {
      try { dialog.scrollIntoView({ block: "nearest" }); } catch (e) {}
    }

    cancel.onclick = function () { dialog.close(); };
    dialog.onclose = function () {
      dialog.remove();
      if (opts.triggerBtn && opts.triggerBtn.focus) opts.triggerBtn.focus();
    };
    form.onsubmit = function (event) {
      event.preventDefault();
      var chosen = input.value.trim();
      dialog.close();
      if (typeof opts.onDownload === "function") opts.onDownload(chosen);
    };
  }

  function choosePngTitle(button, spec, download) {
    button._wqPngHandler = { spec: spec, run: download };
    button.addEventListener("click", function () {
      openTitleDialog({
        specId: spec.id,
        defaultTitle: spec.title || spec.png_title || "",
        triggerBtn: button,
        onDownload: function (title) {
          download(Object.assign({}, spec, { title: title }));
        }
      });
    });
  }

  function triggerDownload(blob, filename) {
    var doc = global.document;
    var a = doc.createElement("a");
    var url = URL.createObjectURL(blob);
    a.href = url;
    a.download = filename;
    doc.body.appendChild(a);
    a.click();
    a.remove();
    setTimeout(function () { URL.revokeObjectURL(url); }, 1000);
  }

  function exportPng(opts) {
    opts = opts || {};
    var doc = global.document;
    var container = opts.container || null;
    var article = container && container.closest ? container.closest(".briefing") : null;
    var FONT = tok("--chart-font", "'Jost', Arial, sans-serif");
    var NAVY = tok("--ink", "#16191d");
    var BG = article ? tok("--bg", "#ffffff") : tok("--bg", "#ffffff");
    var MUTED = tok("--muted", "#4e5c5e");
    var RULE = tok("--rule", "#d2dfe0");
    var ACCENT = tok("--accent", "#0f5c66");
    var displayFont = tok("--display", "'Newsreader', Georgia, serif");

    var PAD = 56, TOP = 42, BOT = 32, S = 2;
    var titleFont = "500 38px " + displayFont;
    var titleStep = 44;
    var subFont = "400 17px " + FONT;
    var legFont = "500 15px " + FONT;
    var capFont = "400 13.5px " + FONT;
    var brandFont = "500 16px " + displayFont;

    var initialSvg = opts.svg || null;
    var initialDims = initialSvg ? parseSvgDims(initialSvg, 900, 420) : { width: 900, height: 420 };
    var w = opts.width || (opts.preserveWidth && !opts.buildSvg ? Math.max(1080, initialDims.width + PAD * 2) : 1200);
    var plotW = w - PAD * 2;

    var probe = doc.createElement("canvas").getContext("2d");
    probe.font = titleFont;
    var titleLines = wrapLines(probe, opts.title || "", plotW);
    probe.font = subFont;
    var subLines = wrapLines(probe, opts.subtitle || "", plotW);
    probe.font = brandFont;
    var brandText = "Mike Konczal";
    var brandW = probe.measureText(brandText).width + 28;
    var pngCaption = stripAttribution(opts.caption || "");
    probe.font = capFont;
    var capLines = wrapLines(probe, pngCaption, Math.max(260, plotW - brandW));

    var legendItems = (opts.legend || []).filter(function (q) {
      return q && q.label && !(q.opacity != null && q.opacity < 1);
    });
    probe.font = legFont;
    var legendRows = legendItems.length ? 1 : 0, lx = PAD;
    legendItems.forEach(function (q) {
      var ww = 22 + probe.measureText(q.label).width + 24;
      if (lx + ww > w - PAD && lx > PAD) { legendRows++; lx = PAD; }
      lx += ww;
    });

    var headH = TOP
      + titleLines.length * titleStep
      + (subLines.length ? 4 + subLines.length * 24 : 0)
      + (legendRows ? 16 + legendRows * 22 : 10)
      + 12;
    var footH = 22 + Math.max(1, capLines.length) * 19 + BOT;

    var svgNode = initialSvg;
    var svgW = initialDims.width;
    var svgH = initialDims.height;

    if (typeof opts.buildSvg === "function") {
      var targetH = opts.png_layout === "natural" ? null : Math.max(360, Math.round(675 - headH - footH));
      svgNode = opts.buildSvg(plotW, targetH);
      var builtDims = parseSvgDims(svgNode, plotW, targetH || 420);
      svgW = builtDims.width;
      svgH = builtDims.height;
    }

    var afterPlot = opts.afterPlot || null;
    var extraH = afterPlot && afterPlot.height ? afterPlot.height : 0;

    function finishCanvas(drawBodyFn, bodyW, bodyH, drawX) {
      var contentH = bodyH + extraH;
      var totalH = headH + contentH + footH;
      var c = doc.createElement("canvas");
      c.width = w * S;
      c.height = totalH * S;
      var g = c.getContext("2d");
      g.scale(S, S);
      g.fillStyle = BG;
      g.fillRect(0, 0, w, totalH);

      var y0 = TOP;
      if (titleLines.length) {
        g.fillStyle = NAVY;
        g.font = titleFont;
        titleLines.forEach(function (ln) { y0 += titleStep; g.fillText(ln, PAD, y0 - 10); });
      }
      if (subLines.length) {
        y0 += 4;
        g.fillStyle = MUTED;
        g.font = subFont;
        subLines.forEach(function (ln) { y0 += 24; g.fillText(ln, PAD, y0 - 6); });
      }
      if (legendItems.length) {
        var x = PAD;
        g.font = legFont;
        y0 += 26;
        legendItems.forEach(function (s) {
          var ww = 22 + g.measureText(s.label).width + 24;
          if (x + ww > w - PAD && x > PAD) { x = PAD; y0 += 22; }
          g.save();
          if (s.mark === "dot") {
            g.fillStyle = s.color;
            g.beginPath();
            g.arc(x + 7, y0 - 8, 5, 0, Math.PI * 2);
            g.fill();
          } else if (s.dash) {
            g.strokeStyle = s.color;
            g.lineWidth = 3;
            g.setLineDash([4, 3]);
            g.beginPath();
            g.moveTo(x, y0 - 8);
            g.lineTo(x + 16, y0 - 8);
            g.stroke();
          } else {
            g.fillStyle = s.color;
            if (s.mark === "bar") g.globalAlpha = 0.35;
            g.fillRect(x, y0 - 10, 15, 4);
          }
          g.restore();
          g.fillStyle = NAVY;
          g.fillText(s.label, x + 22, y0 - 3);
          x += ww;
        });
      }

      drawBodyFn(g, drawX, headH, bodyW, bodyH);

      if (afterPlot && typeof afterPlot.draw === "function") {
        g.save();
        afterPlot.draw(g, PAD, headH + bodyH, plotW);
        g.restore();
      }

      g.strokeStyle = RULE;
      g.lineWidth = 1;
      g.beginPath();
      g.moveTo(PAD, headH + contentH + 10);
      g.lineTo(w - PAD, headH + contentH + 10);
      g.stroke();

      g.fillStyle = MUTED;
      g.font = capFont;
      capLines.forEach(function (ln, i) { g.fillText(ln, PAD, headH + contentH + 31 + i * 19); });

      g.fillStyle = ACCENT;
      g.font = brandFont;
      g.textAlign = "right";
      g.fillText(brandText, w - PAD, headH + contentH + 31);
      g.textAlign = "left";

      return new Promise(function (resolve, reject) {
        c.toBlob(function (blob) {
          if (!blob) { reject(new Error("Empty image")); return; }
          var filename = opts.filename || "chart.png";
          if (!opts.noDownload) triggerDownload(blob, filename);
          var info = { filename: filename, width: c.width, height: c.height, title: opts.title || "", caption: pngCaption, brandText: brandText, blob: blob };
          global.MacroDeskPng._lastExport = info;
          if (typeof opts.onDone === "function") opts.onDone(info);
          resolve(info);
        }, "image/png");
      });
    }

    var fontsReady = (doc.fonts && doc.fonts.ready) ? doc.fonts.ready.catch(function () {}) : Promise.resolve();

    if (typeof opts.drawBody === "function") {
      var bodyH = opts.bodyHeight || 360;
      return fontsReady.then(function () {
        return finishCanvas(function (g, x, y, bw, bh) { opts.drawBody(g, x, y, bw, bh); }, plotW, bodyH, PAD);
      }).catch(function (err) {
        if (typeof opts.onError === "function") opts.onError(err);
        throw err;
      });
    }

    if (!svgNode) {
      var missingErr = new Error("No chart SVG or body renderer provided");
      if (typeof opts.onError === "function") opts.onError(missingErr);
      return Promise.reject(missingErr);
    }

    var scaleToPlot = opts.scaleToPlotWidth !== undefined ? Boolean(opts.scaleToPlotWidth) : !opts.preserveWidth;
    var drawW = (opts.buildSvg || scaleToPlot) ? plotW : Math.min(plotW, svgW);
    var drawH = svgW > 0 ? Math.round(svgH * (drawW / svgW)) : svgH;
    var drawX = Math.round((w - drawW) / 2);

    var clone = svgNode.cloneNode(true);
    if (opts.inlineStyles) inlineSvgStyles(svgNode, clone, FONT);
    if (article || opts.inlineStyles) clone.style.fontFamily = tok("--body", FONT);
    var stripSel = 'g[aria-label="tip"], .hover-layer, .hover-rule, .inspection-line' + (opts.stripSelectors ? ", " + opts.stripSelectors : "");
    clone.querySelectorAll(stripSel).forEach(function (n) { n.remove(); });
    if (typeof opts.prepareClone === "function") opts.prepareClone(clone, svgW, svgH);
    clone.setAttribute("xmlns", "http://www.w3.org/2000/svg");
    if (!clone.getAttribute("viewBox") && svgW > 0 && svgH > 0) {
      clone.setAttribute("viewBox", "0 0 " + svgW + " " + svgH);
    }
    if (drawW !== svgW || drawH !== svgH) {
      clone.setAttribute("width", drawW);
      clone.setAttribute("height", drawH);
    }

    return Promise.all([fontsReady, embeddedFontCss(FONT)]).then(function (res) {
      var css = res[1];
      if (css) {
        var st = doc.createElementNS("http://www.w3.org/2000/svg", "style");
        st.textContent = css;
        clone.insertBefore(st, clone.firstChild);
      }
      var svgStr = new XMLSerializer().serializeToString(clone);
      var img = new Image();
      return new Promise(function (resolve, reject) {
        img.onload = function () {
          finishCanvas(function (g, x, y, bw, bh) { g.drawImage(img, x, y, bw, bh); }, drawW, drawH, drawX)
            .then(resolve, reject);
        };
        img.onerror = function () { reject(new Error("SVG rasterization failed")); };
        img.src = "data:image/svg+xml;charset=utf-8," + encodeURIComponent(svgStr);
      });
    }).catch(function (err) {
      if (typeof opts.onError === "function") opts.onError(err);
      throw err;
    });
  }

  function copyPng(opts) {
    if (!global.navigator || !global.navigator.clipboard || typeof global.navigator.clipboard.write !== "function" || typeof global.ClipboardItem !== "function") {
      var err = new Error("Clipboard PNG copy is unavailable in this context");
      err.code = "CLIPBOARD_UNAVAILABLE";
      return Promise.reject(err);
    }
    var infoPromise = exportPng(Object.assign({}, opts, { noDownload: true }));
    var blobPromise = infoPromise.then(function (info) { return info.blob; });
    return global.navigator.clipboard.write([new global.ClipboardItem({ "image/png": blobPromise })])
      .then(function () { return infoPromise; });
  }

  var activeExportPopovers = [];
  var exportListenersBound = false;

  function closeAllExportPopovers(restoreFocus) {
    var closedAny = false;
    activeExportPopovers.slice().forEach(function (entry) {
      if (!entry.root.isConnected) return;
      if (entry.isOpen && entry.isOpen()) closedAny = true;
      entry.close(restoreFocus);
    });
    activeExportPopovers = activeExportPopovers.filter(function (entry) { return entry.root.isConnected; });
    return closedAny;
  }

  function ensureExportListeners() {
    if (exportListenersBound || !global.document) return;
    exportListenersBound = true;
    global.document.addEventListener("click", function (ev) {
      if (!ev.target || !ev.target.closest || !ev.target.closest(".fig-title-pop, .fig-act-group")) {
        closeAllExportPopovers(false);
      }
    });
    global.document.addEventListener("keydown", function (ev) {
      if (ev.key === "Escape" && closeAllExportPopovers(true)) {
        ev.preventDefault();
      }
    });
  }

  function attachExportBar(opts) {
    opts = opts || {};
    var doc = global.document;
    var toolsEl = opts.toolsEl;
    if (!doc || !toolsEl) return null;
    ensureExportListeners();

    var prevGroup = toolsEl.querySelector(".fig-act-group");
    if (prevGroup) prevGroup.remove();
    var prevPop = toolsEl.querySelector(".fig-title-pop");
    if (prevPop) prevPop.remove();

    var statusEl = opts.statusEl || null;
    if (!statusEl && opts.anchorEl && opts.anchorEl.parentNode) {
      var existingStatus = opts.anchorEl.nextElementSibling;
      if (existingStatus && existingStatus.classList.contains("fig-action-status")) {
        statusEl = existingStatus;
      } else {
        statusEl = el("p", { class: "fig-action-status", role: "status", "aria-live": "polite" });
        opts.anchorEl.insertAdjacentElement("afterend", statusEl);
      }
    }

    var statusTimer = null;
    function setStatus(msg, ms) {
      if (!statusEl) return;
      if (statusTimer) { clearTimeout(statusTimer); statusTimer = null; }
      statusEl.textContent = msg || "";
      if (msg && ms) {
        statusTimer = setTimeout(function () {
          if (statusEl) statusEl.textContent = "";
        }, ms);
      }
    }

    function readDefaultTitle() {
      return typeof opts.getDefaultTitle === "function" ? String(opts.getDefaultTitle() || "") : String(opts.defaultTitle || "");
    }
    function readContextKey() {
      return typeof opts.getContextKey === "function" ? String(opts.getContextKey() || "") : "";
    }

    var lastContextKey = readContextKey();
    var defaultTitle = readDefaultTitle();
    var customTitle = defaultTitle;
    var armed = null;

    function syncContext() {
      var key = readContextKey();
      var nextDefault = readDefaultTitle();
      if (key !== lastContextKey) {
        lastContextKey = key;
        defaultTitle = nextDefault;
        customTitle = nextDefault;
      } else if (nextDefault && nextDefault !== defaultTitle) {
        if (!customTitle || customTitle === defaultTitle) customTitle = nextDefault;
        defaultTitle = nextDefault;
      }
    }

    var copyAttrs = { type: "button", class: "fig-act-btn", "data-fig-action": "copy", "aria-expanded": "false", text: "Copy" };
    if (opts.copyBtnId) copyAttrs.id = opts.copyBtnId;
    var pngAttrs = { type: "button", class: "fig-act-btn", "data-fig-action": "png", "aria-expanded": "false", text: "PNG" };
    if (opts.pngBtnId) pngAttrs.id = opts.pngBtnId;
    if (opts.pngBtnName) pngAttrs.name = opts.pngBtnName;

    var copyBtn = el("button", copyAttrs);
    var pngBtn = el("button", pngAttrs);
    var videoBtn = null;
    if (typeof opts.onVideo === "function") {
      var videoAttrs = { type: "button", class: "fig-act-btn", "data-fig-action": "video", text: "Video" };
      if (opts.videoBtnId) videoAttrs.id = opts.videoBtnId;
      videoBtn = el("button", videoAttrs);
    }

    var actChildren = [copyBtn, pngBtn];
    if (videoBtn) actChildren.push(videoBtn);
    var actGroup = el("div", { class: "fig-act-group" }, actChildren);

    var titlePop = el("div", { class: "fig-title-pop", role: "dialog", "aria-label": "Confirm or edit chart title" });
    titlePop.hidden = true;
    var popPrompt = el("p", { class: "fig-pop-prompt" });
    var titleInputId = "fig-title-" + Math.random().toString(36).slice(2, 9);
    var titleLabel = el("label", { "for": titleInputId, text: "Chart title" });
    var titleReset = el("button", { type: "button", class: "fig-pop-reset", text: "Reset" });
    titleReset.hidden = true;
    var titleInput = el("input", { id: titleInputId, type: "text", class: "fig-pop-input" });
    titleInput.value = customTitle;
    var popSubmit = el("button", { type: "submit", class: "fig-pop-submit" });
    var popForm = el("form", {}, [
      popPrompt,
      el("div", { class: "fig-pop-head" }, [titleLabel, titleReset]),
      titleInput,
      el("div", { class: "fig-pop-actions" }, [
        el("span", { class: "fig-pop-hint", text: "Press Enter or click again" }),
        popSubmit
      ])
    ]);
    titlePop.appendChild(popForm);

    function syncTitleReset() {
      var cur = titleInput.value.trim() || defaultTitle;
      titleReset.hidden = cur === defaultTitle;
    }

    titleInput.addEventListener("input", function () {
      customTitle = titleInput.value;
      syncTitleReset();
    });
    titleReset.addEventListener("click", function () {
      syncContext();
      customTitle = defaultTitle;
      titleInput.value = defaultTitle;
      syncTitleReset();
      if (global.matchMedia && global.matchMedia("(pointer: fine)").matches) {
        titleInput.focus();
        titleInput.select();
      }
    });

    function closePop(restoreFocus) {
      var prev = armed;
      armed = null;
      titlePop.hidden = true;
      copyBtn.setAttribute("aria-expanded", "false");
      pngBtn.setAttribute("aria-expanded", "false");
      if (restoreFocus && prev) {
        (prev === "copy" ? copyBtn : pngBtn).focus();
      }
    }

    var parentDialog = toolsEl.closest ? toolsEl.closest("dialog") : null;
    if (parentDialog) {
      parentDialog.addEventListener("cancel", function (ev) {
        if (!titlePop.hidden) {
          ev.preventDefault();
          closePop(true);
        }
      });
    }

    activeExportPopovers.push({
      root: toolsEl,
      isOpen: function () { return !titlePop.hidden; },
      close: closePop
    });

    function runExport(mode) {
      syncContext();
      var chosen = titleInput.value.trim() || defaultTitle;
      customTitle = chosen;
      closePop(false);
      if (typeof opts.onExport !== "function") return;
      try {
        Promise.resolve(opts.onExport({ title: chosen, mode: mode })).then(function () {
          setStatus(mode === "copy" ? "Copied PNG to clipboard" : "Downloaded PNG", mode === "copy" ? 2500 : 2000);
        }).catch(function (err) {
          if (mode === "copy") {
            var needsHttps = (err && err.code === "CLIPBOARD_UNAVAILABLE") || (global.location && global.location.protocol === "file:");
            setStatus(needsHttps ? "Clipboard copy requires HTTPS; click PNG to download." : "Could not copy PNG; click PNG to download.", 4000);
          } else {
            setStatus("Could not export PNG", 3500);
          }
        });
      } catch (err) {
        setStatus(mode === "copy" ? "Could not copy PNG; click PNG to download." : "Could not export PNG", 4000);
      }
    }

    function arm(mode) {
      syncContext();
      if (armed === mode) {
        runExport(mode);
        return;
      }
      closeAllExportPopovers(false);
      armed = mode;
      var btn = mode === "copy" ? copyBtn : pngBtn;
      popPrompt.textContent = mode === "copy"
        ? "Click Copy again for current title, or edit below:"
        : "Click PNG again for current title, or edit below:";
      popSubmit.textContent = mode === "copy" ? "Copy PNG" : "Download PNG";
      titleInput.value = customTitle || defaultTitle;
      syncTitleReset();
      titlePop.hidden = false;
      btn.setAttribute("aria-expanded", "true");
      if (global.matchMedia && global.matchMedia("(pointer: fine)").matches) {
        titleInput.focus();
        titleInput.select();
      }
    }

    copyBtn.addEventListener("click", function (ev) { ev.stopPropagation(); arm("copy"); });
    pngBtn.addEventListener("click", function (ev) { ev.stopPropagation(); arm("png"); });
    if (videoBtn) {
      videoBtn.addEventListener("click", function (ev) {
        ev.stopPropagation();
        syncContext();
        closeAllExportPopovers(false);
        opts.onVideo({
          title: (titleInput.value.trim() || customTitle || defaultTitle),
          triggerBtn: videoBtn,
          onTitleChange: function (t) {
            customTitle = t;
            titleInput.value = t;
            syncTitleReset();
          }
        });
      });
    }
    popForm.addEventListener("submit", function (ev) {
      ev.preventDefault();
      if (armed === "copy" || armed === "png") runExport(armed);
    });

    if (opts.insertBefore && opts.insertBefore.parentNode === toolsEl) {
      toolsEl.insertBefore(actGroup, opts.insertBefore);
    } else {
      toolsEl.insertBefore(actGroup, toolsEl.firstChild);
    }
    toolsEl.appendChild(titlePop);

    return {
      copyBtn: copyBtn,
      pngBtn: pngBtn,
      videoBtn: videoBtn,
      close: function () { closePop(false); },
      resetTitle: function () {
        lastContextKey = readContextKey();
        defaultTitle = readDefaultTitle();
        customTitle = defaultTitle;
        titleInput.value = defaultTitle;
        syncTitleReset();
      },
      setVideoVisible: function (visible) {
        if (videoBtn) videoBtn.hidden = !visible;
      },
      setStatus: setStatus
    };
  }

  global.MacroDeskPng = {
    exportPng: exportPng,
    copyPng: copyPng,
    openTitleDialog: openTitleDialog,
    choosePngTitle: choosePngTitle,
    attachExportBar: attachExportBar,
    stripAttribution: stripAttribution,
    embeddedFontCss: embeddedFontCss,
    _lastExport: null
  };
})(window);
