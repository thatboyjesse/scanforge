# ScanForge architecture

How the software fits together: what each part does, how data moves between them, the file
formats they share, and why the main decisions were made. **Keep this up to date**: any change to
components, data flow, file formats, APIs or a key decision updates this file in the same commit
(see CLAUDE.md conventions). Last updated 2026-11-26.

## 1. What it does

Retailers in Abuja (Nigeria) photograph a product and get back a small 3D model, a web page that
shows it in 3D and AR, a poster image and a 360° video. Most shoppers use Android phones on
expensive mobile data and buy through Instagram, WhatsApp and Jumia, so every output is built to be
small and shareable: a ~0.5–2 MB GLB, a viewer link, `poster.webp` and `spin.mp4`.

## 2. The parts

```mermaid
flowchart LR
  subgraph Phone["iPhone (LiDAR) · ios/ScanForgeCapture"]
    Cap[Guided capture<br/>ObjectCaptureSession] --> Photos[(HEIC photos<br/>+ depth + gravity)]
    Photos --> PBuild[Build on iPhone<br/>PhotogrammetrySession .reduced]
  end
  subgraph Mac["Studio Mac"]
    Bench[web/ bench<br/>Next.js, :3000]
    CLI[pipeline/worker<br/>cli.js → pipeline.js]
    SF[scanforge<br/>Swift, Object Capture]
    BL[Blender cleanup.py]
    GT[gltf-transform<br/>WebP + Meshopt]
    Out[(output/&lt;id&gt;/)]
  end
  Viewer[viewer/<br/>model-viewer page]
  Shopper((Shopper))

  Photos -- "Send photos (Wi-Fi)" --> Bench
  PBuild -- "Send model (Wi-Fi)" --> Bench
  Bench --> CLI --> SF --> BL --> GT --> Out
  Out --> Bench
  Bench -- serves --> Viewer --> Shopper
```

| Part | Folder | Runs on | Status |
|---|---|---|---|
| Capture app | `ios/ScanForgeCapture` | iPhone/iPad Pro with LiDAR, iOS 17+ | In daily use |
| Reconstruction CLI `scanforge` | `pipeline/photogrammetry` | Mac (Apple silicon) | In use |
| Cleanup | `pipeline/blender/cleanup.py` | Blender 5.3, headless, on the Mac | In use |
| Pipeline + local CLI | `pipeline/worker` (Node ESM) | Mac | In use |
| Test bench | `web/` (Next.js 16, plain JS) | Mac, LAN | In use; seed of the retailer portal |
| Viewer | `viewer/` (static) | Any static host | Works locally; not hosted yet |
| Backend: queue, storage, analytics | `supabase/migrations`, `pipeline/worker/src/worker.js` | Supabase + Mac worker | Written, **never run** |

## 3. iOS capture app (`ios/ScanForgeCapture`)

SwiftUI, Swift 5 language mode. The Xcode project uses synchronized folders, so new files in the
folder are built automatically.

**Capture** (`CaptureView.swift`): Apple's `ObjectCaptureSession` + `ObjectCaptureView`.
- Steps: point at the product → fit the box → walk around → more passes → save.
- Passes are guided in order (`PassKind`): around at product height → **from above** (the top) →
  flipped (underside) → optional low pass. Apple's coverage ring only tracks one loop at a time.
- Photos are HEIC with LiDAR depth and gravity, which gives true scale and an upright model.
- Close-up button (`requestImageCapture`) for logos and stitching.
- Over-capture (extra photos for Mac builds) is a switch in the ⋯ menu, read when a capture starts.
- Instructions and Apple's warnings sit at the top of the screen so they don't cover the ring.

**Build on iPhone** (`OnDeviceReconstruction.swift`, `BuildSettingsView.swift`):
- iOS only offers Apple's `.reduced` detail (2048 texture, ~25k triangles); there is no detail setting.
- Settings before each build: sharpness 0–100% (`TextureSharpener.swift`, off by default; rewrites
  the USDZ with its own 64-byte-aligned zip writer), hard product (feature sensitivity high),
  photos in order (sequential), remove background (object masking).
- Built-in and saved presets. Every attempt is recorded in `capture.json` `builds`, can be rated,
  and shows in Build history (per-settings totals, CSV export).
- The phone's model is Apple's raw output: nothing is cleaned on the phone.

**Talking to the Mac** (`MacUpload.swift`, temporary until Supabase uploads exist):
- Mac address set once (`MacSettingsView`), by typing or scanning the bench's QR
  (`scanforge://mac?address=MacBook-Air.local:3000`).
- Send model to Mac (model.usdz + capture.json) or Send photos to Mac (whole capture).
- Progress: preparing → uploading → the Mac's pipeline stages (polled every 2 s).
- Also: Retry on Mac, Lighting, lit thumbnails, Download, Rename (pushed to the Mac if sent).

**Other**: `Diagnostics.swift` (app.log, an interrupted-activity marker, MetricKit crash reports;
shared from ⋯), `DeviceReport.swift` (the device facts `routing.js` needs), the app icon from
`ios/AppIcon/make-icons.mjs`.

## 4. Mac pipeline (`pipeline/`)

One run, from `cli.js` (local) or `worker.js` (queue), goes through `pipeline.js`:

1. **Input** (`capture.js`, `video.js`): a photos folder, an app capture folder or zip, phone
   video(s) (frames picked with a blur filter), or a ready model (`--device-model`).
2. **Reconstruct** (`steps.js` → `scanforge`, Swift CLI on `PhotogrammetrySession`). Detail
   `preview`…`raw` (default `medium`), `--sensitivity high`, `--ordering sequential`. It writes
   into `.scratch/` and replaces `model.usdz` only on success: Apple's session won't overwrite a
   file, and a failed re-run must not lose the previous model.
3. **Clean up** (`cleanup.py`, headless Blender):
   - join meshes → cut the cloth/floor fringe stuck around the base (`remove_skirt`, default on)
     → drop floating debris → decimate to `TARGET_TRIANGLES` → rescale to `--size-cm` if given
     → sit on the ground, centred;
   - export `model-full.glb` (cleaned, uncompressed: the Blender download) and render turntable
     frames;
   - `--remove-base` (opt-in) cuts a scanned floor or turntable by width jump.
4. **Optimise** (`steps.js` `optimize`, gltf-transform): dedupe, weld, WebP textures (4096 max,
   q85), Meshopt geometry → `model.glb`.
5. **Media**: `poster.webp` and `spin.mp4` from the turntable frames.
6. **QC** (`quality.js`): enough triangles and images, has a texture, file size, not too small or
   large, matches the expected size, base cut kept the product. A failed check makes the CLI exit
   with code 3.
7. **Write** `report.json` and `manifest.json`. A re-run keeps the product's saved name and lighting.

Settings come from `pipeline/worker/.env` (`config.js`; see `.env.example`).

## 5. Test bench (`web/`)

Next.js App Router, plain JS, run with `npm run dev` on the LAN. It is the only server today.

| Route | What |
|---|---|
| `/` | Scan cards (`output/`, `pipeline/worker/output/`); From iPhone uploads with progress, failure reason, Retry; the Mac address and setup QR |
| `/scan/<source>/<sku>` | The real viewer at phone, tablet, desktop and embed sizes; load stats; lighting panel; thumbnail; QC; downloads; QR for AR on a phone |
| `/viewer/…`, `/files/…` | Serve `viewer/` and scan files from one origin (model MIME types, Range for video) |
| `POST /api/uploads?id&kind=model\|photos` | Receive a zip from the app → `uploads/<id>/` → run the pipeline (`lib/uploads.js`) |
| `POST /api/uploads/<id>/retry` | Re-run with `{ detail, sensitivity }` |
| `PATCH /api/scans/<source>/<sku>` | `{ name }` or `{ lighting }` into the manifest |
| `PUT …/thumbnail` | Lit product shot (PNG) → `thumbnail.png` |
| `GET …/download?format=zip\|full\|glb\|usdz` | Downloads named after the product (`lib/downloads.js`) |
| `DELETE /api/scans/<source>/<sku>` | Delete the output folder and its upload record |

There is no auth: trusted network only. The Mac is addressed as `MacBook-Air.local`, because its IP
changes when it switches Wi-Fi networks.

## 6. Viewer (`viewer/`)

A static page around Google's `<model-viewer>`. It is **self-hosted** in `viewer/vendor/`, with
the Meshopt decoder; the CDN took 30 s+ and stalled phones.

- `?m=<org>/<job>` loads a manifest from the models bucket; `?manifest=` loads one from the same site.
- Shows the GLB, uses the USDZ for iOS AR, the GLB for Android AR, and `ar-scale="fixed"` (real size).
- Applies the manifest's `lighting`; shows `thumbnail` (or `poster`) while loading.
- Share (Web Share, or a WhatsApp link) and Embed (iframe code); `?embed=1` or an iframe gives the
  compact layout, `?embed=0` overrides it.
- Hooks for the bench and the app: `window.scanforgeApplyLighting`, `window.scanforgeSnapshot`.
- Analytics go to `view_events` when `config.js` has the anon key.
- Works over plain http on the LAN (no secure-context-only APIs without a fallback).

## 7. Backend (planned path, untested)

- `supabase/migrations`: `orgs`, `org_members`, `scan_jobs` (route `device|hybrid|server`,
  status from draft to ready, a guard trigger, RLS), the `captures` and `models` buckets,
  `view_events`.
- `worker.js` claims jobs with `claim_next_scan_job` (SKIP LOCKED, max 3 attempts, stale claims
  freed after 2 h), downloads, runs the pipeline and publishes to `models/<org>/<job>/`.
- `routing.js` picks device, hybrid or server from the pricing tier and `deviceCapability()`. The
  app sends the `DeviceReport` for this, and the backend should validate it.

This replaces the bench's Wi-Fi uploads once it is set up (iOS plan step 3 in CLAUDE.md).

## 8. Shared data formats

**App capture folder** (`Documents/Captures/<id>/`; also what Send photos uploads):
`Images/*.HEIC`, `capture.json`, `model.usdz` (after a phone build), `thumbnail.png` (lit shot).
Checkpoints are kept separately, in Caches.

**`capture.json`** (`CaptureMetadata`):
- `createdAt`, `app`, `device` (DeviceReport), `shots`, `passes`, `interrupted`, `overCapture`;
- `onDevice {seconds, bytes}`, `builds[]` (settings, preset, result, seconds, bytes, photos,
  thermal, error, rating);
- `name`, `lighting`, `sentToMac`.

**Output folder** (`output/<id>/`):
- `model.glb` (web), `model-full.glb` (Blender), `model.usdz` (Apple's raw; **not cleaned**,
  CLAUDE.md task 5);
- `poster.webp`, `spin.mp4`, `thumbnail.png`, `report.json`, `manifest.json`.

**`manifest.json`** (what the viewer reads): `version, id, sku, name, glb, usdz, poster, video,
sizeMeters {width, height, depth}, updatedAt`, plus optional `lighting`, `thumbnail` and
`thumbnailOrbit`.

**`report.json`**: `source, seconds, video, capture, cleanup {trianglesIn/Out, islandsRemoved,
skirtFacesRemoved, supportRemovedMeters, scaleFactor, sizeMeters}, model, quality {pass, checks},
files, downloads`.

**Upload status** (`uploads/<id>/status.json`): `state` (processing, done, qc-failed or failed),
`kind`, `options {detail, sensitivity}`, `attempts`, `error`, plus device, photos and phoneBuild
facts. Progress is worked out from `process.log`.

**Lighting**: `{ environment: neutral|legacy, exposure 0.2–3, shadowIntensity 0–1, shadowSoftness
0–1, toneMapping: neutral|agx|aces }`. The same rules are in `viewer.js`, `web/lib/scans.js` and
`Lighting.swift`.

## 9. Key decisions and why

| Decision | Why |
|---|---|
| Native iOS app with LiDAR, not video upload | Video has no depth or gravity: scale was 2–3× off and the floor got reconstructed. App captures come out at true scale. |
| Mac builds for quality | iOS builds are capped at `.reduced`. Mac `medium`/`full` gives 4096 textures and 50k+ triangles. |
| Keep 4096 textures in the GLB | Shrinking to 2048 visibly smeared detail; the GLB stays about 1 MB. |
| Hard-product retry | Black or plain products fail alignment on the Mac (CoreOC error 6) without the phone's ARKit poses; high sensitivity fixes it. |
| `remove_skirt` | Wrinkled cloth in hard side light gets kept by object masking. The cut is tuned so stands and bases survive. |
| Self-hosted viewer libraries | CDN too slow or blocked on Nigerian networks. |
| Lit thumbnails from the viewer | Lighting is a viewer setting, so only the viewer can render it faithfully. |
| Bench on `.local` + QR | The studio Mac moves between Airtel and MTN Wi-Fi, so its IP changes. |
| Automatic sharpening reverted | The user preferred Apple's untouched result; sharpness is now an opt-in slider. |

## 10. Known gaps and gotchas

- The Wi-Fi transfer and the bench APIs have no auth; replace them with Supabase uploads.
- `model.usdz` (iOS AR) is Apple's raw output: not cleaned or rescaled.
- Untested: the Supabase backend and queue worker, Android AR with Meshopt/WebP GLBs, a hosted viewer.
- Dev server: after editing `web/lib/*.js`, restart `npm run dev` (it keeps stale modules).
- iOS signing uses a free team: profiles expire every 7 days. Rebuild with `-allowProvisioningUpdates
  -allowProvisioningDeviceRegistration`, then trust the developer on the phone again.
- The phone often runs "serious" hot during capture; heat may stop captures (Diagnostics logs it).
