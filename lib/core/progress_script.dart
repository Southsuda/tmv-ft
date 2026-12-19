/// The progress/resume bridge script, ported verbatim from `PlayerScreen.kt`
/// (`onPageFinished` → `evaluateJavascript`).
///
/// The Kotlin injected `window.ProgressBridge` as an Android `@JavascriptInterface`.
/// Flutter has no such interface, so a small shim reproduces the *same* window API
/// on top of flutter_inappwebview's handler channel — the rest of the script is the
/// original logic, untouched, so behaviour stays comparable.
library;

class ProgressScript {
  static String build({required int expectedStartSeconds}) => '''
(function() {
  // ── shim: same window.ProgressBridge surface the Android app exposed ──
  // The Flutter side injects a JS channel named TMoviesBridge (webview_flutter
  // cannot shadow a channel name), so the ported call sites below stay verbatim.
  window.ProgressBridge = window.ProgressBridge || {
    reportProgress: function(progressMs, durationMs, s, e) {
      try {
        TMoviesBridge.postMessage(JSON.stringify(
          {action: 'progress', progressMs: progressMs, durationMs: durationMs,
           season: s, episode: e}));
      } catch (err) {}
    },
    syncUiVisibility: function(isVisible) {
      try {
        TMoviesBridge.postMessage(JSON.stringify(
          {action: 'ui', visible: !!isVisible}));
      } catch (err) {}
    }
  };

  var lastReportTime = 0;
  var expectedStart = $expectedStartSeconds;
  var hasForcedSeek = false;

  // ── Hide website's custom controls and strip native video controls ──
  function hideInbuiltControls() {
    if (!document.getElementById('tmovies-hide-controls')) {
      var style = document.createElement('style');
      style.id = 'tmovies-hide-controls';
      style.textContent = `
        .jw-controls,
        .jw-controlbar,
        .jw-display-icon-container,
        .vjs-control-bar,
        .vjs-big-play-button,
        .vjs-loading-spinner,
        .vjs-modal-dialog,
        .plyr__controls,
        .art-controls,
        .art-control-bottom,
        .dplayer-controller,
        .dplayer-controller-mask,
        [class*="control-bar"],
        [class*="player-controls"],
        [class*="playback-bar"],
        [class*="bottom-controls"],
        [class*="video-controls"],
        [id*="player-controls"],
        .vjs-control,
        .plyr__control,
        .shaka-controls-container,
        .fluid_controls_container,
        .controls,
        #controls {
          display: none !important;
          opacity: 0 !important;
          visibility: hidden !important;
          pointer-events: none !important;
          height: 0 !important;
          max-height: 0 !important;
        }
        video::-webkit-media-controls,
        video::-webkit-media-controls-enclosure,
        video::-webkit-media-controls-panel,
        video::-webkit-media-controls-play-button,
        video::-webkit-media-controls-timeline,
        video::-webkit-media-controls-current-time-display,
        video::-webkit-media-controls-time-remaining-display,
        video::-webkit-media-controls-mute-button,
        video::-webkit-media-controls-toggle-closed-captions-button,
        video::-webkit-media-controls-volume-slider {
          display: none !important;
          opacity: 0 !important;
          -webkit-appearance: none !important;
        }
      `;
      (document.head || document.documentElement).appendChild(style);
    }

    var videos = document.querySelectorAll('video');
    videos.forEach(function(v) {
      try {
        v.controls = false;
        v.removeAttribute('controls');
      } catch (e) {}
    });
  }

  function hookVideoElements() {
    hideInbuiltControls();
    var videos = document.querySelectorAll('video');
    videos.forEach(function(v) {
      if (v._progressHooked) return;
      v._progressHooked = true;

      // Force seek to our database progress
      var forceSeek = function() {
        if (!hasForcedSeek && expectedStart > 5 && v.duration > 0) {
          if (Math.abs(v.currentTime - expectedStart) > 10) {
            v.currentTime = expectedStart;
          }
          hasForcedSeek = true;
        }
      };
      v.addEventListener('loadedmetadata', forceSeek);
      v.addEventListener('play', forceSeek);
      v.addEventListener('playing', forceSeek);

      v.addEventListener('timeupdate', function() {
        forceSeek();
        var now = Date.now();
        if (now - lastReportTime > 10000 && v.currentTime > 0 && v.duration > 0) {
          // Protection against provider resetting progress
          if (!hasForcedSeek && expectedStart > 120 && v.currentTime < 60) {
            return; // Ignore false starts
          }
          lastReportTime = now;
          if (window.ProgressBridge) {
            var s = 0, e = 0;
            try {
              var url = window.location.href;
              var match = url.match(/tv\\/\\d+\\/(\\d+)\\/(\\d+)/);
              if (match) { s = parseInt(match[1]); e = parseInt(match[2]); }
            } catch (err) {}
            window.ProgressBridge.reportProgress(
              Math.floor(v.currentTime * 1000),
              Math.floor(v.duration * 1000), s, e);
          }
        }
      });
    });
  }

  hookVideoElements();
  var obs = new MutationObserver(function() { hookVideoElements(); });
  obs.observe(document.documentElement, {childList: true, subtree: true});
  console.log('PlayerWebView: Progress tracking active');

  // ── control surface for the native overlay ────────────────────────────────
  // The Android app had no transport of its own; the overlay drives the embed's
  // own <video>, which is the only way play/pause/seek/speed can work here.
  window.TMoviesControl = {
    cmd: function(action, value) {
      var v = document.querySelector('video');
      if (!v) return false;
      try {
        if (action === 'play') { v.play(); }
        else if (action === 'pause') { v.pause(); }
        else if (action === 'toggle') { v.paused ? v.play() : v.pause(); }
        else if (action === 'seek') {
          if (isFinite(value)) v.currentTime = Math.max(0, Math.min(v.duration || value, value));
        }
        else if (action === 'seekBy') {
          var t = (v.currentTime || 0) + (isFinite(value) ? value : 0);
          v.currentTime = Math.max(0, Math.min(v.duration || t, t));
        }
        else if (action === 'rate') {
          v.playbackRate = isFinite(value) ? value : 1;
        }
        else { return false; }
        return true;
      } catch (err) { return false; }
    },
    state: function() {
      var v = document.querySelector('video');
      if (!v) return null;
      return {currentTime: v.currentTime || 0, duration: v.duration || 0,
              paused: !!v.paused, rate: v.playbackRate || 1};
    }
  };

  // Keep the overlay's scrubber live. 1 Hz, and only while a video exists.
  var lastStateTime = 0;
  var pushState = function() {
    var now = Date.now();
    if (now - lastStateTime < 1000) return;
    var st = window.TMoviesControl.state();
    if (!st) return;
    lastStateTime = now;
    try {
      TMoviesBridge.postMessage(JSON.stringify(
        {action: 'state', currentTime: st.currentTime, duration: st.duration,
         paused: st.paused, rate: st.rate}));
    } catch (err) {}
  };
  var stateTimer = setInterval(pushState, 1000);
  pushState();

  // The Kotlin also listened for Vidsuper postMessage events; the payload shape was
  // never documented, so raw events are forwarded to the bridge for inspection
  // instead of being guessed at. Harmless on Vidfast/Vidcore.
  window.addEventListener('message', function(ev) {
    try {
      TMoviesBridge.postMessage(JSON.stringify(
        {action: 'postmessage', data: String(ev && ev.data).slice(0, 500)}));
    } catch (err) {}
  });
})();
''';

  /// The JS channel name used by webview_flutter. `window.ProgressBridge` is a
  /// shim over this, so the ported logic keeps its original call sites.
  static const String channelName = 'TMoviesBridge';

  /// Used to check the bridge end-to-end without depending on the third-party
  /// player actually rendering a `<video>`: verifies the handler path and the DB write.
  static const String selfTest = '''
(function() {
  if (!window.ProgressBridge) { return 'no-bridge'; }
  window.ProgressBridge.reportProgress(123456, 600000, 0, 0);
  return 'sent';
})();
''';
}
