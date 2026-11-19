import Link from 'next/link';
import { formatBytes, formatDate, formatDims } from '../lib/format.js';
import { listScans } from '../lib/scans.js';
import QcBadge from './QcBadge.js';

// Reads the output folders on every request, so new pipeline runs show up on refresh.
export const dynamic = 'force-dynamic';

export default async function Home() {
  const scans = await listScans();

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
      </header>

      {scans.length === 0 ? (
        <p className="empty">
          No scans yet. Run <code>npm run process -- &lt;capture&gt; --sku TEST-001</code> in <code>pipeline/worker</code>.
        </p>
      ) : (
        <ul className="grid">
          {scans.map((scan) => (
            <li key={`${scan.source}/${scan.sku}`}>
              <Link href={`/scan/${scan.source}/${encodeURIComponent(scan.sku)}`} className="card">
                <div className="thumb">
                  {scan.manifest.poster
                    ? <img src={`${scan.base}/${scan.manifest.poster}`} alt="" loading="lazy" />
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
