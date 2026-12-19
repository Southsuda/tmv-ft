# TMovies 1.2.0

Version `1.2.0+4` · universal (arm32 + arm64) and arm64-only APKs.

## Playback

- **TV boxes now decode streams zero-copy.** Stream playback on a TV form factor goes through
  ExoPlayer instead of libmpv, so frames go decoder → surface instead of decoder → CPU → GL
  texture. This is the frame-drop fix for Amlogic boxes; libmpv stays for torrents and desktop.
- **Dolby Vision / 10-bit PQ no longer shows a black picture on weak phones.** A decoder that cannot
  open the file hands over immediately instead of sitting on a frozen clock, the compat path
  tone-maps with `clip` to a real SDR target, and frames are converted to `yuv420p`.
- **Resume and server switches on 4K HLS.** The playhead has to advance before a resume counts as
  successful; a frozen clock earns one more seek and one retry on ExoPlayer before the player moves
  on. Network streams seek after load instead of passing `Media(start:)`.

## Sources

- **Source order is measured, not guessed.** 38 scrapers × 6 titles (228 live fetches), scored on
  coverage, speed and quality. `movy` leads (its misses are catalogue gaps and it is the only 4K
  source for several releases); nine permanently empty sources sit at the end.
- **HEVC is back in the hardware allowlist.** Excluding it had silently pushed every movy 4K row to
  software decode, which is why movy "never played".
- **A late 4K row upgrades the player** within the first 20 seconds, so the first frame can arrive
  fast at 720p and still end up at 2160p.
- **Faster "Finding streams":** early exit at 3 s / 3 rows / 720p, a 10-minute per-title cache, and
  movy skips its metadata call when the title and year are already known.
- **A 429 strikes the provider**, not the URL, so a rate-limited source stops leading every open.
- **CNO's 4K is recognised by dimensions** (e.g. 3832×1604), not just the exact 3840×2160.

## Quality floor

- Auto quality targets 1080p, tolerates 720p, and falls back below that only when nothing better
  answers. The explicit quality picker still allows anything.

## Sports

- **StreamFree works again.** The service moved the playable URL into `iframe` (with
  `additional_sources`), the token parameters are `_t/_ta/_e/_s/_sa`, and `strmfree.pk` joined the
  mirror list.
- **The native P2P engine is gone** — it could never join RB's swarm from a non-RB build. The P2P
  *streams* stay: `/hedy/` feeds are still listed and play through RB's own web player, labelled
  `via web player`; the direct CDN URL is the fallback.

## Fixes

- The profile gate said "You're offline" whenever the local profile table was empty; it now says
  what is actually true — not signed in, or no profiles yet — and keeps Watch Downloads and Continue
  as Guest available.
- External subtitles can be attached mid-playback on ExoPlayer (the item is re-opened at the same
  position with the track attached).
- TV settings gained a Sources section: a switch per scraper.
