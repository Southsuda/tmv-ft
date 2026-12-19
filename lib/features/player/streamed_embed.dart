/// Streamed.pk (`embed.st`) takeover.
///
/// The embed page is not just an ad layer: it mints the only usable media URL.
/// `POST https://embed.st/fetch` (body = protobuf `admin / <id> / <n>`) returns an
/// encrypted blob that the page decrypts with `lock.wasm`, producing
///
///   `https://lbNN.strmd.st/secure/<token>/rtmp/stream/<channel>/<n>/playlist.m3u8`
///
/// That host fingerprints the TLS client: a request replayed from curl, Node or
/// libavformat answers **403**, while the same URL fetched from inside the page
/// answers **200 `#EXTM3U`** (master → `high|low/mono.m3u8` → 6.4 s segments).
/// So the browser has to stay in the loop to fetch it.
///
/// Their own player then fails — clappr/swarmcloud never attaches a source and
/// the page draws its catch-all "Remove sandbox attributes on the iframe tag"
/// text over the video area, which is what the app was showing. Nothing about
/// that message is true: the manifest is fine.
///
/// So: keep the page just long enough to mint the URL, hook `fetch`/`XHR` to
/// catch it, then replace the document with our own `<video>` — native HLS on
/// Android, no clappr, and with the ad iframes deleted there is nothing left to
/// block. [AdShield] keeps doing its job during the mint phase.
library;

class StreamedEmbed {
  /// Hosts whose pages need the takeover.
  static bool matches(String url) {
    final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
    return host == 'embed.st' ||
        host.endsWith('.embed.st') ||
        host == 'streamed.pk' ||
        host.endsWith('.streamed.pk') ||
        host == 'streamed.st' ||
        host.endsWith('.streamed.st');
  }

  /// Injected before the page's own scripts.
  ///
  /// Reports JSON on the `TMoviesBridge` channel so the Dart side can log and
  /// react: `{"action":"streamed","event":"…"}`.
  static String script() => r'''
(function () {
  if (window.__tmStreamed) return;
  window.__tmStreamed = true;

  function report(event, detail) {
    try {
      TMoviesBridge.postMessage(JSON.stringify({
        action: 'streamed', event: event, detail: detail || ''
      }));
    } catch (e) {}
  }

  var taken = false;
  var candidate = '';

  function looksLikeManifest(u) {
    return typeof u === 'string' && /playlist|\.m3u8(\?|$)/i.test(u);
  }

  function takeOver(url) {
    if (taken) return;
    taken = true;
    report('manifest', url);

    // Verify from inside the page (this is the only client the CDN accepts).
    fetch(url, { cache: 'no-store' }).then(function (r) {
      if (!r.ok) throw new Error('HTTP ' + r.status);
      return r.text();
    }).then(function (body) {
      if (body.indexOf('#EXTM3U') < 0) throw new Error('not a playlist');
      report('verified', String(body.length));
      install(url);
    }).catch(function (e) {
      taken = false;
      report('offline', String(e && e.message));
      showMessage('This stream is offline right now.');
    });
  }

  function showMessage(text) {
    try {
      document.body.innerHTML = '';
      document.body.style.cssText =
        'margin:0;background:#000;color:#ddd;display:flex;align-items:center;' +
        'justify-content:center;height:100vh;font:16px/1.4 system-ui;text-align:center';
      var p = document.createElement('div');
      p.textContent = text;
      document.body.appendChild(p);
    } catch (e) {}
  }

  var retries = 0;

  function refresh(masterUrl, videoEl) {
    fetch(masterUrl, { cache: 'no-store' }).then(function (r) { return r.ok ? r.text() : ''; })
      .then(function (body) {
        if (body.indexOf('#EXTM3U') < 0) throw new Error('empty manifest');
        var lines = body.split('\n').map(function (l) { return l.trim(); });
        var media = null;
        for (var i = 0; i < lines.length; i++) {
          if (lines[i] && lines[i].charAt(0) !== '#') { media = lines[i]; break; }
        }
        var next = media ? new URL(media, masterUrl).toString() : masterUrl;
        next += (next.indexOf('?') >= 0 ? '&' : '?') + '_=' + Date.now();
        report('retry', String(retries) + ' -> ' + next.slice(-45));
        videoEl.src = next;
        videoEl.load();
        var p = videoEl.play();
        if (p && p.catch) p.catch(function () {});
      })
      .catch(function (e) { report('retry-failed', String(e && e.message)); });
  }

  // The native player does the decoding: wipe the page (that is where the ads
  // live), then keep re-reading the variant playlist and hand it to Dart.
  function install(url) {
    try {
      var junk = document.querySelectorAll('iframe,script,ins,object,embed,video');
      for (var i = 0; i < junk.length; i++) { try { junk[i].remove(); } catch (e) {} }
      document.body.innerHTML = '';
      document.body.style.cssText = 'margin:0;background:#000';
      report('page-cleared');
    } catch (e) {}

    var lastSeq = '';
    function pump() {
      fetch(url, { cache: 'no-store' })
        .then(function (r) { return r.ok ? r.text() : ''; })
        .then(function (master) {
          if (master.indexOf('#EXTM3U') < 0) throw new Error('master ' + master.length);
          var lines = master.split('\n').map(function (l) { return l.trim(); });
          var media = null;
          for (var i = 0; i < lines.length; i++) {
            if (lines[i] && lines[i].charAt(0) !== '#') { media = lines[i]; break; }
          }
          if (!media) throw new Error('no variant');
          var vurl = new URL(media, url).toString();
          return fetch(vurl, { cache: 'no-store' }).then(function (r) {
            return r.ok ? r.text() : '';
          }).then(function (body) {
            if (body.indexOf('#EXTM3U') < 0) throw new Error('variant ' + body.length);
            var seq = (body.match(/#EXT-X-MEDIA-SEQUENCE:(\d+)/) || [])[1] || '';
            var stamp = seq + ':' + body.length;
            if (stamp === lastSeq) return;
            lastSeq = stamp;
            report('variant', JSON.stringify({ base: vurl, body: body.slice(0, 8000) }));
          });
        })
        .catch(function (e) { report('pump-error', String(e && e.message)); });
    }
    pump();
    setInterval(pump, 3500);
  }

  // ── hooks: catch the minted manifest before any player touches it ──
  var origFetch = window.fetch;
  if (origFetch) {
    window.fetch = function (input) {
      try {
        var u = typeof input === 'string' ? input : (input && input.url);
        if (looksLikeManifest(u)) { candidate = u; takeOver(u); }
      } catch (e) {}
      return origFetch.apply(this, arguments);
    };
  }

  var origOpen = XMLHttpRequest.prototype.open;
  XMLHttpRequest.prototype.open = function (method, url) {
    try {
      var u = String(url);
      if (looksLikeManifest(u)) { candidate = u; takeOver(u); }
    } catch (e) {}
    return origOpen.apply(this, arguments);
  };

  // Media elements are the fallback signal, in case the page ever switches to
  // setting <video src> directly instead of fetching the playlist itself.
  try {
    var desc = Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype, 'src');
    Object.defineProperty(HTMLMediaElement.prototype, 'src', {
      get: desc.get,
      set: function (value) {
        if (looksLikeManifest(value)) { candidate = value; takeOver(value); }
        return desc.set.call(this, value);
      },
      configurable: true
    });
  } catch (e) {}

  // Resource Timing sees every fetch/XHR URL the page makes, even ones that
  // bypass our hooks (saved references, workers). Poll it as a safety net.
  function scanResources() {
    try {
      var entries = performance.getEntriesByType('resource') || [];
      for (var i = entries.length - 1; i >= 0; i--) {
        var name = entries[i].name || '';
        if (looksLikeManifest(name)) { candidate = name; takeOver(name); return; }
      }
    } catch (e) {}
  }

  var beats = 0;
  setInterval(function () {
    scanResources();
    beats++;
    if (beats % 30 === 0) {
      var vids = document.querySelectorAll('video').length;
      var txt = (document.body && document.body.innerText || '').replace(/\s+/g, ' ').slice(0, 90);
      var res = 0;
      var bad = '';
      try {
        var entries = performance.getEntriesByType('resource') || [];
        res = entries.length;
        var fails = [];
        for (var i = 0; i < entries.length; i++) {
          var e = entries[i];
          if (typeof e.responseStatus === 'number' && e.responseStatus >= 400) {
            fails.push(e.responseStatus + ' ' + (e.name || '').slice(-60));
          }
        }
        bad = fails.slice(-3).join(' ; ');
      } catch (e) {}
      var verr = '';
      var v = document.querySelector('video');
      if (v && v.error) verr = ' err=' + v.error.code + '/' + (v.error.message || '');
      report('state', 'videos=' + vids + ' res=' + res + verr + ' bad=' + bad + ' text=' + txt);
    }
  }, 1000);

  report('armed');
})();
''';
}
