import Link from 'next/link';
import { formatBytes, formatDate, formatDims } from '../lib/format.js';
import { headers } from 'next/headers';
import QRCode from 'qrcode';
import { lanAddress, listScans, localHost } from '../lib/scans.js';
import { listUploads, logTail } from '../lib/uploads.js';
import AutoRefresh from './AutoRefresh.js';
import RetryUpload from './RetryUpload.js';
import QcBadge from './QcBadge.js';
import { DeleteScanButton } from './ScanActions.js';

/** The app's BuildSettings, as on its Build history screen. */
function phoneBuildSummary({ settings: s = {}, preset, rating }) {
  const parts = [s.sharpness ? `sharpness ${Math.round(s.sharpness * 100)}%` : 'no sharpening'];
  if (s.hardProduct) parts.push('hard product');
  if (s.photosInOrder) parts.push('photos in order');
  if (s.removeBackground === false) parts.push('background kept');
  return `${preset ?? 'custom'}: ${parts.join(', ')}${rating ? (rating > 0 ? ' 👍' : ' 👎') : ''}`;
}

const UPLOAD_STATES = {
  processing: { label: 'Processing…', className: 'none' },
  done: { label: 'Ready', className: 'pass' },
  'qc-failed': { label: 'QC fail', className: 'fail' },
  failed: { label: 'Failed', className: 'fail' },
};

// Reads the output folders on every request, so new pipeline runs show up on refresh.
export const dynamic = 'force-dynamic';

export default async function Home() {
  const scans = await listScans();
  const uploads = await listUploads();
  const failedLogs = Object.fromEntries(
    await Promise.all(uploads.filter((u) => u.state === 'failed').map(async (u) => [u.id, await logTail(u.id)])),
  );
  const host = (await headers()).get('host') ?? 'localhost:3000';
  const port = host.includes(':') ? host.split(':').pop() : '80';
  const ip = lanAddress();
  const host_ = localHost();
  const phoneAddress = host_ ? `${host_}:${port}` : null;
  // Scanned with the iPhone camera, this opens ScanForge Capture and fills in the Mac address.
  const setupLink = phoneAddress ? `scanforge://mac?address=${encodeURIComponent(phoneAddress)}` : null;
  const setupQr = setupLink ? await QRCode.toString(setupLink, { type: 'svg', margin: 0 }) : null;

  return (
    <main className="page">
      <header className="top">
        <div>
          <h1>Viewer test bench</h1>
          <p className="muted">
            Local scans from <code>output/</code> and <code>pipeline/worker/output/</code>. Pick one to try the
            viewer at phone, tablet and desktop sizes, embedded, and on your phone in AR.
          </p>
        </div>
        {phoneAddress && (
          <div className="address">
            <div className="address-qr" dangerouslySetInnerHTML={{ __html: setupQr }} />
            <div className="address-text">
              <span className="muted small">Scan to connect the iPhone app</span>
              <code>{phoneAddress}</code>
              <span className="muted small">{ip ? `IP right now: ${ip}:${port} · ` : ''}or type it under ⋯ → Mac address</span>
            </div>
          </div>
        )}
      </header>

      <AutoRefresh active={uploads.some((u) => u.state === 'processing')} />

      {uploads.length > 0 && (
        <section className="uploads">
          <h2>From iPhone</h2>
          <ul>
            {uploads.slice(0, 8).map((u) => {
              const state = UPLOAD_STATES[u.state] ?? UPLOAD_STATES.failed;
              const ready = u.state === 'done' || u.state === 'qc-failed';
              return (
                <li key={u.id}>
                  <div className="upload-main">
                    {ready ? <Link href={`/scan/output/${encodeURIComponent(u.id)}`}><strong>{u.name ?? u.id}</strong></Link> : <strong>{u.name ?? u.id}</strong>}
                    <span className="muted small">
                      {[u.kind === 'photos' ? `photos, ${u.options?.detail ?? 'medium'} detail${u.options?.sensitivity === 'high' ? ', hard product' : ''}` : 'phone model',
                        u.attempts > 1 && `attempt ${u.attempts}`, u.device, u.photos && `${u.photos} photos`,
                        u.kind !== 'photos' && u.onDeviceSeconds && `built on phone in ${u.onDeviceSeconds}s`,
                        u.phoneBuild && phoneBuildSummary(u.phoneBuild),
                        formatBytes(u.bytes), `received ${formatDate(u.receivedAt)}`].filter(Boolean).join(' · ')}
                    </span>
                    {u.state === 'processing' && (
                      <div className="bar" role="progressbar" aria-valuemin={0} aria-valuemax={100}
                        aria-valuenow={Math.round((u.progress ?? 0) * 100)} aria-label={u.stage}>
                        <span style={{ width: `${Math.round((u.progress ?? 0) * 100)}%` }} />
                        <em>{u.stage} · {Math.round((u.progress ?? 0) * 100)}%</em>
                      </div>
                    )}
                    {u.state === 'failed' && u.error && <span className="error small">{u.error}</span>}
                    {(u.state === 'failed' || u.state === 'qc-failed') && <RetryUpload id={u.id} kind={u.kind} options={u.options} />}
                    {failedLogs[u.id] && (
                      <details>
                        <summary className="muted small">Log</summary>
                        <pre className="log">{failedLogs[u.id]}</pre>
                      </details>
                    )}
                  </div>
                  <span className={`badge ${state.className}`}>{state.label}</span>
                </li>
              );
            })}
          </ul>
        </section>
      )}

      {scans.length === 0 ? (
        <p className="empty">
          No scans yet. Run <code>npm run process -- &lt;capture&gt; --sku TEST-001</code> in <code>pipeline/worker</code>.
        </p>
      ) : (
        <ul className="grid">
          {scans.map((scan) => (
            <li key={`${scan.source}/${scan.sku}`} className="card-wrap">
              <DeleteScanButton source={scan.source} sku={scan.sku} name={scan.manifest.name} afterDelete="refresh" compact />
              <Link href={`/scan/${scan.source}/${encodeURIComponent(scan.sku)}`} className="card">
                <div className="thumb">
                  {scan.manifest.thumbnail || scan.manifest.poster
                    ? <img src={`${scan.base}/${scan.manifest.thumbnail ?? scan.manifest.poster}?v=${encodeURIComponent(scan.updatedAt)}`} alt="" loading="lazy" />
                    : <span className="muted small">No poster</span>}
                </div>
                <div className="card-body">
                  <div className="card-title">
                    <strong>{scan.manifest.name}</strong>
                    <QcBadge report={scan.report} />
                  </div>
                  <div className="muted small">
                    {[formatDims(scan.manifest.sizeMeters), formatBytes(scan.glbBytes)].filter(Boolean).join(' · ')}
                  </div>
                  <div className="muted small">
                    {scan.source === 'worker' ? 'pipeline/worker/output' : 'output'} · {formatDate(scan.updatedAt)}
                  </div>
                </div>
              </Link>
            </li>
          ))}
        </ul>
      )}
    </main>
  );
}
