'use client';

import { useEffect, useRef, useState } from 'react';

// Viewports to try the viewer at. Embed is the seller's <iframe> snippet (480 px tall, full width).
const DEVICES = [
  { id: 'phone', label: 'iPhone', width: 393, height: 852, device: true },
  { id: 'android', label: 'Small Android', width: 360, height: 740, device: true },
  { id: 'tablet', label: 'Tablet', width: 820, height: 1180, device: true },
  { id: 'desktop', label: 'Desktop', width: 1280, height: 800 },
  { id: 'embed', label: 'Embed', width: null, height: 480, embed: true },
];

const STAGE_PADDING = 48;
const MAX_HEIGHT = 760;

export default function Bench({ viewerPath }) {
  const [deviceId, setDeviceId] = useState('phone');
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
    </section>
  );
}
