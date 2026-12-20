import Foundation

/// The page served at /display. One self-contained file: no external fonts, scripts, or images.
/// Written in plain ES5/CSS so it also works in older embedded web renderers.
///
/// Updates arrive over Server-Sent Events (/api/events). If EventSource is missing or keeps failing,
/// it falls back to polling /api/current once a second (still local), and switches back to SSE when possible.
///
/// Optional URL parameters (all validated in the page before use):
///   ?bg=000000 | transparent     background colour (default black)
///   ?color=ffffff                text colour (default white)
///   ?label=0                     hide the small label
///   ?mode=poll                   force polling instead of SSE
enum DisplayPage {
    static let html = #"""
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>CM170 Sound Level</title>
<style>
  html, body { margin: 0; padding: 0; width: 100%; height: 100%; overflow: hidden; }
  body {
    background: #000; color: #fff;
    font-family: -apple-system, BlinkMacSystemFont, "SF Pro Display", "Helvetica Neue", Helvetica, Arial, sans-serif;
    -webkit-font-smoothing: antialiased; cursor: none; user-select: none; -webkit-user-select: none;
  }
  #wrap { position: absolute; top: 0; left: 0; right: 0; bottom: 0; display: flex; flex-direction: column;
          align-items: center; justify-content: center; text-align: center; }
  #value { font-weight: 600; line-height: 1; white-space: nowrap; letter-spacing: -0.01em;
           font-variant-numeric: tabular-nums; -webkit-font-feature-settings: "tnum"; font-feature-settings: "tnum"; }
  #label { margin-top: 0.04em; font-weight: 500; line-height: 1.1; opacity: 0.7; white-space: nowrap; letter-spacing: 0.04em; }
  .off #value { opacity: 0.3; }
  .off #label { opacity: 0.5; }
  .warn #label { color: #ffb020; opacity: 1; }
  #ref { position: absolute; visibility: hidden; white-space: nowrap; font-weight: 600; font-variant-numeric: tabular-nums;
         -webkit-font-feature-settings: "tnum"; font-feature-settings: "tnum"; letter-spacing: -0.01em; font-size: 100px; left: -9999px; top: 0; }
</style>
</head>
<body>
<div id="wrap" class="off"><div id="value">--.-</div><div id="label">Connecting</div></div>
<span id="ref">000.0</span>
<script>
(function () {
  "use strict";
  var $ = function (id) { return document.getElementById(id); };
  var wrap = $("wrap"), valueEl = $("value"), labelEl = $("label"), refEl = $("ref");

  // ---- options from the URL (validated; never inserted as markup) ----
  var params = {};
  (window.location.search || "").replace(/^\?/, "").split("&").forEach(function (p) {
    if (!p) { return; }
    var kv = p.split("="); try { params[decodeURIComponent(kv[0])] = decodeURIComponent(kv[1] || ""); } catch (e) {}
  });
  function colour(v) {
    if (v === "transparent") { return "transparent"; }
    return /^[0-9a-fA-F]{3,8}$/.test(v || "") ? "#" + v : null;
  }
  var bg = colour(params.bg), fg = colour(params.color);
  if (bg) { document.body.style.background = bg; document.documentElement.style.background = bg; }
  if (fg) { document.body.style.color = fg; }
  var showLabel = params.label !== "0";
  if (!showLabel) { labelEl.style.display = "none"; }

  // ---- fit text to whatever size the host gives us ----
  function fit() {
    var W = window.innerWidth || document.documentElement.clientWidth;
    var H = window.innerHeight || document.documentElement.clientHeight;
    var refW = refEl.getBoundingClientRect().width / 100;          // width of "000.0" per px of font size
    var bySize = (W * 0.94) / (refW || 2.6);
    var byHeight = H * (showLabel ? 0.68 : 0.9);
    var size = Math.max(8, Math.min(bySize, byHeight));
    valueEl.style.fontSize = size + "px";
    labelEl.style.fontSize = Math.max(8, size * 0.2) + "px";
  }

  // ---- rendering ----
  var STATUS_TEXT = {
    disconnected: "Meter not connected", connecting: "Connecting", notResponding: "Meter not responding",
    accessDenied: "USB access denied", error: "Meter error", stale: "No recent data"
  };
  function render(s) {
    if (s && s.available && typeof s.decibels === "number") {
      valueEl.textContent = s.decibels.toFixed(1);
      var label = s.overRange ? "OVER RANGE" : (s.underRange ? "UNDER RANGE" : (s.unit || "dB"));
      labelEl.textContent = label;
      wrap.className = (s.overRange || s.underRange) ? "warn" : "";
    } else {
      valueEl.textContent = "--.-";
      labelEl.textContent = (s && STATUS_TEXT[s.status]) || "No data";
      wrap.className = "off";
    }
  }
  function offline(text) { valueEl.textContent = "--.-"; labelEl.textContent = text; wrap.className = "off"; }

  // ---- transport: SSE first, polling as the fallback ----
  var es = null, pollTimer = null, watchdog = null, lastMsg = 0, sseErrors = 0, sseOpen = false;

  function poll() {
    var xhr = new XMLHttpRequest();
    xhr.open("GET", "/api/current", true);
    xhr.timeout = 2500;
    xhr.onload = function () {
      if (xhr.status === 200) { try { render(JSON.parse(xhr.responseText)); return; } catch (e) {} }
      offline("Server error");
    };
    xhr.onerror = xhr.ontimeout = function () { offline("Reconnecting"); };
    xhr.send();
  }
  function startPolling() { if (!pollTimer) { poll(); pollTimer = setInterval(poll, 1000); } }
  function stopPolling() { if (pollTimer) { clearInterval(pollTimer); pollTimer = null; } }

  function closeSSE() { if (es) { try { es.close(); } catch (e) {} es = null; } sseOpen = false; }
  function startSSE() {
    closeSSE();
    if (!window.EventSource || params.mode === "poll") { startPolling(); return; }
    try { es = new EventSource("/api/events"); } catch (e) { startPolling(); return; }
    es.onopen = function () { sseOpen = true; sseErrors = 0; lastMsg = Date.now(); stopPolling(); };
    es.addEventListener("reading", function (e) {
      lastMsg = Date.now(); stopPolling();
      try { render(JSON.parse(e.data)); } catch (err) {}
    });
    es.addEventListener("ping", function () { lastMsg = Date.now(); });
    es.onerror = function () {
      sseOpen = false; sseErrors += 1;
      offline("Reconnecting");
      if (sseErrors >= 2) { startPolling(); }          // keep showing data while SSE is unavailable
      // EventSource reconnects by itself; if it gave up (readyState CLOSED) we restart it.
      if (es && es.readyState === 2) { setTimeout(startSSE, 2000); }
    };
  }
  // The server pings every 10 s; if nothing arrives for 30 s the connection is dead even if the browser hasn't noticed.
  watchdog = setInterval(function () {
    if (sseOpen && Date.now() - lastMsg > 30000) { offline("Reconnecting"); startSSE(); }
  }, 5000);

  window.addEventListener("resize", fit);
  fit();
  setTimeout(fit, 300);       // once fonts have settled
  startSSE();
})();
</script>
</body>
</html>
"""#
}
