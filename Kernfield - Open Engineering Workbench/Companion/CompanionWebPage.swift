//
//  CompanionWebPage.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// The phone page: static HTML shell, stylesheet and script. Scripts are
/// served as a separate file so the Content-Security-Policy can forbid inline
/// code; labels come from L() and reach the script as JSON.
enum CompanionWebPage {
    static func html() -> String {
        let e = CompanionHTML.escape
        let lang = KernfieldLanguage.current == .german ? "de" : "en"
        return """
        <!doctype html>
        <html lang="\(lang)">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
        <meta name="apple-mobile-web-app-capable" content="yes">
        <meta name="mobile-web-app-capable" content="yes">
        <meta name="apple-mobile-web-app-title" content="Kernfield">
        <meta name="apple-mobile-web-app-status-bar-style" content="black-translucent">
        <meta name="theme-color" content="#101012">
        <title>Kernfield</title>
        <link rel="icon" type="image/png" href="/icon.png">
        <link rel="apple-touch-icon" href="/apple-touch-icon.png">
        <link rel="manifest" href="/manifest.webmanifest">
        <link rel="stylesheet" href="/app.css">
        </head>
        <body>
        <header class="top">
          <img class="logo" src="/icon.png" alt="" width="34" height="34">
          <div class="title"><div class="brand">Kernfield</div><div id="project" class="sub">…</div></div>
          <div id="conn" class="conn" title=""></div>
        </header>
        <nav class="tabs" id="tabs">
          <button type="button" data-module="cfd">CFD</button>
          <button type="button" data-module="fem">FEM</button>
          <button type="button" data-module="rocket">\(e(L("Rocket")))</button>
          <button type="button" data-module="timeline">\(e(L("Timeline")))</button>
        </nav>
        <main>
          <section class="card" data-show="cfd fem">
            <h2>\(e(L("Status")))</h2>
            <div id="detail" class="detail">…</div>
            <div class="bar"><div id="bar-fill" class="fill"></div></div>
            <div class="row"><span id="percent" class="mono"></span><span id="compute" class="pill"></span></div>
            <div id="message" class="muted"></div>
          </section>
          <section class="card" data-show="rocket">
            <h2>\(e(L("Jet simulation")))</h2>
            <div id="rocket-status" class="detail">…</div>
            <div class="bar"><div id="rocket-fill" class="fill"></div></div>
            <div class="row"><span id="rocket-percent" class="mono"></span><span id="rocket-step" class="pill"></span></div>
          </section>
          <section class="card" data-show="cfd">
            <h2>\(e(L("Results")))</h2>
            <div id="forces" class="tiles"></div>
            <div id="assessment" class="muted"></div>
            <img id="chart" class="chart" alt="\(e(L("Force history")))" hidden>
          </section>
          <section class="card" data-show="fem">
            <h2>\(e(L("Results")))</h2>
            <div id="fem-case" class="muted"></div>
            <div id="fem-status" class="detail"></div>
          </section>
          <section class="card" data-show="rocket">
            <h2>\(e(L("Results")))</h2>
            <div id="rocket-tiles" class="tiles"></div>
            <div id="rocket-sizing" class="muted"></div>
            <img id="rocket-image" class="snapshot" alt="\(e(L("Jet simulation, last frame")))" hidden>
          </section>
          <section class="card" data-show="rocket">
            <h2>\(e(L("Jet videos")))</h2>
            <div id="jet-modes" class="chips"></div>
            <video id="jet-video" class="snapshot" controls playsinline preload="metadata" hidden></video>
            <div class="row"><span id="jet-video-info" class="muted"></span><a id="jet-video-download" class="button-link" hidden>\(e(L("Download")))</a></div>
            <div id="jet-videos-empty" class="muted"></div>
          </section>
          <section class="card" data-show="cfd fem">
            <div class="row"><h2>\(e(L("View on the Mac")))</h2><button id="snap-refresh" type="button" class="small">\(e(L("Refresh")))</button></div>
            <img id="snapshot" class="snapshot" alt="\(e(L("Current view")))" hidden>
            <div id="snap-label" class="muted"></div>
          </section>
          <section class="card" data-show="timeline">
            <h2>\(e(L("Project timeline")))</h2>
            <div id="timeline-filters" class="chips"></div>
            <ul id="timeline" class="events timeline"></ul>
          </section>
          <section class="card">
            <h2>\(e(L("Next steps")))</h2>
            <div id="actions" class="actions"></div>
          </section>
          <section class="card">
            <h2>\(e(L("Files")))</h2>
            <ul id="files" class="files"></ul>
          </section>
          <section class="card">
            <h2>\(e(L("Events")))</h2>
            <ul id="events" class="events"></ul>
          </section>
          <p class="foot muted">\(e(L("Only reachable in your tailnet with the access token. Disable it in Kernfield Settings → Phone companion.")))</p>
        </main>
        <div id="viewer" class="viewer" hidden>
          <div class="viewer-bar" id="viewer-bar">
            <button id="viewer-close" type="button" class="small close" aria-label="\(e(L("Close")))">✕ \(e(L("Close")))</button>
            <span id="viewer-title" class="viewer-title"></span>
            <a id="viewer-download" class="small-link">\(e(L("Download")))</a>
          </div>
          <div id="viewer-body" class="viewer-body"></div>
          <div class="viewer-foot"><button id="viewer-back" type="button" class="small close">← \(e(L("Back to overview")))</button></div>
        </div>
        <div id="toast" class="toast" hidden></div>
        <script src="/app.js"></script>
        </body>
        </html>
        """
    }

    static func strings() -> [String: String] {
        [
            "noProject": L("No project open"),
            "unsaved": L("not saved"),
            "connected": L("Connected"),
            "offline": L("Mac not reachable"),
            "locked": L("Access token missing or revoked. Scan the QR code in Kernfield Settings again."),
            "idle": L("Idle"),
            "cfdRunning": L("CFD solver running"),
            "femRunning": L("FEM solve running"),
            "busy": L("Busy"),
            "noForces": L("No force results yet."),
            "reliable": L("Converged"),
            "unreliable": L("Not converged"),
            "averaged": L("time average"),
            "noSnapshot": L("No 3D view is open on the Mac. Prepare a view or open the CFD/FEM results there."),
            "noFiles": L("No exported images, videos or reports for this module yet."),
            "noEvents": L("No events yet."),
            "accepted": L("Started on the Mac."),
            "failed": L("Not possible:"),
            "drag": L("Drag"),
            "lift": L("Lift"),
            "compute": L("Compute"),
            "updated": L("Updated"),
            "noFEMCase": L("No FEM case yet."),
            "femCase": L("Case:"),
            "rocketIdle": L("No jet simulation running."),
            "noRocket": L("No rocket sizing yet. Evaluate it here or on the Mac."),
            "thrust": L("Thrust"),
            "massFlow": L("Mass flow"),
            "exitMach": L("Exit Mach number"),
            "noPreview": L("This file type cannot be shown here. Use Download."),
            "noJetVideos": L("No jet videos yet. Run the jet simulation, then use “Export all jet videos”."),
            "missingVideo": L("not exported"),
            "noTimeline": L("No runs or exports yet. Meshes, solver runs, studies and exports appear here automatically."),
            "all": L("All"),
            "geometry": L("Geometry"),
            "topology": L("Topology"),
            "rocket": L("Rocket"),
            "other": L("Other"),
            "downloadStarted": L("Download started. Safari keeps it under Downloads; this page stays open."),
            "openPDF": L("Open PDF"),
            "pdfHint": L("Opens the report in the iPhone's PDF viewer with all pages. To keep it: Share → Save to Files (or AirDrop to the Mac). Come back with the back gesture (or Done in the home-screen app)."),
        ]
    }

    static func script() -> String {
        let data = (try? JSONSerialization.data(withJSONObject: strings(), options: [.sortedKeys])) ?? Data("{}".utf8)
        // JSON is valid JS; escape "</" defensively although this is not inline.
        let json = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "</", with: "<\\/")
        return "const T = \(json);\n" + scriptBody
    }

    static let css = """
    :root{color-scheme:dark;--bg:#101012;--card:#1d1d21;--text:#f4f4f5;--muted:#a2a2a8;--line:#34343a;--accent:#f16a2a;--ok:#4cbe67;--warn:#e6ae55;--err:#f16c78;--btn:#29292e;--brand:#101012}
    *{box-sizing:border-box}
    body{margin:0;background:var(--bg);color:var(--text);font:15px/1.4 -apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,sans-serif;-webkit-text-size-adjust:100%}
    .top{position:sticky;top:0;z-index:2;display:flex;align-items:center;gap:10px;padding:calc(15px + env(safe-area-inset-top)) 20px 15px;background:var(--brand);color:var(--text)}
    .logo{width:34px;height:34px;border-radius:8px;flex:none}
    .title{flex:1;min-width:0}.sub{font-size:12px;color:#cbd5e1;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
    .brand{font-weight:750;font-size:20px;letter-spacing:-.03em}
    .conn{width:12px;height:12px;border-radius:50%;background:#64748b;flex:none}.conn.ok{background:#22c55e}.conn.bad{background:#ef4444}
    .tabs{position:sticky;top:calc(64px + env(safe-area-inset-top));z-index:2;display:flex;gap:6px;padding:8px 16px;background:var(--bg);max-width:720px;margin:0 auto}
    .tabs button{flex:1;text-align:center;padding:8px 6px;min-height:38px;border-radius:9px;font-weight:600}
    .tabs button.active{background:var(--card);border-color:var(--line);color:var(--accent)}
    .tabs button .dot{display:inline-block;width:7px;height:7px;border-radius:50%;background:#f59e0b;margin-left:6px;vertical-align:middle}
    main{max-width:720px;margin:0 auto;padding:12px 16px calc(24px + env(safe-area-inset-bottom))}
    .card{background:var(--card);border:1px solid var(--line);border-radius:26px;padding:20px 22px;margin:0 0 14px;box-shadow:0 2px 10px #0002}
    .card[hidden]{display:none}
    h2{font-size:19px;letter-spacing:-.02em;margin:0 0 12px}
    .row{display:flex;justify-content:space-between;align-items:center;gap:8px}
    .detail{font-family:ui-monospace,Menlo,monospace;font-size:13px;word-break:break-word;margin-bottom:8px;white-space:pre-wrap}
    .bar{height:9px;background:var(--line);border-radius:9px;overflow:hidden;margin-bottom:8px}.fill{height:100%;width:0;background:var(--accent);transition:width .4s}
    .mono{font-family:ui-monospace,Menlo,monospace;font-size:13px}
    .pill{font-size:12px;padding:2px 8px;border-radius:10px;background:var(--btn)}
    .muted{color:var(--muted);font-size:13px;word-break:break-word}
    .tiles{display:grid;grid-template-columns:repeat(2,1fr);gap:8px;margin-bottom:8px}
    .tile{background:#26262b;border:1px solid var(--line);border-radius:18px;padding:14px}.tile b{display:block;font-size:24px}.tile span{font-size:12px;color:var(--muted)}
    .chart,.snapshot{width:100%;height:auto;border-radius:18px;border:1px solid var(--line);margin-top:8px;background:#111}
    .actions{display:grid;grid-template-columns:1fr;gap:8px}
    button{font:inherit;border:1px solid var(--line);background:var(--btn);color:var(--text);border-radius:16px;padding:11px 12px;text-align:left;min-height:44px;width:100%}
    button.small{width:auto;padding:6px 12px;min-height:34px;font-size:14px}
    button.danger{color:var(--err)}
    button:disabled{opacity:.45}
    button .why{display:block;font-size:12px;color:var(--muted)}
    .files,.events{list-style:none;margin:0;padding:0}
    .files li,.events li{border-top:1px solid var(--line);padding:8px 0;font-size:14px;word-break:break-word}
    .files li:first-child,.events li:first-child{border-top:0}
    .files a{color:var(--accent);text-decoration:none}
    .events .success{color:var(--ok)}.events .warning{color:var(--warn)}.events .error{color:var(--err)}
    .events time{color:var(--muted);font-size:12px;margin-right:6px}
    .viewer{position:fixed;inset:0;z-index:5;display:flex;flex-direction:column;background:#000}
    .viewer[hidden]{display:none}
    .viewer-bar{display:flex;align-items:center;gap:10px;padding:calc(8px + env(safe-area-inset-top)) 12px 8px;background:var(--brand);color:#f8fafc}
    .viewer-title{flex:1;min-width:0;font-size:14px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
    .small-link{color:#93c5fd;text-decoration:none;font-size:14px;padding:6px 4px}
    .viewer-body{flex:1;min-height:0;display:flex;align-items:center;justify-content:center;overflow:auto;-webkit-overflow-scrolling:touch}
    .viewer-body img,.viewer-body video{max-width:100%;max-height:100%;object-fit:contain}
    .viewer-body iframe{width:100%;height:100%;border:0;background:#fff}
    .viewer-body p{color:#e5e7eb;padding:24px;text-align:center}
    .viewer-foot{display:flex;justify-content:center;padding:8px 12px calc(8px + env(safe-area-inset-bottom));background:var(--brand)}
    button.close{background:var(--btn);color:var(--text);border-color:var(--line);font-weight:600}
    .chips{display:flex;flex-wrap:wrap;gap:6px;margin-bottom:8px}
    .chips button{width:auto;min-height:34px;padding:6px 12px;border-radius:17px;font-size:14px;text-align:center}
    .chips button.active{background:var(--accent);border-color:var(--accent);color:#fff}
    .button-link{display:inline-block;padding:8px 12px;border-radius:10px;background:var(--btn);border:1px solid var(--line);color:var(--accent);text-decoration:none;font-size:14px;white-space:nowrap}
    .button-link[hidden]{display:none}
    .pdf-open{padding:24px 16px;text-align:center;display:flex;flex-direction:column;gap:14px;align-items:center}
    .pdf-open .button-link{font-size:17px;padding:12px 20px}
    .timeline li{display:block}.timeline .kind{font-size:12px;font-weight:600;color:var(--muted);margin-right:6px}
    .timeline .figures{font-family:ui-monospace,Menlo,monospace;font-size:12px;color:var(--text);margin-top:2px}
    .timeline li.failed,.timeline li.diverged{color:var(--err)}.timeline li.cancelled{color:var(--warn)}
    .timeline a{color:var(--accent);text-decoration:none}
    .toast{position:fixed;left:16px;right:16px;bottom:calc(16px + env(safe-area-inset-bottom));background:#29292e;color:var(--text);padding:12px 14px;border-radius:14px;z-index:6}
    .foot{text-align:center}
    """

    private static let scriptBody = #"""
    "use strict";
    const $ = (id) => document.getElementById(id);
    const MODULES = ["cfd", "fem", "rocket", "timeline"];
    const EXPORT_FOLDER = { cfd: "CFD/", fem: "FEM/", rocket: "Rocket/", timeline: "" };
    let timelineFilter = "all";
    let timelineLoadedAt = 0;
    let lastChartKey = "";
    let lastSnapshotKey = "";
    let lastRocketKey = null;
    let lastJetVideoPath = null;
    let jetMode = "visual";
    try { jetMode = localStorage.getItem("kernfield.jetMode") || "visual"; } catch (error) {}
    let lastEventId = 0;
    let busyAction = false;
    let lastState = null;
    let moduleChosen = false;
    let currentModule = "cfd";
    try {
      const saved = localStorage.getItem("kernfield.module");
      if (MODULES.includes(saved)) { currentModule = saved; moduleChosen = true; }
    } catch (error) {}

    function el(tag, attrs, text) {
      const node = document.createElement(tag);
      if (attrs) for (const [k, v] of Object.entries(attrs)) { if (v !== undefined && v !== null) node.setAttribute(k, v); }
      if (text !== undefined) node.textContent = text;
      return node;
    }
    function toast(text) {
      const t = $("toast");
      t.textContent = text; t.hidden = false;
      clearTimeout(toast.timer);
      toast.timer = setTimeout(() => { t.hidden = true; }, 4000);
    }
    function fmt(v, digits) { return (typeof v === "number" && isFinite(v)) ? v.toFixed(digits) : "—"; }
    function sizeText(bytes) {
      if (bytes > 1e9) return (bytes / 1e9).toFixed(1) + " GB";
      if (bytes > 1e6) return (bytes / 1e6).toFixed(1) + " MB";
      return Math.max(1, Math.round(bytes / 1e3)) + " kB";
    }
    function tile(label, value) {
      const t = el("div", { class: "tile" }); t.append(el("span", null, label), el("b", null, value)); return t;
    }

    // The QR link ends in #t=<token>. The fragment never reaches the server,
    // but it travels with "Open in Safari" and "Add to Home Screen", whose
    // cookie stores are separate from the code scanner's browser.
    const fragmentToken = new URLSearchParams(location.hash.slice(1)).get("t");
    let sessionAttempted = false;
    async function startSession() {
      if (!fragmentToken || sessionAttempted) return false;
      sessionAttempted = true;
      const response = await fetch("/api/session", {
        method: "POST", credentials: "same-origin", cache: "no-store",
        headers: { "Authorization": "Bearer " + fragmentToken, "X-Kernfield-Request": "1" }
      });
      return response.ok;
    }
    function showLocked() {
      setConn("bad", T.locked);
      $("detail").textContent = T.locked;
      $("rocket-status").textContent = T.locked;
      $("message").textContent = "";
    }
    async function api(path, options) {
      const run = () => fetch(path, Object.assign({ credentials: "same-origin", cache: "no-store" }, options || {}));
      let response = await run();
      if (response.status === 401 && await startSession()) response = await run();
      if (response.status === 401) { showLocked(); throw new Error(T.locked); }
      if (response.ok) sessionAttempted = false;
      return response;
    }
    function setConn(cls, title) { const c = $("conn"); c.className = "conn " + cls; c.title = title; }

    // Module tabs: only the cards and buttons of the chosen module are shown.
    function moduleFromMac(moduleID) {
      if (!moduleID) return null;
      if (moduleID.startsWith("cfd")) return "cfd";
      if (moduleID.startsWith("fem")) return "fem";
      if (moduleID.startsWith("propulsion")) return "rocket";
      return null;
    }
    function selectModule(module, remember) {
      currentModule = module;
      if (remember) {
        moduleChosen = true;
        try { localStorage.setItem("kernfield.module", module); } catch (error) {}
      }
      for (const card of document.querySelectorAll("[data-show]")) {
        card.hidden = !card.getAttribute("data-show").split(" ").includes(module);
      }
      loadTimeline(true);
      if (lastState) render(lastState);
    }
    for (const button of document.querySelectorAll("#tabs button")) {
      button.addEventListener("click", () => selectModule(button.getAttribute("data-module"), true));
    }
    // A push opens the page with ?m=<tab> (cfd, fem, rocket, timeline).
    const linkedModule = new URLSearchParams(location.search).get("m");
    if (MODULES.includes(linkedModule)) { currentModule = linkedModule; moduleChosen = true; }

    // Project timeline: loaded on demand (it reads files on the Mac).
    async function loadTimeline(force) {
      if (currentModule !== "timeline") return;
      if (!force && Date.now() - timelineLoadedAt < 15000) return;
      timelineLoadedAt = Date.now();
      try {
        const response = await api("/api/timeline");
        if (response.ok) renderTimeline(await response.json());
      } catch (error) {}
    }
    let lastTimeline = [];
    function renderTimeline(items) {
      lastTimeline = items;
      const filters = [["all", T.all], ["geometry", T.geometry], ["cfd", "CFD"], ["fem", "FEM"], ["topo", T.topology], ["rocket", T.rocket], ["general", T.other]];
      const chips = $("timeline-filters"); chips.replaceChildren();
      for (const [id, title] of filters) {
        const chip = el("button", { type: "button", class: id === timelineFilter ? "active" : "" }, title);
        chip.addEventListener("click", () => { timelineFilter = id; renderTimeline(lastTimeline); });
        chips.append(chip);
      }
      const list = $("timeline"); list.replaceChildren();
      const visible = items.filter(i => timelineFilter === "all" || i.entry.module === timelineFilter);
      if (!visible.length) list.append(el("li", { class: "muted" }, T.noTimeline));
      for (const item of visible.slice(0, 200)) {
        const e = item.entry;
        const li = el("li", { class: e.outcome });
        li.append(el("time", null, new Date(e.date).toLocaleString()), el("span", { class: "kind" }, item.kindTitle));
        if (e.exportPath && item.signature) {
          const file = { path: e.exportPath, name: e.title, signature: item.signature };
          const link = el("a", { href: signedHref(file) }, e.title);
          link.addEventListener("click", (event) => { event.preventDefault(); openViewer(file, signedHref(file)); });
          li.append(link);
        } else if (e.title && e.title !== item.kindTitle) {
          li.append(document.createTextNode(e.title));
        }
        if (e.figures.length) li.append(el("div", { class: "figures" }, e.figures.map(f => f.label + " " + f.value).join(" · ")));
        if (e.detail && e.detail !== e.title && !e.exportPath) li.append(el("div", { class: "muted" }, e.detail));
        list.append(li);
      }
    }

    function renderTabs(s) {
      const running = {
        cfd: s.compute.isCFDSolverRunning,
        fem: s.compute.isFEMSolverRunning,
        rocket: s.rocket.isRunning,
        timeline: false
      };
      for (const button of document.querySelectorAll("#tabs button")) {
        const module = button.getAttribute("data-module");
        button.classList.toggle("active", module === currentModule);
        const dot = button.querySelector(".dot");
        if (running[module] && !dot) button.append(el("span", { class: "dot" }));
        if (!running[module] && dot) dot.remove();
      }
    }

    function renderCompute(s) {
      const c = s.compute;
      $("detail").textContent = c.detail || s.statusMessage || "—";
      const pct = Math.max(0, Math.min(1, c.progress || 0));
      $("bar-fill").style.width = (pct * 100).toFixed(1) + "%";
      $("percent").textContent = (c.isBusy || c.isCFDSolverRunning || c.isFEMSolverRunning) ? (pct * 100).toFixed(1) + " %" : T.idle;
      $("compute").textContent = T.compute + ": " + c.backend + " · " + c.statusText;
      $("message").textContent = c.isCFDSolverRunning ? T.cfdRunning : (c.isFEMSolverRunning ? T.femRunning : (s.statusMessage !== c.detail ? s.statusMessage : ""));
    }

    function renderCFD(s) {
      const f = s.cfd.forces;
      const tiles = $("forces"); tiles.replaceChildren();
      if (f) {
        tiles.append(tile("Cd", fmt(f.cd, 4)), tile("Cl", fmt(f.cl, 4)), tile(T.drag, fmt(f.dragNewton, 2) + " N"), tile(T.lift, fmt(f.liftNewton, 2) + " N"));
        $("assessment").textContent = (f.isReliable ? "✓ " + T.reliable : "⚠︎ " + T.unreliable) + (f.isTimeAveraged ? " · " + T.averaged : "") + " · " + f.assessment;
        const key = f.history.length + ":" + (f.history.length ? f.history[f.history.length - 1].join(",") : "");
        if (key !== lastChartKey && f.history.length > 1) {
          lastChartKey = key;
          $("chart").src = "/api/forces.svg?k=" + encodeURIComponent(key);
          $("chart").hidden = false;
        }
      } else {
        $("assessment").textContent = T.noForces; $("chart").hidden = true;
      }
    }

    function renderFEM(s) {
      $("fem-case").textContent = s.fem.caseName ? T.femCase + " " + s.fem.caseName + (s.fem.analysisStatus ? " · " + s.fem.analysisStatus : "") : T.noFEMCase;
      $("fem-status").textContent = s.fem.solveStatus || "";
    }

    function renderRocket(s) {
      const r = s.rocket;
      $("rocket-status").textContent = r.statusText || T.rocketIdle;
      const pct = Math.max(0, Math.min(1, r.progress || 0));
      $("rocket-fill").style.width = (r.isRunning ? pct * 100 : (r.resultKey ? 100 : 0)).toFixed(1) + "%";
      $("rocket-percent").textContent = r.isRunning ? (pct * 100).toFixed(1) + " %" : T.idle;
      $("rocket-step").textContent = r.step;
      const tiles = $("rocket-tiles"); tiles.replaceChildren();
      if (typeof r.thrustNewton === "number") {
        tiles.append(
          tile(T.thrust, fmt(r.thrustNewton, 0) + " N"),
          tile("Isp (SL / vac)", fmt(r.ispSeaLevelSeconds, 0) + " / " + fmt(r.ispVacuumSeconds, 0) + " s"),
          tile(T.massFlow, fmt(r.massFlowKgPerSecond, 3) + " kg/s"),
          tile(T.exitMach, fmt(r.exitMach, 2))
        );
        $("rocket-sizing").textContent = "";
      } else {
        $("rocket-sizing").textContent = T.noRocket;
      }
      // The last frame follows the view chosen for the videos.
      const image = $("rocket-image");
      const imageKey = r.resultKey ? r.resultKey + "|" + jetMode : null;
      if (imageKey && imageKey !== lastRocketKey) {
        lastRocketKey = imageKey;
        image.onload = () => { image.hidden = false; };
        image.onerror = () => { image.hidden = true; };
        image.src = "/api/rocket.png?k=" + encodeURIComponent(r.resultKey) + "&mode=" + encodeURIComponent(jetMode);
      } else if (!imageKey) {
        image.hidden = true; lastRocketKey = null;
      }
      renderJetVideos(r);
    }

    function signedHref(file) {
      return "/files/" + file.path.split("/").map(encodeURIComponent).join("/") + "?s=" + encodeURIComponent(file.signature);
    }

    // Every exported jet video (newest per view): pick a view, play it, download it.
    function renderJetVideos(r) {
      const videos = r.videos || [];
      const chips = $("jet-modes"); chips.replaceChildren();
      $("jet-videos-empty").textContent = videos.length ? "" : T.noJetVideos;
      if (!videos.some(v => v.mode === jetMode) && videos.length) jetMode = videos[0].mode;
      for (const video of videos) {
        const chip = el("button", { type: "button", class: video.mode === jetMode ? "active" : "" }, video.title);
        chip.addEventListener("click", () => {
          jetMode = video.mode;
          try { localStorage.setItem("kernfield.jetMode", jetMode); } catch (error) {}
          renderRocket(lastState);
        });
        chips.append(chip);
      }
      const selected = videos.find(v => v.mode === jetMode);
      const player = $("jet-video");
      const download = $("jet-video-download");
      if (!selected) {
        player.hidden = true; download.hidden = true; $("jet-video-info").textContent = ""; lastJetVideoPath = null;
        return;
      }
      const href = signedHref(selected.file);
      if (selected.file.path !== lastJetVideoPath) {
        lastJetVideoPath = selected.file.path;
        player.src = href;
        player.hidden = false;
      }
      download.href = href + "&download=1";
      download.hidden = false;
      $("jet-video-info").textContent = selected.file.name + " · " + sizeText(selected.file.sizeBytes) + " · " + new Date(selected.file.modifiedAt).toLocaleString();
    }

    function renderPreview(s) {
      if (s.preview.isAvailable) {
        $("snap-label").textContent = s.preview.label;
        const key = s.preview.label + "|" + s.cfd.previewStatus;
        if (key !== lastSnapshotKey) { lastSnapshotKey = key; loadSnapshot(); }
      } else {
        $("snapshot").hidden = true; $("snap-label").textContent = T.noSnapshot; lastSnapshotKey = "";
      }
    }

    function renderActions(s) {
      const actions = $("actions"); actions.replaceChildren();
      for (const a of s.actions.filter(a => a.module === currentModule || a.module === "general")) {
        const b = el("button", { type: "button", class: a.isDestructive ? "danger" : "" }, a.title);
        b.disabled = !a.isEnabled || busyAction;
        if (!a.isEnabled && a.reason) b.append(el("span", { class: "why" }, a.reason));
        b.addEventListener("click", () => runAction(a));
        actions.append(b);
      }
    }

    function renderFiles(s) {
      const files = $("files"); files.replaceChildren();
      // PDF reports (exports/Report/) concern the whole project: shown in every tab.
      const list = s.files.filter(f => f.path.startsWith(EXPORT_FOLDER[currentModule]) || f.path.startsWith("Report/"));
      if (!list.length) files.append(el("li", { class: "muted" }, T.noFiles));
      for (const file of list) {
        const li = el("li");
        // Signed per-file link: iOS plays videos and runs downloads outside the
        // page, without its cookie.
        const href = signedHref(file);
        const link = el("a", { href: href }, file.name);
        link.addEventListener("click", (event) => { event.preventDefault(); openViewer(file, href); });
        li.append(link);
        li.append(el("div", { class: "muted" }, file.path.split("/").slice(0, -1).join("/") + " · " + sizeText(file.sizeBytes) + " · " + new Date(file.modifiedAt).toLocaleString()));
        files.append(li);
      }
    }

    function renderEvents(s) {
      const events = $("events"); events.replaceChildren();
      if (!s.events.length) events.append(el("li", { class: "muted" }, T.noEvents));
      for (const ev of s.events.slice().reverse()) {
        const li = el("li", { class: ev.level });
        li.append(el("time", null, new Date(ev.date).toLocaleTimeString()), document.createTextNode(ev.message));
        events.append(li);
      }
      const newest = s.events.length ? s.events[s.events.length - 1] : null;
      if (newest && lastEventId && newest.id > lastEventId && ["finished", "failed", "diverged", "convergence", "queue"].includes(newest.kind)) {
        toast(newest.message);
        if (navigator.vibrate) navigator.vibrate([120, 60, 120]);
      }
      if (newest) lastEventId = newest.id;
    }

    function render(s) {
      lastState = s;
      if (!moduleChosen) {
        const fromMac = moduleFromMac(s.project.moduleID);
        if (fromMac && fromMac !== currentModule) { selectModule(fromMac, false); return; }
      }
      const p = s.project;
      $("project").textContent = (p.name || T.noProject) + (p.isSaved ? "" : " · " + T.unsaved) + (p.moduleTitle ? " · " + p.moduleTitle : "");
      renderTabs(s);
      renderCompute(s);
      renderCFD(s);
      renderFEM(s);
      renderRocket(s);
      renderPreview(s);
      renderActions(s);
      renderFiles(s);
      renderEvents(s);
      loadTimeline(false);
    }

    function loadSnapshot() {
      const img = $("snapshot");
      img.onload = () => { img.hidden = false; };
      img.onerror = () => { img.hidden = true; };
      img.src = "/api/snapshot.png?ts=" + Date.now();
    }

    // In-page viewer: files never replace the page, so there is always a way
    // back (button, Escape, or the browser's back gesture).
    function openViewer(file, href) {
      const body = $("viewer-body"); body.replaceChildren();
      const ext = file.name.split(".").pop().toLowerCase();
      if (["png", "jpg", "jpeg"].includes(ext)) {
        body.append(el("img", { src: href, alt: file.name }));
      } else if (["mp4", "m4v", "mov"].includes(ext)) {
        const video = el("video", { src: href, controls: "", playsinline: "", preload: "metadata" });
        body.append(video);
      } else if (ext === "pdf") {
        // iOS shows only the first page of a PDF inside a frame and offers no
        // Save there; its own PDF viewer has every page and Share → Save to Files.
        // A home-screen web app cannot download over plain HTTP at all.
        const open = el("a", { href: href, class: "button-link" }, T.openPDF);
        open.addEventListener("click", (event) => {
          // In Safari the PDF opens in this tab and the back gesture returns.
          // A home-screen app has no back button, so there it opens as an
          // overlay with Done instead.
          if (navigator.standalone) { event.preventDefault(); window.open(href, "_blank"); }
        });
        const panel = el("div", { class: "pdf-open" });
        panel.append(el("p", null, file.name), open, el("p", { class: "muted" }, T.pdfHint));
        body.append(panel);
      } else if (ext === "html") {
        body.append(el("iframe", { src: href, title: file.name }));
      } else {
        body.append(el("p", null, T.noPreview));
      }
      $("viewer-title").textContent = file.name;
      // Served as an attachment: the browser saves it and this page stays,
      // instead of opening a new tab or window without a way back.
      $("viewer-download").href = href + "&download=1";
      $("viewer").hidden = false;
      document.body.style.overflow = "hidden";
      history.pushState({ viewer: true }, "", location.href);
    }
    function closeViewer(fromHistory) {
      if ($("viewer").hidden) return;
      $("viewer").hidden = true;
      $("viewer-body").replaceChildren();
      document.body.style.overflow = "";
      if (!fromHistory && history.state && history.state.viewer) history.back();
    }
    $("viewer-close").addEventListener("click", () => closeViewer(false));
    $("viewer-back").addEventListener("click", () => closeViewer(false));
    window.addEventListener("popstate", () => closeViewer(true));
    document.addEventListener("keydown", (event) => { if (event.key === "Escape") closeViewer(false); });
    // Swipe down (on the bars or the picture) closes the viewer as well.
    let swipeStart = null;
    $("viewer").addEventListener("touchstart", (event) => {
      const touch = event.touches[0];
      swipeStart = event.touches.length === 1 && !event.target.closest("video") ? { x: touch.clientX, y: touch.clientY } : null;
    }, { passive: true });
    $("viewer").addEventListener("touchend", (event) => {
      if (!swipeStart) return;
      const touch = event.changedTouches[0];
      const dx = touch.clientX - swipeStart.x, dy = touch.clientY - swipeStart.y;
      swipeStart = null;
      if (dy > 90 && Math.abs(dx) < 70) closeViewer(false);
    }, { passive: true });
    for (const link of [$("viewer-download"), $("jet-video-download")]) {
      link.addEventListener("click", () => toast(T.downloadStarted));
    }
    // A reload while the viewer was open must not leave a stale history entry.
    if (history.state && history.state.viewer) history.replaceState(null, "", location.href);

    async function runAction(action) {
      if (!window.confirm(action.title + "\n\n" + action.confirmation)) return;
      busyAction = true;
      try {
        const response = await api("/api/actions/" + encodeURIComponent(action.id), {
          method: "POST",
          headers: { "Content-Type": "application/json", "X-Kernfield-Request": "1" },
          body: JSON.stringify({ confirmed: true, module: currentModule })
        });
        const body = await response.json().catch(() => ({}));
        toast(response.ok ? (body.message || T.accepted) : (T.failed + " " + (body.error || response.status)));
      } catch (error) {
        toast(String(error.message || error));
      } finally {
        busyAction = false;
        refresh();
      }
    }

    async function refresh() {
      try {
        const response = await api("/api/state");
        if (!response.ok) throw new Error(String(response.status));
        render(await response.json());
        setConn("ok", T.connected + " · " + T.updated + " " + new Date().toLocaleTimeString());
      } catch (error) {
        if (String(error.message) !== T.locked) setConn("bad", T.offline);
      }
    }

    $("snap-refresh").addEventListener("click", loadSnapshot);
    document.addEventListener("visibilitychange", () => { if (!document.hidden) refresh(); });
    selectModule(currentModule, false);
    refresh();
    setInterval(() => { if (!document.hidden) refresh(); }, 3000);
    """#
}
