import Foundation

/// Static, secret-free UI served through Home Hub's app-ui extension.
enum HomeHubWebPage {
    static let html = #"""
    <!doctype html><html lang="de"><head>
    <meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
    <meta name="theme-color" content="#101012"><title>Kernfield</title>
    <link rel="stylesheet" href="app.css"></head><body>
    <header class="top"><div class="brand"><span class="brand-icon">K</span><span>Kernfield</span></div><span id="connection" class="connection">Verbinde…</span></header>
    <main>
      <section class="card status-card">
        <div class="status-head"><div><div class="eyebrow">PROJEKT</div><h1 id="project">Kernfield</h1><div id="project-meta" class="muted">—</div></div><div id="progress-ring" class="ring"><span id="progress">—</span></div></div>
        <div class="divider"></div><div class="status-line"><span>Berechnung</span><strong id="compute-status">—</strong></div>
        <div class="status-line"><span>Fortschritt</span><strong id="detail">—</strong></div>
        <div class="status-line"><span>Aktualisiert</span><strong id="updated">—</strong></div>
      </section>
      <section class="card"><div class="card-head"><h2>Aktuelle Ansicht</h2><span id="preview-state" class="muted">—</span></div><img id="preview" alt="Aktuelle Ansicht der Kernfield-App" hidden><p id="preview-empty" class="muted">Keine Ansicht verfügbar.</p></section>
      <section class="card"><div class="card-head"><h2>Ergebnisse</h2><span class="muted">CFD · FEM</span></div><div class="metrics"><div class="metric"><span>Widerstand C<sub>d</sub></span><strong id="cd">—</strong></div><div class="metric"><span>Auftrieb C<sub>l</sub></span><strong id="cl">—</strong></div></div><p id="assessment" class="muted"></p><div class="status-line"><span>CFD-Fall</span><strong id="cfd-case">—</strong></div><div class="status-line"><span>FEM-Fall</span><strong id="fem-case">—</strong></div></section>
      <section class="card"><div class="card-head"><h2>Journal</h2><span class="muted">Letzte Ereignisse</span></div><ul id="events" class="events"></ul></section>
      <p id="message" class="footer"></p>
    </main><script src="app.js"></script></body></html>
    """#

    static let css = #"""
    :root{color-scheme:dark;--bg:#101012;--card:#1d1d21;--line:#34343a;--text:#f4f4f5;--muted:#a2a2a8;--accent:#f16a2a;--green:#4cbe67;--red:#f16c78}
    *{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--text);font:16px/1.45 -apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;-webkit-text-size-adjust:100%}
    .top{max-width:780px;margin:auto;display:flex;align-items:center;justify-content:space-between;gap:12px;padding:calc(24px + env(safe-area-inset-top)) 20px 20px}.brand{display:flex;align-items:center;gap:11px;font-size:21px;font-weight:750;letter-spacing:-.03em}.brand-icon{display:grid;place-items:center;width:34px;height:34px;border-radius:8px;background:#29292e;color:var(--accent);font-weight:800}.connection{font-size:13px;color:var(--muted);white-space:nowrap}.connection:before{content:"";display:inline-block;width:8px;height:8px;margin-right:7px;border-radius:50%;background:var(--red)}.connection.live:before{background:var(--green)}
    main{max-width:780px;margin:auto;padding:0 10px calc(30px + env(safe-area-inset-bottom))}.card{margin:0 0 14px;padding:22px 24px;background:var(--card);border:1px solid var(--line);border-radius:28px;box-shadow:0 2px 10px #0002}.status-head,.card-head{display:flex;align-items:center;justify-content:space-between;gap:16px}.eyebrow{font-size:11px;font-weight:700;letter-spacing:.14em;color:var(--accent)}h1{font-size:30px;letter-spacing:-.04em;margin:3px 0 2px;overflow-wrap:anywhere}h2{font-size:19px;margin:0;letter-spacing:-.02em}.muted{color:var(--muted);font-size:14px}.ring{--p:0%;position:relative;flex:none;width:90px;height:90px;border-radius:50%;background:conic-gradient(var(--accent) var(--p),#2a2a30 0);display:grid;place-items:center}.ring:before{content:"";position:absolute;width:70px;height:70px;border-radius:50%;background:var(--card)}.ring span{position:relative;font-size:16px;font-weight:700}.divider{height:1px;background:var(--line);margin:20px 0 10px}.status-line{display:flex;justify-content:space-between;gap:18px;padding:8px 0;color:var(--muted)}.status-line strong{color:var(--text);font-weight:600;text-align:right;overflow-wrap:anywhere}.card-head{margin-bottom:18px}#preview{display:block;width:100%;max-height:420px;object-fit:contain;background:#111;border-radius:18px}#preview[hidden]{display:none}#preview-empty{padding:70px 0;text-align:center}.metrics{display:grid;grid-template-columns:1fr 1fr;gap:12px}.metric{padding:16px;background:#26262b;border-radius:18px}.metric span{display:block;color:var(--muted);font-size:13px}.metric strong{display:block;font-size:28px;margin-top:5px;font-variant-numeric:tabular-nums}.events{list-style:none;padding:0;margin:0}.events li{border-top:1px solid var(--line);padding:12px 0;overflow-wrap:anywhere}.events li:first-child{border:0}.events time{display:block;color:var(--muted);font-size:12px;margin-bottom:2px}.events .error{color:var(--red)}.events .success{color:var(--green)}.footer{text-align:center;color:var(--muted);font-size:13px;padding:5px 18px}@media(max-width:440px){.card{padding:20px;border-radius:24px}.ring{width:76px;height:76px}.ring:before{width:58px;height:58px}h1{font-size:26px}.metric strong{font-size:24px}}
    """#

    static let js = #"""
    "use strict";
    const $ = id => document.getElementById(id);
    const token = sessionStorage.getItem("homehub.device");
    const base = "/v1/services/kernfield/routes/";
    let previewURL = null;
    async function route(id) {
      if (!token) throw new Error("Geräteschlüssel fehlt. Öffne Kernfield über das Home-Hub-Portal.");
      const response = await fetch(base + id, {headers: {Authorization: "Bearer " + token}, cache: "no-store"});
      if (response.status === 401 || response.status === 403 || response.status === 404) throw new Error("Keine Freigabe für Kernfield. Zugang im Home Hub prüfen.");
      if (!response.ok) throw new Error("Kernfield antwortet nicht (HTTP " + response.status + ").");
      return response;
    }
    function show(id, value) { $(id).textContent = value == null || value === "" ? "—" : String(value); }
    async function refresh() {
      try {
        const state = await (await route("status")).json();
        show("project", state.projectName || "Kein Projekt");
        show("project-meta", (state.projectSaved ? "Gespeichert" : "Nicht gespeichert") + " · " + (state.module || "Kernfield"));
        show("compute-status", state.computeText);
        show("detail", state.detail);
        show("updated", new Date(state.generatedAt).toLocaleTimeString("de-DE", {hour:"2-digit", minute:"2-digit", second:"2-digit"}));
        const pct = Math.max(0, Math.min(100, Math.round((state.progress || 0) * 100)));
        show("progress", (state.cfdRunning || state.femRunning) ? pct + "%" : "—");
        $("progress-ring").style.setProperty("--p", pct + "%");
        show("cd", typeof state.cd === "number" ? state.cd.toFixed(3) : null);
        show("cl", typeof state.cl === "number" ? state.cl.toFixed(3) : null);
        show("assessment", state.assessment);
        show("cfd-case", state.cfdCase);
        show("fem-case", state.femCase);
        show("preview-state", state.previewLabel);
        const list = $("events"); list.replaceChildren();
        for (const item of (state.events || []).slice().reverse()) {
          const li = document.createElement("li"); li.className = item.level || "";
          const time = document.createElement("time"); time.textContent = new Date(item.date).toLocaleString("de-DE");
          const content = document.createElement("span"); content.textContent = item.message;
          li.append(time, content); list.append(li);
        }
        if (!list.childElementCount) { const li = document.createElement("li"); li.textContent = "Noch keine Ereignisse."; list.append(li); }
        if (state.previewAvailable) {
          try {
            const blob = await (await route("preview")).blob();
            const next = URL.createObjectURL(blob);
            $("preview").src = next; $("preview").hidden = false; $("preview-empty").hidden = true;
            if (previewURL) URL.revokeObjectURL(previewURL); previewURL = next;
          } catch (_) { $("preview").hidden = true; $("preview-empty").hidden = false; }
        } else { $("preview").hidden = true; $("preview-empty").hidden = false; }
        $("connection").textContent = "Live"; $("connection").classList.add("live"); $("message").textContent = "Nur lesender Zugriff über Home Hub";
      } catch (error) {
        $("connection").textContent = "Offline"; $("connection").classList.remove("live"); $("message").textContent = error.message;
      }
    }
    refresh(); setInterval(refresh, 5000);
    """#
}
