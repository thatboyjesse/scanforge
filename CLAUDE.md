# 3D Scanner: handover notes for Claude Code

## What this is
A service for retailers (starting with Abuja, Nigeria) that turns product photos or a short phone video into
3D models for web viewing and AR. Most shoppers are on Android, mobile data is expensive, and many sellers sell
through Instagram, WhatsApp and Jumia. So the outputs need to be small GLBs, shareable viewer links and 360° videos.

## Architecture
Full description: `docs/ARCHITECTURE.md` (components, data flow, file formats, APIs, decisions). Summary:
```
video/photos ─► pipeline/worker/src/video.js (frames + blur filter)
            ─► pipeline/photogrammetry  (Swift CLI "scanforge", RealityKit PhotogrammetrySession) ─► model.usdz
            ─► pipeline/blender/cleanup.py (headless: debris removal, decimate, ground, GLB, turntable PNGs)
            ─► pipeline/worker/src/steps.js (gltf-transform: WebP textures + Meshopt) ─► model.glb
            ─► quality.js (QC) ─► manifest.json ─► viewer/ (model-viewer page: AR, share, embed)
```
- `pipeline/worker/src/routing.js`: hybrid routing (`device` / `hybrid` / `server`) by pricing tier and iPhone capability.
- `pipeline/worker/src/worker.js`: Supabase queue worker (`claim_next_scan_job`, SKIP LOCKED); publishes to the `models` bucket.
- `web/`: Next.js (App Router, plain JS) viewer test bench, the seed of the retailer portal. `npm run dev` in `web/`, then
  http://localhost:3000 lists local scans (`output/`, `pipeline/worker/output/`) and previews the real `viewer/` page at phone,
  tablet, desktop and embed sizes with load time, plus a QR code to open it on a phone on the same Wi-Fi for AR.
  TEMPORARY Wi-Fi transfer: the app POSTs a zip to `/api/uploads` on the bench (`web/lib/uploads.js`), which unzips
  into `uploads/<id>/` and runs `cli.js` into `output/<id>/`: "Send model to Mac" (built models, `kind=model`,
  model.usdz + capture.json, cleanup only via `--device-model`) or "Send photos to Mac" (unbuilt scans,
  `kind=photos`, Images/ + capture.json, full Mac reconstruction).
  No auth; replace with Supabase storage uploads (iOS plan step 3).
  Names: the app stores a product name in capture.json (`name`), sent with the upload and passed to `cli.js --name`;
  the bench renames (`PATCH /api/scans/<source>/<sku>`, edits manifest.json only) and deletes scans (`DELETE`, removes
  the output folder and its upload record). Renaming a model already sent from the phone also PATCHes the Mac.
  Lighting: the bench's lighting panel (presets + sliders) previews live through `window.scanforgeApplyLighting` in
  viewer.js and saves `lighting` into manifest.json (`PATCH … { lighting }`); viewer.js applies it for shoppers, and
  cli.js keeps a product's saved name and lighting when it is re-run.
  The iOS app has the same lighting controls (`LightingView.swift`): its preview is the real viewer page from the Mac in a
  WKWebView (only once the model is on the Mac), and the choice is saved in capture.json (`lighting`) and PATCHed to the
  Mac; uploads carrying `lighting` get it applied to the manifest when the pipeline finishes.
  Downloads (`web/lib/downloads.js`, `GET /api/scans/<source>/<sku>/download?format=zip|full|glb|usdz`, also in the app's
  Download menu): files named after the product; `full` is `model-full.glb` (the cleaned, uncompressed GLB the pipeline
  now keeps, not published to the bucket) or, for older scans, made once from model.glb by `decompress()` in steps.js.
  Thumbnails: saving lighting (bench or app) re-shoots a lit product shot with `window.scanforgeSnapshot` (viewer.js,
  renders at ~1024 px; the element must stay on screen or model-viewer stops drawing) and `PUT …/thumbnail` stores it
  as thumbnail.png (+ `thumbnailOrbit` from "Use this view as thumbnail"). Bench cards, the viewer's poster and the
  app's model cards use it; the app syncs bench-made thumbnails on launch and pull-to-refresh.
  Gotcha: the dev server often keeps stale copies of `web/lib/*.js` after edits; restart `npm run dev`.
- `supabase/migrations/`: orgs, members, `scan_jobs` (+ guard trigger, RLS), storage buckets, `view_events` analytics.
- `cleanup.py` `remove_skirt` (on by default, `--keep-skirt` to skip): cuts the fringe of cloth/paper/floor that object
  masking leaves stuck around the base (seen with wrinkled cloth in hard window light). Footprint = largest connected
  piece above a bottom band (10% of height, 1-2 cm); bottom-band and loose faces outside it go. Tuned on shoes,
  controller and a headset stand (its 2.5 cm foot is kept). Phone USDZs aren't cleaned; only Mac outputs are.
- `pipeline/worker/src/cli.js`: local studio use (`npm run process -- --video x.mov --sku X`, or an iOS app capture zip).
- `ios/ScanForgeCapture`: SwiftUI capture app (iOS 17+, LiDAR). Guided `ObjectCaptureSession` capture saved with depth +
  gravity, `capture.json` device report for routing.js, optional on-phone reconstruction, zip + share for AirDrop.
  The Xcode project uses synchronized folders: new files in `ios/ScanForgeCapture/` are picked up automatically.
  Builds with `xcodebuild -project ios/ScanForgeCapture.xcodeproj -scheme ScanForgeCapture -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build`;
  running it needs a LiDAR device and a signing team chosen in Xcode.
  iPhone builds are capped at Apple's `.reduced` detail (2048 texture, ~25k triangles; no custom detail on iOS).
  Capture adds Close-up shots (`requestImageCapture`) and over-capture (extra photos for Mac builds; a switch in the
  home screen's ⋯ menu, on by default, set when a capture starts and recorded as `overCapture` in capture.json).
  Device builds use `-allowProvisioningUpdates -allowProvisioningDeviceRegistration`: the free team's profile expires
  after 7 days and only renews with device registration allowed.
  Build settings (`BuildSettings.swift`, chosen in `BuildSettingsView` before each phone build): sharpness 0-100%
  (`TextureSharpener`, off by default: automatic sharpening was reverted at the user's request), hard product
  (featureSensitivity .high), photos in order (.sequential), remove background (object masking); built-in and saved
  presets. Every build is recorded in capture.json `builds` (settings, time, size, thermal, rating) and listed in
  Build history with per-settings totals and CSV export, to find the best settings. Failed Mac photo builds can be
  retried at another detail level or in hard-product mode (`POST /api/uploads/<id>/retry`, bench and app).
  App icon: `ios/AppIcon/make-icons.mjs` renders light/dark/tinted PNGs into `Assets.xcassets/AppIcon.appiconset`.
  Crash/error tracking (`Diagnostics.swift`, no third-party service): `Documents/Diagnostics/` holds `app.log` (JSON lines),
  `activity.json` (left behind if the app dies mid-capture/build) and MetricKit crash reports. Users share it from the ⋯ menu,
  or pull it over USB: `xcrun devicectl device copy from --device <udid> --domain-type appDataContainer
  --domain-identifier com.jesse.scanforge.capture --source Documents/Diagnostics --destination <dir>`.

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
- iOS capture app: see the plan below.

## iOS capture app plan
Goal: a SwiftUI app for sellers and studio staff that captures better input than a phone video, by using Apple
features the video path can't use. Android sellers and anyone without the app keep using video upload.

Why it beats video upload:
- Video frames have no depth or gravity data, so Object Capture has to guess real-world scale and which way is up.
  `ObjectCaptureSession` saves HEIC photos with LiDAR depth maps and the gravity vector, which gives true scale and an
  upright model, and better results on plain or low-texture products.
- Guided capture (`ObjectCaptureView`) shows coverage as the seller walks around, takes shots automatically when the
  view is new and sharp, and warns about moving too fast, poor light or being too close. That means fewer failed scans
  and less work for the blur filter in `video.js`.
- Flip passes: `beginNewScanPassAfterFlip()` captures the underside in the same session instead of a second video.

Features, in build order:
1. **Capability report**: build the `device` object `routing.js` expects (`platform`, `hasLiDAR`, `osMajor`,
   `supportsObjectCapture` from `ObjectCaptureSession.isSupported`, `thermalState` from `ProcessInfo`,
   `batteryLevel`/`charging` from `UIDevice`, `freeStorageMB`). Port `chooseRoute` to Swift, or call the backend for
   the route; the backend validates it either way.
2. **Guided capture**: `ObjectCaptureSession` + `ObjectCaptureView` (iOS 17+, LiDAR iPhone/iPad Pro) with a
   seller-friendly flow: place the item, walk around it, flip it, done. On devices without it, fall back to a guided
   video recording (turn off HDR, slow circle) that feeds the existing video path.
3. **Uploads**: write photos and a capture checkpoint to `captures/<org_id>/<job_id>/`. Use a background
   `URLSession` with resumable (TUS) uploads, because captures are large, mobile data is expensive and connections drop.
   Offer "upload on Wi-Fi only".
4. **Server handoff**: pass the session's checkpoint directory to the Mac so `PhotogrammetrySession` reuses the
   on-device work (faster server reconstruction). `scanforge` will need a `--checkpoint` option for this.
5. **On-device reconstruction** (`device` and `hybrid` routes): run `PhotogrammetrySession` on the phone at
   `.reduced` detail, show the result straight away, and upload `model.usdz` (it enters the pipeline like
   `--device-model`).
6. **Preview and share**: show the result with AR Quick Look / RealityKit before submitting. Once the server
   finishes, share the viewer link, `spin.mp4` and poster to WhatsApp/Instagram from the share sheet.
7. **Later**: product photo capture from the same session for listings, and Sign in with Apple.

Open questions: minimum iOS version (17 vs 18), whether studio staff need iPad support, and how much of the
seller portal belongs in the app versus the web.

## Conventions
- Keep Node ESM, no TypeScript build step. Add tests in `pipeline/worker/test/` (`node --test`).
- Secrets: the service role key lives only in `pipeline/worker/.env` (gitignored). `viewer/config.js` takes only the anon key.
- Keep `docs/ARCHITECTURE.md` current: any change to components, data flow, file formats, APIs or a key
  decision updates it in the same commit (and its "Last updated" date).
- Commit fixes in small commits on a feature branch and push that branch, not `main` (private repo thatboyjesse/3d-scanner).
