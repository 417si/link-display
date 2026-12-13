import Foundation

/// iPhone 側の Web アプリ（ホーム画面に追加して使う）。
/// Mac から JPEG フレームを WebSocket で受け取って描画し、自分の画面サイズを Mac に伝える。
enum WebPage {
    static func html(wsPort: UInt16, homeURL: String) -> String {
        template
            .replacingOccurrences(of: "__WS_PORT__", with: String(wsPort))
            .replacingOccurrences(of: "__HOME_URL__", with: homeURL)
    }

    static let manifest = """
    {
      "name": "LinkDisplay",
      "short_name": "LinkDisplay",
      "description": "iPhone を Mac の拡張ディスプレイにする",
      "start_url": "/",
      "scope": "/",
      "display": "standalone",
      "orientation": "any",
      "background_color": "#000000",
      "theme_color": "#000000",
      "icons": [
        { "src": "/apple-touch-icon.png", "sizes": "180x180", "type": "image/png" },
        { "src": "/icon-512.png", "sizes": "512x512", "type": "image/png", "purpose": "any" }
      ]
    }
    """

    private static let template = #"""
    <!doctype html>
    <html lang="ja">
    <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no,viewport-fit=cover">
    <meta name="apple-mobile-web-app-capable" content="yes">
    <meta name="mobile-web-app-capable" content="yes">
    <meta name="apple-mobile-web-app-status-bar-style" content="black-translucent">
    <meta name="apple-mobile-web-app-title" content="LinkDisplay">
    <meta name="application-name" content="LinkDisplay">
    <meta name="theme-color" content="#000000">
    <meta name="format-detection" content="telephone=no">
    <link rel="manifest" href="/manifest.json">
    <link rel="apple-touch-icon" href="/apple-touch-icon.png">
    <link rel="icon" type="image/png" href="/icon-512.png">
    <title>LinkDisplay</title>
    <style>
      :root { color-scheme: dark; }
      html, body { margin: 0; height: 100%; background: #000; overflow: hidden; color: #fff;
                   font: 15px -apple-system, system-ui, sans-serif;
                   -webkit-user-select: none; user-select: none; -webkit-touch-callout: none;
                   -webkit-tap-highlight-color: transparent; touch-action: none; overscroll-behavior: none; }
      #probe { position: fixed; visibility: hidden; pointer-events: none;
               padding: env(safe-area-inset-top) env(safe-area-inset-right)
                        env(safe-area-inset-bottom) env(safe-area-inset-left); }
      #screen { position: fixed; left: 0; top: 0; width: 0; height: 0; background: #000; }

      /* 接続画面 */
      #welcome { position: fixed; inset: 0; display: flex; align-items: center; justify-content: center;
                 background: #000; transition: opacity .4s; }
      #welcome.hidden { opacity: 0; pointer-events: none; }
      .card { text-align: center; padding: 24px; max-width: 520px; }
      .card img { width: 76px; height: 76px; border-radius: 18px; border: 1px solid rgba(255,255,255,.14); box-sizing: border-box; }
      .card h1 { font-size: 24px; margin: 14px 0 4px; letter-spacing: .5px; }
      #wstatus { color: #9db0ff; margin: 6px 0 18px; min-height: 1.4em; }
      .tips { font-size: 13px; color: #aaa; line-height: 1.6; text-align: left; display: inline-block; }
      .tips b { color: #ddd; font-weight: 600; }
      .tips li { margin: 4px 0; }
      .spinner { display: inline-block; width: 12px; height: 12px; border: 2px solid #9db0ff;
                 border-right-color: transparent; border-radius: 50%; animation: spin .8s linear infinite;
                 vertical-align: -1px; margin-right: 6px; }
      @keyframes spin { to { transform: rotate(360deg); } }

      /* 表示中の小さな通知 */
      #toast { position: fixed; left: 50%; top: 40%; transform: translateX(-50%); padding: 10px 16px;
               background: rgba(30,30,30,.88); border-radius: 12px; opacity: 0; transition: opacity .3s;
               pointer-events: none; }

      /* 設定パネル（タップで開く） */
      #panel { position: fixed; left: 50%; bottom: calc(14px + env(safe-area-inset-bottom));
               transform: translateX(-50%); background: rgba(28,28,30,.94); border-radius: 16px;
               padding: 14px 16px; width: min(380px, 86vw); display: none;
               box-shadow: 0 8px 30px rgba(0,0,0,.5); -webkit-backdrop-filter: blur(20px); backdrop-filter: blur(20px); }
      #panel.open { display: block; }
      #panel .row { display: flex; align-items: center; justify-content: space-between; gap: 8px; margin: 6px 0; }
      #panel .label { color: #aaa; font-size: 13px; }
      #panel .val { font-variant-numeric: tabular-nums; }
      #panel button { font: inherit; color: #fff; background: #3a3a3c; border: 0; border-radius: 10px;
                      padding: 8px 14px; min-width: 44px; }
      #panel button:active { background: #555; }
      #panel .small { font-size: 12px; color: #888; line-height: 1.5; margin-top: 8px; }
    </style>
    </head>
    <body>
    <div id="probe"></div>
    <canvas id="screen" width="0" height="0"></canvas>

    <div id="welcome">
      <div class="card">
        <img src="/apple-touch-icon.png" alt="">
        <h1>LinkDisplay</h1>
        <div id="wstatus"><span class="spinner"></span>Mac に接続中…</div>
        <ul class="tips" id="tips"></ul>
      </div>
    </div>

    <div id="toast"></div>

    <div id="panel">
      <div class="row"><span class="label">画面の拡大（iPhone 側）</span><span class="val" id="magVal">全体</span></div>
      <div class="row">
        <button id="magOut">−</button>
        <button id="magReset">全体を表示</button>
        <button id="magIn">＋</button>
      </div>
      <div class="small" style="margin: 0 0 12px">2 本指で拡大・縮小、1 本指で移動、ダブルタップで 2 倍 ⇄ 全体</div>
      <div class="row"><span class="label">表示の大きさ</span><span class="val" id="zoomVal">実寸</span></div>
      <div class="row">
        <button id="zoomOut">小さく</button>
        <button id="zoomReset">実寸に戻す</button>
        <button id="zoomIn">大きく</button>
      </div>
      <div class="row"><span class="label">Mac 側の解像度</span><span class="val" id="macVal">—</span></div>
      <div class="row"><span class="label">通信</span><span class="val" id="statVal">—</span></div>
      <div class="small" id="panelNote"></div>
      <div class="row" style="justify-content:flex-end;margin-top:10px"><button id="closePanel">閉じる</button></div>
    </div>

    <script>
    (() => {
      const WS_PORT = __WS_PORT__;
      const HOME_URL = "__HOME_URL__";
      const $ = (id) => document.getElementById(id);
      const cv = $('screen');
      const g = cv.getContext('2d', { alpha: false });
      const isStandalone = window.navigator.standalone === true ||
                           window.matchMedia('(display-mode: standalone)').matches;

      // ---------- 保存設定 ----------
      function load(key, def) { try { const v = localStorage.getItem(key); return v === null ? def : JSON.parse(v); } catch (_) { return def; } }
      function save(key, v) { try { localStorage.setItem(key, JSON.stringify(v)); } catch (_) {} }
      let zoom = load('ld.zoom', 1.0);   // 1.0 = 実寸。大きいほど文字が大きく見える
      // iPhone 側だけでの拡大（Mac の解像度は変えずに、受け取った画面を拡大して見せる）
      const MAG_MIN = 1, MAG_MAX = 4;
      let mag = Math.min(MAG_MAX, Math.max(MAG_MIN, Number(load('ld.mag', 1)) || 1));   // 1 = 画面全体が収まる大きさ
      let panX = 0, panY = 0;            // 拡大中の表示位置（中央からのずれ）

      // ---------- 端末の 1 インチあたりのポイント数を推定 ----------
      // iPhone は機種ごとに ppi がほぼ決まっているので、画面サイズと倍率から推定する
      function estimatePtPerInch() {
        const dpr = window.devicePixelRatio || 1;
        const s = Math.min(screen.width, screen.height);
        const ua = navigator.userAgent;
        const isIPad = /iPad/.test(ua) || (/Macintosh/.test(ua) && navigator.maxTouchPoints > 1);
        const isIPhone = /iPhone|iPod/.test(ua);
        if (isIPad) return s === 744 ? 163 : 132;          // iPad mini は 163、それ以外の iPad は 132
        if (isIPhone) {
          if (dpr >= 3) return (s === 375) ? 155 : 153.3;  // 460ppi 級（mini は少し高密度）
          return 163;                                       // 326ppi の iPhone（SE / XR / 11 など）
        }
        return 160;                                         // その他の端末の目安
      }
      const PT_PER_INCH = estimatePtPerInch();

      // ---------- 表示領域（ノッチ・Dynamic Island・ホームバーを避ける） ----------
      function safeArea() {
        const s = getComputedStyle($('probe'));
        return { t: parseFloat(s.paddingTop) || 0, r: parseFloat(s.paddingRight) || 0,
                 b: parseFloat(s.paddingBottom) || 0, l: parseFloat(s.paddingLeft) || 0 };
      }
      function area() {
        const sa = safeArea();
        return { x: sa.l, y: sa.t,
                 w: Math.max(100, window.innerWidth - sa.l - sa.r),
                 h: Math.max(100, window.innerHeight - sa.t - sa.b) };
      }
      function layout() {
        if (!cv.width || !cv.height) return;
        const a = area();
        const k = Math.min(a.w / cv.width, a.h / cv.height) * mag;
        const w = cv.width * k, h = cv.height * k;
        // はみ出している方向にだけ動かせる（端より内側には入り込まない）
        const maxX = Math.max(0, (w - a.w) / 2), maxY = Math.max(0, (h - a.h) / 2);
        panX = Math.min(maxX, Math.max(-maxX, panX));
        panY = Math.min(maxY, Math.max(-maxY, panY));
        cv.style.width = Math.round(w) + 'px';
        cv.style.height = Math.round(h) + 'px';
        cv.style.left = Math.round(a.x + (a.w - w) / 2 + panX) + 'px';
        cv.style.top = Math.round(a.y + (a.h - h) / 2 + panY) + 'px';
      }

      // ---------- iPhone 側の拡大表示 ----------
      function updateMagLabel() {
        $('magVal').textContent = mag <= 1.001 ? '全体' : Math.round(mag * 100) + '%';
      }
      let magSaveTimer = null;
      // 画面上の (cx, cy) の位置を動かさずに倍率を変える
      function setMag(m, cx, cy) {
        m = Math.min(MAG_MAX, Math.max(MAG_MIN, m));
        const a = area();
        const acx = a.x + a.w / 2, acy = a.y + a.h / 2;
        if (cx === undefined) { cx = acx; cy = acy; }
        const r = m / mag;
        const ox = acx + panX, oy = acy + panY;   // 今の画面の中心
        panX = cx - (cx - ox) * r - acx;
        panY = cy - (cy - oy) * r - acy;
        mag = m;
        if (mag <= 1.001) { mag = 1; panX = 0; panY = 0; }
        layout();
        updateMagLabel();
        clearTimeout(magSaveTimer);
        magSaveTimer = setTimeout(() => save('ld.mag', mag), 300);
      }

      // ---------- 接続画面 ----------
      function setWelcome(text, spinning) {
        $('wstatus').innerHTML = (spinning ? '<span class="spinner"></span>' : '') + text;
      }
      function buildTips() {
        const tips = [];
        if (!isStandalone) {
          tips.push('<b>共有ボタン → ホーム画面に追加</b> で、アプリとして全画面で使えます');
          if (HOME_URL && !location.href.startsWith(HOME_URL)) {
            tips.push('ホーム画面に追加するときは <b>' + HOME_URL + '</b> で開くと、Mac の IP が変わっても使えます');
          }
        }
        tips.push('iPhone を横にするとディスプレイも横向き、縦にすると縦向きになります');
        tips.push('使う間は 設定 › 画面表示と明るさ › <b>自動ロック</b> を「なし」にすると画面が消えません');
        tips.push('表示中は 2 本指で拡大、ダブルタップで 2 倍 ⇄ 全体。タップで設定');
        $('tips').innerHTML = tips.map(t => '<li>' + t + '</li>').join('');
      }
      let hasFrame = false;
      function showWelcome(on) { $('welcome').classList.toggle('hidden', !on); }

      let toastTimer = null;
      function toast(msg) {
        const t = $('toast');
        t.textContent = msg;
        t.style.opacity = '1';
        clearTimeout(toastTimer);
        toastTimer = setTimeout(() => { t.style.opacity = '0'; }, 1800);
      }

      // ---------- 通信 ----------
      let ws = null, reconnectTimer = null;
      let latest = null, decoding = false;
      let frames = 0, bytes = 0;

      function isOpen() { return ws && ws.readyState === WebSocket.OPEN; }
      function ack() { if (isOpen()) ws.send('ack'); }

      function sendInfo() {
        if (!isOpen()) return;
        const a = area();
        ws.send(JSON.stringify({ type: 'screen', width: Math.round(a.w), height: Math.round(a.h),
                                 ptPerInch: PT_PER_INCH, scale: 1 / zoom }));
      }

      function scheduleReconnect() {
        if (reconnectTimer) return;
        reconnectTimer = setTimeout(() => { reconnectTimer = null; connect(); }, 1000);
      }

      function connect() {
        if (ws && (ws.readyState === WebSocket.OPEN || ws.readyState === WebSocket.CONNECTING)) return;
        if (!hasFrame) setWelcome('Mac に接続中…', true);
        const sock = new WebSocket(`ws://${location.hostname}:${WS_PORT}/`);
        sock.binaryType = 'blob';
        sock.onopen = () => {
          if (!hasFrame) setWelcome('接続しました。ディスプレイを準備中…', true);
          sendInfo();
        };
        sock.onmessage = (e) => {
          if (typeof e.data === 'string') { onStatus(e.data); return; }
          if (latest) ack();          // 描画が追いつかず捨てるフレームも ack する
          latest = e.data;
          bytes += e.data.size;
          pump();
        };
        sock.onclose = () => {
          if (ws === sock) { ws = null; latest = null; }
          if (hasFrame) toast('Mac との接続が切れました。再接続中…');
          else setWelcome('Mac で LinkDisplay を起動してください<br><small style="color:#888">自動で再接続します</small>', true);
          scheduleReconnect();
        };
        sock.onerror = () => { try { sock.close(); } catch (_) {} };
        ws = sock;
      }

      function onStatus(text) {
        try {
          const s = JSON.parse(text);
          if (s.type !== 'status') return;
          if (s.capture === 'denied' && !hasFrame) {
            setWelcome('Mac の「画面収録」の許可が必要です<br><small style="color:#888">Mac の LinkDisplay のウインドウに手順が出ています</small>', false);
          } else if (!hasFrame && isOpen()) {
            setWelcome('接続しました。ディスプレイを準備中…', true);
          }
          if (s.width) $('macVal').textContent = s.width + '×' + s.height + 'pt';
          $('panelNote').textContent = s.mode === 'fixed'
            ? 'Mac 側で --size が指定されているため、大きさは固定です'
            : (s.notice ? s.notice + '。' : '') + '基準: ' + s.mac + '。Mac の画面と同じ物差しで見えるように合わせています。ずれていたら「小さく / 大きく」で調整してください';
        } catch (_) {}
      }

      async function pump() {
        if (decoding || !latest) return;
        decoding = true;
        const blob = latest;
        latest = null;
        try {
          const bmp = await createImageBitmap(blob);
          if (cv.width !== bmp.width || cv.height !== bmp.height) {
            cv.width = bmp.width;
            cv.height = bmp.height;
            layout();
          }
          g.drawImage(bmp, 0, 0);
          if (bmp.close) bmp.close();
          frames++;
          if (!hasFrame) { hasFrame = true; showWelcome(false); }
        } catch (err) {
          console.error(err);
        }
        decoding = false;
        ack();
        if (latest) pump();
      }

      // ---------- 回転・サイズ変化 ----------
      let resizeTimer = null;
      function onResize() {
        layout();
        clearTimeout(resizeTimer);
        resizeTimer = setTimeout(() => { layout(); sendInfo(); }, 400);
      }
      window.addEventListener('resize', onResize);
      window.addEventListener('orientationchange', () => setTimeout(onResize, 300));

      // ---------- 設定パネル ----------
      function updateZoomLabel() {
        $('zoomVal').textContent = Math.abs(zoom - 1) < 0.001 ? '実寸' : Math.round(zoom * 100) + '%';
      }
      let zoomTimer = null;
      function setZoom(z) {
        zoom = Math.min(2.5, Math.max(0.5, Math.round(z * 100) / 100));
        save('ld.zoom', zoom);
        updateZoomLabel();
        clearTimeout(zoomTimer);
        zoomTimer = setTimeout(sendInfo, 350);
      }
      $('magIn').onclick = (e) => { e.stopPropagation(); setMag(mag * 1.25); };
      $('magOut').onclick = (e) => { e.stopPropagation(); setMag(mag / 1.25); };
      $('magReset').onclick = (e) => { e.stopPropagation(); setMag(1); };
      $('zoomIn').onclick = (e) => { e.stopPropagation(); setZoom(zoom * 1.1); };
      $('zoomOut').onclick = (e) => { e.stopPropagation(); setZoom(zoom / 1.1); };
      $('zoomReset').onclick = (e) => { e.stopPropagation(); setZoom(1); };
      $('closePanel').onclick = (e) => { e.stopPropagation(); $('panel').classList.remove('open'); };
      $('panel').addEventListener('click', (e) => e.stopPropagation());
      document.addEventListener('click', () => {
        if (hasFrame) $('panel').classList.toggle('open');
        keepAwake();
      });

      setInterval(() => {
        $('statVal').textContent = isOpen()
          ? `${frames} fps · ${(bytes * 8 / 1e6).toFixed(1)} Mbps` : '切断中';
        frames = 0; bytes = 0;
      }, 1000);

      // ---------- スリープ防止（使える環境なら） ----------
      let wakeLock = null;
      async function keepAwake() {
        try {
          if ('wakeLock' in navigator && !wakeLock) {
            wakeLock = await navigator.wakeLock.request('screen');
            wakeLock.addEventListener('release', () => { wakeLock = null; });
          }
        } catch (_) {}
      }

      document.addEventListener('visibilitychange', () => {
        if (!document.hidden) { connect(); keepAwake(); onResize(); }
      });
      // ---------- タッチ操作：ピンチで拡大、1 本指で移動、タップでパネル、ダブルタップで 2 倍 ⇄ 全体 ----------
      // （Safari 自体のズームは止めて、画面の拡大はこちらで行う）
      document.addEventListener('gesturestart', (e) => e.preventDefault());
      const inPanel = (e) => e.target && e.target.closest && e.target.closest('#panel');
      let touchMode = null, startDist = 1, lastX = 0, lastY = 0, moved = false, touchStart = 0;
      let lastTap = 0, tapTimer = null;
      function pinchInfo(ts) {
        const p = ts[0], q = ts[1];
        return { d: Math.hypot(p.clientX - q.clientX, p.clientY - q.clientY) || 1,
                 x: (p.clientX + q.clientX) / 2, y: (p.clientY + q.clientY) / 2 };
      }
      document.addEventListener('touchstart', (e) => {
        if (inPanel(e) || !hasFrame) return;
        if (e.touches.length >= 2) {
          const pi = pinchInfo(e.touches);
          touchMode = 'pinch'; startDist = pi.d; lastX = pi.x; lastY = pi.y; moved = true;
        } else if (e.touches.length === 1) {
          touchMode = 'pan'; lastX = e.touches[0].clientX; lastY = e.touches[0].clientY;
          moved = false; touchStart = Date.now();
        }
      }, { passive: false });
      document.addEventListener('touchmove', (e) => {
        e.preventDefault();
        if (inPanel(e) || !hasFrame) return;
        if (touchMode === 'pinch' && e.touches.length >= 2) {
          const pi = pinchInfo(e.touches);
          panX += pi.x - lastX; panY += pi.y - lastY;        // 2 本指のまま動かすと移動
          lastX = pi.x; lastY = pi.y;
          setMag(mag * (pi.d / startDist), pi.x, pi.y);
          startDist = pi.d;
        } else if (touchMode === 'pan' && e.touches.length === 1) {
          const t = e.touches[0];
          const dx = t.clientX - lastX, dy = t.clientY - lastY;
          if (Math.abs(t.clientX - lastX) + Math.abs(t.clientY - lastY) > 1) moved = true;
          lastX = t.clientX; lastY = t.clientY;
          if (mag > 1) { panX += dx; panY += dy; layout(); }
        }
      }, { passive: false });
      document.addEventListener('touchend', (e) => {
        if (inPanel(e) || !hasFrame) return;
        e.preventDefault();   // タップは自分で判定する（ブラウザのクリックは出さない）
        if (e.touches.length === 1) {   // ピンチから 1 本指に戻ったら移動を続ける
          touchMode = 'pan'; lastX = e.touches[0].clientX; lastY = e.touches[0].clientY; moved = true;
          return;
        }
        if (e.touches.length > 0) return;
        const wasTap = touchMode === 'pan' && !moved && Date.now() - touchStart < 350;
        touchMode = null;
        if (!wasTap) return;
        const t = e.changedTouches[0];
        const now = Date.now();
        if (now - lastTap < 300) {            // ダブルタップ：2 倍 ⇄ 全体
          clearTimeout(tapTimer);
          lastTap = 0;
          setMag(mag > 1.001 ? 1 : 2, t.clientX, t.clientY);
        } else {                               // タップ：設定パネルの開閉
          lastTap = now;
          tapTimer = setTimeout(() => {
            $('panel').classList.toggle('open');
            keepAwake();
          }, 300);
        }
      }, { passive: false });

      buildTips();
      updateZoomLabel();
      updateMagLabel();
      keepAwake();
      connect();
    })();
    </script>
    </body>
    </html>
    """#
}
