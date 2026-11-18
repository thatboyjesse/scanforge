# 3D Scanner: handover notes for Claude Code

## What this is
A service for retailers (starting with Abuja, Nigeria) that turns product photos or a short phone video into
3D models for web viewing and AR. Most shoppers are on Android, mobile data is expensive, and many sellers sell
through Instagram, WhatsApp and Jumia. So the outputs need to be small GLBs, shareable viewer links and 360° videos.

## Architecture
```
video/photos ─► pipeline/worker/src/video.js (frames + blur filter)
            ─► pipeline/photogrammetry  (Swift CLI "scanforge", RealityKit PhotogrammetrySession) ─► model.usdz
            ─► pipeline/blender/cleanup.py (headless: debris removal, decimate, ground, GLB, turntable PNGs)
            ─► pipeline/worker/src/steps.js (gltf-transform: WebP textures + Meshopt) ─► model.glb
            ─► quality.js (QC) ─► manifest.json ─► viewer/ (model-viewer page: AR, share, embed)
```
- `pipeline/worker/src/routing.js`: hybrid routing (`device` / `hybrid` / `server`) by pricing tier and iPhone capability.
- `pipeline/worker/src/worker.js`: Supabase queue worker (`claim_next_scan_job`, SKIP LOCKED); publishes to the `models` bucket.
- `supabase/migrations/`: orgs, members, `scan_jobs` (+ guard trigger, RLS), storage buckets, `view_events` analytics.
- `pipeline/worker/src/cli.js`: local studio use (`npm run process -- --video x.mov --sku X`).

## Status
Written on a Windows PC, so nothing Mac-only has been run yet.
- Tested: Node worker (15 tests: routing, QC, GLB optimisation, video frame extraction), and the viewer page in a browser.
- **Never compiled or run:** `pipeline/photogrammetry` (Swift) and `pipeline/blender/cleanup.py`.
- Not tested: AR on real phones, Supabase migrations against a real project, the queue worker end to end.

## Tasks, in order
1. Build `pipeline/photogrammetry` (`swift build -c release`) and fix compile errors. Watch for:
   `PhotogrammetrySession.Output` cases, `Request.Detail`, `Configuration` property names, and Swift 6 strict-concurrency
   complaints (lower to Swift 5 language mode if needed).
2. `cd pipeline/worker && npm install && npm test` (expect 15 passing).
3. Run `cleanup.py` headless on `viewer/demo/model.glb` with `--previews` and fix errors. Watch for:
   the Eevee engine identifier (differs by Blender version), the world "Background" node in Blender 4.x/5.x,
   `wm.usd_import` handling `.usdz`, and the Standard view transform name.
4. Run a real scan end to end with `npm run process -- --video <file> --sku TEST-001`. Check `output/TEST-001/`:
   model.glb under 3 MB, textures look right, the model sits upright on the ground at real-world scale, and the spin.mp4 plays.
5. Known gap: `model.usdz` (for iOS AR) is Apple's raw output and is NOT cleaned. The GLB is cleaned, so they can differ.
   Consider exporting the cleaned mesh to USDZ from Blender (`wm.usd_export` with a `.usdz` path) or with Reality Converter.
6. Tune the defaults in `pipeline/worker/.env` (TARGET_TRIANGLES, TEXTURE_SIZE, VIDEO_TARGET_FRAMES, QC_*) on real products.

## Later roadmap
- Host `viewer/` (e.g. Vercel) and test AR on Android and iPhone. Google's Scene Viewer fallback may not read
  Meshopt/WebP GLBs. If AR fails on Android, also publish an uncompressed `model-ar.glb`.
- Retailer portal (Next.js + Supabase, Paystack billing). Per-product Open Graph previews need server rendering.
- iOS capture app (SwiftUI + `ObjectCaptureSession`): device capability report for routing.js, on-device
  reconstruction for the self-serve tier, and resumable (TUS) uploads, since videos exceed Supabase's 50 MB default.

## Conventions
- Keep Node ESM, no TypeScript build step. Add tests in `pipeline/worker/test/` (`node --test`).
- Secrets: the service role key lives only in `pipeline/worker/.env` (gitignored). `viewer/config.js` takes only the anon key.
- Commit fixes in small commits on a feature branch and push that branch, not `main` (private repo thatboyjesse/3d-scanner).
