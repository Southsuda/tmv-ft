/// Ad / redirect defenses for the third-party embed players.
///
/// Why this exists: the embeds (`vidfast`, `vidcore`) navigate their own **main
/// frame** to ad pages and open popups. On the phone that shows up as a
/// full-screen advert replacing the player. The Android original never defended
/// the movie player against this — `PlayerScreen.kt` literally says
/// `return false // Block nothing, allow all redirects and player hosts` — it
/// only blocked popup windows. The working defenses lived in `SportsScreen.kt`
/// (main-frame allow-list + a `window.open` dummy that also defeats
/// anti-adblock checks). This is that approach, adapted to the movie player.
///
/// Two rules matter and they are in tension, so both are explicit:
///   • **Sub-frames are never blocked.** Players embed their own iframes on
///     third-party domains; blocking those kills playback (the Kotlin comment
///     says exactly this).
///   • **The main frame may only stay inside the player's own host family.**
///     Anything else is an ad/redirect page.
///
/// The verdict logic is pure so it can be unit-tested without a WebView.
library;

enum ShieldVerdict { allow, block }

class AdShield {
  /// Hosts that belong to the same player. Navigating between them is normal
  /// (e.g. `vidfast.pro` redirects to `vidfast.vc`).
  static const Map<String, String> _families = {
    'vidfast.pro': 'vidfast',
    'vidfast.vc': 'vidfast',
    'vidcore.net': 'vidcore',
    'vidcore.io': 'vidcore',
    'vidsuper.net': 'vidsuper',
  };

  static String? _familyOf(String? host) =>
      host == null ? null : _families[host.toLowerCase()];

  /// Registrable-ish domain: last two labels. Good enough for the hosts in play
  /// (no multi-part TLDs here) and deliberately simple.
  static String? _domainOf(String? host) {
    if (host == null || host.isEmpty) return null;
    final parts = host.toLowerCase().split('.');
    if (parts.length < 2) return host.toLowerCase();
    return parts.sublist(parts.length - 2).join('.');
  }

  /// Should the main frame be allowed to navigate to [url]?
  ///
  /// [sourceHost] is the host of the embed we asked for; [pageHost] is where the
  /// WebView currently is (it moves after a redirect).
  static ShieldVerdict mainFrameVerdict(
    String url, {
    required String? sourceHost,
    String? pageHost,
  }) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return ShieldVerdict.allow;

    // Not a network navigation.
    final lower = trimmed.toLowerCase();
    if (lower.startsWith('about:') ||
        lower.startsWith('data:') ||
        lower.startsWith('blob:') ||
        lower.startsWith('javascript:')) {
      return ShieldVerdict.allow;
    }

    final Uri uri;
    try {
      uri = Uri.parse(trimmed);
    } catch (_) {
      return ShieldVerdict.block;
    }
    if (uri.host.isEmpty) return ShieldVerdict.allow;

    final host = uri.host.toLowerCase();

    // Same family as the source or the current page (covers the .pro -> .vc hop).
    final family = _familyOf(host);
    if (family != null &&
        (family == _familyOf(sourceHost) || family == _familyOf(pageHost))) {
      return ShieldVerdict.allow;
    }

    // Same site as the page we are already on (subdomains, CDN pages).
    final domain = _domainOf(host);
    if (domain != null &&
        (domain == _domainOf(pageHost) || domain == _domainOf(sourceHost))) {
      return ShieldVerdict.allow;
    }

    return ShieldVerdict.block;
  }

  /// Injected into the embed page. Runs early (page-started) and again on
  /// page-finished, and re-applies itself as the page mutates.
  ///
  /// Everything it does is logged through the bridge as `adshield` messages, so
  /// what it removed is auditable from logcat rather than invisible.
  static String script() => '''
(function() {
  // NOTE: this script is injected on page-started AND page-finished, and
  // the site is an SPA that swaps its DOM without a full reload: the first
  // injection often lands on an empty shell document whose observers die
  // with it. So never return early — every injection re-runs the sweeps
  // and re-attaches the observer if it went away with the old document.
  window.__tmAdShield = true;

  function report(what, detail) {
    try {
      TMoviesBridge.postMessage(JSON.stringify(
        {action: 'adshield', what: what, detail: String(detail).slice(0, 1000)}));
    } catch (e) {}
  }

  // 1. window.open -> inert dummy. Returning an object rather than null also
  //    satisfies the anti-adblock checks that test whether window.open() is
  //    null (same trick as SportsScreen.kt).
  var dummyWindow = function() {
    return {
      close: function() {}, closed: false, focus: function() {}, blur: function() {},
      document: {}, location: { href: '' }
    };
  };
  try { window.open = dummyWindow; } catch (e) {}
  try { window.onbeforeunload = function() { return null; }; } catch (e) {}

  // 2. Click hijacking: embeds cover the video with invisible anchors that open
  //    an ad on any tap. Block clicks on anchors that leave the page or open a
  //    new window — capture phase, so it wins before the embed's own handler.
  document.addEventListener('click', function(ev) {
    var el = ev.target;
    if (!el || !el.closest) { return; }
    var a = el.closest('a[href]');
    if (!a) { return; }
    var href = a.getAttribute('href') || '';
    var target = (a.getAttribute('target') || '').toLowerCase();
    var external = /^https?:\/\//i.test(href);
    var sameSite = href.indexOf(window.location.host) !== -1;
    if (target === '_blank' || (external && !sameSite)) {
      ev.preventDefault();
      ev.stopPropagation();
      report('blocked-click', href);
    }
  }, true);

  // 3. Remove ad containers and full-screen ad overlays.
  var AD_SELECTORS = [
    'ins.adsbygoogle',
    '[id^="google_ads"]',
    '[class*="adsbygoogle"]',
    'iframe[src*="doubleclick"]',
    'iframe[src*="googlesyndication"]',
    'iframe[src*="/ad/"]',
    '[id*="popup-ad"]', '[class*="popup-ad"]',
    '[id*="ad-overlay"]', '[class*="ad-overlay"]',
    '[class*="adblock-notice"]', '[id*="adblock-notice"]'
  ];

  // 3b. Banner iframes (the RB web player's gambling banners, e.g. BOLA808,
  //     cover up to ~40% of the screen in portrait). They are wide-and-short
  //     iframes in normal flow above the player, or overlays on it — neither
  //     matches the selectors above. Geometry, not hostnames: an iframe with
  //     aspect > 3 that sits above the <video> (or overlaps it) is a banner,
  //     never the player (16:9). Fail-safe: if the page has no <video>
  //     element (player not yet injected, or iframe-wrapped player), do
  //     nothing — we would rather show an ad than kill playback.
  function hideBox(el) {
    try {
      el.style.display = 'none';
      el.style.height = '0px';
      el.style.margin = '0px';
      el.style.padding = '0px';
      el.style.overflow = 'hidden';
    } catch (e) {}
  }

  // 3a. External-link banners: their gambling creatives are site-rendered
  //     divs, not iframes (zero iframes/videos exist in the main document
  //     until the player boots). A wide box above any height whose only
  //     links point off-domain is a banner slot — the player controls and
  //     site nav link same-domain. Fail-safe: never hides anything that
  //     contains the video or an iframe.
  function hostOf(u) {
    try { return new URL(u).hostname.toLowerCase(); } catch (e) { return ''; }
  }
  function domainOf(h) {
    var parts = h.split('.');
    if (parts.length < 2) { return h; }
    return parts.slice(parts.length - 2).join('.');
  }
  function sweepLinkBanners() {
    var pageDomain = domainOf(window.location.hostname || '');
    if (!pageDomain) { return 0; }
    var removed = 0;
    var divs = document.querySelectorAll('div,section,aside');
    for (var d = 0; d < divs.length; d++) {
      var el = divs[d];
      if (el.__tmLinkChecked) { continue; }
      var r;
      try { r = el.getBoundingClientRect(); } catch (e) { continue; }
      if (!r || r.width === 0 || r.height === 0) { continue; }
      el.__tmLinkChecked = true;
      if (r.width < window.innerWidth * 0.8 || r.height > 600) { continue; }
      if (el.querySelector && el.querySelector('video, iframe')) { continue; }
      var txt = (el.textContent || '').trim();
      if (txt.length > 300) { continue; }
      var links = el.querySelectorAll ? el.querySelectorAll('a[href]') : [];
      var external = 0;
      var sameSite = 0;
      for (var a = 0; a < links.length; a++) {
        var h = hostOf(links[a].href || '');
        if (!h || h === (window.location.hostname || '') ||
            domainOf(h) === pageDomain) { sameSite++; } else { external++; }
      }
      // Creatives these pages serve are <img> (no anchors, or onclick):
      // an external <img> with no same-site anchors is a banner slot.
      // The site header/footer/nav carry same-site anchors, so they stay.
      if (external === 0 && links.length > 0) {
        var imgs0 = el.querySelectorAll ? el.querySelectorAll('img') : [];
        var extImg0 = false;
        for (var im0 = 0; im0 < imgs0.length; im0++) {
          var sh0 = hostOf(imgs0[im0].src || '');
          if (sh0 && sh0 !== (window.location.hostname || '') &&
              domainOf(sh0) !== pageDomain) { extImg0 = true; break; }
        }
        // Header strips carry nav text; ad strips carry only a brand +
        // tagline. Keep the header, hide the short ad strip.
        if (!(extImg0 && txt.length < 80)) { continue; }
      }
      if (links.length === 0) {
        var imgs = el.querySelectorAll ? el.querySelectorAll('img') : [];
        var extImg = false;
        for (var im2 = 0; im2 < imgs.length; im2++) {
          var sh2 = hostOf(imgs[im2].src || '');
          if (sh2 && sh2 !== (window.location.hostname || '') &&
              domainOf(sh2) !== pageDomain) { extImg = true; break; }
        }
        if (!extImg) { continue; }
      }
      if (external > 0 && external < links.length) { continue; }
      report('removed-link-banner', (el.className || el.id || 'div').toString().slice(0, 60) +
        ' ' + Math.round(r.width) + 'x' + Math.round(r.height));
      hideBox(el);
      var par3 = el.parentElement;
      var hops3 = 0;
      while (par3 && hops3 < 2) {
        var pr3;
        try { pr3 = par3.getBoundingClientRect(); } catch (e) { break; }
        if (!pr3 || pr3.height > r.height + 20 || pr3.width === 0) { break; }
        hideBox(par3);
        par3 = par3.parentElement;
        hops3++;
      }
      removed++;
    }
    return removed;
  }

  function sweepBanners() {
    var videos = document.querySelectorAll('video');
    var frames = document.querySelectorAll('iframe');
    // One-shot DOM census for diagnostics.
    if (!window.__tmDiag) {
      window.__tmDiag = true;
      try {
        var fi = document.querySelectorAll('iframe');
        var info = [];
        for (var k = 0; k < fi.length; k++) {
          var fr;
          try { fr = fi[k].getBoundingClientRect(); } catch (e) { continue; }
          info.push(Math.round(fr.width) + 'x' + Math.round(fr.height) +
            ' ' + (fi[k].src || '').slice(0, 50));
        }
        var allDivs = document.querySelectorAll('div,section,aside');
        var wide = 0, wideExt = 0, vid = videos.length ? videos[0].getBoundingClientRect() : null;
        var pageDom = domainOf(window.location.hostname || '');
        for (var d2 = 0; d2 < allDivs.length; d2++) {
          var dr;
          try { dr = allDivs[d2].getBoundingClientRect(); } catch (e) { continue; }
          if (!dr || dr.width < window.innerWidth * 0.8 || dr.height === 0) { continue; }
          wide++;
          var links0 = allDivs[d2].querySelectorAll ? allDivs[d2].querySelectorAll('a[href]') : [];
          for (var a2 = 0; a2 < links0.length; a2++) {
            var hh = hostOf(links0[a2].href || '');
            if (hh && hh !== (window.location.hostname || '') && domainOf(hh) !== pageDom) {
              wideExt++;
              break;
            }
          }
        }
        report('banner-diag', 'videos=' + videos.length +
          ' frames=' + fi.length +
          ' divs=' + allDivs.length + ' wide=' + wide + ' wideExt=' + wideExt +
          ' vr=' + (vid ? Math.round(vid.width) + 'x' + Math.round(vid.height) + '@' + Math.round(vid.top) : 'none') +
          ' [' + info.join(' | ').slice(0, 120) + ']');
      } catch (e) {}
    }
    // Reference rect = the player itself: the <video> when it is in this
    // document, else the iframe that looks like a 16:9 player, else the
    // largest viewport-dominating box (canvas-rendered player). If neither
    // exists yet, do nothing — we would rather show an ad than kill playback.
    var ref = null;
    if (videos.length > 0) {
      try { ref = videos[0].getBoundingClientRect(); } catch (e) {}
    }
    var playerFrame = false;
    if (!ref || ref.width === 0) {
      for (var k3 = 0; k3 < frames.length; k3++) {
        var fr3;
        try { fr3 = frames[k3].getBoundingClientRect(); } catch (e) { continue; }
        if (!fr3 || fr3.width < 300 || fr3.height === 0) { continue; }
        var a3 = fr3.width / fr3.height;
        if (a3 >= 1.2 && a3 <= 2.6) { ref = fr3; playerFrame = true; break; }
      }
    }
    if (!ref || ref.width === 0) {
      var boxes = document.querySelectorAll('div,section,aside');
      var best = 0;
      for (var b = 0; b < boxes.length; b++) {
        var br;
        try { br = boxes[b].getBoundingClientRect(); } catch (e) { continue; }
        if (!br || br.width < window.innerWidth * 0.8 || br.height < window.innerHeight * 0.35) { continue; }
        if (br.height * br.width > best) { best = br.height * br.width; ref = br; }
      }
    }
    if (!ref || ref.width === 0) { return 0; }
    var removed = 0;
    // In-player overlay ads (their CASHBACK box): small boxes over the
    // video carrying an image but no video. Player controls are smaller
    // and image-less, so they survive the >80px height bar.
    {
      var overs = document.querySelectorAll('div,section,aside,a');
      for (var o = 0; o < overs.length; o++) {
        var el = overs[o];
        if (el.__tmOverlayChecked) { continue; }
        var r2;
        try { r2 = el.getBoundingClientRect(); } catch (e) { continue; }
        if (!r2 || r2.width === 0 || r2.height < 80) { continue; }
        el.__tmOverlayChecked = true;
        if (r2.width >= window.innerWidth * 0.45) { continue; }
        var overlap = !(r2.right < ref.left || r2.left > ref.right ||
                        r2.bottom < ref.top || r2.top > ref.bottom);
        if (!overlap) { continue; }
        if (el.querySelector && el.querySelector('video')) { continue; }
        var hasMedia = !!(el.querySelector && el.querySelector('img, iframe, canvas'));
        if (!hasMedia) {
          var bgm;
          try { bgm = window.getComputedStyle(el).backgroundImage || ''; } catch (e) { continue; }
          if (bgm.indexOf('url(') === -1 && bgm.indexOf('gradient(') === -1) { continue; }
        }
        report('removed-overlay-ad', (el.className || el.id || 'div').toString().slice(0, 60) +
          ' ' + Math.round(r2.width) + 'x' + Math.round(r2.height));
        hideBox(el);
        var par = el.parentElement;
        var hops2 = 0;
        while (par && hops2 < 2) {
          var pr;
          try { pr = par.getBoundingClientRect(); } catch (e) { break; }
          if (!pr || pr.height > r2.height + 20 || pr.width === 0) { break; }
          hideBox(par);
          par = par.parentElement;
          hops2++;
        }
        removed++;
      }
    }
    // Div banners above the player: wide-and-short boxes carrying an image
    // or an external anchor but no player content.
    {
      var divs = document.querySelectorAll('div,section,aside');
      for (var d = 0; d < divs.length; d++) {
        var el2 = divs[d];
        if (el2.__tmDivChecked) { continue; }
        var r3;
        try { r3 = el2.getBoundingClientRect(); } catch (e) { continue; }
        if (!r3 || r3.width < window.innerWidth * 0.85 || r3.height === 0) { continue; }
        el2.__tmDivChecked = true;
        if ((r3.width / r3.height) <= 3.0) { continue; }
        if (!(r3.bottom <= ref.top + 10)) { continue; }
        if (el2.querySelector && el2.querySelector('video, iframe')) { continue; }
        if (!el2.querySelector || !el2.querySelector('img, a')) { continue; }
        report('removed-div-banner', (el2.className || el2.id || 'div').toString().slice(0, 60) +
          ' ' + Math.round(r3.width) + 'x' + Math.round(r3.height));
        hideBox(el2);
        removed++;
      }
    }
    for (var i = 0; i < frames.length; i++) {
      var f = frames[i];
      if (playerFrame) {
        var fpr;
        try { fpr = f.getBoundingClientRect(); } catch (e) { continue; }
        if (fpr.width === ref.width && fpr.height === ref.height &&
            Math.abs(fpr.top - ref.top) < 2) { continue; }
      }
      var r;
      try { r = f.getBoundingClientRect(); } catch (e) { continue; }
      if (!r || r.width === 0 || r.height === 0) { continue; }
      if ((r.width / r.height) <= 3.0) { continue; }
      var above = (r.bottom <= ref.top + 10);
      var overlaps = !(r.right < ref.left || r.left > ref.right ||
                       r.bottom < ref.top || r.top > ref.bottom);
      if (!above && !overlaps) { continue; }
      report('removed-banner', (f.src || 'iframe').slice(0, 80) +
        ' ' + Math.round(r.width) + 'x' + Math.round(r.height));
      var parent = f.parentElement;
      try { f.remove(); } catch (e) { if (f.parentNode) f.parentNode.removeChild(f); }
      // Collapse emptied wrapper divs so the banner's slot disappears too.
      var hops = 0;
      while (parent && hops < 3) {
        var txt = (parent.textContent || '').trim();
        if (parent.querySelector && parent.querySelector('video, iframe')) { break; }
        if (txt.length > 4) { break; }
        hideBox(parent);
        parent = parent.parentElement;
        hops++;
      }
      removed++;
    }
    return removed;
  }

  function sweep() {
    var removed = 0;

    AD_SELECTORS.forEach(function(sel) {
      var nodes;
      try { nodes = document.querySelectorAll(sel); } catch (e) { return; }
      for (var i = 0; i < nodes.length; i++) {
        var n = nodes[i];
        if (n && n.parentNode) { n.parentNode.removeChild(n); removed++; }
      }
    });

    // Full-viewport fixed overlays that contain no video and no iframe are ads:
    // a player's own controls are never that large. Logged by selector so a
    // wrong call is visible and reversible.
    var all = document.querySelectorAll('div,section,aside');
    for (var j = 0; j < all.length; j++) {
      var el = all[j];
      if (el.__tmChecked) { continue; }
      el.__tmChecked = true;
      var cs;
      try { cs = window.getComputedStyle(el); } catch (e) { continue; }
      if (!cs || (cs.position !== 'fixed' && cs.position !== 'absolute')) { continue; }
      var z = parseInt(cs.zIndex, 10);
      if (!(z > 1000)) { continue; }
      var r = el.getBoundingClientRect();
      var covers = (r.width * r.height) >= (window.innerWidth * window.innerHeight * 0.6);
      if (!covers) { continue; }
      if (el.querySelector('video, iframe')) { continue; }
      report('removed-overlay', (el.id || el.className || el.tagName) + ' z=' + z);
      if (el.parentNode) { el.parentNode.removeChild(el); }
      removed++;
    }

    try { removed += sweepLinkBanners(); } catch (e) { report('sweepLinkBanners-threw', String(e).slice(0, 100)); }
    if (removed > 0) { report('sweep', removed + ' element(s) removed'); }
    try { removed += sweepBanners(); } catch (e) { report('sweepBanners-threw', String(e).slice(0, 100)); }
    ensureP2pTag();
    if (removed > 0) { report('sweep', removed + ' element(s) removed'); }
  }

  // P2P tag for the RB web player pages (their chrome hides our Flutter
  // top bar, and the WebView eats the reveal taps): a small fixed badge
  // over the video saying the stream is peer-to-peer. Page-scoped, so
  // it cannot leak onto movie embeds.
  function ensureP2pTag() {
    try {
      var host = window.location.hostname || '';
      if (host.indexOf('superabbit77hd') === -1 && host.indexOf('superrabbit77hd') === -1) { return; }
    } catch (e) { return; }
    try {
      var existing = document.getElementById('tm-p2p-tag');
      if (existing) { return; }
      var d = document.createElement('div');
      d.id = 'tm-p2p-tag';
      d.textContent = 'P2P \u00B7 via peers';
      d.style.cssText =
        'position:fixed;top:8px;right:8px;z-index:2147483647;' +
        'background:rgba(0,0,0,0.55);color:#ff5c39;font:600 11px sans-serif;' +
        'padding:4px 8px;border-radius:6px;border:1px solid #ff5c39;' +
        'pointer-events:none;';
      document.body.appendChild(d);
    } catch (e) {}
  }

  sweep();
  ensureP2pTag();
  try {
    if (!window.__tmAdShieldObs) {
      window.__tmAdShieldObs = true;
      var obs = new MutationObserver(function() { sweep(); });
      obs.observe(document.documentElement, {childList: true, subtree: true});
    }
  } catch (e) {}
})();
''';
}
