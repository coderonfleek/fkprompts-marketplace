// capscreen library — browse, play, share and manage recordings. Talks to web/server.py (same origin).
"use strict";

const $ = (s) => document.querySelector(s);
const state = { all: [], shown: [], current: null, live: null, indexing: false, folder: "", drive: {} };
const uploading = () => state.all.some((r) => r.upload && r.upload.state === "uploading");

// ---------- formatting ----------
const fmtDur = (s) => {
  if (s == null || isNaN(s)) return "–:––";
  s = Math.round(s);
  const h = Math.floor(s / 3600), m = Math.floor((s % 3600) / 60), r = s % 60;
  return h ? `${h}:${String(m).padStart(2, "0")}:${String(r).padStart(2, "0")}` : `${m}:${String(r).padStart(2, "0")}`;
};
const fmtSize = (b) => {
  if (b == null) return "–";
  const u = ["B", "KB", "MB", "GB"]; let i = 0;
  while (b >= 1000 && i < u.length - 1) { b /= 1000; i++; }
  return `${b.toFixed(b < 10 && i ? 1 : 0)} ${u[i]}`;
};
const dayKey = (r) => (r.created_at || r.id).slice(0, 10);
const dayLabel = (key) => {
  const d = new Date(key + "T12:00:00");
  const today = new Date(); today.setHours(12, 0, 0, 0);
  const diff = Math.round((today - d) / 86400000);
  const long = d.toLocaleDateString(undefined, { weekday: "short", day: "numeric", month: "short", year: today.getFullYear() === d.getFullYear() ? undefined : "numeric" });
  return diff === 0 ? ["Today", long] : diff === 1 ? ["Yesterday", long] : [long, ""];
};
const timeOf = (r) => r.created_at ? new Date(r.created_at).toLocaleTimeString(undefined, { hour: "2-digit", minute: "2-digit" }) : "";

function el(tag, attrs = {}, ...kids) {
  const n = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs)) {
    if (v == null || v === false) continue;
    if (k === "class") n.className = v;
    else if (k === "style") n.style.cssText = v;   // CSSOM, allowed by the page's CSP (style attributes aren't)
    else if (k.startsWith("on")) n.addEventListener(k.slice(2), v);
    else n.setAttribute(k, v === true ? "" : v);
  }
  for (const k of kids.flat()) if (k != null && k !== false) n.append(k.nodeType ? k : document.createTextNode(String(k)));
  return n;
}
const svg = (inner, cls) => {
  const s = document.createElementNS("http://www.w3.org/2000/svg", "svg");
  s.setAttribute("viewBox", "0 0 24 24"); if (cls) s.setAttribute("class", cls);
  s.innerHTML = inner; // static markup only
  return s;
};

// ---------- api ----------
async function api(path, body) {
  const opt = body === undefined ? {} : {
    method: "POST", headers: { "Content-Type": "application/json", "X-Capscreen": "1" }, body: JSON.stringify(body),
  };
  const r = await fetch(path, opt);
  let data = null;
  try { data = await r.json(); } catch { /* non-JSON error page */ }
  if (!r.ok) throw new Error((data && data.error) || `${r.status} ${r.statusText}`);
  return data;
}

let toastTimer;
function toast(msg, error = false) {
  const t = $("#toast");
  t.textContent = msg; t.classList.toggle("error", error); t.hidden = false;
  clearTimeout(toastTimer); toastTimer = setTimeout(() => (t.hidden = true), error ? 5000 : 2200);
}

async function copy(text, what) {
  try { await navigator.clipboard.writeText(text); toast(`${what} copied`); }
  catch { toast("Couldn't copy to the clipboard", true); }
}

// ---------- load + render ----------
async function load() {
  try {
    const d = await api("/api/library");
    state.all = d.recordings; state.live = d.recording_now; state.indexing = d.indexing; state.folder = d.folder;
    state.drive = d.drive || {};
    if (state.current) state.current = state.all.find((r) => r.id === state.current.id) || state.current;
    render();
    renderLive();
  } catch (e) {
    $("#list").replaceChildren(el("div", { class: "empty" }, el("h2", {}, "Library server not reachable"),
      el("p", {}, "Start it again with ", el("code", {}, "capscreen library"), ".")));
  }
  $("#list").setAttribute("aria-busy", "false");
}

function filtered() {
  const q = $("#q").value.trim().toLowerCase();
  let list = state.all.filter((r) => !q || [r.title, r.app, r.window_title, r.id].some((s) => (s || "").toLowerCase().includes(q)));
  const by = $("#sort").value;
  const t = (r) => r.created_at || r.id;
  list.sort(by === "old" ? (a, b) => t(a).localeCompare(t(b))
    : by === "long" ? (a, b) => (b.duration_s || 0) - (a.duration_s || 0)
    : by === "big" ? (a, b) => (b.size_bytes || 0) - (a.size_bytes || 0)
    : (a, b) => t(b).localeCompare(t(a)));
  return list;
}

function render() {
  const list = filtered();
  state.shown = list;

  const total = state.all.reduce((a, r) => a + (r.duration_s || 0), 0);
  const bytes = state.all.reduce((a, r) => a + (r.size_bytes || 0), 0);
  $("#stats").replaceChildren(
    el("div", { class: "stat" }, el("b", {}, state.all.length), el("span", {}, state.all.length === 1 ? "Recording" : "Recordings")),
    el("div", { class: "stat" }, el("b", {}, fmtDur(total)), el("span", {}, "Total length")),
    el("div", { class: "stat" }, el("b", {}, fmtSize(bytes)), el("span", {}, "On disk")),
    ...(state.indexing ? [el("span", { class: "indexing" }, "Indexing new videos…")] : []),
  );

  const main = $("#list");
  if (!state.all.length) {
    main.replaceChildren(el("div", { class: "empty" }, el("h2", {}, "No recordings yet"),
      el("p", {}, "Start one from the menu bar (⌥⇧R) or with ", el("code", {}, "capscreen start <window>"), ". It shows up here when you stop.")));
    return;
  }
  if (!list.length) {
    main.replaceChildren(el("div", { class: "empty" }, el("h2", {}, "Nothing matches"), el("p", {}, "Try another word, or clear the search.")));
    return;
  }

  const groups = new Map();
  const byDay = $("#sort").value === "new" || $("#sort").value === "old";
  for (const r of list) {
    const k = byDay ? dayKey(r) : "all";
    if (!groups.has(k)) groups.set(k, []);
    groups.get(k).push(r);
  }
  const sections = [];
  for (const [k, items] of groups) {
    const head = k === "all" ? null : (() => {
      const [a, b] = dayLabel(k);
      const len = items.reduce((s, r) => s + (r.duration_s || 0), 0);
      return el("div", { class: "day-head" }, el("h2", {}, el("mark", {}, a)), b ? el("span", {}, b) : null,
        el("span", {}, `· ${items.length} recording${items.length === 1 ? "" : "s"} · ${fmtDur(len)}`));
    })();
    sections.push(el("section", { class: "day" }, head, el("div", { class: "grid" }, items.map(card))));
  }
  main.replaceChildren(...sections);
}

function card(r) {
  const thumb = el("div", { class: "thumb" },
    r.poster_url ? el("img", { src: r.poster_url, alt: "", loading: "lazy" })
      : el("div", { class: "placeholder" }, r.indexed ? "No preview" : "Indexing…"),
    el("span", { class: "play", "aria-hidden": "true" }, svg('<path d="M7 4.5v15l12-7.5z"/>')),
    el("span", { class: "dur" }, fmtDur(r.duration_s)));
  return el("button", { class: "card", type: "button", "aria-label": `Play ${r.title}`, onclick: () => openPlayer(r.id) },
    thumb,
    el("div", { class: "card-body" },
      el("div", { class: "card-title" }, r.title),
      el("div", { class: "meta" }, el("span", {}, timeOf(r)), el("span", {}, r.app), el("span", {}, fmtSize(r.size_bytes))),
      el("div", { class: "tags" }, tags(r))));
}

function tags(r) {
  const out = [];
  if (r.missing) out.push(el("span", { class: "chip warn" }, "File missing"));
  if (r.audio && r.audio.mic) out.push(el("span", { class: "chip mic", title: r.audio.mic }, "Mic"));
  if (r.audio && r.audio.system_audio) out.push(el("span", { class: "chip sys" }, "System audio"));
  if (r.camera) out.push(el("span", { class: "chip cam", title: r.camera }, "Camera"));
  if (r.upload && r.upload.state === "uploading") out.push(el("span", { class: "chip up" }, `Uploading ${pct(r.upload)}%`));
  else if (r.upload && r.upload.state === "error") out.push(el("span", { class: "chip warn" }, "Upload failed"));
  else if (r.drive) out.push(el("span", { class: "chip drive" }, r.drive.shared ? "On Drive · shared" : "On Drive"));
  if (!out.length) out.push(el("span", { class: "chip" }, "No audio"));
  return out;
}

function renderLive() {
  const box = $("#live"), l = state.live;
  if (!l) { box.hidden = true; return; }
  box.hidden = false;
  box.classList.toggle("paused", l.paused);
  box.replaceChildren(el("span", { class: "dot" }), el("span", {}, l.paused ? "PAUSED" : "REC"),
    el("span", {}, fmtDur(l.elapsed_s)), el("span", { class: "what" }, l.window_title ? `${l.app} — ${l.window_title}` : l.app));
}

// ---------- player ----------
function openPlayer(id, push = true) {
  const r = state.all.find((x) => x.id === id);
  if (!r) return;
  if (state.current && state.current.id !== id) closeTrim();
  state.current = r;
  const v = $("#p-video");
  $("#p-missing").hidden = !r.missing;
  v.hidden = r.missing;
  if (!r.missing && v.dataset.src !== r.video_url) {
    v.src = r.video_url; v.dataset.src = r.video_url; v.dataset.id = r.id; if (r.poster_url) v.poster = r.poster_url;
  }
  $("#p-title").value = r.title;
  setHint();
  const rows = [
    ["Recorded", r.created_at ? new Date(r.created_at).toLocaleString(undefined, { dateStyle: "medium", timeStyle: "short" }) : "–"],
    ["Length", fmtDur(r.duration_s)],
    ["Size", fmtSize(r.size_bytes)],
    ["Frame", r.width ? `${r.width} × ${r.height}` : "–"],
    ["Window", r.window_title ? `${r.app} — ${r.window_title}` : r.app],
    ["Mic", (r.audio && r.audio.mic) || "Off"],
    ["System", r.audio && r.audio.system_audio ? "On" : "Off"],
    ["Camera", r.camera || "Off"],
    ["Drive", r.drive ? (r.drive.share_link || "Uploaded") : "Not uploaded"],
    ["File", r.file],
  ];
  if (r.trimmed) rows.splice(2, 0, ["Trimmed", `${fmtT(r.trimmed.from_s)} → ${fmtT(r.trimmed.to_s)} of ${fmtDur(r.trimmed.source_duration_s)}`]);
  $("#p-details").replaceChildren(...rows.flatMap(([k, val]) => [el("dt", {}, k), el("dd", {}, val)]));
  for (const b of ["#p-reveal", "#p-open", "#p-download", "#p-copy-path", "#p-trim"]) $(b).disabled = r.missing;
  renderDrive(r);
  renderTrimStatus(r);
  const i = state.shown.findIndex((x) => x.id === id);
  $("#p-prev").disabled = i <= 0; $("#p-next").disabled = i < 0 || i >= state.shown.length - 1;
  const sheet = $("#player");
  if (sheet.hidden) { sheet.hidden = false; document.body.style.overflow = "hidden"; $("#p-close").focus(); }
  if (push && location.hash !== `#${id}`) history.pushState({ id }, "", `#${id}`);
}

// ---------- Google Drive ----------
const pct = (u) => Math.floor((u.sent * 100) / Math.max(u.total, 1));
const driveIcon = () => el("span", { class: "ic", "aria-hidden": "true" },
  svg('<path d="M7 18h10a4 4 0 0 0 .5-7.97A6 6 0 0 0 6.1 9.5 4.5 4.5 0 0 0 7 18z"/><path d="M12 15V10M9.5 12.5 12 10l2.5 2.5"/>'));

function renderDrive(r) {
  const box = $("#p-drive"), d = state.drive || {};
  const kids = [el("div", { class: "drive-head" }, driveIcon(), "Google Drive")];
  const act = (path, body) => api(`/api/recordings/${encodeURIComponent(r.id)}/${path}`, body || {});

  if (!d.connected) {
    kids.push(el("p", {}, "Upload this recording and get a link you can send to anyone."));
    kids.push(el("div", { class: "drive-row" },
      el("button", { class: "btn orange", onclick: () => { if (!d.client) return openSetup(); sessionStorage.setItem("capscreen-return", location.hash); location.href = "/drive/connect"; } }, "Connect Google Drive"),
      d.client ? el("button", { class: "linkish", onclick: openSetup }, "Use another client file") : null));
  } else if (r.upload && r.upload.state === "uploading") {
    const u = r.upload;
    kids.push(el("div", { class: "progress", role: "progressbar", "aria-valuenow": pct(u), "aria-valuemin": 0, "aria-valuemax": 100 },
      el("i", { style: `width:${pct(u)}%` })));
    kids.push(el("div", { class: "drive-row" },
      el("span", { class: "mono-note" }, `Uploading ${pct(u)}% · ${fmtSize(u.sent)} of ${fmtSize(u.total)}`),
      el("button", { class: "linkish", onclick: () => act("cancel").then(refreshNow) }, "Cancel")));
  } else if (r.upload && r.upload.state === "error") {
    kids.push(el("p", {}, `Upload failed: ${r.upload.error}`));
    kids.push(el("div", { class: "drive-row" },
      el("button", { class: "btn orange", onclick: () => act("upload").then(refreshNow).catch((e) => toast(e.message, true)) }, "Try again"),
      el("button", { class: "linkish", onclick: () => act("cancel").then(refreshNow) }, "Dismiss")));
  } else if (r.drive) {
    const dr = r.drive;
    if (dr.outdated) {
      kids.push(el("p", { class: "drive-note" }, "Drive still has the version from before you trimmed it."));
      kids.push(el("div", { class: "drive-row" }, el("button", { class: "btn orange", onclick: async () => {
        try { Object.assign(r, await act("upload")); renderDrive(r); render(); } catch (e) { toast(e.message, true); }
      } }, "Upload trimmed version")));
    }
    const field = el("input", { readonly: true, value: dr.share_link, "aria-label": "Share link" });
    field.addEventListener("focus", () => field.select());
    kids.push(el("div", { class: `link-field${dr.shared ? "" : " off"}` }, field,
      el("button", { onclick: () => copy(dr.share_link, "Share link"), disabled: !dr.shared }, "Copy link")));
    const toggle = el("div", { class: "toggle", role: "switch", tabindex: 0, "aria-checked": String(!!dr.shared) },
      el("span", { class: "sw" }, dr.shared ? "ON" : "OFF"),
      el("span", {}, dr.shared ? "Anyone with the link can view" : "Link sharing is off. Only you can open it"));
    const flip = async () => {
      try { const u = await act("share", { shared: !dr.shared }); Object.assign(r, u); renderDrive(r); render(); toast(u.drive.shared ? "Link sharing on" : "Link sharing off"); }
      catch (e) { toast(e.message, true); refreshNow(); }
    };
    toggle.addEventListener("click", flip);
    toggle.addEventListener("keydown", (e) => { if (e.key === " " || e.key === "Enter") { e.preventDefault(); flip(); } });
    kids.push(toggle);
    kids.push(el("div", { class: "drive-row" },
      el("a", { class: "btn", href: dr.web_view_link, target: "_blank", rel: "noopener", style: "display:inline-flex;align-items:center;text-decoration:none;color:inherit" }, "Open in Drive"),
      el("span", { class: "mono-note" }, `Uploaded ${new Date(dr.uploaded_at).toLocaleString(undefined, { dateStyle: "medium", timeStyle: "short" })}`)));
  } else {
    kids.push(el("p", {}, "Uploads to a \"capscreen\" folder in your Drive and makes a view-only link."));
    kids.push(el("div", { class: "drive-row" },
      el("button", { class: "btn orange", disabled: r.missing, onclick: async () => {
        try { Object.assign(r, await act("upload")); renderDrive(r); render(); } catch (e) { toast(e.message, true); }
      } }, "Upload to Drive")));
  }
  if (d.connected) {
    kids.push(el("div", { class: "account" }, el("span", {}, d.account || "Connected"),
      el("button", { class: "linkish", onclick: disconnect }, "Disconnect")));
  }
  box.replaceChildren(...kids);
}

async function disconnect() {
  if (!confirm("Disconnect Google Drive? Files already uploaded stay in your Drive and their links keep working.")) return;
  try { await api("/api/drive/logout", {}); toast("Google Drive disconnected"); refreshNow(); }
  catch (e) { toast(e.message, true); }
}

function openSetup() {
  $("#d-file").value = ""; $("#d-file-name").textContent = "No file chosen"; $("#d-connect").disabled = true;
  $("#drive-setup").hidden = false;
}

let setupJSON = null;
$("#d-file").addEventListener("change", async () => {
  const f = $("#d-file").files[0];
  if (!f) return;
  $("#d-file-name").textContent = f.name;
  setupJSON = await f.text();
  $("#d-connect").disabled = false;
});
$("#d-cancel").addEventListener("click", () => ($("#drive-setup").hidden = true));
$("#d-connect").addEventListener("click", async () => {
  try {
    await api("/api/drive/client", { json: setupJSON });
    sessionStorage.setItem("capscreen-return", location.hash);
    location.href = "/drive/connect";
  } catch (e) { toast(e.message, true); }
});

async function refreshNow() {
  try {
    const d = await api("/api/library");
    const prev = state.all;
    state.all = d.recordings; state.drive = d.drive || {}; state.live = d.recording_now;
    afterRefresh(prev);
    render(); renderLive();
    if (state.current) { const c = state.all.find((x) => x.id === state.current.id); if (c) openPlayer(c.id, false); }
  } catch { /* ignore */ }
}

function closePlayer(push = true) {
  const v = $("#p-video");
  closeTrim();
  v.pause(); v.removeAttribute("src"); v.removeAttribute("poster"); delete v.dataset.id; delete v.dataset.src; v.load();
  $("#player").hidden = true; document.body.style.overflow = "";
  state.current = null;
  if (push && location.hash) history.pushState({}, "", location.pathname);
}

function step(d) {
  if (!state.current) return;
  const i = state.shown.findIndex((x) => x.id === state.current.id);
  const n = state.shown[i + d];
  if (n) openPlayer(n.id);
}

function setHint(saved) {
  const h = $("#p-title-hint");
  h.textContent = saved ? "Saved" : "Press Return to save. The file name doesn't change.";
  h.classList.toggle("saved", !!saved);
}

async function saveTitle() {
  const r = state.current; if (!r) return;
  const title = $("#p-title").value;
  if (title.trim() === r.title) return;
  try {
    const u = await api(`/api/recordings/${encodeURIComponent(r.id)}/title`, { title });
    Object.assign(r, u);
    $("#p-title").value = u.title;
    setHint(true);
    render();
  } catch (e) { toast(e.message, true); }
}

let confirmAction = null;
function askConfirm(title, body, okLabel, okClass, action) {
  $("#c-title").textContent = title; $("#c-body").textContent = body;
  $("#c-ok").textContent = okLabel; $("#c-ok").className = `btn ${okClass}`;
  confirmAction = action;
  $("#confirm").hidden = false; $("#c-cancel").focus();
}

function confirmTrash() {
  const r = state.current; if (!r) return;
  askConfirm("Move to Trash?", `"${r.title}" goes to the Trash, with its poster and details. You can put it back from the Trash.`
    + (r.drive ? " The copy on Google Drive stays there." : ""), "Move to Trash", "coral", doTrash);
}

async function doTrash() {
  const r = state.current;
  if (!r) return;
  try {
    const i = state.shown.findIndex((x) => x.id === r.id);
    await api(`/api/recordings/${encodeURIComponent(r.id)}/trash`, {});
    const next = state.shown[i + 1] || state.shown[i - 1];
    state.all = state.all.filter((x) => x.id !== r.id);
    render();
    toast("Moved to the Trash");
    if (next) openPlayer(next.id); else closePlayer();
  } catch (e) { toast(e.message, true); }
}

// ---------- trim ----------
const trim = { open: false, start: 0, end: 0, dur: 0, previewing: false };
const fmtT = (s) => {
  if (s == null || isNaN(s)) return "–";
  const m = Math.floor(s / 60), r = s - m * 60;
  return `${m}:${r.toFixed(1).padStart(4, "0")}`;
};
const vid = () => $("#p-video");

function openTrim() {
  const v = vid(), r = state.current;
  if (!r || r.missing) return;
  const begin = () => {
    trim.dur = v.duration || r.duration_s || 0;
    if (!trim.dur) return toast("The video hasn't loaded yet", true);
    Object.assign(trim, { open: true, start: 0, end: trim.dur, previewing: false });
    $("#trim").hidden = false; $("#p-trim").disabled = true;
    renderTrim();
    $("#trim").scrollIntoView({ block: "nearest" });
  };
  if (isNaN(v.duration) && !r.duration_s) v.addEventListener("loadedmetadata", begin, { once: true }); else begin();
}

function closeTrim() {
  trim.open = false; trim.previewing = false;
  $("#trim").hidden = true; $("#p-trim").disabled = !!(state.current && state.current.missing);
}

function renderTrim() {
  if (!trim.open) return;
  const pc = (t) => `${(t / trim.dur) * 100}%`;
  $("#t-cut-l").style.cssText = `left:0;width:${pc(trim.start)}`;
  $("#t-keep").style.cssText = `left:${pc(trim.start)};width:${pc(trim.end - trim.start)}`;
  $("#t-cut-r").style.cssText = `left:${pc(trim.end)};right:0`;
  $("#t-h-start").style.left = pc(trim.start);
  $("#t-h-end").style.left = pc(trim.end);
  $("#t-head").style.left = pc(Math.min(vid().currentTime || 0, trim.dur));
  for (const [h, t] of [["#t-h-start", trim.start], ["#t-h-end", trim.end]]) {
    $(h).setAttribute("aria-valuemin", 0); $(h).setAttribute("aria-valuemax", trim.dur.toFixed(1));
    $(h).setAttribute("aria-valuenow", t.toFixed(1)); $(h).setAttribute("aria-valuetext", fmtT(t));
  }
  $("#t-start").textContent = fmtT(trim.start); $("#t-end").textContent = fmtT(trim.end);
  $("#t-len").textContent = fmtT(trim.end - trim.start);
  const busy = !!(state.current && state.current.trim && state.current.trim.state === "trimming");
  const unchanged = trim.start < 0.05 && trim.end > trim.dur - 0.05;
  $("#t-save").disabled = busy || unchanged; $("#t-copy").disabled = busy || unchanged;
}

const MIN_KEEP = 0.5;
function setStart(t) { trim.start = Math.max(0, Math.min(t, trim.end - MIN_KEEP)); renderTrim(); }
function setEnd(t) { trim.end = Math.min(trim.dur, Math.max(t, trim.start + MIN_KEEP)); renderTrim(); }

function trackTime(e) {
  const box = $("#t-track").getBoundingClientRect();
  return Math.max(0, Math.min(1, (e.clientX - box.left) / box.width)) * trim.dur;
}

for (const [id, set, which] of [["#t-h-start", setStart, "start"], ["#t-h-end", setEnd, "end"]]) {
  const h = $(id);
  h.addEventListener("pointerdown", (e) => {
    e.preventDefault(); e.stopPropagation(); h.setPointerCapture(e.pointerId); vid().pause(); trim.previewing = false;
    const move = (ev) => { set(trackTime(ev)); vid().currentTime = trim[which]; };
    const up = () => { h.removeEventListener("pointermove", move); h.removeEventListener("pointerup", up); };
    h.addEventListener("pointermove", move); h.addEventListener("pointerup", up);
  });
  h.addEventListener("keydown", (e) => {
    const step = e.shiftKey ? 1 : 0.1;
    if (e.key === "ArrowLeft" || e.key === "ArrowRight") {
      e.preventDefault(); e.stopPropagation();
      set(trim[which] + (e.key === "ArrowLeft" ? -step : step)); vid().currentTime = trim[which];
    }
  });
}
$("#t-track").addEventListener("pointerdown", (e) => {
  if (e.target.classList.contains("t-handle")) return;
  vid().currentTime = trackTime(e); renderTrim();
});

$("#p-trim").addEventListener("click", openTrim);
$("#t-cancel").addEventListener("click", closeTrim);
$("#t-reset").addEventListener("click", () => { trim.start = 0; trim.end = trim.dur; renderTrim(); });
$("#t-set-start").addEventListener("click", () => setStart(vid().currentTime));
$("#t-set-end").addEventListener("click", () => setEnd(vid().currentTime));
$("#t-preview").addEventListener("click", () => {
  const v = vid(); trim.previewing = true; v.currentTime = trim.start; v.play();
});
vid().addEventListener("timeupdate", () => {
  if (!trim.open) return;
  const v = vid();
  if (trim.previewing && v.currentTime >= trim.end) { v.pause(); trim.previewing = false; v.currentTime = trim.end; }
  renderTrim();
});
vid().addEventListener("pause", () => { if (trim.previewing && vid().currentTime < trim.end - 0.2) trim.previewing = false; });

async function submitTrim(mode) {
  const r = state.current; if (!r) return;
  vid().pause();
  try {
    const u = await api(`/api/recordings/${encodeURIComponent(r.id)}/trim`, { start: trim.start, end: trim.end, mode });
    Object.assign(r, u);
    renderTrimStatus(r); renderTrim(); render();
  } catch (e) { toast(e.message, true); }
}
$("#t-copy").addEventListener("click", () => submitTrim("copy"));
$("#t-save").addEventListener("click", () => {
  const r = state.current; if (!r) return;
  askConfirm("Trim this video?",
    `Keeps ${fmtT(trim.start)} → ${fmtT(trim.end)} (${fmtT(trim.end - trim.start)}). The untrimmed original goes to the Trash, so you can still put it back.`
    + (r.drive ? " The copy on Google Drive isn't changed." : ""), "Trim video", "teal", () => submitTrim("replace"));
});

function renderTrimStatus(r) {
  const st = $("#t-status"), t = r.trim;
  if (!t || t.mode === "copy-result") { st.hidden = true; return; }
  if (!trim.open) openTrim();
  st.hidden = false;
  st.classList.toggle("error", t.state === "error");
  if (t.state === "trimming") {
    const p = Math.round((t.progress || 0) * 100);
    st.replaceChildren(el("span", {}, `Trimming… ${p}%`),
      el("div", { class: "progress" }, el("i", { style: `width:${p}%` })));
  } else {
    st.replaceChildren(el("span", {}, `Trim failed: ${t.error} `),
      el("button", { class: "linkish", onclick: () => api(`/api/recordings/${encodeURIComponent(r.id)}/trim-dismiss`, {}).then(refreshNow) }, "Dismiss"));
  }
}

// Watch trim jobs finish: a replaced video reloads in place; a copy opens.
const trimWatch = new Map();   // id → mode
function afterRefresh(prev) {
  for (const r of prev) if (r.trim && r.trim.state === "trimming") trimWatch.set(r.id, r.trim.mode);
  for (const [id, mode] of [...trimWatch]) {
    const now = state.all.find((x) => x.id === id);
    if (now && now.trim && now.trim.state === "trimming") continue;
    trimWatch.delete(id);
    if (now && now.trim && now.trim.state === "error") continue;
    if (mode === "replace") {
      toast("Trimmed. The original is in the Trash");
      if (state.current && state.current.id === id) { closeTrim(); openPlayer(id, false); }
    } else {
      const copy = state.all.find((x) => x.trim && x.trim.mode === "copy-result");
      toast("Saved a trimmed copy");
      if (copy) { api(`/api/recordings/${encodeURIComponent(copy.id)}/trim-dismiss`, {}); openPlayer(copy.id); }
    }
  }
}

// ---------- wiring ----------
$("#q").addEventListener("input", render);
$("#sort").addEventListener("change", render);
$("#p-close").addEventListener("click", () => closePlayer());
$("#p-prev").addEventListener("click", () => step(-1));
$("#p-next").addEventListener("click", () => step(1));
$("#p-title-form").addEventListener("submit", (e) => { e.preventDefault(); saveTitle(); $("#p-title").blur(); });
$("#p-title").addEventListener("blur", saveTitle);
$("#p-title").addEventListener("input", () => setHint(false));
$("#p-copy-path").addEventListener("click", () => state.current && copy(state.current.path, "File path"));
$("#p-download").addEventListener("click", () => { if (state.current) location.href = state.current.download_url; });
$("#p-reveal").addEventListener("click", () => state.current && api(`/api/recordings/${encodeURIComponent(state.current.id)}/reveal`, {}).catch((e) => toast(e.message, true)));
$("#p-open").addEventListener("click", () => state.current && api(`/api/recordings/${encodeURIComponent(state.current.id)}/open`, {}).catch((e) => toast(e.message, true)));
$("#p-trash").addEventListener("click", confirmTrash);
$("#c-cancel").addEventListener("click", () => ($("#confirm").hidden = true));
$("#c-ok").addEventListener("click", () => { $("#confirm").hidden = true; const a = confirmAction; confirmAction = null; if (a) a(); });
$("#confirm").addEventListener("click", (e) => { if (e.target.id === "confirm") $("#confirm").hidden = true; });

document.addEventListener("keydown", (e) => {
  if (!$("#confirm").hidden) { if (e.key === "Escape") $("#confirm").hidden = true; return; }
  if (!$("#drive-setup").hidden) { if (e.key === "Escape") $("#drive-setup").hidden = true; return; }
  if ($("#player").hidden) {
    if (e.key === "/" && document.activeElement !== $("#q")) { e.preventDefault(); $("#q").focus(); }
    return;
  }
  const typing = document.activeElement && document.activeElement.tagName === "INPUT";
  if (trim.open && !typing && (e.key === "i" || e.key === "o")) {
    e.preventDefault(); (e.key === "i" ? setStart : setEnd)(vid().currentTime); return;
  }
  if (e.key === "Escape") { if (typing) $("#p-title").blur(); else closePlayer(); }
  else if (!typing && e.key === "ArrowLeft" && e.metaKey) step(-1);
  else if (!typing && e.key === "ArrowRight" && e.metaKey) step(1);
  else if (!typing && e.key === " " && document.activeElement !== $("#p-video")) {
    e.preventDefault(); const v = $("#p-video"); v.paused ? v.play() : v.pause();
  }
});

window.addEventListener("popstate", () => {
  const id = location.hash.slice(1);
  if (id) openPlayer(id, false); else if (!$("#player").hidden) closePlayer(false);
});

// Live: refresh the in-progress badge every second, the list every 5s (picks up new recordings and renames
// made elsewhere) without disturbing an open player.
let tick = 0;
setInterval(async () => {
  tick++;
  if (state.live && !state.live.paused) { state.live.elapsed_s++; renderLive(); }
  const trimming = state.all.some((r) => r.trim && r.trim.state === "trimming");
  if (tick % 5 === 0 || state.live || state.indexing || uploading() || trimming) {
    try {
      const d = await api("/api/library");
      const changed = JSON.stringify(d.recordings) !== JSON.stringify(state.all) || d.indexing !== state.indexing
        || JSON.stringify(d.drive) !== JSON.stringify(state.drive);
      state.live = d.recording_now; state.indexing = d.indexing; state.drive = d.drive || {}; renderLive();
      if (changed) {
        const prev = state.all;
        state.all = d.recordings;
        afterRefresh(prev);
        if (state.current) { const c = state.all.find((r) => r.id === state.current.id); if (c && document.activeElement !== $("#p-title")) openPlayer(c.id, false); }
        render();
      }
    } catch { /* server gone; keep the page as is */ }
  }
}, 1000);

// Coming back from Google sign-in: /?drive_connected=… or /?drive_error=…
const params = new URLSearchParams(location.search);
if (params.has("drive_connected") || params.has("drive_error")) {
  const back = sessionStorage.getItem("capscreen-return") || location.hash;
  sessionStorage.removeItem("capscreen-return");
  history.replaceState({}, "", location.pathname + back);
  if (params.has("drive_error")) toast(params.get("drive_error"), true);
  else toast(`Google Drive connected${params.get("drive_connected") ? ` as ${params.get("drive_connected")}` : ""}`);
}

// Deep link: /?trim=5,20#<id> opens the player with the trim bar (handles at 5s and 20s if given).
load().then(() => {
  const id = location.hash.slice(1);
  if (!id) return;
  openPlayer(id, false);
  if (params.has("trim")) {
    const [a, b] = (params.get("trim") || "").split(",").map(Number);
    openTrim();
    if (!isNaN(b)) setEnd(b);
    if (!isNaN(a)) setStart(a);
  }
});
