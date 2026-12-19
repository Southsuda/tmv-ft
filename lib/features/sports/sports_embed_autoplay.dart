/// Autoplay assistant for third-party sports embeds (PPV / JWPlayer / Clappr / HTML5).
///
/// Bypasses gesture restrictions, clicks through overlay play buttons, and
/// directly commands the player APIs to start streaming without requiring a manual tap.
library;

class SportsEmbedAutoplay {
  static String script() => r'''
(function() {
  // Re-arm on every injection (SPA pages swap DOM without a full reload;
  // a one-shot guard would die with the first empty shell document).
  window.__tmAutoplayArmed = true;

  function tryPlay() {
    // 1. Direct JWPlayer API
    try {
      if (typeof window.jwplayer === 'function') {
        var p = window.jwplayer('player') || window.jwplayer();
        if (p && typeof p.getState === 'function') {
          var state = p.getState();
          if (state !== 'playing' && state !== 'buffering') {
            if (p.setMute) p.setMute(false);
            if (p.play) p.play();
          }
        }
      }
    } catch(e) {}

    // 2. Direct Clappr API
    try {
      if (window.player && typeof window.player.play === 'function') {
        window.player.play();
      }
    } catch(e) {}

    // 3. HTML5 Video tags
    try {
      var videos = document.querySelectorAll('video');
      for (var i = 0; i < videos.length; i++) {
        var v = videos[i];
        if (v.paused) {
          v.play().catch(function() {
            // If browser blocks unmuted audio autoplay, play muted first then unmute
            v.muted = true;
            v.play().then(function() {
              setTimeout(function() { v.muted = false; }, 800);
            }).catch(function(){});
          });
        }
      }
    } catch(e) {}

    // 4. Click play button overlays (JWPlayer, Clappr, custom CSS)
    try {
      var selectors = [
        '.jw-display-icon-container',
        '.jw-icon-playback',
        '.player-poster',
        '[data-player-play]',
        '.play-button',
        '.vjs-big-play-button',
        'button[aria-label="Play"]',
        'button[title="Play"]'
      ];
      for (var s = 0; s < selectors.length; s++) {
        var el = document.querySelector(selectors[s]);
        if (el && typeof el.click === 'function') {
          el.click();
        }
      }
    } catch(e) {}
  }

  // Poll aggressively for the first 10 seconds while the scripts/player mount
  var attempts = 0;
  var interval = setInterval(function() {
    attempts++;
    tryPlay();
    if (attempts > 30) clearInterval(interval);
  }, 400);

  // Also bind to DOM ready and load events
  if (document.readyState === 'complete') {
    tryPlay();
  } else {
    window.addEventListener('load', tryPlay);
    document.addEventListener('DOMContentLoaded', tryPlay);
  }
})();
''';
}
