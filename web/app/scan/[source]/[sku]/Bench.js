'use client';

import { useRouter } from 'next/navigation';
import { useEffect, useRef, useState } from 'react';

// Viewports to try the viewer at. Embed is the seller's <iframe> snippet (480 px tall, full width).
const DEVICES = [
  { id: 'phone', label: 'iPhone', width: 393, height: 852, device: true },
  { id: 'android', label: 'Small Android', width: 360, height: 740, device: true },
  { id: 'tablet', label: 'Tablet', width: 820, height: 1180, device: true },
  { id: 'desktop', label: 'Desktop', width: 1280, height: 800 },
  { id: 'embed', label: 'Embed', width: null, height: 480, embed: true },
];

// Lighting: the viewer's defaults (viewer/index.html) and seller-friendly starting points.
const DEFAULT_LIGHTING = { environment: 'neutral', exposure: 1, shadowIntensity: 1, shadowSoftness: 0.8, toneMapping: 'neutral' };
const PRESETS = [
  { id: 'studio', label: 'Studio', lighting: DEFAULT_LIGHTING },
  { id: 'bright', label: 'Bright', lighting: { environment: 'neutral', exposure: 1.35, shadowIntensity: 0.5, shadowSoftness: 1, toneMapping: 'neutral' } },
  { id: 'soft', label: 'Soft', lighting: { environment: 'neutral', exposure: 1.1, shadowIntensity: 0.6, shadowSoftness: 1, toneMapping: 'agx' } },
  { id: 'contrast', label: 'Contrast', lighting: { environment: 'legacy', exposure: 1, shadowIntensity: 1, shadowSoftness: 0.3, toneMapping: 'aces' } },
  { id: 'showroom', label: 'Showroom', lighting: { environment: 'legacy', exposure: 1.15, shadowIntensity: 0.8, shadowSoftness: 0.6, toneMapping: 'agx' } },
];
const sameLighting = (a, b) => Object.keys(DEFAULT_LIGHTING).every((k) => a[k] === b[k]);

const STAGE_PADDING = 48;
const MAX_HEIGHT = 760;

export default function Bench({ viewerPath, source, sku, savedLighting }) {
  const router = useRouter();
  const [deviceId, setDeviceId] = useState('phone');
  const [saved, setSaved] = useState({ ...DEFAULT_LIGHTING, ...savedLighting });
  const [lighting, setLighting] = useState(saved);
  const lightingRef = useRef(lighting);
  const [reloads, setReloads] = useState(0);
  const [stats, setStats] = useState({});
  const [stageWidth, setStageWidth] = useState(0);
  const stageRef = useRef(null);
  const frameRef = useRef(null);

  const device = DEVICES.find((d) => d.id === deviceId);
  // The full page in an iframe would count as embedded, so say which one we want.
  const src = `${viewerPath}&embed=${device.embed ? 1 : 0}`;

  // Shrink big viewports to fit, like a browser's device toolbar.
  useEffect(() => {
    const observer = new ResizeObserver(([entry]) => setStageWidth(entry.contentRect.width));
    observer.observe(stageRef.current);
    return () => observer.disconnect();
  }, []);

  // Live preview: push edits into the viewer in the frame (viewer.js exposes scanforgeApplyLighting).
  const applyLighting = (value) => frameRef.current?.contentWindow?.scanforgeApplyLighting?.(value);
  useEffect(() => {
    lightingRef.current = lighting;
    applyLighting(lighting);
  }, [lighting]);

  async function saveLighting() {
    // Default lighting is stored as no lighting, so manifests stay clean.
    const body = { lighting: sameLighting(lighting, DEFAULT_LIGHTING) ? null : lighting };
    const res = await fetch(`/api/scans/${source}/${encodeURIComponent(sku)}`, {
      method: 'PATCH',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(body),
    });
    if (!res.ok) throw new Error((await res.json().catch(() => null))?.error ?? `HTTP ${res.status}`);
    setSaved(lighting);
    // Re-shoot the thumbnail so cards show the new lighting (same angle as before).
    await updateThumbnail();
  }

  /** Snapshot the viewer in the frame and save it as the product thumbnail. */
  async function updateThumbnail({ currentView = false } = {}) {
    const snapshot = frameRef.current?.contentWindow?.scanforgeSnapshot;
    if (!snapshot) throw new Error('The viewer has not loaded yet.');
    const { dataUrl, orbit } = await snapshot(currentView ? { orbit: 'current' } : {});
    const png = await (await fetch(dataUrl)).blob();
    const query = orbit ? `?orbit=${encodeURIComponent(orbit)}` : '';
    const res = await fetch(`/api/scans/${source}/${encodeURIComponent(sku)}/thumbnail${query}`, {
      method: 'PUT',
      headers: { 'Content-Type': 'image/png' },
      body: png,
    });
    if (!res.ok) throw new Error((await res.json().catch(() => null))?.error ?? `HTTP ${res.status}`);
    router.refresh();
  }

  const width = device.width ?? Math.max(stageWidth - STAGE_PADDING, 320);
  const border = device.device ? 20 : 2;
  const scale = stageWidth
    ? Math.min(1, (stageWidth - STAGE_PADDING) / (width + border), MAX_HEIGHT / (device.height + border))
    : 1;

  // Same origin, so we can listen to the <model-viewer> inside the frame for load time and errors.
  function onFrameLoad() {
    setStats({ status: 'loading' });
    const win = frameRef.current?.contentWindow;
    const doc = frameRef.current?.contentDocument;
    const viewer = doc?.getElementById('viewer');
    if (!viewer) return setStats({ status: 'error', error: 'Viewer page did not load.' });

    const message = doc.getElementById('message');
    const read = () => {
      // viewer.js applies the saved lighting before the model loads; re-apply unsaved edits on top.
      applyLighting(lightingRef.current);
      const dims = viewer.getDimensions?.();
      setStats({
        status: 'loaded',
        // The frame's own clock starts when its navigation starts: page + manifest + GLB.
        ms: Math.round(win.performance.now()),
        dims: dims ? `${(dims.x * 100).toFixed(1)} × ${(dims.z * 100).toFixed(1)} × ${(dims.y * 100).toFixed(1)} cm` : null,
        ar: viewer.canActivateAR,
      });
    };
    if (viewer.loaded) return read();
    viewer.addEventListener('load', read, { once: true });
    viewer.addEventListener('error', () => setStats({ status: 'error', error: 'model-viewer could not load the GLB.' }), { once: true });
    // Manifest problems (missing file, bad link) show in the page's own message box.
    const watch = new MutationObserver(() => {
      if (!message.hidden) setStats({ status: 'error', error: message.textContent });
    });
    watch.observe(message, { attributes: true, attributeFilter: ['hidden'] });
  }

  return (
    <section>
      <div className="toolbar">
        <div className="seg" role="group" aria-label="Viewport">
          {DEVICES.map((d) => (
            <button key={d.id} type="button" aria-pressed={d.id === deviceId} onClick={() => setDeviceId(d.id)}>
              {d.label}
            </button>
          ))}
        </div>
        <button type="button" className="btn" onClick={() => setReloads((n) => n + 1)}>Reload</button>
        <a className="btn" href={src} target="_blank" rel="noreferrer">Open in new tab ↗</a>
      </div>

      <div className="stage" ref={stageRef}>
        <div className="frame-box" style={{ width: (width + border) * scale, height: (device.height + border) * scale }}>
          <div
            className={`frame${device.device ? '' : ' flat'}`}
            style={{ width: width + border, height: device.height + border, transform: `scale(${scale})` }}
          >
            <iframe
              key={`${src}#${reloads}`}
              ref={frameRef}
              src={src}
              title="Viewer preview"
              allow="xr-spatial-tracking; fullscreen; clipboard-write"
              onLoad={onFrameLoad}
            />
          </div>
        </div>
      </div>

      <p className="frame-label muted small">
        {device.label} · {Math.round(width)} × {device.height}
        {scale < 1 ? ` · shown at ${Math.round(scale * 100)}%` : ''}
      </p>

      <div className="stats">
        {stats.status === 'loading' && <span className="muted">Loading model…</span>}
        {stats.status === 'loaded' && (
          <>
            <span>Model shown after <b>{stats.ms} ms</b> <span className="muted">(cached files load faster; use Reload)</span></span>
            {stats.dims && <span>Measured <b>{stats.dims}</b></span>}
            <span>AR here: <b>{stats.ar ? 'available' : 'no (desktop)'}</b></span>
          </>
        )}
        {stats.status === 'error' && <span className="error">{stats.error}</span>}
      </div>

      <LightingPanel
        lighting={lighting}
        saved={saved}
        onChange={setLighting}
        onSave={saveLighting}
        onThumbnail={() => updateThumbnail({ currentView: true })}
      />
    </section>
  );
}

function LightingPanel({ lighting, saved, onChange, onSave, onThumbnail }) {
  const [state, setState] = useState({ busy: false, error: null, savedAt: null, note: null });
  const dirty = !sameLighting(lighting, saved);
  const set = (key, value) => onChange({ ...lighting, [key]: value });
  const preset = PRESETS.find((p) => sameLighting(p.lighting, lighting));

  async function run(action, note) {
    setState({ busy: true, error: null, savedAt: null, note: null });
    try {
      await action();
      setState({ busy: false, error: null, savedAt: Date.now(), note });
    } catch (err) {
      setState({ busy: false, error: err.message, savedAt: null, note: null });
    }
  }
  const save = () => run(onSave, 'Saved: shoppers see this lighting, thumbnail updated');

  return (
    <section className="lighting">
      <div className="lighting-head">
        <h2>Lighting</h2>
        <span className="muted small">
          {dirty ? 'Unsaved: only you see this' : state.note ?? 'What shoppers see'}
        </span>
      </div>

      <div className="seg presets" role="group" aria-label="Lighting presets">
        {PRESETS.map((p) => (
          <button key={p.id} type="button" aria-pressed={preset?.id === p.id} onClick={() => onChange(p.lighting)}>
            {p.label}
          </button>
        ))}
      </div>

      <div className="controls">
        <Slider label="Brightness" min={0.3} max={2.5} step={0.05} value={lighting.exposure}
          format={(v) => `${Math.round(v * 100)}%`} onChange={(v) => set('exposure', v)} />
        <Slider label="Shadow strength" min={0} max={1} step={0.05} value={lighting.shadowIntensity}
          format={(v) => `${Math.round(v * 100)}%`} onChange={(v) => set('shadowIntensity', v)} />
        <Slider label="Shadow softness" min={0} max={1} step={0.05} value={lighting.shadowSoftness}
          format={(v) => `${Math.round(v * 100)}%`} onChange={(v) => set('shadowSoftness', v)} />

        <label className="control">
          <span>Environment</span>
          <select value={lighting.environment} onChange={(e) => set('environment', e.target.value)}>
            <option value="neutral">Soft studio</option>
            <option value="legacy">Bright room (stronger reflections)</option>
          </select>
        </label>
        <label className="control">
          <span>Colour response</span>
          <select value={lighting.toneMapping} onChange={(e) => set('toneMapping', e.target.value)}>
            <option value="neutral">True colour (neutral)</option>
            <option value="agx">Soft highlights (AgX)</option>
            <option value="aces">Punchy contrast (ACES)</option>
          </select>
        </label>
      </div>

      <div className="lighting-actions">
        <button type="button" className="btn primary" onClick={save} disabled={!dirty || state.busy}>
          {state.busy ? 'Saving…' : 'Save for shoppers'}
        </button>
        <button type="button" className="btn" onClick={() => onChange(saved)} disabled={!dirty || state.busy}>
          Undo changes
        </button>
        <button type="button" className="btn" disabled={dirty || state.busy}
          title={dirty ? 'Save the lighting first' : 'Rotate the preview to the angle you want, then click'}
          onClick={() => run(onThumbnail, 'Thumbnail updated from the current view')}>
          Use this view as thumbnail
        </button>
        {state.error && <span className="error small">{state.error}</span>}
      </div>
    </section>
  );
}

function Slider({ label, min, max, step, value, format, onChange }) {
  return (
    <label className="control">
      <span>{label} <b>{format(value)}</b></span>
      <input type="range" min={min} max={max} step={step} value={value}
        onChange={(e) => onChange(Math.round(Number(e.target.value) * 100) / 100)} />
    </label>
  );
}
