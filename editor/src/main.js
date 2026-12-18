import { EditorState, StateField, StateEffect, EditorSelection } from "@codemirror/state";
import { EditorView, Decoration, WidgetType, keymap, drawSelection, highlightSpecialChars } from "@codemirror/view";
import { defaultKeymap, history, historyKeymap } from "@codemirror/commands";
import { markdown } from "@codemirror/lang-markdown";
import { syntaxHighlighting, defaultHighlightStyle } from "@codemirror/language";
import { scanBlocks, insertChart, removeBlock, moveBlock, directiveText } from "./blocks.js";
import { initChanges } from "./changes.js";

const PAGE = location.pathname.split("/").filter(Boolean)[1];
const $ = (s) => document.querySelector(s);
const api = async (path, opt) => { const r = await fetch(path, opt); const j = await r.json().catch(() => ({})); return { ok: r.ok, status: r.status, body: j }; };
const jsonOpt = (method, body) => ({ method, headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) });

let lastPreview = null, view, revision = "", info = { cards: {}, meta: null, errors: [], diagnostics: [] }, conflict = false, library = [];
const setInfo = StateEffect.define();

// ---------- thumbnails: poll the service until the headless-Chrome render is cached; failures show a retry affordance
const thumbUrls = new Map();   // key -> object URL, so a rebuilt card shows its image at once instead of refetching
function loadThumb(key, box, onLayout = () => {}) {
  let tries = 0, stopped = false; box.classList.remove("failed");
  if (thumbUrls.has(key)) { const img = new Image(); img.alt = ""; img.onload = onLayout; img.src = thumbUrls.get(key); box.replaceChildren(img); onLayout(); return; }
  const attempt = async () => {
    if (stopped || !box.isConnected) return;
    const r = await fetch("/thumb/" + key + ".png");
    if (r.ok) { const u = URL.createObjectURL(await r.blob()); thumbUrls.set(key, u); const img = new Image(); img.alt = ""; img.onload = onLayout; img.src = u; box.replaceChildren(img); onLayout(); return; }
    const j = await r.json().catch(() => ({}));
    if (j.state === "error" || ++tries > 60) {
      box.classList.add("failed");
      const b = document.createElement("button"); b.type = "button"; b.textContent = "Thumbnail failed. Retry";
      b.onclick = async () => { await api("/api/thumb/" + key + "/retry", jsonOpt("POST", {})); box.textContent = ""; loadThumb(key, box, onLayout); };
      box.replaceChildren(b); onLayout(); return;
    }
    setTimeout(attempt, 900);
  };
  setTimeout(attempt, 60);   // widget DOM is attached after toDOM returns
}

// ---------- inline chart cards (block widgets that replace the directive line; the document stays plain text)
class CardWidget extends WidgetType {
  constructor(b, i) { super(); this.b = b; this.i = i; }
  eq(o) { return JSON.stringify(o.i) === JSON.stringify(this.i) && o.b.showTitle === this.b.showTitle && o.b.window === this.b.window && o.b.id === this.b.id; }
  get estimatedHeight() { return 190; }
  ignoreEvent() { return true; }
  toDOM(v) {
    const b = this.b, i = this.i || {}, el = document.createElement("div"); el.className = "chart-card-inline";
    // eq() ignores document position so typing above a card does not rebuild it; resolve where it is NOW when a button is used.
    const at = () => v.posAtDOM(el);
    el.dataset.chart = b.id; el.setAttribute("role", "group"); el.setAttribute("aria-label", "Chart: " + (i.title || b.id));
    const head = document.createElement("div"); head.className = "cc-head";
    const t = document.createElement("strong"); t.textContent = i.title || b.id; head.append(t);
    if (i.status && i.status !== "built") { const s = document.createElement("span"); s.className = "badge"; s.textContent = i.status.toUpperCase(); head.append(s); }
    if (i.headline_status === "proposed") { const s = document.createElement("span"); s.className = "badge"; s.textContent = "PROPOSED HEADLINE"; head.append(s); }
    const tools = document.createElement("span"); tools.className = "cc-tools";
    const mk = (label, aria, fn) => { const x = document.createElement("button"); x.type = "button"; x.textContent = label; x.setAttribute("aria-label", aria + " (" + (i.title || b.id) + ")"); x.onclick = fn; tools.append(x); return x; };
    mk("Up", "Move chart up", () => act(v, at(), "up")); mk("Down", "Move chart down", () => act(v, at(), "down")); mk("Remove", "Remove this chart", () => act(v, at(), "remove"));
    head.append(tools); el.append(head);
    const body = document.createElement("div"); body.className = "cc-body";
    const th = document.createElement("div"); th.className = "cc-thumb"; th.textContent = i.status && i.status !== "built" ? "" : "Rendering preview...";
    body.append(th);
    const side = document.createElement("div"); side.className = "cc-side";
    const id = document.createElement("div"); id.className = "cc-id"; id.textContent = b.collection + "/" + b.id; side.append(id);
    if (i.status && i.status !== "built") { const p = document.createElement("p"); p.textContent = i.reason || "Not available in this build."; side.append(p); }
    if (i.windows && i.windows.length) {
      const lab = document.createElement("label"); lab.textContent = "Time window ";
      const sel = document.createElement("select"); sel.setAttribute("aria-label", "Time window for " + (i.title || b.id));
      const o0 = new Option("Use chart default" + (i.default_window && !b.window ? " (" + labelOf(i, i.default_window) + ")" : ""), ""); sel.add(o0);
      i.windows.forEach((w) => sel.add(new Option(w.label, w.id)));
      if (b.window && !i.windows.some((w) => w.id === b.window)) sel.add(new Option(b.window + " (not available)", b.window));
      sel.value = b.window || "";
      sel.onchange = () => updateChart(v, at(), {window: sel.value}); lab.append(sel); side.append(lab);
      if (i.window_ok === false) { const p = document.createElement("p"); p.className = "warn"; p.textContent = i.window_reason + " Choose a valid window or use the chart default."; side.append(p); }
    }
    const titleButton = document.createElement("button");
    titleButton.type = "button"; titleButton.textContent = "Rewrite chart title";
    titleButton.onclick = () => window.editPngTitle(PAGE, b.id, i.title || b.id);
    const label = document.createElement("label");
    const show = document.createElement("input");
    show.type = "checkbox"; show.checked = b.showTitle;
    show.onchange = () => updateChart(v, at(), {showTitle: show.checked});
    label.append(show, " Show title above this chart");
    if (i.png_title_override) {
      const saved = document.createElement("p");
      saved.textContent = "Title on page: " + i.png_title_override;
      side.append(saved);
    }
    side.append(titleButton, label);
    body.append(side); el.append(body);
    if (i.thumb && (!i.status || i.status === "built")) loadThumb(i.thumb, th, () => v.requestMeasure());
    return el;
  }
}

// ---- formatting: bold, italic, underline, link (toolbar buttons and Cmd/Ctrl-B, I, U, K). Markdown has no underline, so it is written ++like this++.
const MARKS = { bold: "**", italic: "*", underline: "++" };
function toggleMark(view, kind) {
  const m = MARKS[kind], n = m.length, doc = view.state.doc;
  view.dispatch(view.state.changeByRange((r) => {
    const before = doc.sliceString(Math.max(0, r.from - n), r.from), after = doc.sliceString(r.to, Math.min(doc.length, r.to + n));
    if (before === m && after === m)   // already wrapped: unwrap
      return { changes: [{ from: r.from - n, to: r.from }, { from: r.to, to: r.to + n }], range: EditorSelection.range(r.from - n, r.to - n) };
    if (r.empty) return { changes: { from: r.from, insert: m + m }, range: EditorSelection.cursor(r.from + n) };
    return { changes: [{ from: r.from, insert: m }, { from: r.to, insert: m }], range: EditorSelection.range(r.from + n, r.to + n) };
  }));
  view.focus();
  return true;
}
function linkAt(view) {   // an existing [text](url) around the selection, if any
  const r = view.state.selection.main, line = view.state.doc.lineAt(r.from), re = /\[([^\]]*)\]\(([^)\s]*)\)/g;
  let m;
  while ((m = re.exec(line.text))) { const from = line.from + m.index, to = from + m[0].length; if (r.from >= from && r.to <= to) return { from, to, text: m[1], url: m[2] }; }
  return null;
}
function askLink(view) {
  const dlg = document.getElementById("link-dialog"), url = document.getElementById("link-url"), rm = document.getElementById("link-remove"), st = document.getElementById("link-status");
  const r = view.state.selection.main, existing = linkAt(view);
  const picked = view.state.sliceDoc(r.from, r.to);
  url.value = existing ? existing.url : (/^https?:\/\/\S+$/.test(picked) ? picked : "");
  rm.hidden = !existing; st.textContent = "";
  document.getElementById("link-ok").textContent = existing ? "Update link" : "Add link";
  dlg.returnValue = "cancel";
  dlg.onclose = null;
  rm.onclick = () => { dlg.returnValue = "remove"; dlg.close("remove"); };
  dlg.onclose = () => {
    if (dlg.returnValue === "remove" && existing) view.dispatch({ changes: { from: existing.from, to: existing.to, insert: existing.text }, selection: { anchor: existing.from + existing.text.length } });
    else if (dlg.returnValue === "ok") {
      let u = url.value.trim(); if (!u) return view.focus();
      if (!/^[a-z][a-z0-9+.-]*:/i.test(u) && !u.startsWith("/") && !u.startsWith("#")) u = "https://" + u;
      if (existing) view.dispatch({ changes: { from: existing.from, to: existing.to, insert: "[" + existing.text + "](" + u + ")" } });
      else {
        const text = /^https?:\/\//.test(picked) || !picked ? (picked && !r.empty ? picked : "link text") : picked;
        const ins = "[" + text + "](" + u + ")";
        view.dispatch({ changes: { from: r.from, to: r.to, insert: ins }, selection: picked && !/^https?:\/\//.test(picked) ? { anchor: r.from + ins.length } : { anchor: r.from + 1, head: r.from + 1 + text.length } });
      }
    }
    view.focus();
  };
  dlg.showModal(); url.focus(); url.select();
  return true;
}
function format(view, kind) { return kind === "link" ? askLink(view) : toggleMark(view, kind); }
const labelOf = (i, id) => ((i.windows || []).find((w) => w.id === id) || {}).label || id;
const keyOf = (b) => b.collection + "/" + b.id + "|" + (b.window || "");

function build(state, infoNow) {
  const ranges = [];
  for (const b of scanBlocks(state.doc.toString())) {
    if (b.kind !== "chart") continue;
    ranges.push(Decoration.replace({ widget: new CardWidget(b, (infoNow.cards || {})[keyOf(b)]), block: true }).range(b.from, b.to));
  }
  return Decoration.set(ranges, true);
}
const cards = StateField.define({
  create: (s) => ({ info, deco: build(s, info) }),
  update(v, tr) {
    let inf = v.info; for (const e of tr.effects) if (e.is(setInfo)) inf = e.value;
    return tr.docChanged || inf !== v.info ? { info: inf, deco: build(tr.state, inf) } : v;
  },
  provide: (f) => [EditorView.decorations.from(f, (v) => v.deco), EditorView.atomicRanges.of((view) => view.state.field(f).deco)],
});

// ---------- block operations: each is ONE transaction so undo/redo restore text, order and caret
function blocksOf(v) { const t = v.state.doc.toString(); return { t, bl: scanBlocks(t) }; }
function act(v, from, what) {
  const { t, bl } = blocksOf(v), idx = bl.findIndex((x) => x.from === from && x.kind === "chart"); if (idx < 0) return;
  if (what === "remove") { const r = removeBlock(t, bl, idx); v.dispatch({ changes: r, selection: { anchor: r.from }, userEvent: "delete" }); }
  else { const m = moveBlock(t, bl, idx, what === "up" ? -1 : 1); if (!m) return; v.dispatch({ changes: { from: m.from, to: m.to, insert: m.insert }, selection: { anchor: m.caretAt }, userEvent: "move" }); }
  v.focus();
}
function updateChart(v, from, changes) {
  const { bl } = blocksOf(v), x = bl.find((q) => q.from === from && q.kind === "chart"); if (!x) return;
  const updated = {...x, ...changes};
  v.dispatch({ changes: { from: x.from, to: x.to, insert: directiveText(x.collection, x.id, updated.window, updated.showTitle) }, userEvent: "input" });
}
function keyMove(dir) {
  return (v) => {
    const { t, bl } = blocksOf(v), pos = v.state.selection.main.head;
    let idx = bl.findIndex((x) => pos >= x.from && pos <= x.to); if (idx < 0) idx = bl.findIndex((x) => x.from >= pos) - (dir > 0 ? 1 : 0);
    const m = moveBlock(t, bl, idx, dir); if (!m) return true;
    v.dispatch({ changes: { from: m.from, to: m.to, insert: m.insert }, selection: { anchor: m.caretAt }, scrollIntoView: true, userEvent: "move" }); return true;
  };
}
function insertFromPicker(c) {
  const sel = view.state.selection.main, r = insertChart(view.state.doc, sel.to, c.collection || "jobs", c.id);
  view.dispatch({ ...r, scrollIntoView: true, userEvent: "input.paste" }); view.focus();
}

// ---------- saving: Saving / Saved / Save failed, debounce, revision token
let saveTimer, resolveTimer, saving = Promise.resolve(), dirty = false;
// A question's title and answer: edited in the fields above the story, saved as front matter in the same story.md. null on release pages.
let meta = null;
const payload = () => ({ text: view.state.doc.toString(), meta, base_revision: revision });
const ANSWER_MAX = 240;
function showMeta(m) {
  meta = m; $("#meta-fields").hidden = !m; $("#page-title").hidden = !!m;
  if (!m) return;
  $("#title-input").value = m.title; $("#answer-input").value = m.answer; countAnswer();
}
function countAnswer() {
  const n = $("#answer-input").value.split(/\s+/).filter(Boolean).join(" ").length, c = $("#answer-count");
  c.textContent = n + " / " + ANSWER_MAX; c.classList.toggle("over", n > ANSWER_MAX);
}
function loadText(text, m) {   // replace the editor contents with a saved version (no save is triggered)
  view.dispatch({ changes: { from: 0, to: view.state.doc.length, insert: text } });
  if (m) showMeta(m);
  clearTimeout(saveTimer); dirty = false;
}
const setSave = (cls, text) => { const s = $("#save-state"); s.className = cls; s.textContent = text; };
function schedule() {
  dirty = true; setSave("unsaved", "Unsaved changes");
  clearTimeout(saveTimer); saveTimer = setTimeout(save, 700);
  clearTimeout(resolveTimer); resolveTimer = setTimeout(refreshInfo, 450);
}
function save() {
  if (conflict) return saving;
  saving = saving.then(async () => {
    if (!dirty) return;
    const body = payload(); dirty = false; setSave("saving", "Saving...");
    try {
      const r = await api("/api/page/" + PAGE + "/story", jsonOpt("PUT", body));
      if (r.ok) { revision = r.body.revision; if (r.body.title) document.title = "Edit: " + r.body.title; if (!dirty) setSave("saved", "Saved " + r.body.saved_at); else setSave("unsaved", "Unsaved changes"); document.dispatchEvent(new Event("story-saved")); }
      else if (r.status === 409) { dirty = true; showConflict(r.body); }
      else { dirty = true; setSave("failed", "Save failed: " + (r.body.error || r.status)); }
    } catch (e) { dirty = true; setSave("failed", "Save failed (service unreachable). Your text is still in the editor."); }
  });
  return saving;
}
function showConflict(b) {
  conflict = true; setSave("failed", "Save conflict");
  const box = $("#conflict"); box.hidden = false;
  box.innerHTML = "<p><strong>This story changed on disk</strong> (another tab or an external edit). Your unsaved text is still here and a copy was written to <code></code>.</p>";
  box.querySelector("code").textContent = b.recovery;
  const mk = (t, fn) => { const x = document.createElement("button"); x.type = "button"; x.textContent = t; x.onclick = fn; box.append(x); };
  mk("Load the disk version", () => { conflict = false; box.hidden = true; revision = b.revision; dirty = false; loadText(b.text, b.meta); setSave("saved", "Loaded disk version"); refreshInfo(); });
  mk("Keep mine and overwrite", () => { conflict = false; box.hidden = true; revision = b.revision; dirty = true; save(); });
}
let resolveSeq = 0;
async function refreshInfo() {
  const seq = ++resolveSeq;
  const r = await api("/api/page/" + PAGE + "/resolve", jsonOpt("POST", { text: view.state.doc.toString() }));
  if (r.ok && seq === resolveSeq) applyInfo(r.body);
}
function applyInfo(i) { info = i; view.dispatch({ effects: setInfo.of(i) }); renderStatus(); }

function renderStatus() {
  const m = info.meta, n = $("#notices"); n.replaceChildren();
  $("#data-line").textContent = m ? "Data for " + m.reference_month + " · build " + m.build_id + " · built " + (m.built_at || "").replace("T", " ").replace("Z", " UTC") + " · edition " + (m.edition_id || "none (neutral titles)") : "No data build available";
  const add = (cls, t) => { const p = document.createElement("p"); p.className = cls; p.textContent = t; n.append(p); };
  (info.notes || []).forEach((t) => add("note", t));
  (info.errors || []).forEach((e) => add("err", e));
  (info.diagnostics || []).forEach((d) => add(d.level === "error" ? "err" : "warn", "Line " + d.line + ": " + d.message));
  Object.entries(info.cards || {}).forEach(([k, c]) => {
    if (c.status && c.status !== "built") add("warn", k.split("|")[0] + " is " + c.status.toUpperCase() + ": " + (c.reason || ""));
    else if (c.window_ok === false) add("warn", k.split("|")[0] + ": " + c.window_reason);
  });
}

// ---------- chart picker
function renderPicker(filter) {
  const q = (filter || "").toLowerCase().trim(), list = $("#picker-list"); list.replaceChildren();
  const io = new IntersectionObserver((es) => es.forEach((e) => { if (e.isIntersecting) { io.unobserve(e.target); loadThumb(e.target.dataset.thumb, e.target); } }), { root: list });
  library.forEach((c) => { c.topics = [].concat(c.topics || []); });
  library.filter((c) => !q || (c.title + " " + c.id + " " + (c.topics || []).join(" ")).toLowerCase().includes(q)).forEach((c) => {
    const row = document.createElement("button"); row.type = "button"; row.className = "picker-row";
    const ok = c.status === "built"; row.disabled = !ok;
    const th = document.createElement("div"); th.className = "pk-thumb"; if (ok && c.thumb) { th.dataset.thumb = c.thumb; io.observe(th); }
    const tx = document.createElement("div"); tx.className = "pk-text";
    const t = document.createElement("div"); t.className = "pk-title"; t.textContent = c.title; tx.append(t);
    const s = document.createElement("div"); s.className = "pk-meta"; s.textContent = c.id + (c.topics && c.topics.length ? " · " + c.topics.join(", ") : ""); tx.append(s);
    const st = document.createElement("div"); st.className = "pk-status" + (ok ? "" : " bad"); st.textContent = ok ? "Built · last obs. " + (c.latest_observation || "n/a") : c.status.toUpperCase() + (c.reason ? ": " + c.reason.slice(0, 140) : ""); tx.append(st);
    row.append(th, tx); row.onclick = () => insertFromPicker(c); list.append(row);
    if (ok) {
      const edit = document.createElement("button");
      edit.type = "button"; edit.className = "picker-title-edit"; edit.textContent = "Rewrite chart title";
      edit.setAttribute("aria-label", "Rewrite chart title for " + c.title);
      edit.onclick = () => window.editPngTitle(PAGE, c.id, c.title);
      list.append(edit);
    }
  });
  if (!list.children.length) list.textContent = "No charts match.";
}

// ---------- publish (explicit, only the exact previewed draft) and data-change notices
function setPub(published, extra) {
  const e = $("#pub-state");
  // A release record has one reference_month and build_id; a question snapshot has `sources` (one build per collection) and separate graphics and text dates.
  const when = (t) => t.replace("T", " ").replace("Z", " UTC");
  const line = !published ? "Not published yet, or showing the draft only. "
    : published.sources ? "Published: today's snapshot " + (published.snapshot_date || "") + ", graphics " + when(published.graphics_updated_at || published.published_at) + ", text " + when(published.text_updated_at || published.published_at) + " (" + published.sources.map((x) => x.collection + " " + x.reference_month).join(", ") + "). "
    : "Published: " + published.reference_month + " data, " + when(published.published_at) + " (build " + published.build_id + "). ";
  e.textContent = line;
  const x = $("#pub-extra"); x.textContent = extra || ""; x.hidden = !extra;      // the one-off message stays visible; the record line sits under Details
}
let publishing = false, readerRoute = "";
function publishFeedback(message, state, record = null) {
  const box = $("#publish-feedback"); box.hidden = false; box.dataset.state = state;
  $("#publish-message").textContent = message;
  const link = $("#published-link"); link.hidden = !record;
  if (record) link.href = "/" + readerRoute + "/";
}
function confirmPublication(message) {
  const dialog = $("#publish-confirm"); $("#publish-confirm-details").textContent = message;
  return new Promise((resolve) => {
    dialog.addEventListener("close", () => resolve(dialog.returnValue === "publish"), { once: true });
    dialog.returnValue = "cancel"; dialog.showModal();
  });
}
async function publish() {
  if (publishing) return;
  publishing = true;
  const button = $("#publish-btn"); button.disabled = true; button.setAttribute("aria-busy", "true"); button.textContent = "Publishing…";
  publishFeedback("Publishing… Saving your draft and updating the reader page.", "pending");
  try {
  // One click: save any pending edits and publish directly in a single server pass (no intermediate preview build).
  clearTimeout(saveTimer); clearTimeout(resolveTimer); ++resolveSeq;
  await save();
  if (dirty || conflict) { publishFeedback("Not published. Resolve the save problem, then try Publish again.", "error"); return; }
  let r = await api("/api/page/" + PAGE + "/publish", jsonOpt("POST", { revision, confirmed: false }));
  if (!r.ok && r.status === 409 && r.body.reason === "needs_confirm") {
    if (r.body.info) applyInfo(r.body.info);
    const prop = r.body.proposed || [], held = r.body.held || [];
    const msg = (prop.length ? "Headlines still marked PROPOSED: " + prop.join(", ") : "") + (held.length ? "\nCharts not available in this build: " + held.join(", ") : "");
    if (!await confirmPublication(msg)) { publishFeedback("Not published. Your draft is saved.", "info"); return; }
    publishFeedback("Publishing… Updating the reader page.", "pending");
    r = await api("/api/page/" + PAGE + "/publish", jsonOpt("POST", { revision, confirmed: true }));
  }
  if (r.ok) {
    if (r.body.info) applyInfo(r.body.info);
    window.__published = r.body.record; lastPreview = null; setPub(r.body.record, "Published. Reader page updated.");
    const time = new Intl.DateTimeFormat("en-US", {timeZone:"America/New_York",hour:"numeric",minute:"2-digit",second:"2-digit",timeZoneName:"short"}).format(new Date(r.body.record.published_at));
    publishFeedback("Published at " + time + ". The reader page is updated.", "success", r.body.record);
  }
  else { const pr = (r.body.problems || []).map((p) => (p.line ? "line " + p.line + ": " : "") + p.message).join("; "); const message = "Not published. " + (r.body.error || "Try again.") + (pr ? " " + pr : ""); setPub(window.__published, message); publishFeedback(message, "error"); if (r.body.reason === "data_changed") checkNewer(); }
  } catch (e) {
    publishFeedback("Publication could not be confirmed. Check the published page or reload before retrying. Your draft is kept.", "error");
  } finally {
    publishing = false; button.disabled = false; button.removeAttribute("aria-busy"); button.textContent = "Publish";
  }
}
// Question pages only: re-pin every collection to its newest validated build and publish a new dated snapshot. The story is carried forward byte-identical
// (the server reads the last published snapshot, not this editor), so the text date does not move.
async function updateGraphics() {
  const b = $("#graphics-btn"); b.disabled = true; b.setAttribute("aria-busy", "true"); b.textContent = "Updating…";
  publishFeedback("Updating graphics. The text is not touched.", "pending");
  try {
    const r = await api("/api/page/" + PAGE + "/update-graphics", jsonOpt("POST", {}));
    if (!r.ok) publishFeedback("Graphics not updated. " + (r.body.error || "Try again."), "error");
    else if (r.body.status === "current") publishFeedback("Graphics already use the newest builds. Nothing was published.", "info");
    else {
      setPub(r.body.record, "");        // the status line shows the new snapshot at once, no reload
      publishFeedback("Graphics updated: " + r.body.changes.map((c) => c.collection + " " + c.old.reference_month + " -> " + c.new.reference_month).join("; ") + ". The text is unchanged.", "success", {});
    }
  } catch (e) {
    publishFeedback("The graphics update could not be confirmed. Check the published page before retrying.", "error");
  } finally {
    b.disabled = false; b.removeAttribute("aria-busy"); b.textContent = "Update graphics";
  }
}
function banner(id, html, buttons) {
  const b = $(id); b.hidden = false; b.replaceChildren(); const p = document.createElement("p"); p.textContent = html; b.append(p);
  buttons.forEach(([t, fn]) => { const x = document.createElement("button"); x.type = "button"; x.textContent = t; x.onclick = fn; b.append(x); });
}
function showChange(n) {
  if (!n) return;
  banner("#change", n.message, [["Dismiss", async () => { await api("/api/page/" + PAGE + "/ack", jsonOpt("POST", {})); $("#change").hidden = true; }]]);
}
async function checkNewer() {
  const r = await api("/api/page/" + PAGE + "/latest"); const n = r.ok && Object.values(r.body.newer || {})[0];
  if (!n || n.error) { $("#newer").hidden = true; return; }
  banner("#newer", "A newer data build is available: " + n.old_reference_month + " (build " + n.old_build_id + ") -> " + n.reference_month + " (build " + n.build_id + "). Your draft stays pinned to the old data until you refresh.",
    [["Refresh data", async () => {
      const rr = await api("/api/page/" + PAGE + "/refresh", jsonOpt("POST", {})); $("#newer").hidden = true; if (rr.body.notice) showChange(rr.body.notice);
      lastPreview = null; await refreshInfo(); const lib = await api("/api/page/" + PAGE + "/library"); library = lib.body.charts || []; renderPicker($("#picker-search").value);
    }]]);
}

// ---------- commit: this page's own folders only, after a save; never pushes
function initCommit() {
  const dlg = $("#commit-dialog"), list = $("#commit-files"), msg = $("#commit-message"), status = $("#commit-status"), go = $("#commit-go");
  $("#commit-btn").onclick = async () => {
    clearTimeout(saveTimer); await save();
    if (dirty || conflict) { setSave("failed", "Save first: resolve the save problem, then commit."); return; }
    const r = await api("/api/page/" + PAGE + "/commit");
    list.replaceChildren(); status.textContent = "";
    const files = (r.body && r.body.files) || [];
    files.forEach((f) => { const li = document.createElement("li"); const st = document.createElement("span"); st.className = "st"; st.textContent = f.status; li.append(st, f.path); list.append(li); });
    if (!files.length) { const li = document.createElement("li"); li.textContent = "Nothing to commit: this page matches the last commit."; list.append(li); }
    msg.value = (r.body && r.body.message) || ""; go.disabled = !files.length;
    dlg.showModal(); if (files.length) msg.select();
  };
  const commit = async () => {
    go.disabled = true; status.textContent = "Committing…";
    const r = await api("/api/page/" + PAGE + "/commit", jsonOpt("POST", { message: msg.value }));
    if (!r.ok) { status.textContent = r.body.error || "Commit failed."; go.disabled = false; return; }
    dlg.close(); setSave("saved", "Committed " + r.body.commit.split(" ")[0]);
    document.dispatchEvent(new Event("story-committed"));
  };
  go.onclick = commit;
  msg.addEventListener("keydown", (e) => { if (e.key === "Enter") { e.preventDefault(); if (!go.disabled) commit(); } });
}

// ---------- preview
async function preview() {
  const w = window.open("", "_blank"); clearTimeout(saveTimer); await save();
  const r = await api("/api/page/" + PAGE + "/preview", jsonOpt("POST", payload()));
  if (r.ok) {
    revision = r.body.revision; lastPreview = { token: r.body.url.split("/").filter(Boolean)[2], revision: r.body.revision, build_id: r.body.meta.build_id };
    if (w) w.location = r.body.url; else location.href = r.body.url; setPub(null, "Preview ready. Review it, then click Publish.");
  }
  else { if (w) w.close(); if (r.status === 409) showConflict(r.body); else setSave("failed", "Preview failed: " + (r.body.error || r.status)); }
}

(async function init() {
  const r = await api("/api/page/" + PAGE);
  if (!r.ok) { document.body.textContent = "Unknown page."; return; }
  revision = r.body.revision; info = r.body.info; $("#page-title").textContent = r.body.page.title; document.title = "Edit: " + r.body.page.title;
  showMeta(r.body.meta);
  readerRoute = r.body.page.route;
  $("#chrome-warn").hidden = r.body.chrome;
  view = new EditorView({
    parent: $("#editor"),
    state: EditorState.create({
      doc: r.body.text,
      extensions: [history(), drawSelection(), highlightSpecialChars(), markdown(), syntaxHighlighting(defaultHighlightStyle), EditorView.lineWrapping, cards,
        keymap.of([{ key: "Mod-k", run: (v) => format(v, "link"), preventDefault: true }, { key: "Mod-b", run: (v) => format(v, "bold"), preventDefault: true }, { key: "Mod-i", run: (v) => format(v, "italic"), preventDefault: true }, { key: "Mod-u", run: (v) => format(v, "underline"), preventDefault: true }, { key: "Alt-ArrowUp", run: keyMove(-1) }, { key: "Alt-ArrowDown", run: keyMove(1) }, ...defaultKeymap, ...historyKeymap]),
        EditorView.contentAttributes.of({ "aria-label": "Story text (Markdown)", spellcheck: "true" }),
        EditorView.updateListener.of((u) => { if (u.docChanged) schedule(); })],
    }),
  });
  window.__view = view;   // exposed for local verification only
  document.querySelectorAll("#fmt-bar [data-fmt]").forEach((b) => { b.onmousedown = (e) => e.preventDefault(); b.onclick = () => format(view, b.dataset.fmt); });
  if (meta) {
    $("#title-input").addEventListener("input", (e) => { meta.title = e.target.value; schedule(); });
    $("#answer-input").addEventListener("input", (e) => { meta.answer = e.target.value; countAnswer(); schedule(); });
  }
  $("#save-btn").onclick = () => { clearTimeout(saveTimer); if (!dirty && !conflict) { setSave("saved", "Saved (no changes)"); return; } save(); };
  initCommit();
  $("#add-paragraph").onclick = () => {
    const doc = view.state.doc, end = doc.length;
    const insert = end === 0 || doc.line(doc.lines).length === 0 ? "" : "\n\n";
    view.dispatch({ changes: { from: end, insert }, selection: { anchor: end + insert.length }, scrollIntoView: true, userEvent: "input" });
    view.focus();
  };
  renderStatus(); setSave("saved", "Saved");
  const lib = await api("/api/page/" + PAGE + "/library"); library = lib.body.charts || []; if (lib.body.error) { const p = document.createElement("p"); p.className = "err"; p.textContent = lib.body.error; $("#notices").append(p); }
  renderPicker(""); $("#picker-search").addEventListener("input", (e) => renderPicker(e.target.value));
  document.addEventListener("png-title-saved", refreshInfo);
  $("#preview-btn").disabled = $("#publish-btn").disabled = false;
  $("#preview-btn").onclick = preview; $("#publish-btn").onclick = publish;
  if (readerRoute.indexOf("questions/") === 0) {
    const gb = $("#graphics-btn"); gb.hidden = false; gb.onclick = updateGraphics;
    const nd = r.body.newer_data || [];
    if (nd.length) { gb.title = "Newer data: " + nd.map((x) => x.collection + " " + x.snapshot_reference_month + " -> " + x.latest_reference_month).join("; ") + ". The text is not changed."; gb.dataset.stale = "1"; }
  }
  initChanges({
    page: PAGE, editorRevision: () => revision, isDirty: () => dirty || conflict,
    loadDisk: (text, m, rev) => {      // an agent saved the file: show that text in the editor (only offered when nothing is unsaved)
      loadText(text, m); revision = rev; setSave("saved", "Loaded saved version"); refreshInfo();
    },
  });
  window.__published = r.body.published; setPub(r.body.published, ""); showChange(r.body.notice); checkNewer(); setInterval(checkNewer, 30000);
  window.addEventListener("beforeunload", (e) => { if (dirty || conflict) { e.preventDefault(); e.returnValue = ""; } });
  document.addEventListener("visibilitychange", () => { if (document.hidden && dirty && !conflict) save(); });
})();
