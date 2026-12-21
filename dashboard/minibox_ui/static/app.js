// MiniBox control panel. Every button sends one request; the server turns it into one `minibox`
// command and returns that command, which is shown in the bottom bar. Once a second the page reads
// /api/state and updates in place. Text from containers only ever goes through textContent.

const $ = (sel, root = document) => root.querySelector(sel);
const $$ = (sel, root = document) => [...root.querySelectorAll(sel)];
const MIB = 1024 * 1024;

let state = null; // last /api/state
let route = { view: "containers", id: null, create: false };
let tab = "shell";
const terms = new Map(); // "console" | "monitor" | container id -> Term

function el(tag, props = {}, ...children) {
  const node = Object.assign(document.createElement(tag), props);
  node.append(...children);
  return node;
}
const set = (node, text) => { if (node.textContent !== text) node.textContent = text; };

// Update a list in place, reusing nodes: replacing them every second would lose focus and clicks.
function sync(parent, items, key, create, update) {
  const old = new Map([...parent.children].map((n) => [n.dataset.key, n]));
  items.forEach((item, i) => {
    const k = String(key(item));
    const node = old.get(k) ?? Object.assign(create(item), {});
    node.dataset.key = k;
    old.delete(k);
    update(node, item);
    if (parent.children[i] !== node) parent.insertBefore(node, parent.children[i] ?? null);
  });
  old.forEach((n) => n.remove());
}

function size(bytes) {
  if (bytes < MIB) return `${Math.round(bytes / 1024)} KB`;
  if (bytes < 1024 * MIB) return `${(bytes / MIB).toFixed(bytes < 10 * MIB ? 1 : 0)} MB`;
  return `${(bytes / 1024 / MIB).toFixed(1)} GB`;
}

// ------------------------------------------------------------------ server

async function api(path, body) {
  let res;
  try {
    res = await fetch(path, body === undefined ? {} : {
      method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body),
    });
  } catch {
    throw Object.assign(new Error("The panel is not running. Start it again: sudo minibox-ui"), { offline: true });
  }
  const data = await res.json().catch(() => ({}));
  if (!res.ok) {
    throw Object.assign(new Error(data.error ?? `The server answered ${res.status}.`), { offline: res.status === 401 });
  }
  return data;
}

function ran(command) {
  if (command) { set($("#last"), command); $("#last").title = command; }
}

let toastTimer;
function toast(message) {
  $("#toast p").textContent = message;
  $("#toast").hidden = false;
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => { $("#toast").hidden = true; }, 10000);
}
$("#toast button").onclick = () => { $("#toast").hidden = true; };

// Run something for a button: show it is busy, report a failure, refresh the page.
async function press(button, work) {
  if (button.getAttribute("aria-busy") === "true") return;
  button.setAttribute("aria-busy", "true");
  try {
    const res = await work();
    ran(res?.command);
    $("#toast").hidden = true;
    return res;
  } catch (e) {
    toast(e.message);
  } finally {
    button.removeAttribute("aria-busy");
    await refresh();
  }
}

let refreshing = null;
let again = false;
function refresh() {
  if (refreshing) { again = true; return refreshing; }
  refreshing = (async () => {
    do {
      again = false;
      try {
        state = await api(`/api/state${route.id ? `?selected=${route.id}` : ""}`);
        $("#offline").hidden = true;
        render();
      } catch (e) {
        set($("#offline"), e.message);
        $("#offline").hidden = false;
      }
    } while (again);
  })().finally(() => { refreshing = null; });
  return refreshing;
}
setInterval(() => { if (!document.hidden) refresh(); }, 1000);
document.addEventListener("visibilitychange", () => { if (!document.hidden) refresh(); });

// ------------------------------------------------------------------ routes

function readRoute() {
  const [view, id] = location.hash.replace(/^#\/?/, "").split("/");
  if (view === "monitor" || view === "console") route = { view, id: null, create: false };
  else route = { view: "containers", id: view === "c" ? id : null, create: view === "new" };
  for (const name of ["containers", "monitor", "console"]) {
    $(`#view-${name}`).hidden = name !== route.view;
    const link = $(`[data-nav=${name}]`);
    if (name === route.view) link.setAttribute("aria-current", "page");
    else link.removeAttribute("aria-current");
  }
  if (route.view !== "containers") {
    if (!terms.has(route.view)) terms.set(route.view, new Term($(`#view-${route.view}`), route.view));
    terms.get(route.view).show();
  }
  if (route.id) showTab(tab);
  refresh();
}
addEventListener("hashchange", readRoute);

// ------------------------------------------------------------------ containers

const current = () => state?.containers.find((c) => c.id === route.id);

function stateLabel(node, c) {
  const names = { oom: "out of memory", pids: "process limit" };
  node.className = `state ${c.trip ? "tripped" : c.status}`;
  set(node, c.trip ? names[c.trip] : c.status === "oom killed" ? "out of memory" : c.status);
}

function render() {
  const { host, containers } = state;
  const live = containers.filter((c) => c.live).length;
  set($("#host"), `${host.name}, ${host.cpus} cores, ${size(host.mem_free)} free, ${live} running`);
  if (route.view === "containers" && !route.id && !route.create) {
    // Nothing chosen: open the newest running container, or the form if there is none.
    const first = containers.find((c) => c.live);
    location.replace(first ? `#/c/${first.id}` : "#/new");
    return;
  }

  sync($("#containers"), containers, (c) => c.id, (c) => {
    const a = el("a", { href: `#/c/${c.id}` }, el("b", { textContent: c.id }), el("span"), el("small"));
    return el("li", {}, a);
  }, (li, c) => {
    const a = li.firstChild;
    if (c.id === route.id) a.setAttribute("aria-current", "page"); else a.removeAttribute("aria-current");
    stateLabel(a.children[1], c);
    set(a.children[2], `${c.image}: ${!idle(c.command) ? c.command : c.live ? "waiting for work" : "used for work in the panel"}`);
  });
  $("#list-empty").hidden = containers.length > 0;
  $("#new-link").setAttribute("aria-current", String(route.create));

  $("#create").hidden = !route.create;
  renderImages();
  if (!ready) startForm();

  const c = current();
  $("#detail").hidden = !c;
  if (route.id && !c) { location.replace("#/"); return; }
  if (c) renderDetail(c);
  // A shell whose container is gone has nothing left to show.
  for (const [key, term] of terms) {
    if (key.startsWith("mb_") && !containers.some((x) => x.id === key)) { term.dispose(); terms.delete(key); }
  }
}

const idle = (command) => command === "sh -c 'while :; do sleep 1; done'";
const NETWORK = { none: "no network", private: "private network", host: "Ubuntu's network" };

function renderDetail(c) {
  if ($("#d-id").dataset.id !== c.id) {
    $("#d-id").replaceChildren(el("span", { textContent: c.id }), el("span"));
    $("#d-id").dataset.id = c.id;
  }
  stateLabel($("#d-id").children[1], { ...c, trip: null });
  const folders = c.binds.map((b) => `${b.src} as ${b.dst} (${b.mode === "ro" ? "read only" : "can change it"})`);
  set($("#d-facts"), [
    `Image ${c.image}`, NETWORK[c.network] + (c.ip ? ` ${c.ip}` : ""),
    folders.length ? `shares ${folders.join(", ")}` : "no shared folders",
    idle(c.command) ? "" : `runs ${c.command}`,
  ].filter(Boolean).join("; "));

  const can = { pause: c.status === "running", resume: c.status === "paused", stop: c.live, again: true, remove: true };
  for (const [act, yes] of Object.entries(can)) {
    const b = $(`.head .actions [data-act=${act}]`);
    b.disabled = !yes;
    if (act === "resume") b.hidden = c.status !== "paused";
    if (act === "pause") b.hidden = c.status === "paused";
  }

  $("#d-trip").hidden = !c.trip;
  if (c.trip === "oom") {
    set($("#d-trip p"), `The kernel ended this container: it needed more than its ${c.limits.mem ?? ""} of memory.`);
  } else if (c.trip === "pids") {
    set($("#d-trip p"), `The kernel refused to start more than ${c.limits.pids} processes.`);
  }
  $("#d-ended").hidden = c.live || c.trip === "oom";
  set($("#d-ended"), {
    "oom killed": "It ran out of memory and the kernel ended it.",
    stopped: "You stopped it. Its files and output are kept until you remove it.",
    exited: `Its command finished with exit code ${c.exit_code ?? "unknown"}. Its files and output are kept until you remove it.`,
  }[c.status] ?? "It is starting.");
  $("#d-live").hidden = !c.usage;
  $("#side").style.gridColumn = c.usage ? "" : "1 / -1";

  if (c.usage) renderUsage(c);
  sync($("#procs"), state.processes, (p) => p.pid, (p) => {
    const end = el("button", { className: "button", textContent: "End" });
    end.onclick = () => press(end, () => api(`/api/c/${route.id}/end`, { pid: Number(end.dataset.inner) }));
    return el("tr", {}, el("td", { className: "num" }), el("td", { className: "num" }), el("td"),
      el("td", { className: "num" }), el("td", {}, end));
  }, (tr, p) => {
    const [inner, pid, command, mem, end] = tr.children;
    set(inner, String(p.inner ?? "?"));
    set(pid, String(p.pid));
    set(command, `${"\u00a0\u00a0".repeat(p.depth)}${p.command}${p.state === "Z" ? " (ended)" : ""}`);
    command.title = p.command;
    set(mem, size(p.rss));
    end.firstChild.dataset.inner = p.inner;
    end.firstChild.setAttribute("aria-label", `End process ${p.inner}`);
    end.firstChild.hidden = p.inner === 1;
  });
  const running = c.status === "running";
  $("#end-all").disabled = !running || state.processes.length < 2;
  for (const b of $$("[data-work]")) {
    const need = b.dataset.need;
    b.disabled = !running || (need?.endsWith("_max") && !c.usage?.[need]);
  }
  set($("#work-note"), !running && c.live ? "It is paused. Resume it to start more work."
    : c.usage && !(c.usage.mem_max && c.usage.pids_max)
      ? "Filling up is off where this container has no limit, because this computer would run out instead."
      : "Ask for more than the limit to see the kernel hold it back.");

  const shell = terms.get(c.id);
  $("#shell-start").hidden = Boolean(shell);
  $("#open-shell").disabled = !running;
  for (const [key, t] of terms) if (key.startsWith("mb_")) t.root.hidden = key !== c.id;
  if (tab === "logs") loadText("logs", c);
}

function renderUsage(c) {
  const u = c.usage;
  const cores = (pct) => (pct / 100).toFixed(2);
  const cpuFull = u.cpu_max ?? state.host.cpus * 100;
  const rows = [
    { key: "cpu", name: "CPU", now: u.cpu === null ? "..." : cores(u.cpu), unit: "cores",
      max: u.cpu_max === null ? null : cores(u.cpu_max), part: (u.cpu ?? 0) / cpuFull,
      note: u.throttled ? `cpu.max: held back ${u.throttled.toLocaleString("en")} times` : "cpu.max: not held back so far" },
    { key: "mem", name: "Memory", now: size(u.mem), unit: "", max: u.mem_max === null ? null : size(u.mem_max),
      part: u.mem / (u.mem_max ?? state.host.mem_free + u.mem),
      note: "memory.max: going over it ends the container" },
    { key: "pids", name: "Processes", now: String(u.pids), unit: "", max: u.pids_max === null ? null : String(u.pids_max),
      part: u.pids / (u.pids_max ?? 1000), tripped: c.trip === "pids",
      note: u.refused ? `pids.max: refused ${u.refused.toLocaleString("en")} new processes` : "pids.max: none refused so far" },
  ];
  sync($("#meters"), rows, (r) => r.key, (r) => el("div", { className: "meter" },
    el("span", { textContent: r.name }),
    el("span", { className: "value" }, el("b"), el("span"), el("span", { className: "of" })),
    el("div", { className: "track" }, el("div", { className: `fill ${r.key}` })), el("small")),
  (node, r) => {
    const [now, unit, of] = node.children[1].children;
    set(now, r.now);
    set(unit, r.unit ? ` ${r.unit}` : "");
    set(of, r.max === null ? " no limit" : ` of ${r.max}`);
    const fill = node.children[2].firstChild;
    fill.style.transform = `scaleX(${Math.min(1, Math.max(0, r.part))})`;
    fill.classList.toggle("tripped", Boolean(r.tripped));
    set(node.children[3], r.note);
  });
}

// ------------------------------------------------------------------ container buttons

$(".head").addEventListener("click", async (e) => {
  const button = e.target.closest("[data-act]");
  const c = current();
  if (!button || !c) return;
  const act = button.dataset.act;
  if (act === "again") { fillForm(c); location.hash = "#/new"; return; }
  if (act === "remove") {
    $("#confirm-title").textContent = `Remove ${c.id}?`;
    $("#confirm-text").textContent = (c.live ? "It is still running and will be ended first. " : "")
      + "Every file it changed and its output are deleted.";
    $("#confirm").returnValue = "no";
    $("#confirm").showModal();
    await new Promise((done) => $("#confirm").addEventListener("close", done, { once: true }));
    if ($("#confirm").returnValue !== "yes") return;
  }
  await press(button, () => api(`/api/c/${c.id}/${act}`, {}));
});

for (const button of $$("[data-work]")) {
  button.onclick = () => {
    const kind = button.dataset.work;
    const body = kind === "cpu-max" ? { kind: "cpu", amount: Math.min(64, state.host.cpus) }
      : { kind, amount: button.dataset.amount && $(`#${button.dataset.amount}`).value };
    press(button, () => api(`/api/c/${route.id}/work`, body));
  };
}
$("#end-all").onclick = (e) => press(e.currentTarget, () => api(`/api/c/${route.id}/end`, {}));

// ------------------------------------------------------------------ side panel

function showTab(name) {
  tab = name;
  for (const b of $$("[role=tab]")) {
    const on = b.dataset.tab === name;
    b.setAttribute("aria-selected", String(on));
    b.tabIndex = on ? 0 : -1;
    $(`#pane-${b.dataset.tab}`).hidden = !on;
  }
  if (name === "shell") requestAnimationFrame(() => terms.get(route.id)?.show(false));
  else {
    if ($(`#pane-${name}`).dataset.id !== route.id) $(`#pane-${name}`).textContent = "";
    loadText(name, { id: route.id });
  }
}
$(".tabs").addEventListener("click", (e) => { if (e.target.dataset.tab) showTab(e.target.dataset.tab); });
$(".tabs").addEventListener("keydown", (e) => {
  const step = { ArrowRight: 1, ArrowLeft: -1 }[e.key];
  if (!step) return;
  const all = $$("[role=tab]");
  const next = all[(all.findIndex((b) => b.dataset.tab === tab) + step + all.length) % all.length];
  showTab(next.dataset.tab);
  next.focus();
});

async function loadText(name, c) {
  const pane = $(`#pane-${name}`);
  let text;
  try {
    text = (await api(`/api/c/${c.id}/${name}`)).text;
  } catch (e) {
    text = e.message;
  }
  if (route.id !== c.id) return; // another container was opened meanwhile
  const atEnd = pane.scrollTop + pane.clientHeight >= pane.scrollHeight - 8;
  pane.dataset.id = c.id;
  set(pane, text || "It has printed nothing. Only its first command writes here; work started with the buttons does not.");
  if (name === "logs" && atEnd) pane.scrollTop = pane.scrollHeight;
}

$("#open-shell").onclick = () => {
  const id = route.id;
  const term = new Term($("#shells"), "shell", id);
  terms.set(id, term);
  $("#shell-start").hidden = true;
  ran(`sudo minibox exec ${id} /bin/sh`);
  term.show();
};

// ------------------------------------------------------------------ terminals

const LIGHT_ON_INK = {
  background: "#1c1c1c", foreground: "#e7e9e6", cursor: "#e3a21a", cursorAccent: "#1c1c1c",
  selectionBackground: "#2e64a8", selectionForeground: "#ffffff",
};

class Term {
  constructor(parent, kind, id = null) {
    Object.assign(this, { kind, id, ws: null });
    this.screen = el("div", { className: "screen" });
    this.root = el("div", { className: "term" }, this.screen);
    parent.append(this.root);
    this.xterm = new Terminal({
      fontFamily: '"Hyperlegible Mono", ui-monospace, monospace', fontSize: kind === "monitor" ? 14 : 15,
      theme: LIGHT_ON_INK, cursorBlink: true, scrollback: 5000,
    });
    this.fit = new FitAddon.FitAddon();
    this.xterm.loadAddon(this.fit);
    const bytes = new TextEncoder();
    this.xterm.onData((d) => this.send(bytes.encode(d)));
    this.xterm.onBinary((d) => this.send(Uint8Array.from(d, (ch) => ch.charCodeAt(0))));
    this.xterm.onResize(({ cols, rows }) => this.send(JSON.stringify({ cols, rows })));
    this.observer = new ResizeObserver(() => { if (this.opened && this.root.offsetParent) this.fit.fit(); });
    this.observer.observe(this.screen);
  }

  send(data) { if (this.ws?.readyState === WebSocket.OPEN) this.ws.send(data); }

  async show(focus = true) {
    if (!this.opened) {
      this.opened = true;
      // Cell size is measured once, so the font must be there first.
      await document.fonts.load('15px "Hyperlegible Mono"').catch(() => {});
      this.xterm.open(this.screen);
      // The canvas renderer draws block and line characters to fill the cell exactly, which the
      // monitor's bars and graphs are made of.
      this.xterm.loadAddon(new CanvasAddon.CanvasAddon());
      this.fit.fit();
      this.connect();
    }
    this.fit.fit();
    if (focus) this.xterm.focus();
  }

  connect() {
    $(".over", this.root)?.remove();
    const q = new URLSearchParams({ cols: this.xterm.cols, rows: this.xterm.rows });
    if (this.id) q.set("id", this.id);
    const ws = new WebSocket(`ws://${location.host}/ws/${this.kind}?${q}`);
    ws.binaryType = "arraybuffer";
    ws.onmessage = (e) => this.xterm.write(new Uint8Array(e.data));
    ws.onclose = () => { if (this.ws === ws) this.closed(); };
    this.ws = ws;
  }

  closed() {
    const restart = el("button", { className: "button", textContent: "Open it again" });
    restart.onclick = () => { this.xterm.reset(); this.connect(); this.xterm.focus(); };
    const name = { shell: "The shell", monitor: "The monitor", console: "The terminal" }[this.kind];
    this.root.append(el("div", { className: "over" }, el("span", { textContent: `${name} has ended.` }), restart));
  }

  dispose() {
    const ws = this.ws;
    this.ws = null;
    ws?.close();
    this.observer.disconnect();
    this.xterm.dispose();
    this.root.remove();
  }
}

// ------------------------------------------------------------------ new container form

const SIZES = {
  small: { cpu: "0.5", mem: "64M", pids: "30" },
  medium: { cpu: "1", mem: "256M", pids: "100" },
  large: { cpu: "2", mem: "1G", pids: "500" },
  none: { cpu: "", mem: "", pids: "" },
};
let ready = false;
let scales = {};

function toMb(text) {
  const m = /^\s*(\d+(?:\.\d+)?)\s*([kmg]?)b?\s*$/i.exec(text);
  return m ? m[1] * { "": 1 / MIB, k: 1 / 1024, m: 1, g: 1024 }[m[2].toLowerCase()] : NaN;
}

function startForm() {
  ready = true;
  const { cpus, mem_free: free } = state.host;
  const steps = [16, 32, 48, 64, 96, 128, 192, 256, 384, 512, 768, 1024, 1536, 2048, 3072, 4096, 6144, 8192, 12288, 16384]
    .filter((m) => m * MIB <= Math.max(free, 256 * MIB));
  const near = (list, v) => list.reduce((best, x, i) => (Math.abs(x - v) < Math.abs(list[best] - v) ? i : best), 0);
  const counts = [5, 10, 15, 20, 30, 40, 50, 75, 100, 150, 200, 300, 500, 1000];
  // Each slider ends in "no limit", like dragging a volume control all the way up.
  const listScale = (list, show, parse) => ({
    min: 0, max: list.length, step: 1,
    text: (v) => (v >= list.length ? "" : show(list[v])),
    value: (t) => (t.trim() === "" ? list.length : near(list, parse(t) || list[0])),
  });
  scales = {
    cpu: { min: 0.1, max: cpus + 0.1, step: 0.1,
      text: (v) => (v > cpus + 0.05 ? "" : String(+(+v).toFixed(1))),
      value: (t) => (t.trim() === "" ? cpus + 0.1 : parseFloat(t) || 0.1) },
    mem: listScale(steps, (m) => (m % 1024 ? `${m}M` : `${m / 1024}G`), toMb),
    pids: listScale(counts, String, Number),
  };
  for (const [name, s] of Object.entries(scales)) {
    const range = $(`#${name}-range`);
    Object.assign(range, { min: s.min, max: s.max, step: s.step });
    range.oninput = () => { $(`#${name}`).value = s.text(Number(range.value)); changed(); };
    $(`#${name}`).oninput = changed;
  }
  if (!$("#cpu").value && !$("#mem").value) setLimits(SIZES.small);
  changed();
}

function setLimits(l) {
  for (const name of ["cpu", "mem", "pids"]) $(`#${name}`).value = l[name] ?? "";
}

let imageNames = "";
function renderImages() {
  if (imageNames === state.images.join("\n")) return;
  const chosen = $("[name=image]:checked")?.value;
  imageNames = state.images.join("\n");
  $("#images").replaceChildren(...state.images.map((name) => el("label", {},
    el("input", { type: "radio", name: "image", value: name }), el("span", {}, el("b", { textContent: name })))));
  const pick = $$("[name=image]").find((r) => r.value === (chosen ?? "alpine")) ?? $("[name=image]");
  if (pick) pick.checked = true;
  $("#no-images").hidden = state.images.length > 0;
  if (ready) changed();
}

function addFolder(v = { src: "", dst: "", mode: "ro" }) {
  const mode = el("select", { ariaLabel: "Access" },
    el("option", { value: "ro", textContent: "Read only" }), el("option", { value: "rw", textContent: "Can change it" }));
  mode.value = v.mode;
  const drop = el("button", { type: "button", className: "button", textContent: "Remove" });
  const row = el("div", { className: "folder" },
    el("input", { type: "text", className: "mono", value: v.src, placeholder: "/home/me/data", ariaLabel: "Folder on this computer", spellcheck: false }),
    el("input", { type: "text", className: "mono", value: v.dst, placeholder: "/data in container", ariaLabel: "Path inside the container", spellcheck: false }),
    mode, drop);
  drop.onclick = () => { row.remove(); changed(); };
  $("#folders").append(row);
  return row;
}
$("#add-folder").onclick = () => { $("input", addFolder()).focus(); changed(); };

function form() {
  return {
    image: $("[name=image]:checked")?.value, cpu: $("#cpu").value, mem: $("#mem").value,
    pids: $("#pids").value, weight: $("#weight").value,
    network: $("[name=network]:checked").value,
    command: $("[name=start]:checked").value === "command" ? $("#command").value : "",
    volumes: $$(".folder").map((r) => ({ src: r.children[0].value, dst: r.children[1].value, mode: r.children[2].value })),
  };
}

function fillForm(c) {
  if (!ready) startForm();
  const image = $$("[name=image]").find((r) => r.value === c.image);
  if (image) image.checked = true;
  setLimits(Object.fromEntries(Object.entries(c.limits).map(([k, v]) => [k, v === null ? "" : String(v)])));
  $("#weight").value = c.limits.cpu_weight ?? "";
  $(`[name=network][value=${c.network}]`).checked = true;
  $(`[name=start][value=${idle(c.command) ? "idle" : "command"}]`).checked = true;
  $("#command").value = idle(c.command) ? "" : c.command;
  $("#folders").replaceChildren();
  c.binds.forEach((b) => addFolder(b));
  changed();
}

let previewTimer;
let previewRound = 0;
function changed() {
  const f = form();
  for (const [name, s] of Object.entries(scales)) {
    const range = $(`#${name}-range`);
    if (range !== document.activeElement) range.value = s.value(f[name]);
    range.setAttribute("aria-valuetext", f[name] || "no limit");
  }
  for (const b of $$("[data-size]")) {
    const s = SIZES[b.dataset.size];
    b.setAttribute("aria-pressed", String(["cpu", "mem", "pids"].every((k) => s[k] === f[k].trim())));
  }
  const open = [["cpu", "CPU"], ["mem", "memory"], ["pids", "processes"]].filter(([k]) => !f[k].trim()).map(([, n]) => n);
  $("#limit-warning").hidden = open.length === 0;
  set($("#limit-warning"), `No limit on ${open.join(", ").replace(/, ([^,]*)$/, " or $1")}: it can use everything this computer has.`);
  $("#command").hidden = $("[name=start]:checked").value !== "command";
  $("#no-folders").hidden = $$(".folder").length > 0;
  $("#create-error").hidden = true;
  clearTimeout(previewTimer);
  const round = ++previewRound;
  previewTimer = setTimeout(async () => {
    let text;
    try { text = (await api("/api/preview", form())).command; } catch (e) { text = e.message; }
    if (round === previewRound) set($("#preview"), text);
  }, 120);
}
$("#create").addEventListener("input", changed);
$("#create").addEventListener("change", changed);
$("#sizes").addEventListener("click", (e) => {
  const chosen = SIZES[e.target.dataset.size];
  if (chosen) { setLimits(chosen); changed(); }
});
$$("[name=start]").forEach((r) => r.addEventListener("change", () => { if (r.value === "command") $("#command").focus(); }));

$("#create").onsubmit = async (e) => {
  e.preventDefault();
  const button = $("#run");
  if (button.getAttribute("aria-busy") === "true") return;
  button.setAttribute("aria-busy", "true");
  button.textContent = "Starting...";
  try {
    const res = await api("/api/run", form());
    ran(res.command);
    await refresh();
    tab = "shell";
    location.hash = `#/c/${res.output.split("\n").pop()}`;
  } catch (err) {
    $("#create-error").textContent = err.message;
    $("#create-error").hidden = false;
  } finally {
    button.removeAttribute("aria-busy");
    button.textContent = "Run container";
  }
};

readRoute();
