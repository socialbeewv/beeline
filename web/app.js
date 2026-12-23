// Beeline phone app. Talks to QuickBooks Time through the Beeline sign-in service (same address),
// with each person's own sign-in. Nothing is stored on a server: sign-in tokens stay on this phone.
"use strict";

const ORIGIN = location.origin;
const KEY = { creds: "beeline.creds", verifier: "beeline.verifier", qbo: "beeline.qbo", qboVerifier: "beeline.qboVerifier", recent: "beeline.recent",
  itemByJob: "beeline.itemByJob", lastItem: "beeline.lastItem" };
const ARROW = " › ";

const S = {
  creds: null, user: null, jobs: [], jobById: new Map(), field: null, items: [], filters: new Map(),
  open: null, today: [], loading: false, error: null, busy: false,
};

// ---------- small helpers ----------
const $ = (id) => document.getElementById(id);
const esc = (s) => String(s ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);
const load = (k, d) => { try { const v = localStorage.getItem(k); return v ? JSON.parse(v) : d; } catch { return d; } };
const save = (k, v) => { try { localStorage.setItem(k, JSON.stringify(v)); } catch {} };
const drop = (k) => { try { localStorage.removeItem(k); } catch {} };
const pad = (n) => String(n).padStart(2, "0");

function iso(d) {
  const off = -d.getTimezoneOffset();
  const sign = off >= 0 ? "+" : "-";
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}T${pad(d.getHours())}:${pad(d.getMinutes())}:${pad(d.getSeconds())}` +
    `${sign}${pad(Math.floor(Math.abs(off) / 60))}:${pad(Math.abs(off) % 60)}`;
}
const ymd = (d) => `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
const clock = (d) => d.toLocaleTimeString([], { hour: "numeric", minute: "2-digit" });
const hhmm = (d) => `${pad(d.getHours())}:${pad(d.getMinutes())}`;
function dur(sec) {
  sec = Math.max(0, Math.round(sec));
  const h = Math.floor(sec / 3600), m = Math.floor((sec % 3600) / 60);
  return h ? `${h}h ${pad(m)}m` : `${m}m`;
}
const clientOf = (path) => (path || "").split(ARROW)[0];

function toast(msg) {
  const t = $("toast");
  t.textContent = msg;
  t.hidden = false;
  clearTimeout(toast.timer);
  toast.timer = setTimeout(() => (t.hidden = true), 2600);
}

function showError(msg) {
  S.error = msg;
  const b = $("errorBar");
  b.hidden = !msg;
  b.textContent = msg || "";
}

/// A typed "HH:MM" (from a time box) as today's date; null if empty, in the future, or before `earliest`.
function timeToday(value, earliest) {
  if (!value) return null;
  const [h, m] = value.split(":").map(Number);
  if (Number.isNaN(h) || Number.isNaN(m)) return null;
  const d = new Date();
  d.setHours(h, m, 0, 0);
  if (d > new Date()) return null;
  if (earliest && d < earliest) return null;
  return d;
}

// ---------- sign-in ----------
function randomHex() {
  const a = new Uint8Array(32);
  crypto.getRandomValues(a);
  return [...a].map((b) => b.toString(16).padStart(2, "0")).join("");
}
async function sha256hex(text) {
  const d = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return [...new Uint8Array(d)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

async function signIn() {
  const verifier = randomHex();
  save(KEY.verifier, { v: verifier, at: Date.now() });
  const state = await sha256hex(verifier);
  window.open(`${ORIGIN}/start?state=${state}`, "_blank");
  pollClaim();
}

async function pollClaim() {
  const pending = load(KEY.verifier, null);
  if (!pending || Date.now() - pending.at > 5 * 60 * 1000) { drop(KEY.verifier); return; }
  $("signInStatus").textContent = "Finish signing in, then come back here. This page will update on its own.";
  $("signInBtn").disabled = true;
  for (let i = 0; i < 150; i++) {
    try {
      const r = await fetch(`${ORIGIN}/claim`, { method: "POST", headers: { "content-type": "application/json" },
        body: JSON.stringify({ verifier: pending.v }) });
      if (r.ok) {
        const body = await r.json();
        drop(KEY.verifier);
        $("signInBtn").disabled = false;
        if (body.error || !body.access_token) {
          $("signInStatus").textContent = `Not connected: ${body.error || "no access was granted"}`;
          return;
        }
        setCreds(body);
        await start();
        return;
      }
    } catch {}
    await new Promise((res) => setTimeout(res, 2000));
  }
  drop(KEY.verifier);
  $("signInBtn").disabled = false;
  $("signInStatus").textContent = "Sign-in timed out. Tap the button to try again.";
}

function setCreds(b) {
  S.creds = {
    access: b.access_token,
    refresh: b.refresh_token || S.creds?.refresh,
    expires: Date.now() + (Number(b.expires_in) || 864000) * 1000,
  };
  save(KEY.creds, S.creds);
}

async function refreshIfNeeded(force) {
  if (!S.creds?.refresh) return false;
  if (!force && S.creds.expires - Date.now() > 24 * 3600 * 1000) return true;
  const r = await fetch(`${ORIGIN}/refresh`, { method: "POST", headers: { "content-type": "application/json" },
    body: JSON.stringify({ refresh_token: S.creds.refresh, access_token: S.creds.access }) });
  if (!r.ok) return false;
  setCreds(await r.json());
  return true;
}

function signOut() {
  drop(KEY.creds);
  S.creds = null;
  S.user = null;
  S.open = null;
  closeSheet();
  render();
}

// ---------- QuickBooks Time ----------
async function api(method, path, { query, body } = {}, retried = false) {
  await refreshIfNeeded(false).catch(() => {});
  const qs = query ? "?" + new URLSearchParams(query).toString() : "";
  const init = { method, headers: { authorization: "Bearer " + S.creds.access } };
  if (body) { init.headers["content-type"] = "application/json"; init.body = JSON.stringify(body); }
  const r = await fetch(`${ORIGIN}/api/${path}${qs}`, init);
  if (r.status === 401 && !retried) {
    if (await refreshIfNeeded(true).catch(() => false)) return api(method, path, { query, body }, true);
    signOut();
    throw new Error("Your sign-in expired. Please sign in again.");
  }
  const json = await r.json().catch(() => ({}));
  if (!r.ok && r.status !== 207 && r.status !== 417) {
    throw new Error(json?.error?.message || json?.error || `QuickBooks Time answered ${r.status}`);
  }
  return json;
}
const results = (json, key) => Object.values(json?.results?.[key] || {});
function checkItem(item) {
  if (!item) throw new Error("QuickBooks Time returned no result");
  const code = Number(item._status_code ?? 200);
  if (code < 200 || code >= 300) {
    const msg = item._status_message || `error ${code}`;
    throw new Error(item._status_extra ? `${msg}: ${item._status_extra}` : msg);
  }
  return item;
}
const parseDate = (s) => (s ? new Date(s) : null);

async function loadUser() {
  const json = await api("GET", "current_user");
  const u = results(json, "users")[0];
  const perms = u.permissions || {};
  S.user = { id: u.id, name: [u.first_name, u.last_name].filter(Boolean).join(" ") || `User ${u.id}`,
    isManager: ["admin", "status_box", "manage_timesheets", "approve_timesheets"].some((k) => perms[k] === true) };
}

async function loadJobs() {
  let all = [], page = 1, more = true;
  while (more && page <= 50) {
    const json = await api("GET", "jobcodes", { query: { active: "yes", type: "regular", limit: 200, page } });
    all = all.concat(results(json, "jobcodes"));
    more = !!json.more;
    page++;
  }
  const byId = new Map(all.map((j) => [j.id, j]));
  const path = (id) => {
    const parts = [];
    let cur = id, n = 0;
    while (byId.has(cur) && n < 6) { const j = byId.get(cur); parts.unshift(j.name); cur = j.parent_id; n++; }
    return parts.join(ARROW);
  };
  S.jobs = all.filter((j) => !j.has_children).map((j) => ({ id: j.id, name: j.name, path: path(j.id) }))
    .sort((a, b) => a.path.localeCompare(b.path, undefined, { sensitivity: "base" }));
  S.jobById = new Map(S.jobs.map((j) => [j.id, j]));
}

async function loadServiceItems() {
  const json = await api("GET", "customfields", { query: { active: "yes", applies_to: "timesheet", limit: 200 } });
  const fields = results(json, "customfields").filter((f) => (f.type || "managed-list") === "managed-list");
  const f = fields.find((x) => /service item/i.test(x.name)) || fields.find((x) => /service/i.test(x.name));
  S.field = f ? { id: f.id, name: f.name || "Service Item" } : null;
  S.items = [];
  if (!S.field) return;
  let page = 1, more = true;
  while (more && page <= 20) {
    const j = await api("GET", "customfielditems", { query: { customfield_id: S.field.id, active: "yes", limit: 200, page } });
    S.items = S.items.concat(results(j, "customfielditems").filter((i) => i.name).map((i) => ({ id: i.id, name: i.name })));
    more = !!j.more;
    page++;
  }
  S.items.sort((a, b) => a.name.localeCompare(b.name, undefined, { sensitivity: "base" }));
}

/// Service items allowed for one job (all items if the account doesn't limit them).
async function itemsFor(jobId) {
  if (!S.field) return [];
  if (!S.filters.has(jobId)) {
    let allowed = null;
    try {
      const json = await api("GET", "customfielditem_jobcode_filters", { query: { jobcode_ids: jobId } });
      for (const f of results(json, "customfielditem_jobcode_filters")) {
        if (f.id === jobId) {
          const ids = f.filtered_customfielditems?.[String(S.field.id)];
          if (Array.isArray(ids) && ids.length) allowed = new Set(ids.map(Number));
        }
      }
    } catch {}
    S.filters.set(jobId, allowed);
  }
  const allowed = S.filters.get(jobId);
  return allowed ? S.items.filter((i) => allowed.has(i.id)) : S.items;
}

const itemOf = (ts) => (S.field ? ts?.customfields?.[String(S.field.id)] || "" : "");
const cf = (item) => (S.field && item ? { [String(S.field.id)]: item } : undefined);

async function loadOpen() {
  const since = new Date(Date.now() - 7 * 86400000);
  const json = await api("GET", "timesheets", { query: { user_ids: S.user.id, on_the_clock: "yes", start_date: ymd(since) } });
  const t = results(json, "timesheets").find((x) => !x.end);
  S.open = t ? { id: t.id, jobId: t.jobcode_id, start: parseDate(t.start), notes: t.notes || "", item: itemOf(t) } : null;
}

async function timesheetsBetween(from, to) {
  let out = [], page = 1, more = true;
  while (more && page <= 10) {
    const json = await api("GET", "timesheets", { query: { user_ids: S.user.id, start_date: ymd(from), end_date: ymd(to),
      on_the_clock: "both", limit: 200, page } });
    out = out.concat(results(json, "timesheets"));
    more = !!json.more;
    page++;
  }
  return out.map((t) => ({ id: t.id, jobId: t.jobcode_id, start: parseDate(t.start), end: parseDate(t.end),
    seconds: Number(t.duration) || 0, notes: t.notes || "", item: itemOf(t), manual: t.type === "manual" }));
}

async function loadToday() {
  const today = new Date();
  S.today = (await timesheetsBetween(today, today)).sort((a, b) => (a.start || 0) - (b.start || 0));
}

const jobPath = (id) => S.jobById.get(id)?.path || `Job ${id}`;

// ---------- actions ----------
async function run(label, fn) {
  if (S.busy) return;
  S.busy = true;
  renderStatus();
  try {
    await fn();
    showError(null);
    if (label) toast(label);
  } catch (e) {
    showError(e.message || String(e));
  } finally {
    S.busy = false;
    await refresh(true);
  }
}

async function postTimesheet(fields) {
  const json = await api("POST", "timesheets", { body: { data: [fields] } });
  return checkItem(results(json, "timesheets")[0]);
}
async function putTimesheet(fields) {
  const json = await api("PUT", "timesheets", { body: { data: [fields] } });
  return checkItem(results(json, "timesheets")[0]);
}
async function deleteTimesheet(id) {
  const json = await api("DELETE", "timesheets", { query: { ids: id } });
  const r = results(json, "timesheets")[0];
  if (r) checkItem(r);
}

function rememberJob(jobId, item) {
  const recent = load(KEY.recent, []).filter((x) => x !== jobId);
  recent.unshift(jobId);
  save(KEY.recent, recent.slice(0, 6));
  if (item) {
    const m = load(KEY.itemByJob, {});
    m[jobId] = item;
    save(KEY.itemByJob, m);
    save(KEY.lastItem, item);
  }
}

/// Clock in to a job, or switch to it (closing the current timesheet at the same moment).
async function clockInTo(jobId, at, item) {
  await loadOpen();
  if (S.open && at <= S.open.start) at = new Date();
  if (S.open) {
    await putTimesheet({ id: S.open.id, end: iso(at), notes: S.open.notes, customfields: cf(S.open.item) });
  }
  const fields = { user_id: S.user.id, jobcode_id: jobId, type: "regular", start: iso(at), end: "", notes: "" };
  if (cf(item)) fields.customfields = cf(item);
  await postTimesheet(fields);
  rememberJob(jobId, item);
}

async function clockOut(at) {
  await loadOpen();
  if (!S.open) return;
  if (at <= S.open.start) at = new Date();
  await putTimesheet({ id: S.open.id, end: iso(at), notes: S.open.notes, customfields: cf(S.open.item) });
}

async function setItem(item) {
  if (!S.open) return;
  await putTimesheet({ id: S.open.id, customfields: cf(item) });
  rememberJob(S.open.jobId, item);
}

async function saveNotes(text) {
  if (!S.open) return;
  await putTimesheet({ id: S.open.id, notes: text });
}

/// Works out what moving the current start time does to earlier timesheets (same rules as the Mac app):
/// earlier timesheets that overlap are shortened, and ones fully covered are removed.
async function planStartFix(newStart) {
  await loadOpen();
  const open = S.open;
  if (!open) throw new Error("You're not clocked in.");
  const old = open.start;
  const dayBefore = new Date(Math.min(newStart, old) - 86400000);
  const finished = (await timesheetsBetween(dayBefore, old))
    .filter((e) => e.id !== open.id && !e.manual && e.start && e.end);
  const trims = [], removals = [];
  let stretch = null;
  const lines = [`${clientOf(jobPath(open.jobId))} starts at ${clock(newStart)} instead of ${clock(old)}.`];
  let needsConfirm = false;
  if (newStart < old) {
    const overlapping = finished.filter((e) => e.end > new Date(+newStart + 1000) && e.start < old)
      .sort((a, b) => a.start - b.start);
    for (const e of overlapping) {
      if (e.start >= new Date(+newStart - 30000)) {
        removals.push(e);
        lines.push(`Removes ${clientOf(jobPath(e.jobId))}, ${clock(e.start)}–${clock(e.end)}.`);
        needsConfirm = true;
      } else {
        trims.push(e);
        lines.push(`${clientOf(jobPath(e.jobId))} ends at ${clock(newStart)} instead of ${clock(e.end)}.`);
        if (Math.abs(e.end - old) > 90000) needsConfirm = true;
      }
    }
    if (trims.length > 1) needsConfirm = true;
  } else {
    stretch = finished.find((e) => Math.abs(e.end - old) <= 90000) || null;
    if (stretch) lines.push(`${clientOf(jobPath(stretch.jobId))} ends at ${clock(newStart)} instead of ${clock(old)}.`);
  }
  return { open, old, start: newStart, trims, removals, stretch, lines, needsConfirm };
}

async function applyStartFix(plan) {
  const { open, start } = plan;
  const removed = [], trimmed = [];
  try {
    for (const e of plan.removals) { await deleteTimesheet(e.id); removed.push(e); }
    for (const e of plan.trims) {
      await putTimesheet({ id: e.id, end: iso(start), customfields: cf(e.item) });
      trimmed.push(e);
    }
    await moveOpenStart(open, start);
    if (plan.stretch) {
      try { await putTimesheet({ id: plan.stretch.id, end: iso(start), customfields: cf(plan.stretch.item) }); } catch {}
    }
  } catch (err) {
    // Put earlier timesheets back the way they were.
    for (const e of trimmed) { try { await putTimesheet({ id: e.id, end: iso(e.end), customfields: cf(e.item) }); } catch {} }
    for (const e of removed) {
      try {
        const f = { user_id: S.user.id, jobcode_id: e.jobId, type: "regular", start: iso(e.start), end: iso(e.end), notes: e.notes };
        if (cf(e.item)) f.customfields = cf(e.item);
        await postTimesheet(f);
      } catch {}
    }
    throw new Error(`QuickBooks didn't accept ${clock(start)} (${err.message}). Nothing was changed.`);
  }
}

/// Changes the open timesheet's start and checks it stuck; otherwise re-creates it at the new start.
async function moveOpenStart(open, start) {
  let firstErr = null;
  try {
    await putTimesheet({ id: open.id, start: iso(start), end: "", customfields: cf(open.item) });
    await loadOpen();
    if (S.open && S.open.id === open.id && Math.abs(S.open.start - start) < 90000) return;
  } catch (e) { firstErr = e; }
  await deleteTimesheet(open.id);
  const f = { user_id: S.user.id, jobcode_id: open.jobId, type: "regular", start: iso(start), end: "", notes: open.notes };
  if (cf(open.item)) f.customfields = cf(open.item);
  try {
    await postTimesheet(f);
  } catch (e) {
    try { await postTimesheet({ ...f, start: iso(open.start) }); } catch {}
    throw firstErr || e;
  }
}

// ---------- rendering ----------
let tickTimer = null;

function render() {
  const signedIn = !!S.creds && !!S.user;
  $("loading").hidden = !S.starting;
  $("signedIn").hidden = !signedIn || S.reportOpen || S.itemsOpen;
  $("reportScreen").hidden = !signedIn || !S.reportOpen;
  $("itemsScreen").hidden = !signedIn || !S.itemsOpen;
  $("menuBtn").hidden = !signedIn;
  $("signedOut").hidden = signedIn || S.starting;
  if (signedIn) { renderStatus(); renderToday(); }
}

function renderStatus() {
  const c = $("statusCard");
  if (!S.user) return;
  if (!S.open) {
    c.innerHTML = `
      <div class="label"><span class="dot off"></span>Not clocked in</div>
      <div class="client">Hi ${esc(S.user.name.split(" ")[0])}</div>
      <button class="btn primary big" id="clockInBtn" ${S.busy ? "disabled" : ""}>Clock in</button>`;
    $("clockInBtn").onclick = () => openPicker("in");
    return;
  }
  const o = S.open;
  const path = jobPath(o.jobId);
  const parts = path.split(ARROW);
  c.innerHTML = `
    <div class="label"><span class="dot"></span>On the clock</div>
    <div class="client">${esc(parts[0])}</div>
    ${parts.length > 1 ? `<div class="path">${esc(parts.slice(1).join(ARROW))}</div>` : ""}
    ${ymd(o.start) !== ymd(new Date()) ? `<div class="error-bar" style="margin:10px 0 0">Still clocked in since ${esc(o.start.toLocaleString([], { weekday: "short", hour: "numeric", minute: "2-digit" }))}. Forgot to clock out? Tap Clock out and set when you stopped.</div>` : ""}
    <div class="timer" id="timer">${dur((Date.now() - o.start) / 1000)}</div>
    <button class="since" id="sinceBtn">since ${esc(clock(o.start))} &#9998;</button>
    ${S.field ? `<div class="field"><label>${esc(S.field.name)}</label>
      <button class="btn" id="itemBtn" style="width:100%;text-align:left">${esc(o.item || "Choose…")}</button></div>` : ""}
    <div class="field"><label>What are you working on?</label>
      <textarea id="notes" placeholder="Notes for this timesheet">${esc(o.notes)}</textarea>
      <div class="row" style="justify-content:flex-end;margin-top:8px">
        <button class="btn small" id="saveNotesBtn" hidden>Save notes</button></div></div>
    <div class="grid2">
      <button class="btn primary" id="switchBtn" ${S.busy ? "disabled" : ""}>Switch</button>
      <button class="btn danger" id="outBtn" ${S.busy ? "disabled" : ""}>Clock out</button>
    </div>`;
  $("switchBtn").onclick = () => openPicker("switch");
  $("outBtn").onclick = openClockOut;
  $("sinceBtn").onclick = openStartFix;
  if (S.field) $("itemBtn").onclick = () => openItemPicker(o.jobId, o.item, (item) => run("Service item saved", () => setItem(item)));
  const notes = $("notes"), btn = $("saveNotesBtn");
  notes.oninput = () => (btn.hidden = notes.value === o.notes);
  btn.onclick = () => run("Notes saved", () => saveNotes(notes.value));
}

function renderToday() {
  const list = $("todayList");
  let total = 0;
  const now = Date.now();
  list.innerHTML = S.today.length ? "" : `<li class="muted">Nothing yet today.</li>`;
  for (const t of S.today) {
    const live = !t.end;
    const secs = live && t.start ? (now - t.start) / 1000 : (t.start && t.end ? (t.end - t.start) / 1000 : t.seconds);
    total += secs;
    const li = document.createElement("li");
    if (live) li.className = "live";
    li.innerHTML = `<div><div>${esc(clientOf(jobPath(t.jobId)))}</div>
      <div class="t">${t.start ? esc(clock(t.start)) : ""}${t.end ? "–" + esc(clock(t.end)) : live ? " – now" : ""}${t.item ? " · " + esc(t.item) : ""}</div></div>
      <div class="d">${dur(secs)}</div>`;
    list.appendChild(li);
  }
  $("todayTotal").textContent = dur(total);
}

function tick() {
  if (S.open && $("timer")) $("timer").textContent = dur((Date.now() - S.open.start) / 1000);
}

// ---------- sheets ----------
function openSheet(html) {
  $("sheetBody").innerHTML = html;
  $("sheet").hidden = false;
  $("sheetBackdrop").hidden = false;
}
function closeSheet() {
  $("sheet").hidden = true;
  $("sheetBackdrop").hidden = true;
  $("sheetBody").innerHTML = "";
}

/// Client picker for clocking in or switching, with an optional earlier start time.
function openPicker(mode) {
  const earliest = mode === "switch" && S.open ? new Date(+S.open.start + 60000) : null;
  openSheet(`
    <h2>${mode === "switch" ? "Switch to" : "Clock in to"}</h2>
    <div class="seg" id="whenSeg"><button class="on" data-w="now">Now</button><button data-w="earlier">Earlier</button></div>
    <div class="field" id="whenField" hidden>
      <label>${mode === "switch" ? "Switched at" : "Started at"}</label>
      <input type="time" id="whenTime" value="${hhmm(new Date(Date.now() - 15 * 60000))}">
    </div>
    <div class="field"><input type="search" id="q" placeholder="Search clients" autocomplete="off"></div>
    <div id="pickList"></div>`);
  let earlier = false;
  $("whenSeg").onclick = (e) => {
    const w = e.target.dataset?.w;
    if (!w) return;
    earlier = w === "earlier";
    [...$("whenSeg").children].forEach((b) => b.classList.toggle("on", b.dataset.w === w));
    $("whenField").hidden = !earlier;
  };
  const draw = () => {
    const q = $("q").value.trim().toLowerCase();
    const recentIds = load(KEY.recent, []).filter((id) => S.jobById.has(id) && id !== S.open?.jobId);
    const match = (j) => !q || j.path.toLowerCase().includes(q);
    const recent = q ? [] : recentIds.map((id) => S.jobById.get(id)).filter(match);
    const rest = S.jobs.filter((j) => match(j) && j.id !== S.open?.jobId && (q || !recentIds.includes(j.id)));
    const row = (j) => {
      const p = j.path.split(ARROW);
      return `<li><button data-id="${j.id}">${esc(p[0])}${p.length > 1 ? `<span class="sub">${esc(p.slice(1).join(ARROW))}</span>` : ""}</button></li>`;
    };
    $("pickList").innerHTML =
      (recent.length ? `<div class="section-title">Recent</div><ul class="list">${recent.map(row).join("")}</ul>` : "") +
      `<div class="section-title">${q ? "Matches" : "All clients"}</div>` +
      (rest.length ? `<ul class="list">${rest.map(row).join("")}</ul>` : `<p class="muted">No clients match.</p>`);
  };
  $("q").oninput = draw;
  draw();
  $("pickList").onclick = async (e) => {
    const b = e.target.closest("button[data-id]");
    if (!b) return;
    const jobId = Number(b.dataset.id);
    let at = new Date();
    if (earlier) {
      at = timeToday($("whenTime").value, earliest);
      if (!at) {
        toast(earliest ? `Pick a time after ${clock(S.open.start)} that has passed` : "Pick a time that has already passed");
        return;
      }
    }
    if (!S.field) {
      closeSheet();
      return run(mode === "switch" ? "Switched" : "Clocked in", () => clockInTo(jobId, at, null));
    }
    const remembered = load(KEY.itemByJob, {})[jobId] || load(KEY.lastItem, "");
    openItemPicker(jobId, remembered, (item) => run(mode === "switch" ? "Switched" : "Clocked in", () => clockInTo(jobId, at, item)));
  };
}

async function openItemPicker(jobId, current, onPick) {
  openSheet(`<h2>${esc(S.field.name)}</h2><p class="muted small">${esc(clientOf(jobPath(jobId)))}</p><div id="itemList" class="muted">Loading&hellip;</div>`);
  const items = await itemsFor(jobId);
  const list = $("itemList");
  if (!list) return;
  if (!items.length) { list.textContent = "No service items are set up for this client in QuickBooks Time."; return; }
  const sorted = current && items.some((i) => i.name === current)
    ? [items.find((i) => i.name === current), ...items.filter((i) => i.name !== current)] : items;
  list.className = "";
  list.innerHTML = `<ul class="list">${sorted.map((i) =>
    `<li><button data-name="${esc(i.name)}" class="${i.name === current ? "chosen" : ""}">${esc(i.name)}${i.name === current ? " ✓" : ""}</button></li>`).join("")}</ul>`;
  list.onclick = (e) => {
    const b = e.target.closest("button[data-name]");
    if (!b) return;
    closeSheet();
    onPick(b.dataset.name);
  };
}

const localDT = (d) => `${ymd(d)}T${hhmm(d)}`;

/// Clock out now, or at an earlier time, including a time on an earlier day
/// (for when someone forgot to clock out and stayed on the clock overnight).
function openClockOut() {
  const o = S.open;
  const startedEarlierDay = ymd(o.start) !== ymd(new Date());
  // Suggest 5:30 PM on the day they started if they were left on overnight, otherwise now.
  let suggested = new Date();
  if (startedEarlierDay) {
    suggested = new Date(o.start); suggested.setHours(17, 30, 0, 0);
    if (suggested <= o.start) suggested = new Date(+o.start + 60 * 60000);
  }
  openSheet(`
    <h2>Clock out</h2>
    ${startedEarlierDay ? `<div class="summary"><p>You've been on the clock since <b>${esc(o.start.toLocaleString([], { weekday: "short", month: "short", day: "numeric", hour: "numeric", minute: "2-digit" }))}</b>. If you forgot to clock out, set when you actually stopped.</p></div>` : ""}
    <div class="field"><label>${startedEarlierDay ? "I stopped working at" : "Clock out at an earlier time"}</label>
      <input type="datetime-local" id="outTime" value="${localDT(suggested)}" min="${localDT(new Date(+o.start + 60000))}" max="${localDT(new Date())}">
      <button class="btn ${startedEarlierDay ? "primary" : ""} big" id="outAt">Clock out at this time</button></div>
    <button class="btn ${startedEarlierDay ? "" : "primary"} big" id="outNow">Clock out now</button>`);
  $("outNow").onclick = () => { closeSheet(); run("Clocked out", () => clockOut(new Date())); };
  $("outAt").onclick = () => {
    const v = $("outTime").value;
    const at = v ? new Date(v) : null;
    if (!at || isNaN(at) || at <= o.start || at > new Date()) return toast(`Pick a time between ${clock(o.start)} and now`);
    closeSheet();
    run(`Clocked out at ${at.toLocaleString([], { weekday: "short", hour: "numeric", minute: "2-digit" })}`, () => clockOut(at));
  };
}

function openStartFix() {
  const o = S.open;
  openSheet(`
    <h2>Change start time</h2>
    <p class="muted small">${esc(clientOf(jobPath(o.jobId)))} started at ${esc(clock(o.start))}. If you forgot to switch or clock in, set when you really started.</p>
    <div class="field"><label>Started at</label><input type="time" id="fixTime" value="${hhmm(o.start)}"></div>
    <div id="fixPlan"></div>
    <button class="btn primary big" id="fixNext">Continue</button>`);
  $("fixNext").onclick = async () => {
    const dayStart = new Date(); dayStart.setHours(0, 0, 0, 0);
    const at = timeToday($("fixTime").value, dayStart);
    if (!at || Math.abs(at - new Date()) < 60000) return toast("Pick a time today that has already passed");
    if (Math.abs(at - o.start) < 30000) return closeSheet();
    $("fixNext").disabled = true;
    $("fixNext").textContent = "Checking…";
    let plan;
    try {
      plan = await planStartFix(at);
    } catch (e) {
      closeSheet();
      return showError(e.message);
    }
    if (!plan.needsConfirm) {
      closeSheet();
      return run(`Start moved to ${clock(at)}`, () => applyStartFix(plan));
    }
    $("fixPlan").innerHTML = `<div class="summary">${plan.lines.map((l) => `<p>${esc(l)}</p>`).join("")}</div>`;
    $("fixNext").disabled = false;
    $("fixNext").textContent = "Save changes";
    $("fixNext").onclick = () => { closeSheet(); run(`Start moved to ${clock(at)}`, () => applyStartFix(plan)); };
  };
}

function openMenu() {
  openSheet(`
    <h2>${esc(S.user.name)}</h2>
    <button class="btn big" id="reportBtn">Time report</button>
    ${S.user.isManager ? `<button class="btn big" id="itemsBtn">Service items</button>` : ""}
    <button class="btn big" id="reloadBtn">Refresh</button>
    <button class="btn big danger" id="signOutBtn">Sign out on this phone</button>
    <p class="muted small" style="margin-top:16px">Tip: add Beeline to your home screen. On iPhone, tap Share, then Add to Home Screen. On Android, tap the menu, then Add to Home screen.</p>`);
  $("reloadBtn").onclick = () => { closeSheet(); refresh(true); };
  $("reportBtn").onclick = () => { closeSheet(); openReport(); };
  if ($("itemsBtn")) $("itemsBtn").onclick = () => { closeSheet(); openItems(); };
  $("signOutBtn").onclick = signOut;
}

// ---------- time report ----------
let teamCache = null;
async function loadTeam() {
  if (teamCache) return teamCache;
  let all = [], page = 1, more = true;
  while (more && page <= 10) {
    const json = await api("GET", "users", { query: { active: "yes", limit: 200, page } });
    all = all.concat(results(json, "users"));
    more = !!json.more;
    page++;
  }
  teamCache = all.map((u) => ({ id: u.id, name: [u.first_name, u.last_name].filter(Boolean).join(" ") || `User ${u.id}` }))
    .sort((a, b) => a.name.localeCompare(b.name));
  return teamCache;
}

function rangeDates(kind) {
  const today = new Date(); today.setHours(0, 0, 0, 0);
  const monday = new Date(today); monday.setDate(today.getDate() - ((today.getDay() + 6) % 7));
  const add = (d, n) => { const x = new Date(d); x.setDate(x.getDate() + n); return x; };
  switch (kind) {
    case "lastweek": return [add(monday, -7), add(monday, -1)];
    case "last14": return [add(today, -13), today];
    case "thismonth": return [new Date(today.getFullYear(), today.getMonth(), 1), today];
    case "lastmonth": return [new Date(today.getFullYear(), today.getMonth() - 1, 1), new Date(today.getFullYear(), today.getMonth(), 0)];
    case "custom": {
      const f = $("reportFrom").value, t = $("reportTo").value;
      if (!f || !t) return null;
      const [a, b] = [new Date(f + "T00:00:00"), new Date(t + "T00:00:00")];
      return a <= b ? [a, b] : [b, a];
    }
    default: return [monday, today];
  }
}

async function openReport() {
  S.reportOpen = true;
  render();
  window.scrollTo(0, 0);
  const who = $("reportWho");
  who.innerHTML = `<option value="${S.user.id}">${esc(S.user.name)} (me)</option>`;
  if (S.user.isManager) {
    try {
      const team = await loadTeam();
      who.innerHTML = `<option value="all">Everyone</option>` +
        team.map((u) => `<option value="${u.id}" ${u.id === S.user.id ? "selected" : ""}>${esc(u.name)}${u.id === S.user.id ? " (me)" : ""}</option>`).join("");
    } catch (e) { toast("Couldn't load the team list"); }
  }
  $("reportWhoField").hidden = !S.user.isManager;
  const t = new Date();
  $("reportFrom").value = ymd(new Date(t.getFullYear(), t.getMonth(), 1));
  $("reportTo").value = ymd(t);
}

async function runReport() {
  const range = rangeDates($("reportRange").value);
  if (!range) return toast("Pick both dates");
  const [from, to] = range;
  const whoVal = $("reportWho").value;
  const team = S.user.isManager ? await loadTeam().catch(() => []) : [];
  const people = whoVal === "all" ? team : [team.find((u) => String(u.id) === whoVal) || { id: S.user.id, name: S.user.name }];
  $("reportRun").disabled = true;
  $("reportRun").textContent = "Loading…";
  $("reportPrint").disabled = true;
  try {
    let sheets = [], jobs = {}, page = 1, more = true;
    while (more && page <= 40) {
      const json = await api("GET", "timesheets", { query: {
        user_ids: people.map((p) => p.id).join(","), start_date: ymd(from), end_date: ymd(to),
        on_the_clock: "both", limit: 200, page } });
      sheets = sheets.concat(results(json, "timesheets"));
      Object.assign(jobs, json.supplemental_data?.jobcodes || {});
      more = !!json.more;
      page++;
    }
    const jobName = (id) => {
      const parts = []; let cur = id, n = 0;
      while (jobs[cur] && n < 6) { parts.unshift(jobs[cur].name); cur = jobs[cur].parent_id; n++; }
      return parts.length ? parts : (S.jobById.get(id)?.path.split(ARROW) || [`Job ${id}`]);
    };
    const now = new Date();
    const rows = sheets.map((t) => {
      const start = parseDate(t.start), end = parseDate(t.end);
      const secs = start && end ? (end - start) / 1000 : start && !end && t.type !== "manual" ? (now - start) / 1000 : Number(t.duration) || 0;
      const path = jobName(t.jobcode_id);
      return { user: t.user_id, date: t.date || (start ? ymd(start) : ""), start, end, live: !end && t.type !== "manual",
        manual: t.type === "manual", secs, client: path[0], sub: path.slice(1).join(ARROW), item: itemOf(t), notes: t.notes || "" };
    }).sort((a, b) => (a.date + (a.start ? a.start.toISOString() : "")).localeCompare(b.date + (b.start ? b.start.toISOString() : "")));
    $("reportOut").innerHTML = reportHTML(people, rows, from, to);
    $("reportPrint").disabled = false;
  } catch (e) {
    toast(e.message);
  } finally {
    $("reportRun").disabled = false;
    $("reportRun").textContent = "Show report";
  }
}

function reportHTML(people, rows, from, to) {
  const hrs = (s) => (s / 3600).toFixed(2);
  const fmtDay = (d) => new Date(d + "T00:00:00").toLocaleDateString([], { weekday: "short", month: "short", day: "numeric" });
  const longDate = (d) => d.toLocaleDateString([], { month: "short", day: "numeric", year: "numeric" });
  const sumBy = (list, key) => {
    const m = new Map();
    for (const r of list) { const k = key(r) || "(none)"; m.set(k, (m.get(k) || 0) + r.secs); }
    return [...m.entries()].sort((a, b) => b[1] - a[1]);
  };
  const summaryTable = (title, entries, total) => `<table><thead><tr><th>${esc(title)}</th><th class="n">Hours</th></tr></thead><tbody>
    ${entries.map(([k, v]) => `<tr><td>${esc(k)}</td><td class="n">${hrs(v)}</td></tr>`).join("")}
    <tr class="total"><td>Total</td><td class="n">${hrs(total)}</td></tr></tbody></table>`;
  const total = rows.reduce((a, r) => a + r.secs, 0);
  let html = `<h1>Time report</h1>
    <p class="meta">${esc(longDate(from))} – ${esc(longDate(to))} · ${people.length > 1 ? `${people.length} people` : esc(people[0]?.name || "")} · ${hrs(total)} hours · printed ${esc(new Date().toLocaleString([], { dateStyle: "medium", timeStyle: "short" }))}</p>`;
  if (people.length > 1) {
    const byPerson = people.map((p) => [p.name, rows.filter((r) => r.user === p.id).reduce((a, r) => a + r.secs, 0)])
      .filter(([, v]) => v > 0).sort((a, b) => b[1] - a[1]);
    html += `<h3><span>Everyone</span><span>${hrs(total)} h</span></h3>` + summaryTable("Person", byPerson, total) +
      summaryTable("Client", sumBy(rows, (r) => r.client), total);
  }
  for (const p of people) {
    const mine = rows.filter((r) => r.user === p.id);
    if (people.length > 1 && !mine.length) continue;
    const mt = mine.reduce((a, r) => a + r.secs, 0);
    html += `<h3><span>${esc(p.name)}</span><span>${hrs(mt)} h</span></h3>`;
    if (!mine.length) { html += `<p class="meta">No time in this range.</p>`; continue; }
    html += `<div class="report-scroll"><table><thead><tr><th>Time</th><th>Client</th>${S.field ? `<th>${esc(S.field.name)}</th>` : ""}<th class="n">Hours</th></tr></thead><tbody>`;
    let day = "";
    for (const r of mine) {
      if (r.date !== day) {
        day = r.date;
        const dt = mine.filter((x) => x.date === day).reduce((a, x) => a + x.secs, 0);
        html += `<tr class="day"><td colspan="${S.field ? 3 : 2}">${esc(fmtDay(day))}</td><td class="n">${hrs(dt)}</td></tr>`;
      }
      const when = r.manual ? "Manual entry" : `${r.start ? esc(clock(r.start)) : ""}–${r.end ? esc(clock(r.end)) : "now"}`;
      html += `<tr><td>${when}</td><td>${esc(r.client)}${r.sub ? `<div class="notes">${esc(r.sub)}</div>` : ""}${r.notes ? `<div class="notes">${esc(r.notes)}</div>` : ""}</td>
        ${S.field ? `<td>${esc(r.item)}</td>` : ""}<td class="n">${hrs(r.secs)}</td></tr>`;
    }
    html += `<tr class="total"><td colspan="${S.field ? 3 : 2}">Total</td><td class="n">${hrs(mt)}</td></tr></tbody></table></div>`;
    html += summaryTable("Client", sumBy(mine, (r) => r.client), mt);
    if (S.field) html += summaryTable(S.field.name, sumBy(mine, (r) => r.item), mt);
  }
  return html;
}

$("reportRange").onchange = () => ($("reportCustom").hidden = $("reportRange").value !== "custom");
$("reportRun").onclick = runReport;
$("reportPrint").onclick = () => window.print();
$("reportClose").onclick = () => { S.reportOpen = false; $("reportOut").innerHTML = ""; render(); };

// ---------- service items (admins, QuickBooks Online) ----------
const Q = { creds: null, items: [], accounts: [], incomeAccount: null };

function setQbo(b) {
  Q.creds = { access: b.access_token, refresh: b.refresh_token || Q.creds?.refresh,
    expires: Date.now() + (Number(b.expires_in) || 3600) * 1000, realm: b.realm_id || Q.creds?.realm };
  save(KEY.qbo, Q.creds);
}

async function qboRefresh() {
  if (!Q.creds?.refresh) return false;
  const r = await fetch(`${ORIGIN}/qbo/refresh`, { method: "POST", headers: { "content-type": "application/json" },
    body: JSON.stringify({ refresh_token: Q.creds.refresh }) });
  if (!r.ok) return false;
  setQbo(await r.json());
  return true;
}

async function qbo(method, kind, { query, body } = {}, retried = false) {
  if (Q.creds.expires - Date.now() < 120000) await qboRefresh().catch(() => {});
  const qs = new URLSearchParams({ minorversion: "75" });
  if (query) qs.set("query", query);
  const init = { method, headers: { authorization: "Bearer " + Q.creds.access } };
  if (body) { init.headers["content-type"] = "application/json"; init.body = JSON.stringify(body); }
  const r = await fetch(`${ORIGIN}/qbo/api/v3/company/${Q.creds.realm}/${kind}?${qs}`, init);
  if (r.status === 401 && !retried) {
    if (await qboRefresh().catch(() => false)) return qbo(method, kind, { query, body }, true);
    drop(KEY.qbo); Q.creds = null;
    throw new Error("Your QuickBooks Online connection expired. Connect again.");
  }
  const json = await r.json().catch(() => ({}));
  const fault = json?.Fault?.Error?.[0];
  if (!r.ok || fault) throw new Error(fault ? (fault.Detail || fault.Message) : `QuickBooks Online answered ${r.status}`);
  return json;
}

async function connectQbo() {
  const verifier = randomHex();
  save(KEY.qboVerifier, { v: verifier, at: Date.now() });
  window.open(`${ORIGIN}/qbo/start?state=${await sha256hex(verifier)}`, "_blank");
  pollQboClaim();
}

async function pollQboClaim() {
  const pending = load(KEY.qboVerifier, null);
  if (!pending || Date.now() - pending.at > 5 * 60 * 1000) { drop(KEY.qboVerifier); return; }
  if ($("itemsBody")) $("itemsBody").innerHTML = `<p class="muted">Finish connecting in the other tab, then come back here. This page updates on its own.</p>`;
  for (let i = 0; i < 150; i++) {
    try {
      const r = await fetch(`${ORIGIN}/claim`, { method: "POST", headers: { "content-type": "application/json" },
        body: JSON.stringify({ verifier: pending.v }) });
      if (r.ok) {
        const b = await r.json();
        drop(KEY.qboVerifier);
        if (b.error || !b.access_token || !b.realm_id) { toast(`Not connected: ${b.error || "no access was granted"}`); return renderItems(); }
        setQbo(b);
        return loadItems();
      }
    } catch {}
    await new Promise((res) => setTimeout(res, 2000));
  }
  drop(KEY.qboVerifier);
  renderItems();
}

function openItems() {
  if (!S.user?.isManager) return toast("Only admins and managers can manage service items");
  S.itemsOpen = true;
  render();
  window.scrollTo(0, 0);
  renderItemsSimple();
}

/// Service items are kept in QuickBooks Online. Beeline shows the current list (from QuickBooks Time)
/// and opens QuickBooks' own Products & services page to add, rename or remove them.
function renderItemsSimple() {
  const body = $("itemsBody");
  if (!body) return;
  body.innerHTML = `
    <a class="btn primary big" style="display:block;text-align:center;text-decoration:none" href="https://qbo.intuit.com/app/items" target="_blank" rel="noopener">Open Products &amp; services in QuickBooks</a>
    <div class="summary" style="margin-top:14px">
      <p><b>Add:</b> New &rarr; Service &rarr; type the name &rarr; Save and close.</p>
      <p><b>Remove:</b> find the item, open the Action menu &rarr; Make inactive. Past timesheets stay correct.</p>
      <p><b>Rename:</b> Action menu &rarr; Edit &rarr; change the name &rarr; Save and close.</p>
    </div>
    <div class="row between" style="margin-top:6px">
      <div class="section-title">In Beeline now (${S.items.length})</div>
      <button class="btn ghost" id="itemsRefresh">Refresh</button>
    </div>
    <div>${S.items.map((i) => `<div class="item-row"><div class="name">${esc(i.name)}</div></div>`).join("") || `<p class="muted">No service items found.</p>`}</div>`;
  $("itemsRefresh").onclick = async () => {
    $("itemsRefresh").textContent = "Refreshing\u2026";
    try { S.filters.clear(); await loadServiceItems(); toast("Service items refreshed"); } catch (e) { toast(e.message); }
    renderItemsSimple();
  };
}

async function loadItems() {
  $("itemsBody").innerHTML = `<p class="muted">Loading from QuickBooks Online&hellip;</p>`;
  try {
    const [items, accts] = await Promise.all([
      qbo("GET", "query", { query: "select * from Item where Type = 'Service' and Active in (true, false) maxresults 1000" }),
      qbo("GET", "query", { query: "select * from Account where AccountType = 'Income' and Active = true maxresults 200" }),
    ]);
    Q.items = (items.QueryResponse?.Item || []).sort((a, b) => a.Name.localeCompare(b.Name, undefined, { sensitivity: "base" }));
    Q.accounts = accts.QueryResponse?.Account || [];
    // New items use the income account most existing service items use.
    const counts = {};
    for (const it of Q.items) if (it.Active && it.IncomeAccountRef?.value) counts[it.IncomeAccountRef.value] = (counts[it.IncomeAccountRef.value] || 0) + 1;
    const best = Object.entries(counts).sort((a, b) => b[1] - a[1])[0]?.[0];
    Q.incomeAccount = best || Q.accounts[0]?.Id || null;
  } catch (e) {
    toast(e.message);
  }
  renderItems();
}

function renderItems() {
  const body = $("itemsBody");
  if (!body) return;
  if (!Q.creds) {
    body.innerHTML = `<p>Service items live in QuickBooks Online, so Beeline needs a one-time connection there (admins only).</p>
      <button class="btn primary big" id="qboConnect">Connect QuickBooks Online</button>`;
    $("qboConnect").onclick = connectQbo;
    return;
  }
  const active = Q.items.filter((i) => i.Active), archived = Q.items.filter((i) => !i.Active);
  const acctOptions = Q.accounts.map((a) => `<option value="${esc(a.Id)}" ${a.Id === Q.incomeAccount ? "selected" : ""}>${esc(a.Name)}</option>`).join("");
  body.innerHTML = `
    <div class="field"><label>Add a service item</label>
      <div class="row"><input type="text" id="newItem" placeholder="e.g. Drone Footage" maxlength="100"><button class="btn primary" id="addItem">Add</button></div></div>
    ${Q.accounts.length > 1 ? `<details><summary>Income account for new items</summary>
      <div class="field"><select id="itemAccount">${acctOptions}</select></div></details>` : ""}
    <div class="section-title">Active (${active.length})</div>
    <div>${active.map((i) => `<div class="item-row"><div class="name">${esc(i.Name)}</div>
      <button class="btn" data-rename="${esc(i.Id)}">Rename</button>
      <button class="btn danger" data-archive="${esc(i.Id)}">Remove</button></div>`).join("") || `<p class="muted">No service items yet.</p>`}</div>
    ${archived.length ? `<details><summary>Removed (${archived.length})</summary>
      ${archived.map((i) => `<div class="item-row archived"><div class="name">${esc(i.Name.replace(/ \(deleted.*\)$/, ""))}</div>
        <button class="btn" data-restore="${esc(i.Id)}">Restore</button></div>`).join("")}</details>` : ""}
    <p class="muted small" style="margin-top:16px">Removing hides an item from new timesheets. QuickBooks keeps it, so past timesheets and reports stay correct, and you can restore it anytime.</p>
    <button class="btn ghost" id="qboDisconnect">Disconnect QuickBooks Online on this device</button>`;
  $("addItem").onclick = addItem;
  $("newItem").onkeydown = (e) => { if (e.key === "Enter") addItem(); };
  if ($("itemAccount")) $("itemAccount").onchange = (e) => (Q.incomeAccount = e.target.value);
  $("qboDisconnect").onclick = () => { drop(KEY.qbo); Q.creds = null; renderItems(); };
  body.onclick = (e) => {
    const b = e.target.closest("button");
    if (!b) return;
    const find = (id) => Q.items.find((i) => i.Id === id);
    if (b.dataset.archive) {
      const it = find(b.dataset.archive);
      if (confirmInline(b, `Remove`)) updateItem(it, { Active: false }, `Removed ${it.Name}`);
    } else if (b.dataset.restore) {
      const it = find(b.dataset.restore);
      updateItem(it, { Active: true, Name: it.Name.replace(/ \(deleted.*\)$/, "") }, "Restored");
    } else if (b.dataset.rename) {
      const it = find(b.dataset.rename);
      const row = b.closest(".item-row");
      row.innerHTML = `<input type="text" value="${esc(it.Name)}" maxlength="100" style="flex:1">
        <button class="btn primary">Save</button><button class="btn">Cancel</button>`;
      const [input, saveB, cancelB] = [row.querySelector("input"), ...row.querySelectorAll("button")];
      input.focus();
      cancelB.onclick = (ev) => { ev.stopPropagation(); renderItems(); };
      saveB.onclick = (ev) => {
        ev.stopPropagation();
        const name = input.value.trim();
        if (name && name !== it.Name) updateItem(it, { Name: name }, "Renamed"); else renderItems();
      };
    }
  };
}

/// Two-tap confirm on a button: first tap asks "Sure?", second tap within 4s does it.
function confirmInline(button, label) {
  if (button.dataset.armed) return true;
  button.dataset.armed = "1";
  button.textContent = "Sure?";
  setTimeout(() => { if (button.isConnected) { delete button.dataset.armed; button.textContent = label; } }, 4000);
  return false;
}

async function addItem() {
  const name = $("newItem").value.trim();
  if (!name) return;
  if (/[:\t\n]/.test(name)) return toast("Names can't include colons or tabs");
  const existing = Q.items.find((i) => i.Name.replace(/ \(deleted.*\)$/, "").toLowerCase() === name.toLowerCase());
  if (existing?.Active) return toast(`${existing.Name} already exists`);
  if (existing) return updateItem(existing, { Active: true, Name: name }, `Restored ${name}`);
  if (!Q.incomeAccount) return toast("No income account found in QuickBooks Online");
  $("addItem").disabled = true;
  try {
    await qbo("POST", "item", { body: { Name: name, Type: "Service", IncomeAccountRef: { value: Q.incomeAccount } } });
    toast(`Added ${name}`);
  } catch (e) { toast(e.message); }
  await loadItems();
}

async function updateItem(item, changes, done) {
  try {
    await qbo("POST", "item", { body: { sparse: true, Id: item.Id, SyncToken: item.SyncToken, ...changes } });
    toast(done);
  } catch (e) { toast(e.message); }
  await loadItems();
}

$("itemsClose").onclick = () => { S.itemsOpen = false; render(); };

// ---------- startup ----------
let lastRefresh = 0;
async function refresh(force) {
  if (!S.creds || !S.user) return;
  if (!force && Date.now() - lastRefresh < 20000) return;
  lastRefresh = Date.now();
  try {
    await Promise.all([loadOpen(), loadToday()]);
    if (S.error && !S.busy) { /* keep the last error visible until the next action */ }
  } catch (e) {
    showError(e.message);
  }
  render();
}

async function start() {
  if (!S.creds) { S.starting = false; render(); return; }
  S.starting = true;
  render();
  try {
    await loadUser();
    await Promise.all([loadJobs(), loadServiceItems()]);
    await Promise.all([loadOpen(), loadToday()]);
    lastRefresh = Date.now();
  } catch (e) {
    if (S.user) showError(e.message);
    else $("signInStatus").textContent = `Couldn't load your account: ${e.message}`;
  }
  S.starting = false;
  render();
  if (S.user && location.hash === "#report") openReport();
  if (S.user && location.hash === "#items") openItems();
  clearInterval(tickTimer);
  tickTimer = setInterval(() => { tick(); refresh(false); }, 30000);
}

$("signInBtn").onclick = signIn;
$("menuBtn").onclick = openMenu;
$("sheetBackdrop").onclick = closeSheet;
document.addEventListener("visibilitychange", () => { if (!document.hidden) { tick(); refresh(false); } });

S.creds = load(KEY.creds, null);
if (load(KEY.verifier, null)) pollClaim();
start();
