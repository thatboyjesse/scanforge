# 3D Scanner: product scan pipeline

Turns product photos into web- and AR-ready 3D models for retailers.

```
photos ──► scanforge (Apple Object Capture) ──► model.usdz ─┐
                                                           ├─► Blender cleanup ─► GLB optimise ─► quality check ─► publish
iPhone/iPad on-device model.usdz ──────────────────────────┘
```

**Outputs per product:** `model.glb` (web viewer + Android AR, usually < 3 MB), `model.usdz` (iOS AR Quick Look),
`poster.webp`, `spin.mp4` (360° video for WhatsApp/Instagram), `report.json`.

## Layout

| Path | What it is |
|---|---|
| `pipeline/photogrammetry/` | `scanforge`: Swift CLI wrapping RealityKit `PhotogrammetrySession` (macOS only) |
| `pipeline/blender/cleanup.py` | Headless Blender: remove debris, decimate, ground & centre, export GLB, render turntable |
| `pipeline/worker/` | Node: runs the steps, compresses the GLB, runs quality checks, hybrid routing, Supabase queue worker |
| `supabase/migrations/` | Orgs, members, `scan_jobs` queue, storage buckets, RLS |

## Mac setup (once)

Needs a Mac with Apple Silicon (or Intel + 4 GB AMD GPU), macOS 14+.

```bash
xcode-select --install                      # Swift toolchain
brew install node ffmpeg                    # Node 20+, ffmpeg for spin videos
brew install --cask blender                 # Blender 4.x

cd pipeline/photogrammetry && swift build -c release && cd -
cd pipeline/worker && npm install && cp .env.example .env && cd -
```

Smoke test the reconstruction tool alone:

```bash
pipeline/photogrammetry/.build/release/scanforge ~/scans/mug ~/scans/mug.usdz --detail preview
```

## Process a scan locally (studio)

```bash
cd pipeline/worker
npm run process -- --video ~/scans/mug.mov --sku MUG-001                # video capture (recommended)
npm run process -- --video top.mov --video bottom.mov --sku MUG-001     # second pass with the product flipped
npm run process -- ~/scans/mug --sku MUG-001                            # folder of photos (videos inside are picked up too)
npm run process -- --device-model ~/Downloads/scan.usdz --sku MUG-001   # model built on iPhone
```

Options: `--detail full`, `--frames 90` (frames kept per video, default 70), `--sensitivity high` (low-texture objects).

Results go to `pipeline/worker/output/<SKU>/`. Exit code 3 means the model was built but failed the quality check.
The reasons are in `report.json`.

### Video capture (fastest)

The pipeline samples the video, scores every candidate frame for sharpness, keeps the sharpest frame in each time slot
(70 per video by default), and skips stretches that are all motion blur.

1. **Settings > Camera > Record Video:** choose 4K at 30 fps, and turn **HDR Video off** (HDR frames come out washed out).
2. Lock focus and exposure: long-press the product in the Camera app until **AE/AF LOCK** shows.
3. Move **slowly**: about 20–30 seconds per full circle. Do one loop at a low angle, one at eye level, one looking down,
   all in one continuous video (about 60–90 s).
4. Keep the whole product in frame, filling about two thirds of it.
5. If the underside matters, flip the product and record a second, shorter video, then pass both with two `--video` flags.
6. On a turntable, keep the camera still and spin the product slowly (about 30 s per turn) against a plain background.

### Photo capture

60–150 photos, 3 heights (low, eye level, top-down), turntable steps of about 10–15°, fixed exposure, soft even light,
plain background. Use `--ordering sequential` for turntable sets.

## Hybrid routing

`pipeline/worker/src/routing.js` decides where each scan is reconstructed:

| Route | When | What happens |
|---|---|---|
| `device` | Self-serve tier with a capable device (LiDAR, iOS 17+, cool, charged, has storage) | Phone builds the model and uploads only the USDZ. If it fails QC and photos exist, it is re-queued as `server`. |
| `hybrid` | Standard tier with a capable device | Phone shows an instant preview; the server builds the final model from the photos. |
| `server` | Premium tier, Android, older iPhones, studio uploads | Photos are uploaded; a Mac worker builds the model. |

## Queue worker (Supabase)

1. Apply the migration: `supabase db push` (or paste the SQL into the dashboard).
2. Fill in `SUPABASE_URL` and `SUPABASE_SERVICE_ROLE_KEY` in `pipeline/worker/.env`.
3. On each processing Mac: `npm run worker`. Several Macs can share the queue safely.

Videos (`.mov`, `.mp4`) can go in the `photos/` folder alongside or instead of photos; the worker extracts frames
automatically. A 60–90 s 4K clip is about 300–600 MB, which is over Supabase's default 50 MB upload limit. Raise the
limit in the project's Storage settings and use resumable (TUS) uploads from the app.

The capture app or portal creates a `scan_jobs` row, uploads to `captures/<org_id>/<job_id>/photos/` (or `device/model.usdz`),
sets `photos_uploaded` / `device_model_uploaded`, then sets `status = 'queued'`. The worker publishes deliverables to the
public `models` bucket and writes their URLs into `outputs`.

## Viewer page (`viewer/`)

A static page built with Google's `<model-viewer>`. It lets people rotate and zoom the product, see its dimensions in cm,
open AR (WebXR or Scene Viewer on Android, Quick Look on iPhone), share it (native share sheet or WhatsApp), and copy
an embed code. View analytics go to Supabase.

```
viewer/?m=<org_id>/<job_id>            loads <modelsBase>/<org_id>/<job_id>/manifest.json (written by the worker)
viewer/?manifest=demo/manifest.json    a manifest on the same site (local testing)
...&embed=1                            model + AR button only, for iframes on retailer sites
```

- Set `modelsBase`, `supabaseUrl` and `supabaseAnonKey` in `viewer/config.js`.
- Run it locally with `python -m http.server 8080 --directory viewer`, then open `http://localhost:8080/?manifest=demo/manifest.json`.
- Rebuild the demo model with `cd pipeline/worker && node scripts/make-demo.js`.
- Analytics: the `view_events` table and the `model_stats` view (views, unique viewers, interaction rate, AR opens, shares).
- **Test on real phones before launch.** The GLBs use Meshopt and WebP compression. WebXR (Chrome on ARCore phones) and
  Quick Look (which uses the USDZ) are fine. Google's Scene Viewer fallback may not read these compressed GLBs, so if AR fails
  on some Android phones, publish an extra uncompressed `model-ar.glb` for Scene Viewer.

## Tests

```bash
cd pipeline/worker && npm test     # routing, quality checks, GLB optimisation (runs on any OS)
```

The Swift tool and Blender script need a Mac with Blender installed. They have not been run yet.

## Next steps

- [ ] First real scans on the Mac; tune `TARGET_TRIANGLES`, `TEXTURE_SIZE` and the QC limits
- [ ] Host the viewer (for example on Vercel) and test AR on real Android phones and iPhones
- [ ] Per-product share previews (Open Graph tags need a server-rendered page; this belongs in the portal)
- [ ] Retailer portal (Next.js + Supabase) with Paystack billing
- [ ] iOS capture app: guided `ObjectCaptureSession` capture with LiDAR depth and gravity, on-device reconstruction, background uploads (plan in `CLAUDE.md`)
