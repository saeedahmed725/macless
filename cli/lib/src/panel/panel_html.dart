/// Embedded single-page macOS Xcode iOS Simulator-style UI served by `macless panel`.
///
/// Features a realistic titanium iPhone hardware chassis with clickable physical
/// side buttons (Power, Volume Up, Volume Down), macOS Simulator top toolbar
/// icons, Xcode-style keyboard shortcuts (`Ctrl+Shift+H`, `Ctrl+L`, `Ctrl+S`,
/// `Ctrl+R`), hardware-decoded Turbo JPEG (`MJPG`) streaming, PNG screenshots
/// with shutter flash, and WebM screen recording.
const String kPanelHtml = r'''<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width, initial-scale=1" />
<title>iPhone — iOS 27 (Macless Simulator)</title>
<style>
  :root {
    --bg-top: #1c1d22;
    --bg-bot: #111216;
    --chrome-bg: rgba(34, 36, 42, 0.88);
    --chrome-border: rgba(255, 255, 255, 0.08);
    --text: #f3f4f6;
    --muted: #9ca3af;
    --accent: #0a84ff;
    --green: #30d158;
    --red: #ff453a;
    --amber: #ff9f0a;
    --titanium-1: #5a5d66;
    --titanium-2: #2d2f36;
    --titanium-3: #1b1c20;
    --titanium-4: #444750;
  }
  * { box-sizing: border-box; user-select: none; -webkit-user-select: none; }
  html, body {
    margin: 0; padding: 0; width: 100%; height: 100%;
    background: radial-gradient(circle at 50% 20%, #252730 0%, var(--bg-top) 45%, var(--bg-bot) 100%);
    color: var(--text);
    font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Segoe UI", Roboto, sans-serif;
    overflow: hidden;
    display: flex; flex-direction: column;
  }

  /* macOS Simulator Unified Titlebar / Toolbar */
  .sim-titlebar {
    height: 44px;
    padding: 0 12px;
    display: flex; align-items: center; justify-content: space-between;
    gap: 10px;
    background: var(--chrome-bg);
    backdrop-filter: blur(20px);
    -webkit-backdrop-filter: blur(20px);
    border-bottom: 1px solid var(--chrome-border);
    flex-shrink: 0;
    z-index: 20;
  }
  .sim-left {
    display: flex; align-items: center; gap: 9px; min-width: 0;
  }
  .sim-status-dot {
    width: 8px; height: 8px; border-radius: 50%; flex-shrink: 0;
    background: var(--amber);
    box-shadow: 0 0 8px rgba(255, 159, 10, .65);
    transition: background .2s, box-shadow .2s;
  }
  .sim-status-dot.ok {
    background: var(--green);
    box-shadow: 0 0 8px rgba(48, 209, 88, .65);
  }
  .sim-status-dot.err {
    background: var(--red);
    box-shadow: 0 0 8px rgba(255, 69, 58, .65);
  }
  .sim-titles {
    display: flex; flex-direction: column; min-width: 0; line-height: 1.15;
  }
  .sim-device-name {
    font-size: 12.5px; font-weight: 600; letter-spacing: -0.01em;
    display: flex; align-items: center; gap: 6px; white-space: nowrap;
  }
  .turbo-pill {
    font-size: 9px; font-weight: 700; letter-spacing: .06em;
    padding: 1.5px 5.5px; border-radius: 999px;
    background: rgba(48, 209, 88, .16); color: #5ce67d;
    border: 1px solid rgba(48, 209, 88, .35);
    display: none;
  }
  .turbo-pill.on { display: inline-block; }
  .sim-subtitle {
    font-size: 10.5px; color: var(--muted);
    font-variant-numeric: tabular-nums;
    white-space: nowrap; overflow: hidden; text-overflow: ellipsis;
  }

  .sim-tools {
    display: flex; align-items: center; gap: 4px; flex-shrink: 0;
  }
  .icon-btn {
    appearance: none;
    height: 28px; min-width: 28px; padding: 0 7px;
    border-radius: 7px;
    border: 1px solid transparent;
    background: transparent;
    color: #d1d5db;
    display: inline-flex; align-items: center; justify-content: center; gap: 5px;
    font-size: 11px; font-weight: 500;
    cursor: pointer;
    transition: background .12s, color .12s, border-color .12s, transform .06s;
  }
  .icon-btn svg { width: 15px; height: 15px; stroke: currentColor; fill: none; stroke-width: 1.75; stroke-linecap: round; stroke-linejoin: round; }
  .icon-btn:hover { background: rgba(255, 255, 255, .1); color: #fff; }
  .icon-btn:active { transform: scale(.94); background: rgba(255, 255, 255, .16); }
  .icon-btn.active {
    background: rgba(10, 132, 255, .24);
    border-color: rgba(10, 132, 255, .45);
    color: #60b0ff;
  }
  .icon-btn.recording {
    background: rgba(255, 69, 58, .24);
    border-color: rgba(255, 69, 58, .55);
    color: #ff6961;
    animation: recPulse 1.1s ease-in-out infinite;
  }
  .icon-btn.recording .rec-dot { fill: var(--red); stroke: var(--red); }
  @keyframes recPulse { 0%, 100% { opacity: 1; } 50% { opacity: .62; } }

  .divider {
    width: 1px; height: 16px; margin: 0 2px;
    background: rgba(255, 255, 255, .12);
  }

  /* Stage holding the realistic iPhone Simulator chassis */
  main {
    flex: 1; min-height: 0;
    display: flex; align-items: center; justify-content: center;
    padding: 16px 26px 18px;
    position: relative;
  }

  .iphone-rig {
    position: relative;
    display: inline-flex;
    align-items: center;
    justify-content: center;
    max-height: 100%;
    max-width: 100%;
  }

  /* Realistic Titanium Outer Frame */
  .iphone-chassis {
    position: relative;
    padding: 4px;
    border-radius: 50px;
    background: linear-gradient(
      145deg,
      #717580 0%,
      #343740 16%,
      #1f2127 50%,
      #3f424c 82%,
      #6a6e79 100%
    );
    box-shadow:
      0 34px 70px rgba(0, 0, 0, .72),
      0 10px 24px rgba(0, 0, 0, .55),
      inset 0 0 0 1px rgba(255, 255, 255, .22);
    display: flex;
    align-items: center;
    justify-content: center;
  }

  /* Subtle metallic antenna bands */
  .antenna {
    position: absolute; height: 3px; width: 4px;
    background: rgba(15, 16, 20, .65);
    pointer-events: none;
  }
  .antenna.tl { left: 0; top: 76px; }
  .antenna.tr { right: 0; top: 76px; }
  .antenna.bl { left: 0; bottom: 76px; }
  .antenna.br { right: 0; bottom: 76px; }

  /* Glossy Black Glass Inner Bezel */
  .iphone-bezel {
    position: relative;
    padding: 11px;
    border-radius: 46px;
    background: #060608;
    box-shadow:
      inset 0 0 0 1.5px rgba(255, 255, 255, .06),
      inset 0 0 12px rgba(0, 0, 0, .95);
    display: flex;
    align-items: center;
    justify-content: center;
  }

  /* Subtle top ear-speaker grille on the black bezel */
  .ear-speaker {
    position: absolute;
    top: 4px; left: 50%;
    transform: translateX(-50%);
    width: 46px; height: 3.5px;
    border-radius: 99px;
    background: #17181c;
    box-shadow: inset 0 1px 1px rgba(0,0,0,.9), 0 0.5px 0 rgba(255,255,255,.06);
    pointer-events: none;
    z-index: 5;
  }

  .screen-wrap {
    position: relative;
    border-radius: 36px;
    overflow: hidden;
    background: #000;
    line-height: 0;
  }

  canvas#screen {
    display: block;
    max-height: calc(100vh - 108px);
    max-width: calc(100vw - 88px);
    width: auto; height: auto;
    background: #000;
    cursor: pointer;
    touch-action: none;
  }

  /* Camera shutter flash effect */
  .shutter-flash {
    position: absolute; inset: 0;
    background: #fff; opacity: 0; pointer-events: none;
    transition: opacity .26s ease-out;
    z-index: 8;
  }
  .shutter-flash.flash { opacity: .88; transition: none; }

  /* Status overlay inside iPhone screen */
  .overlay {
    position: absolute; inset: 0;
    display: flex; flex-direction: column; align-items: center; justify-content: center;
    gap: 10px;
    background: rgba(8, 10, 14, .84);
    backdrop-filter: blur(6px);
    color: var(--muted); font-size: 13px; text-align: center;
    padding: 24px; pointer-events: none;
    transition: opacity .2s ease;
    z-index: 6;
  }
  .overlay.hidden { opacity: 0; }
  .spinner {
    width: 22px; height: 22px; border-radius: 50%;
    border: 2.5px solid rgba(255,255,255,.15);
    border-top-color: var(--accent);
    animation: spin .8s linear infinite;
  }
  @keyframes spin { to { transform: rotate(360deg); } }

  /* Physical clickable hardware buttons on the left & right titanium edges */
  .hw-btn {
    position: absolute;
    border: none; padding: 0;
    cursor: pointer;
    background: linear-gradient(180deg, #6b707c 0%, #3d4049 50%, #5a5e69 100%);
    box-shadow: 0 2px 5px rgba(0,0,0,.6);
    transition: transform .08s ease, filter .12s ease;
    z-index: 10;
  }
  .hw-btn:hover { filter: brightness(1.3); }

  .hw-btn.left {
    left: -5px; width: 5px;
    border-radius: 3px 0 0 3px;
  }
  .hw-btn.left:active { transform: translateX(2px); }

  .hw-btn.right {
    right: -5px; width: 5px;
    border-radius: 0 3px 3px 0;
  }
  .hw-btn.right:active { transform: translateX(-2px); }

  .hw-action { top: 17%; height: 28px; }
  .hw-volup  { top: 24%; height: 52px; }
  .hw-voldown{ top: 33.5%; height: 52px; }
  .hw-power  { top: 26%; height: 74px; }

  /* Floating macOS-style toast */
  .toast {
    position: fixed;
    bottom: 16px; left: 50%;
    transform: translateX(-50%) translateY(14px);
    padding: 7px 14px;
    border-radius: 999px;
    background: rgba(28, 30, 36, .92);
    border: 1px solid rgba(255, 255, 255, .14);
    backdrop-filter: blur(14px);
    color: var(--text);
    font-size: 12px; font-weight: 500;
    box-shadow: 0 12px 30px rgba(0, 0, 0, .5);
    opacity: 0; pointer-events: none;
    transition: opacity .2s ease, transform .2s ease;
    z-index: 40;
  }
  .toast.show { opacity: 1; transform: translateX(-50%) translateY(0); }
</style>
</head>
<body>
  <header class="sim-titlebar">
    <div class="sim-left">
      <span id="dot" class="sim-status-dot"></span>
      <div class="sim-titles">
        <div class="sim-device-name">
          <span>iPhone</span>
          <span style="color:var(--muted);font-weight:400;">— iOS 27</span>
          <span id="turboBadge" class="turbo-pill">TURBO</span>
        </div>
        <div id="stats" class="sim-subtitle">Connecting to iDroid...</div>
      </div>
    </div>

    <div class="sim-tools">
      <button id="btnHome" class="icon-btn" title="Home (Ctrl+Shift+H)">
        <svg viewBox="0 0 24 24"><path d="M3 10.5L12 3l9 7.5"/><path d="M5 9.5V20h14V9.5"/></svg>
      </button>
      <button id="btnSwitcher" class="icon-btn" title="App Switcher">
        <svg viewBox="0 0 24 24"><rect x="6" y="4" width="12" height="16" rx="2.5"/><path d="M3 7v10M21 7v10"/></svg>
      </button>
      <button id="btnCC" class="icon-btn" title="Control Center">
        <svg viewBox="0 0 24 24"><line x1="4" y1="8" x2="20" y2="8"/><circle cx="9" cy="8" r="2.2" fill="currentColor"/><line x1="4" y1="16" x2="20" y2="16"/><circle cx="15" cy="16" r="2.2" fill="currentColor"/></svg>
      </button>

      <div class="divider"></div>

      <button id="btnShot" class="icon-btn" title="Save Screenshot PNG (Ctrl+S)">
        <svg viewBox="0 0 24 24"><path d="M4 8h3l1.5-2.5h7L17 8h3a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2v-8a2 2 0 0 1 2-2z"/><circle cx="12" cy="13.5" r="3.2"/></svg>
      </button>
      <button id="btnRec" class="icon-btn" title="Record Video WebM (Ctrl+R)">
        <svg viewBox="0 0 24 24"><circle cx="12" cy="12" r="8"/><circle class="rec-dot" cx="12" cy="12" r="3.5" fill="currentColor"/></svg>
      </button>

      <div class="divider"></div>

      <button id="btnQuality" class="icon-btn active" title="Toggle 50% Fast / 100% Native resolution">50%</button>
    </div>
  </header>

  <main>
    <div class="iphone-rig">
      <!-- Physical side hardware buttons -->
      <button id="hwAction" class="hw-btn left hw-action" title="Home / App Switcher"></button>
      <button id="hwVolUp" class="hw-btn left hw-volup" title="Volume Up (Ctrl+Up)"></button>
      <button id="hwVolDown" class="hw-btn left hw-voldown" title="Volume Down (Ctrl+Down)"></button>
      <button id="hwPower" class="hw-btn right hw-power" title="Side / Power Button (Ctrl+L)"></button>

      <div class="iphone-chassis">
        <span class="antenna tl"></span>
        <span class="antenna tr"></span>
        <span class="antenna bl"></span>
        <span class="antenna br"></span>

        <div class="iphone-bezel">
          <div class="ear-speaker"></div>
          <div class="screen-wrap">
            <canvas id="screen" width="585" height="1266"></canvas>
            <div id="flash" class="shutter-flash"></div>
            <div id="overlay" class="overlay">
              <div class="spinner"></div>
              <div id="overlayText">Waiting for iDroid display...</div>
            </div>
          </div>
        </div>
      </div>
    </div>
  </main>

  <div id="toast" class="toast"></div>

<script>
(() => {
  const MAGIC_MJPG = 0x47504A4D;
  const MAGIC_RGBA = 0x41424752;

  const canvas = document.getElementById('screen');
  const ctx = canvas.getContext('2d', { alpha: false });
  const dot = document.getElementById('dot');
  const turboBadge = document.getElementById('turboBadge');
  const stats = document.getElementById('stats');
  const overlay = document.getElementById('overlay');
  const overlayText = document.getElementById('overlayText');
  const flashEl = document.getElementById('flash');
  const toastEl = document.getElementById('toast');

  let ws = null;
  let imgData = null;
  let halfScale = true;
  let turbo = false;
  let panelOn = true;
  let refreshHz = 0;
  let frameCount = 0;
  let fps = 0;
  let lastW = 0, lastH = 0, lastKb = 0;
  let dragging = false;
  let activePointerId = null;
  let toastTimer = 0;

  // Coalesce high-frequency pointermove events to 1 per frame for silky dragging.
  let pendingMove = null;
  let moveRaf = 0;

  let recorder = null;
  let recordedChunks = [];

  function showToast(msg) {
    toastEl.textContent = msg;
    toastEl.classList.add('show');
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => toastEl.classList.remove('show'), 1800);
  }

  setInterval(() => {
    fps = frameCount;
    frameCount = 0;
    updateStats();
  }, 1000);

  function updateStats() {
    if (!ws || ws.readyState !== WebSocket.OPEN) return;
    const res = lastW ? `${lastW}x${lastH}` : '--';
    const sz = lastKb ? ` · ${lastKb} KB` : '';
    const pwr = panelOn ? 'Active' : 'Asleep';
    const hz = refreshHz ? ` · ${refreshHz}Hz` : '';
    stats.textContent = `${res} · ${fps} fps${sz} · ${pwr}${hz}`;
  }

  function sendJson(obj) {
    if (ws && ws.readyState === WebSocket.OPEN) {
      ws.send(JSON.stringify(obj));
    }
  }

  function flushMove() {
    moveRaf = 0;
    if (pendingMove) {
      sendJson(pendingMove);
      pendingMove = null;
    }
  }

  function connect() {
    const proto = location.protocol === 'https:' ? 'wss:' : 'ws:';
    ws = new WebSocket(`${proto}//${location.host}/ws`);
    ws.binaryType = 'arraybuffer';

    ws.onopen = () => {
      dot.className = 'sim-status-dot ok';
      stats.textContent = 'Connected — waiting for frame...';
      sendJson({ t: 'config', halfScale });
      sendJson({ t: 'ack' });
    };

    ws.onclose = () => {
      dot.className = 'sim-status-dot err';
      stats.textContent = 'Disconnected — reconnecting...';
      overlayText.textContent = 'Reconnecting to iDroid Simulator...';
      overlay.classList.remove('hidden');
      setTimeout(connect, 800);
    };

    ws.onmessage = async (ev) => {
      if (typeof ev.data === 'string') {
        const msg = JSON.parse(ev.data);
        if (msg.t === 'power') {
          panelOn = !!msg.on;
          refreshHz = msg.hz || refreshHz;
          if (!panelOn) {
            overlayText.textContent = 'Display asleep — press right Side Button (Ctrl+L)';
            overlay.classList.remove('hidden');
          } else if (lastW > 0) {
            overlay.classList.add('hidden');
          }
          updateStats();
        } else if (msg.t === 'status') {
          turbo = !!msg.turbo;
          turboBadge.classList.toggle('on', turbo);
          if (!msg.connected) {
            dot.className = 'sim-status-dot err';
            overlayText.textContent = msg.message || 'Waiting for iDroid link...';
            overlay.classList.remove('hidden');
          } else {
            dot.className = 'sim-status-dot ok';
          }
        }
        return;
      }

      const buf = ev.data;
      if (buf.byteLength < 16) return;
      const hdr = new DataView(buf, 0, 16);
      const magic = hdr.getUint32(0, true);
      const w = hdr.getUint32(4, true);
      const h = hdr.getUint32(8, true);

      if (magic === MAGIC_MJPG) {
        const jpegLen = hdr.getUint32(12, true);
        if (buf.byteLength < 16 + jpegLen) return;
        lastKb = Math.round(jpegLen / 1024);
        const blob = new Blob([new Uint8Array(buf, 16, jpegLen)], { type: 'image/jpeg' });
        try {
          const bmp = await createImageBitmap(blob);
          if (canvas.width !== bmp.width || canvas.height !== bmp.height) {
            canvas.width = bmp.width;
            canvas.height = bmp.height;
            lastW = bmp.width;
            lastH = bmp.height;
          }
          ctx.drawImage(bmp, 0, 0);
          bmp.close();
          overlay.classList.add('hidden');
          frameCount++;
        } catch (_) {}
        sendJson({ t: 'ack' });
        return;
      }

      if (magic === MAGIC_RGBA) {
        const expected = 16 + w * h * 4;
        if (buf.byteLength < expected) return;
        lastKb = Math.round((w * h * 4) / 1024);
        if (canvas.width !== w || canvas.height !== h) {
          canvas.width = w;
          canvas.height = h;
          imgData = ctx.createImageData(w, h);
          lastW = w;
          lastH = h;
        }
        imgData.data.set(new Uint8ClampedArray(buf, 16, w * h * 4));
        ctx.putImageData(imgData, 0, 0);
        overlay.classList.add('hidden');
        frameCount++;
        sendJson({ t: 'ack' });
      }
    };
  }

  function normCoords(ev) {
    const rect = canvas.getBoundingClientRect();
    const x = Math.max(0, Math.min(1, (ev.clientX - rect.left) / rect.width));
    const y = Math.max(0, Math.min(1, (ev.clientY - rect.top) / rect.height));
    return { x, y };
  }

  canvas.addEventListener('pointerdown', (ev) => {
    if (ev.button !== 0) return;
    ev.preventDefault();
    canvas.setPointerCapture(ev.pointerId);
    dragging = true;
    activePointerId = ev.pointerId;
    pendingMove = null;
    const { x, y } = normCoords(ev);
    sendJson({ t: 'touch', phase: 0, x, y });
  });

  canvas.addEventListener('pointermove', (ev) => {
    if (!dragging || ev.pointerId !== activePointerId) return;
    ev.preventDefault();
    const { x, y } = normCoords(ev);
    pendingMove = { t: 'touch', phase: 1, x, y };
    if (!moveRaf) moveRaf = requestAnimationFrame(flushMove);
  });

  function endPointer(ev, phase) {
    if (!dragging || ev.pointerId !== activePointerId) return;
    ev.preventDefault();
    if (moveRaf) { cancelAnimationFrame(moveRaf); moveRaf = 0; }
    pendingMove = null;
    dragging = false;
    activePointerId = null;
    const { x, y } = normCoords(ev);
    sendJson({ t: 'touch', phase, x, y });
  }

  canvas.addEventListener('pointerup', (ev) => endPointer(ev, 2));
  canvas.addEventListener('pointercancel', (ev) => endPointer(ev, 3));

  let wheelLock = false;
  canvas.addEventListener('wheel', (ev) => {
    ev.preventDefault();
    if (wheelLock) return;
    wheelLock = true;
    const { x, y } = normCoords(ev);
    const dy = ev.deltaY > 0 ? -0.15 : 0.15;
    const y2 = Math.max(0.05, Math.min(0.95, y + dy));
    sendJson({ t: 'swipe', x1: x, y1: y, x2: x, y2, ms: 110 });
    setTimeout(() => { wheelLock = false; }, 120);
  }, { passive: false });

  // Actions
  const goHome = () => {
    sendJson({ t: 'swipe', x1: 0.5, y1: 0.99, x2: 0.5, y2: 0.42, ms: 200 });
  };
  const openSwitcher = () => {
    sendJson({ t: 'swipe', x1: 0.5, y1: 0.99, x2: 0.5, y2: 0.62, ms: 400 });
  };
  const openCC = () => {
    sendJson({ t: 'swipe', x1: 0.88, y1: 0.01, x2: 0.88, y2: 0.45, ms: 200 });
  };
  const pressPower = () => {
    sendJson({ t: 'key', name: 'power' });
    showToast('Side Button');
  };
  const pressVolUp = () => {
    sendJson({ t: 'key', name: 'volup' });
    showToast('Volume Up');
  };
  const pressVolDown = () => {
    sendJson({ t: 'key', name: 'voldown' });
    showToast('Volume Down');
  };

  function takeScreenshot() {
    flashEl.classList.add('flash');
    requestAnimationFrame(() => requestAnimationFrame(() => flashEl.classList.remove('flash')));
    const a = document.createElement('a');
    a.download = `Simulator-Screenshot-${new Date().toISOString().replace(/[:.]/g, '-')}.png`;
    a.href = canvas.toDataURL('image/png');
    a.click();
    showToast('Saved PNG Screenshot');
  }

  const btnRec = document.getElementById('btnRec');
  function toggleRecording() {
    if (recorder && recorder.state === 'recording') {
      recorder.stop();
      btnRec.classList.remove('recording');
      showToast('Saved WebM Recording');
      return;
    }
    if (!canvas.captureStream || typeof MediaRecorder === 'undefined') {
      showToast('MediaRecorder unavailable');
      return;
    }
    recordedChunks = [];
    const stream = canvas.captureStream(60);
    const mime = MediaRecorder.isTypeSupported('video/webm;codecs=vp9')
      ? 'video/webm;codecs=vp9'
      : 'video/webm';
    recorder = new MediaRecorder(stream, { mimeType: mime, videoBitsPerSecond: 6000000 });
    recorder.ondataavailable = (e) => { if (e.data && e.data.size > 0) recordedChunks.push(e.data); };
    recorder.onstop = () => {
      const blob = new Blob(recordedChunks, { type: mime });
      const url = URL.createObjectURL(blob);
      const a = document.createElement('a');
      a.download = `Simulator-Recording-${new Date().toISOString().replace(/[:.]/g, '-')}.webm`;
      a.href = url;
      a.click();
      setTimeout(() => URL.revokeObjectURL(url), 5000);
    };
    recorder.start(250);
    btnRec.classList.add('recording');
    showToast('Recording iOS Screen...');
  }

  // Toolbar bindings
  document.getElementById('btnHome').onclick = goHome;
  document.getElementById('btnSwitcher').onclick = openSwitcher;
  document.getElementById('btnCC').onclick = openCC;
  document.getElementById('btnShot').onclick = takeScreenshot;
  btnRec.onclick = toggleRecording;

  // Physical side hardware button bindings
  document.getElementById('hwAction').onclick = goHome;
  document.getElementById('hwVolUp').onclick = pressVolUp;
  document.getElementById('hwVolDown').onclick = pressVolDown;
  document.getElementById('hwPower').onclick = pressPower;

  const btnQuality = document.getElementById('btnQuality');
  btnQuality.onclick = () => {
    halfScale = !halfScale;
    btnQuality.textContent = halfScale ? '50%' : '100%';
    btnQuality.classList.toggle('active', halfScale);
    sendJson({ t: 'config', halfScale });
    showToast(halfScale ? 'Fast 50% Scale' : 'Native 100% Scale');
  };

  // USB HID Keyboard (Usage Page 0x07) + Xcode Simulator shortcuts
  const HID_MAP = {
    KeyA:0x04, KeyB:0x05, KeyC:0x06, KeyD:0x07, KeyE:0x08, KeyF:0x09, KeyG:0x0A,
    KeyH:0x0B, KeyI:0x0C, KeyJ:0x0D, KeyK:0x0E, KeyL:0x0F, KeyM:0x10, KeyN:0x11,
    KeyO:0x12, KeyP:0x13, KeyQ:0x14, KeyR:0x15, KeyS:0x16, KeyT:0x17, KeyU:0x18,
    KeyV:0x19, KeyW:0x1A, KeyX:0x1B, KeyY:0x1C, KeyZ:0x1D,
    Digit1:0x1E, Digit2:0x1F, Digit3:0x20, Digit4:0x21, Digit5:0x22,
    Digit6:0x23, Digit7:0x24, Digit8:0x25, Digit9:0x26, Digit0:0x27,
    Enter:0x28, Escape:0x29, Backspace:0x2A, Tab:0x2B, Space:0x2C,
    Minus:0x2D, Equal:0x2E, BracketLeft:0x2F, BracketRight:0x30, Backslash:0x31,
    Semicolon:0x33, Quote:0x34, Backquote:0x35, Comma:0x36, Period:0x37, Slash:0x38,
    ArrowRight:0x4F, ArrowLeft:0x50, ArrowDown:0x51, ArrowUp:0x52,
    ShiftLeft:0xE1, ShiftRight:0xE5
  };

  window.addEventListener('keydown', (ev) => {
    if (ev.ctrlKey || ev.metaKey) {
      const k = ev.key.toLowerCase();
      if (ev.shiftKey && k === 'h') { ev.preventDefault(); goHome(); return; }
      if (!ev.shiftKey && k === 'l') { ev.preventDefault(); pressPower(); return; }
      if (!ev.shiftKey && k === 's') { ev.preventDefault(); takeScreenshot(); return; }
      if (!ev.shiftKey && k === 'r') { ev.preventDefault(); toggleRecording(); return; }
      if (ev.key === 'ArrowUp') { ev.preventDefault(); pressVolUp(); return; }
      if (ev.key === 'ArrowDown') { ev.preventDefault(); pressVolDown(); return; }
      return;
    }
    if (ev.altKey) return;
    const usage = HID_MAP[ev.code];
    if (!usage) return;
    ev.preventDefault();
    sendJson({ t: 'hid', page: 0x07, usage, down: true });
  });

  window.addEventListener('keyup', (ev) => {
    if (ev.ctrlKey || ev.altKey || ev.metaKey) return;
    const usage = HID_MAP[ev.code];
    if (!usage) return;
    ev.preventDefault();
    sendJson({ t: 'hid', page: 0x07, usage, down: false });
  });

  connect();
})();
</script>
</body>
</html>
''';
