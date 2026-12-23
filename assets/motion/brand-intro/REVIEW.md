# REVIEW — folio-ferry Minimal English Flagship Reel (16:9 v3)

## Creative Calls

- Rewrote the 16:9 reel into a crisp 12.0 s ultra-minimal English Op-Art film (`2-4 words` per shot, zero example document names, zero Chinese copy) using a pure Verdigris Waterway palette (`#FFFFFF` White Gallery -> live dual-layer `#5EEAD4` Signal Mint diagonal Color Flood -> `#0B1D26` Abyssal Waterway dark room), closing on `folio-ferry` and `Proven by source. Stopped on revoke.`.
- Removed all red horizontal bars and red text strikethrough lines per feedback: `WIKI · GRAPH · CACHE · MEMORY` now hold cleanly for full readability and then dissolve away sequentially (`opacity 1 -> 0`, `y +12 px`, `blur 6 px`), leaving only `02 · POLICY GATE` / `REVOKED` on screen.
- Audio: intentionally silent 12.0 s launch bumper (`<= 15 s`).

## Measured & Visual Checks

- `hyperframes check --json`: `ok: true`; `lint`: 0 errors / 0 warnings; `runtime`: 0 errors / 0 warnings; `layout`: 0 errors / 0 warnings / 0 info; `contrast`: 8/8 passed; `craft`: 0 errors / 0 warnings / 0 info.
- Visual review across all beats, all 3 seams (`3.0s`, `6.2s`, `9.0s`), the 360 px phone sheet, and the 3.0–5.5 s `act2-policy` range strip:
  - Pure mint diagonal Color Flood cleanly bisects the white ribbons into dark room with zero red clutter and zero seam jump.
  - Sequential dissolve of `WIKI`, `GRAPH`, `CACHE`, `MEMORY` reads cleanly at full speed and on stills (`5.14 s` -> `5.50 s`).
  - All copy (`>= 28 px`) remains crisp at 360 px width.
- Post-render verification: `ffprobe` confirms `h264`, `1920x1080`, `yuv420p`, `30 fps`, `360 frames`, `12.000 s` (`2,503,361 bytes`); `hyperframes audio --json` confirms no audio stream (measured without hearing, intentional silent delivery).

## Weakest Shot & Future Polish

- `act3-view` (`6.2-9.0 s`): clean symmetrical framing around the reverse-tilt ribbon fold; if sound design is added later, subtle muted drops synchronized with each dissolving chip in Act 2 and a clean swell on the Act 3 fold would elevate the rhythm further.
