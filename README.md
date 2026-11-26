# ScanForge

Turn a product into a web- and AR-ready 3D model with an iPhone and a Mac.

A seller scans a product with the **ScanForge Capture** iPhone app (guided, LiDAR, true scale). The phone can build a
quick model itself, or send the photos to a **studio Mac**, which builds a sharper model and cleans it up. What comes
out is small enough for mobile data:

- `model.glb`: compressed web model, usually 0.5–2 MB, for the viewer page and Android AR
- `model.usdz`: for iPhone AR Quick Look
- `poster.webp` and `spin.mp4`: a product image and a 360° video for WhatsApp/Instagram
- a **viewer page** where shoppers can rotate the product, see it in their room (AR), share it, or embed it

How the parts fit together, the file formats and the design decisions are in
**[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)**.

```
iPhone app ──(photos or phone-built model, over Wi-Fi)──► Mac: Object Capture ► Blender cleanup ► GLB optimise ► QC
                                                                                                        │
                                          shoppers ◄── viewer page (model-viewer: 3D, AR, share) ◄──────┘
```

## What's in the repo

| Path | What it is |
|---|---|
| `ios/ScanForgeCapture/` | iPhone app (SwiftUI): guided capture, build on iPhone, send to Mac, lighting, downloads |
| `pipeline/photogrammetry/` | `scanforge`: Swift CLI around Apple's `PhotogrammetrySession` (macOS) |
| `pipeline/blender/cleanup.py` | Headless Blender: cut background fringe and debris, decimate, rescale, ground, export, turntable |
| `pipeline/worker/` | Node: runs the whole pipeline, compresses the GLB, quality checks, local CLI, queue worker |
| `web/` | Next.js test bench on the Mac: receives uploads from the app, previews and edits products |
| `viewer/` | Static viewer page (Google `<model-viewer>`, self-hosted) |
| `supabase/migrations/` | Database for the hosted version: orgs, scan job queue, storage, analytics (not run yet) |

## Requirements

| For | You need |
|---|---|
| The Mac pipeline and bench | A Mac with **Apple silicon** (Object Capture needs it), recent macOS, Xcode (Swift toolchain), Node 20+, Blender 4.2+ (tested with 5.3), ffmpeg |
| The iPhone app | An **iPhone or iPad Pro with LiDAR** (iPhone 12 Pro or newer Pro), iOS 17+, a USB cable, and an Apple ID (a free account works) |

The iPhone and the Mac must be on the **same Wi-Fi network** to send scans.

## Install

### 1. Mac tools

```bash
xcode-select --install          # or install Xcode from the App Store (needed for the iPhone app)
brew install node ffmpeg
brew install --cask blender
```

The pipeline looks for Blender at `/Applications/Blender.app`. If it's elsewhere, set `BLENDER_BIN` in
`pipeline/worker/.env`.

### 2. Clone and build

```bash
git clone https://github.com/thatboyjesse/scanforge.git
cd scanforge

# Reconstruction CLI
cd pipeline/photogrammetry && swift build -c release && cd -

# Pipeline
cd pipeline/worker && npm install && cp .env.example .env && npm test && cd -

# Test bench
cd web && npm install && cd -
```

`npm test` should report all tests passing. If `swift build` fails with a package cache error, run
`swift build -c release --disable-dependency-cache`.

### 3. iPhone app

1. Plug the iPhone into the Mac and unlock it. Tap **Trust** if it asks.
2. Open `ios/ScanForgeCapture.xcodeproj` in Xcode.
3. Select the **ScanForgeCapture** target, go to **Signing & Capabilities**, and set:
   - **Team**: your Apple ID (Xcode → Settings → Accounts to add one; a free "Personal Team" works);
   - **Bundle Identifier**: change it to something unique, such as `com.yourname.scanforge.capture`.
4. Choose your iPhone as the run destination and press **▶ Run**.
5. On the iPhone:
   - turn on **Settings → Privacy & Security → Developer Mode** if asked (the phone restarts);
   - then **Settings → General → VPN & Device Management → your Apple ID → Trust**.

> With a free Apple ID, the app stops opening after **7 days**. Run it from Xcode again to renew it. A paid Apple
> Developer account makes it last a year.

From the command line, once a team is set:

```bash
cd ios
xcodebuild -project ScanForgeCapture.xcodeproj -scheme ScanForgeCapture \
  -destination 'id=<your iPhone UDID>' -allowProvisioningUpdates -allowProvisioningDeviceRegistration build
xcrun devicectl device install app --device <UDID> <path to the built ScanForgeCapture.app>
```

`xcrun devicectl list devices` shows the UDID.

## Run

### Start the Mac side

```bash
cd web && npm run dev
```

Open **http://localhost:3000**. It's the test bench: every product, uploads from the phone, and the viewer at
phone, tablet and desktop sizes. Keep it running while you scan; the phone sends to it. If macOS asks whether `node`
may accept incoming connections, choose **Allow**.

### Connect the iPhone app (once)

In the app, tap **⋯ → Mac address… → Scan QR code on the Mac** and scan the code at the top right of the bench.
Allow **Local Network** access when iOS asks. It should say **Connected**.

### Scan a product

1. Put the product on a **plain, smooth, matte surface** in **soft, even light** (no direct sun or hard shadows).
2. In the app, tap **New capture**, fit the box to the product, tap **Start capture**.
3. Walk slowly around it until the ring fills. Then follow the passes the app suggests: **from above** (the top),
   then **flip** it for the underside. Tap **Close-up** over logos, labels and stitching.
4. Then either:
   - **Build** on the iPhone (about 1–2 minutes, Apple's "reduced" detail), or
   - **⋯ → Send photos to Mac** for the best quality (built on the Mac in about 3 minutes, 4096 textures).
5. On the bench, the product appears under **From iPhone**, then in the product list. Open it to check it in the
   viewer, adjust **Lighting**, rename it, download it (including a copy for Blender), or scan the QR code to try AR
   on a phone.

If a Mac build fails (black, shiny or plain products), use **Retry on Mac** in the app or on the bench, with
**Hard product** on.

### Command line (no app)

```bash
cd pipeline/worker
npm run process -- ~/Downloads/Capture-2026-11-19-164226.zip --sku MUG-001   # capture AirDropped from the app
npm run process -- ~/scans/mug-photos --sku MUG-001                          # folder of photos
npm run process -- --video mug.mov --sku MUG-001 --size-cm 12                # phone video (give the real size)
npm run process -- --device-model scan.usdz --sku MUG-001                    # model built on an iPhone
```

Useful options: `--detail preview|reduced|medium|full|raw`, `--sensitivity high` (hard products), `--name "Mug"`,
`--size-cm 12` (rescale to the real longest side), `--remove-base` (cut a scanned turntable or floor), `--out <dir>`.
Results go to `output/<SKU>/` (or `pipeline/worker/output/`). Exit code 3 means the model was built but failed a
quality check; `report.json` says which. The bench lists these too.

Video works, but without LiDAR the scale is a guess: always pass `--size-cm`. Turn **HDR Video off**, move slowly
(about 20–30 s per circle) and do loops at three heights.

### Viewer on its own

```bash
python3 -m http.server 8080 --directory viewer
# open http://localhost:8080/?manifest=demo/manifest.json
```

For a hosted version, set `modelsBase`, `supabaseUrl` and `supabaseAnonKey` in `viewer/config.js`.

## Tests

```bash
cd pipeline/worker && npm test
```

## Troubleshooting

| Problem | Fix |
|---|---|
| The app says it can't reach the Mac | Same Wi-Fi on both; `npm run dev` running in `web/`; Local Network allowed for ScanForge in iOS Settings; rescan the bench's QR |
| The app won't open ("Untrusted Developer" / "no longer available") | Trust the developer in Settings → General → VPN & Device Management, or reinstall from Xcode (free accounts expire after 7 days) |
| Floor or cloth stuck to the bottom of the model | Rescan in soft light on a smooth surface. The Mac cleanup cuts most of it; the phone's own model isn't cleaned |
| Mac build fails with "error 6" | Retry with **Hard product** (black, shiny or plain products) |
| Bench shows old behaviour after editing `web/lib/` | Restart `npm run dev` |

## Status

Working end to end on one studio Mac and one iPhone 14 Pro Max: capture, phone builds, Wi-Fi transfer, Mac builds,
cleanup, the bench and the viewer. **Not yet done or tested:** hosting the viewer publicly, Android AR with the
compressed GLBs, the Supabase backend and queue worker, and authentication (the bench is for a trusted network
only). The iPhone's `model.usdz` is Apple's raw output and isn't cleaned like the GLB. See
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for details.
