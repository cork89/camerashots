(function () {
  var $ = function (id) { return document.getElementById(id); };
  var video = $('video'), outline = $('outline'), finder = $('finder'), statusEl = $('status');
  var frame = document.createElement('canvas');
  var fctx = frame.getContext('2d', { willReadFrequently: true });
  var detector = new AR.Detector({ dictionaryName: 'ARUCO_MIP_36h12', maxHammingDistance: 5 });

  // Paired computers: [{url, token}]. Each QR code adds one. Tokens arrive in the
  // URL fragment, which is never sent to the server that hosts this page.
  var MAX_COMPUTERS = 8, MARKER_IDS = 250;
  var computers = [];
  try { computers = JSON.parse(localStorage.getItem('computers')) || []; } catch (e) {}
  try { // from before several computers were supported
    var legacy = localStorage.getItem('token');
    if (legacy && !computers.length) computers.push({ url: location.origin, token: legacy });
    localStorage.removeItem('token');
  } catch (e) {}
  computers = computers.filter(function (c) { return c && cleanUrl(c.url) && /^[0-9a-f]{48}$/.test(c.token); });
  computers.forEach(function (c) { c.layout = null; c.error = null; });

  function cleanUrl(url) {
    try {
      var u = new URL(url);
      if (u.protocol === 'https:' || (u.protocol === 'http:' && u.hostname === '127.0.0.1')) return u.origin;
    } catch (e) {}
    return '';
  }
  function name(c) { return new URL(c.url).hostname.split('.')[0]; }
  function save() {
    var data = computers.map(function (c) { return { url: c.url, token: c.token }; });
    try { localStorage.setItem('computers', JSON.stringify(data)); } catch (e) {}
  }

  function readHash() {
    var url = '', token = '';
    var add = /^#add=([^&]+)&t=([0-9a-f]{48})$/.exec(location.hash);
    var old = /^#t=([0-9a-f]{48})$/.exec(location.hash);
    if (add) { try { url = cleanUrl(decodeURIComponent(add[1])); } catch (e) {} token = add[2]; }
    else if (old) { url = location.origin; token = old[1]; }
    if (!location.hash) return;
    history.replaceState(null, '', location.pathname);
    if (!url) { flash('That QR code is not a CameraShots pairing code.'); return; }
    var existing = computers.filter(function (c) { return c.url === url; })[0];
    if (existing) {
      existing.token = token; // after Reset pairing
      existing.error = null;
    } else if (computers.length >= MAX_COMPUTERS) {
      flash('Already paired with ' + MAX_COMPUTERS + ' computers.');
      return;
    } else {
      computers.push({ url: url, token: token, layout: null, error: null });
      // Marker ID blocks follow this order, so keep it stable.
      computers.sort(function (a, b) { return a.url < b.url ? -1 : 1; });
    }
    save();
    flash('Paired with ' + name(computers.filter(function (c) { return c.url === url; })[0]) + '.');
    heartbeat();
  }

  var aim = null, aimTime = 0, busy = false, stream = null, starting = false;
  var cameraError = '', flashUntil = 0, shotUrl = null, shotFile = null;

  function status(text) { if (statusEl.textContent !== text) statusEl.textContent = text; }
  function flash(text) { status(text); flashUntil = Date.now() + 2500; }

  // quiet: the computer is probably just off or asleep, so don't nag about it.
  function failure(text, quiet) { var e = new Error(text); e.quiet = quiet; return e; }

  function api(c, method, path, extra) {
    var options = Object.assign({ method: method, headers: { Authorization: 'Bearer ' + c.token } }, extra);
    return fetch(c.url + path, options).then(function (r) {
      if (r.ok) return r;
      return r.text().then(function (t) {
        if (r.status === 401) throw failure('Not paired with ' + name(c) + '. Scan its QR code from the CameraShots menu.');
        if (r.status >= 502) throw failure('CameraShots is not running on ' + name(c) + '.', true);
        throw failure(t);
      });
    }, function () { throw failure('Cannot reach ' + name(c) + '.', true); });
  }

  function active() { return !document.hidden && $('result').hidden; }

  // Every computer shows its markers; the ones in view decide which one takes the shot.
  function heartbeat() {
    if (!active()) return Promise.resolve();
    var size = Math.floor(MARKER_IDS / Math.max(1, computers.length));
    return Promise.all(computers.map(function (c, i) {
      var query = '?start=' + i * size + '&count=' + size;
      return api(c, 'POST', '/api/heartbeat' + query).then(function (r) { return r.text(); }).then(function (v) {
        if (!active()) { stop(); return; } // closed while the request was in flight
        if (c.layout && c.layout.version === +v) return;
        return api(c, 'GET', '/api/layout').then(function (r) { return r.json(); }).then(function (l) {
          c.layout = l;
          if (aim && aim.computer === c) aim = null;
        });
      }).then(function () { c.error = null; }, function (e) { c.error = e; c.layout = null; });
    }));
  }
  function stop() {
    computers.forEach(function (c) { api(c, 'POST', '/api/stop', { keepalive: true }).catch(function () {}); });
  }

  function startCamera() {
    if (starting || (stream && stream.getVideoTracks()[0].readyState === 'live')) return;
    if (!navigator.mediaDevices) { cameraError = 'The camera needs an HTTPS address.'; return; }
    starting = true;
    navigator.mediaDevices.getUserMedia({
      audio: false,
      video: { facingMode: 'environment', width: { ideal: 1920 }, height: { ideal: 1080 } }
    }).then(function (s) {
      starting = false;
      cameraError = '';
      stream = s;
      if (document.hidden) { stopCamera(); return; }
      video.srcObject = s;
      return video.play();
    }).catch(function (e) {
      starting = false;
      cameraError = 'Camera unavailable: ' + e.message;
    });
  }
  function stopCamera() {
    if (stream) stream.getTracks().forEach(function (t) { t.stop(); });
    stream = null;
  }

  // The part of the frame visible in the viewfinder (object-fit: cover).
  function visibleView() {
    var s = Math.max(finder.clientWidth / frame.width, finder.clientHeight / frame.height);
    var w = finder.clientWidth / s, h = finder.clientHeight / s;
    var x = (frame.width - w) / 2, y = (frame.height - h) / 2;
    return [{ x: x, y: y }, { x: x + w, y: y }, { x: x + w, y: y + h }, { x: x, y: y + h }];
  }

  function drawOutlines(markers) {
    if (outline.width !== frame.width || outline.height !== frame.height) {
      outline.width = frame.width;
      outline.height = frame.height;
    }
    var c = outline.getContext('2d');
    c.clearRect(0, 0, outline.width, outline.height);
    c.strokeStyle = '#ffd21f';
    c.lineWidth = 3;
    markers.forEach(function (m) {
      c.beginPath();
      m.corners.forEach(function (p) { c.lineTo(p.x, p.y); });
      c.closePath();
      c.stroke();
    });
  }

  // Small picture of the monitor with the aimed region filled in.
  function drawMap() {
    var map = $('map'), c = map.getContext('2d');
    map.width = 192;
    map.height = 120;
    var layout = aim && aim.computer.layout;
    if (!layout || !layout.monitors[aim.m]) return;
    var mon = layout.monitors[aim.m], s = Math.min(188 / mon.w, 116 / mon.h);
    c.translate((192 - mon.w * s) / 2, (120 - mon.h * s) / 2);
    c.fillStyle = '#ffd21f';
    c.fillRect(aim.x * s, aim.y * s, aim.w * s, aim.h * s);
    c.strokeStyle = '#aaa';
    c.lineWidth = 2;
    c.strokeRect(0, 0, mon.w * s, mon.h * s);
  }

  function scan() {
    if (!active()) return;
    var ready = computers.filter(function (c) { return c.layout; });
    if (ready.length && video.videoWidth && video.readyState >= 2) {
      var s = Math.min(1, 1280 / Math.max(video.videoWidth, video.videoHeight));
      var w = Math.round(video.videoWidth * s), h = Math.round(video.videoHeight * s);
      if (frame.width !== w || frame.height !== h) { frame.width = w; frame.height = h; }
      fctx.drawImage(video, 0, 0, w, h);
      var markers = detector.detect(fctx.getImageData(0, 0, w, h)), view = visibleView(), found = null;
      ready.forEach(function (c) {
        var f = Region.locate(markers, c.layout, view);
        if (f && (!found || f.markers > found.markers)) { found = f; found.computer = c; }
      });
      if (found) { aim = found; aimTime = Date.now(); }
      else if (Date.now() - aimTime > 500) aim = null;
      drawOutlines(markers);
      drawMap();
    } else if (!ready.length) aim = null;
    var problem = aim && aim.computer.error;
    var canShoot = !!aim && !busy && !problem && !cameraError;
    $('shutter').disabled = !canShoot;
    finder.classList.toggle('ready', canShoot);
    if (Date.now() < flashUntil) return;
    var loud = computers.filter(function (c) { return c.error && !c.error.quiet; })[0];
    if (!computers.length) status('Scan the QR code from the CameraShots menu.');
    else if (cameraError) status(cameraError);
    else if (problem) status(problem.message);
    else if (busy) status('Capturing…');
    else if (aim) status((computers.length > 1 ? name(aim.computer) + ' · ' : '') + aim.w + ' × ' + aim.h + (aim.markers === 1 ? ' (approximate, 1 marker)' : ''));
    else if (loud) status(loud.message);
    else if (!ready.length) status(computers.length === 1 && computers[0].error ? computers[0].error.message : computers.some(function (c) { return c.error; }) ? 'Cannot reach any of your computers.' : 'Connecting…');
    else status('Point at your monitor');
  }

  function tick() {
    try { scan(); } catch (e) { console.error(e); }
    setTimeout(tick, 60);
  }

  $('shutter').onclick = function () {
    if (!aim || busy) return;
    busy = true;
    var a = aim;
    api(a.computer, 'POST', '/api/capture?v=' + a.version + '&m=' + a.m + '&x=' + a.x + '&y=' + a.y + '&w=' + a.w + '&h=' + a.h)
      .then(function (r) {
        $('copied').textContent = r.headers.get('X-Copied') ? 'Copied to computer clipboard' : '';
        return r.blob();
      })
      .then(function (blob) {
        if (shotUrl) URL.revokeObjectURL(shotUrl);
        shotUrl = URL.createObjectURL(blob);
        shotFile = new File([blob], 'screenshot.png', { type: 'image/png' });
        $('shot').src = shotUrl;
        $('share').hidden = !(navigator.canShare && navigator.canShare({ files: [shotFile] }));
        $('result').hidden = false;
        stop();
      })
      .catch(function (e) { flash(e.message); })
      .finally(function () { busy = false; });
  };
  $('share').onclick = function () { navigator.share({ files: [shotFile] }).catch(function () {}); };
  $('again').onclick = function () { $('result').hidden = true; aim = null; heartbeat(); };

  document.addEventListener('visibilitychange', function () {
    if (document.hidden) {
      stop();
      stopCamera();
    } else {
      startCamera();
      heartbeat();
    }
  });
  window.addEventListener('pagehide', stop);

  readHash();
  window.addEventListener('hashchange', readHash);
  (function beat() { heartbeat().finally(function () { setTimeout(beat, 1500); }); })();
  startCamera();
  tick();
})();
