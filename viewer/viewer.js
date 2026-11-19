import { config } from './config.js';

// Decoder for Meshopt-compressed GLBs (what the pipeline produces), self-hosted next to this file.
const MESHOPT_DECODER = new URL('vendor/meshopt_decoder.js', import.meta.url).href;

const $ = (id) => document.getElementById(id);
const viewer = $('viewer');
const params = new URLSearchParams(location.search);
// Inside an iframe means embedded, unless ?embed=0 says otherwise (the web/ test bench previews the full page in one).
const embedded = params.has('embed') ? params.get('embed') === '1' : window.self !== window.top;
const modelPath = params.get('m'); // "<org_id>/<job_id>"

if (embedded) document.documentElement.classList.add('embed');
$('brand').textContent = config.brandName ? `3D by ${config.brandName}` : '';

// ---------------------------------------------------------------- manifest

/** Where to load the manifest from. `?manifest=` is limited to this site or the models bucket. */
function manifestUrl() {
  if (modelPath && config.modelsBase) {
    if (!/^[\w-]+\/[\w-]+$/.test(modelPath)) throw new Error('Invalid model link.');
    return new URL(`${config.modelsBase.replace(/\/$/, '')}/${modelPath}/manifest.json`);
  }
  const raw = params.get('manifest');
  if (!raw) throw new Error('No product selected.');
  const url = new URL(raw, location.href);
  const allowed = [location.origin];
  if (config.modelsBase) allowed.push(new URL(config.modelsBase).origin);
  if (!allowed.includes(url.origin)) throw new Error('This model link is not allowed.');
  return url;
}

async function loadManifest() {
  const url = manifestUrl();
  const res = await fetch(url, { cache: 'no-cache' });
  if (!res.ok) throw new Error('This product could not be found.');
  const manifest = await res.json();
  if (!manifest.glb) throw new Error('This product has no 3D model yet.');
  const resolve = (file) => (file ? new URL(file, url).href : null);
  return {
    ...manifest,
    glb: resolve(manifest.glb),
    usdz: resolve(manifest.usdz),
    poster: resolve(manifest.poster),
    thumbnail: resolve(manifest.thumbnail),
  };
}

// ---------------------------------------------------------------- analytics

// crypto.randomUUID only exists on secure pages (https, localhost); plain http on the LAN
// (phones testing against the Mac, the iOS app's preview) needs the fallback.
const randomId = () =>
  crypto.randomUUID?.() ?? `${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 12)}`;

const session = (() => {
  try {
    let id = sessionStorage.getItem('sf_session');
    if (!id) sessionStorage.setItem('sf_session', (id = randomId()));
    return id;
  } catch {
    return randomId();
  }
})();

const platform = /iPhone|iPad|iPod/.test(navigator.userAgent) ||
  (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1)
  ? 'ios'
  : /Android/.test(navigator.userAgent) ? 'android' : 'desktop';

const sent = new Set();
function track(event, { once = true } = {}) {
  if (once && sent.has(event)) return;
  sent.add(event);
  if (!config.supabaseUrl || !config.supabaseAnonKey || !modelPath) return;
  const [orgId, jobId] = modelPath.split('/');
  let referrer = null;
  try { referrer = document.referrer ? new URL(document.referrer).hostname : null; } catch { /* ignore */ }
  fetch(`${config.supabaseUrl}/rest/v1/view_events`, {
    method: 'POST',
    keepalive: true,
    headers: {
      apikey: config.supabaseAnonKey,
      Authorization: `Bearer ${config.supabaseAnonKey}`,
      'Content-Type': 'application/json',
      Prefer: 'return=minimal',
    },
    body: JSON.stringify({ org_id: orgId, job_id: jobId, event, session_id: session, platform, embedded, referrer }),
  }).catch(() => {});
}

// ---------------------------------------------------------------- UI

let toastTimer;
function toast(text) {
  const el = $('toast');
  el.textContent = text;
  el.classList.add('show');
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => el.classList.remove('show'), 2200);
}

function showMessage(text) {
  viewer.hidden = true;
  $('panel').hidden = true;
  $('message').textContent = text;
  $('message').hidden = false;
}

function formatDims(size) {
  if (!size) return '';
  const cm = (m) => (m * 100 >= 10 ? Math.round(m * 100) : (m * 100).toFixed(1));
  return `W ${cm(size.width)} × D ${cm(size.depth)} × H ${cm(size.height)} cm`;
}

/** Link to the full viewer page for this product (never the embed form). */
function shareUrl() {
  const url = new URL(location.href);
  url.searchParams.delete('embed');
  return url.href;
}

function embedCode() {
  const url = new URL(shareUrl());
  url.searchParams.set('embed', '1');
  const safe = url.href.replace(/"/g, '&quot;');
  return `<iframe src="${safe}" title="3D product view" width="100%" height="480" style="border:0;border-radius:12px" allow="xr-spatial-tracking; fullscreen" loading="lazy"></iframe>`;
}

async function copy(text) {
  try {
    await navigator.clipboard.writeText(text);
    return true;
  } catch {
    const area = Object.assign(document.createElement('textarea'), { value: text });
    document.body.append(area);
    area.select();
    const ok = document.execCommand('copy');
    area.remove();
    return ok;
  }
}

$('share').addEventListener('click', async () => {
  track('share', { once: false });
  const title = $('name').textContent;
  const url = shareUrl();
  if (navigator.share) {
    try { await navigator.share({ title, text: `See ${title} in 3D`, url }); } catch { /* cancelled */ }
    return;
  }
  window.open(`https://wa.me/?text=${encodeURIComponent(`See ${title} in 3D: ${url}`)}`, '_blank', 'noopener');
});

$('embed').addEventListener('click', async () => {
  track('embed_copy', { once: false });
  toast((await copy(embedCode())) ? 'Embed code copied' : 'Could not copy');
});

$('ar-launch').addEventListener('click', () => track('ar_click', { once: false }));

// ---------------------------------------------------------------- lighting

// Optional `lighting` in the manifest, set per product on the bench (web/). Anything missing or
// out of range keeps the defaults in index.html. Shape:
//   { environment: 'neutral'|'legacy', exposure: 0.2-3, shadowIntensity: 0-1, shadowSoftness: 0-1,
//     toneMapping: 'neutral'|'aces'|'agx' }
const range = (min, max) => (v) => (typeof v === 'number' && v >= min && v <= max ? String(v) : null);
const oneOf = (...allowed) => (v) => (allowed.includes(v) ? v : null);
const LIGHTING = {
  environment: ['environment-image', oneOf('neutral', 'legacy')],
  exposure: ['exposure', range(0.2, 3)],
  shadowIntensity: ['shadow-intensity', range(0, 1)],
  shadowSoftness: ['shadow-softness', range(0, 1)],
  toneMapping: ['tone-mapping', oneOf('neutral', 'aces', 'agx')],
};
const DEFAULT_LIGHTING = Object.fromEntries(
  Object.entries(LIGHTING).map(([key, [attr]]) => [key, viewer.getAttribute(attr)]),
);

function applyLighting(lighting = {}) {
  for (const [key, [attr, check]] of Object.entries(LIGHTING)) {
    const value = check(lighting?.[key]) ?? DEFAULT_LIGHTING[key];
    if (value == null) viewer.removeAttribute(attr);
    else viewer.setAttribute(attr, value);
  }
}

// The bench previews lighting edits live through this before they are saved.
window.scanforgeApplyLighting = applyLighting;

// ---------------------------------------------------------------- thumbnail

// Product shot the bench and the iOS app save as the thumbnail after a lighting change, so cards
// show the lighting shoppers get. Taken from manifest.thumbnailOrbit (an angle someone chose), or a
// three-quarter view, unless `orbit: 'current'` keeps the view on screen.
const DEFAULT_SHOT_ORBIT = '-25deg 72deg auto';
const SHOT_PIXELS = 1024; // rendered size, whatever size the viewer has on screen
let thumbnailOrbit = null;

async function snapshot({ orbit } = {}) {
  if (!viewer.loaded) await new Promise((r) => viewer.addEventListener('load', r, { once: true }));
  const { theta, phi, radius } = viewer.getCameraOrbit();
  const current = `${theta}rad ${phi}rad ${radius}m`;
  const shotOrbit = orbit === 'current' ? current : orbit ?? thumbnailOrbit ?? DEFAULT_SHOT_ORBIT;

  const autoRotate = viewer.autoRotate;
  viewer.autoRotate = false;
  // Render at SHOT_PIXELS: model-viewer draws at its CSS size x devicePixelRatio, so size the
  // element for the shot and put it back afterwards. It must stay on screen (model-viewer stops
  // rendering when it isn't intersecting the viewport), so it's made invisible instead.
  const style = viewer.getAttribute('style');
  const cssSize = SHOT_PIXELS / (window.devicePixelRatio || 1);
  viewer.style.cssText += `;position:fixed;left:0;top:0;width:${cssSize}px;height:${cssSize}px;opacity:0;pointer-events:none;`;
  await new Promise((r) => setTimeout(r, 150)); // let model-viewer notice the resize
  viewer.resetTurntableRotation(0);
  viewer.cameraOrbit = shotOrbit;
  viewer.jumpCameraToGoal();
  await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)));
  const blob = await viewer.toBlob({ mimeType: 'image/png', idealAspect: true });

  if (style == null) viewer.removeAttribute('style');
  else viewer.setAttribute('style', style);
  viewer.cameraOrbit = current;
  viewer.jumpCameraToGoal();
  viewer.autoRotate = autoRotate;
  const dataUrl = await new Promise((r) => {
    const reader = new FileReader();
    reader.onload = () => r(reader.result);
    reader.readAsDataURL(blob);
  });
  return { dataUrl, orbit: orbit === 'current' ? current : null };
}

window.scanforgeSnapshot = snapshot;

// ---------------------------------------------------------------- viewer

viewer.addEventListener('progress', (e) => {
  const p = e.detail.totalProgress;
  $('progress').querySelector('span').style.width = `${Math.round(p * 100)}%`;
  $('progress').classList.toggle('done', p >= 1);
});

viewer.addEventListener('camera-change', (e) => {
  if (e.detail.source === 'user-interaction') track('interact');
});

viewer.addEventListener('ar-status', (e) => {
  if (e.detail.status === 'session-started') track('ar_open');
});

viewer.addEventListener('error', () => showMessage('The 3D model failed to load. Check your connection and try again.'));

viewer.addEventListener('load', () => {
  track('view');
  if (!$('dims').textContent) {
    const d = viewer.getDimensions();
    const text = formatDims({ width: d.x, height: d.y, depth: d.z });
    $('dims').textContent = text;
    $('dims').hidden = !text;
  }
  // AR only works on phones/tablets; tell desktop visitors how to get it.
  $('hint').hidden = embedded || viewer.canActivateAR;
}, { once: true });

async function start() {
  await customElements.whenDefined('model-viewer');
  customElements.get('model-viewer').meshoptDecoderLocation = MESHOPT_DECODER;

  let manifest;
  try {
    manifest = await loadManifest();
  } catch (err) {
    showMessage(err.message);
    return;
  }

  document.title = `${manifest.name} · 3D view`;
  $('name').textContent = manifest.name;
  $('sku').textContent = manifest.sku && manifest.sku !== manifest.name ? `SKU ${manifest.sku}` : '';
  const dims = formatDims(manifest.sizeMeters);
  $('dims').textContent = dims;
  $('dims').hidden = !dims;
  $('panel').hidden = false;

  applyLighting(manifest.lighting);
  viewer.alt = `3D model of ${manifest.name}`;
  // The lit thumbnail matches what loads next; the pipeline's Blender poster is the fallback.
  thumbnailOrbit = manifest.thumbnailOrbit ?? null;
  if (manifest.thumbnail || manifest.poster) viewer.poster = manifest.thumbnail ?? manifest.poster;
  if (manifest.usdz) viewer.iosSrc = manifest.usdz;
  viewer.src = manifest.glb;
}

start();
