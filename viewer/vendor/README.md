# Vendored viewer libraries

Served with the viewer instead of from a CDN, so the page works on slow or filtered networks
(the jsdelivr copy took 30 s+ to arrive, and stalled entirely in the iOS app's WKWebView).

| File | Source | Licence |
|---|---|---|
| `model-viewer.min.js` | `@google/model-viewer@4.0.0/dist/model-viewer.min.js` | BSD-3-Clause / Apache-2.0 (`model-viewer.LICENSE`) |
| `meshopt_decoder.js` | `meshoptimizer@0.22.0/meshopt_decoder.js` | MIT (`meshoptimizer.LICENSE.md`) |

To upgrade, download the new versions from the same paths on cdn.jsdelivr.net and update this table.
model-viewer only reaches out to gstatic.com for Draco/KTX2 decoders, which our GLBs don't use.
