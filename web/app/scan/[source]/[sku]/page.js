import Link from 'next/link';
import { headers } from 'next/headers';
import { notFound } from 'next/navigation';
import QRCode from 'qrcode';
import { formatBytes, formatDate, formatDims } from '../../../../lib/format.js';
import { getScan, localHost } from '../../../../lib/scans.js';
import QcBadge from '../../../QcBadge.js';
import { DeleteScanButton, EditableName } from '../../../ScanActions.js';
import Bench from './Bench.js';

export const dynamic = 'force-dynamic';

export async function generateMetadata({ params }) {
  const { sku } = await params;
  return { title: `${decodeURIComponent(sku)} · Viewer test bench` };
}

export default async function ScanPage({ params }) {
  const { source, sku } = await params;
  const scan = await getScan(source, decodeURIComponent(sku));
  if (!scan) notFound();

  const viewerPath = `/viewer/index.html?manifest=${encodeURIComponent(`${scan.base}/manifest.json`)}`;

  // Phone link: same server, but on this Mac's Wi-Fi address instead of localhost.
  const host = (await headers()).get('host') ?? 'localhost:3000';
  const port = host.includes(':') ? host.split(':').pop() : '80';
  const macHost = localHost();
  const phoneUrl = macHost ? `http://${macHost}:${port}${viewerPath}` : null;
  const qrSvg = phoneUrl ? await QRCode.toString(phoneUrl, { type: 'svg', margin: 0 }) : null;

  const { manifest, report } = scan;
  const cleanup = report?.cleanup;

  return (
    <main className="page">
      <header className="top">
        <div>
          <Link href="/" className="back">← All scans</Link>
          <EditableName source={scan.source} sku={scan.sku} name={manifest.name} />
          <p className="muted small">
            {scan.source === 'worker' ? 'pipeline/worker/output' : 'output'}/{scan.sku} · updated {formatDate(scan.updatedAt)}
          </p>
        </div>
        <div className="header-actions">
          <QcBadge report={report} />
          <DeleteScanButton source={scan.source} sku={scan.sku} name={manifest.name} />
        </div>
      </header>

      <div className="bench">
        <Bench viewerPath={viewerPath} source={scan.source} sku={scan.sku} savedLighting={manifest.lighting} />

        <aside className="side">
          <section className="panel">
            <h2>Test on your phone</h2>
            {phoneUrl ? (
              <>
                <div className="qr" dangerouslySetInnerHTML={{ __html: qrSvg }} />
                <p className="small muted" style={{ margin: 0 }}>
                  Scan with the phone camera (same Wi-Fi as this Mac), then tap <b>View in your room</b> to test AR.
                </p>
                <a className="url" href={phoneUrl}>{phoneUrl}</a>
              </>
            ) : (
              <p className="small muted">No Wi-Fi address found. Connect this Mac to the same network as your phone.</p>
            )}
          </section>

          <section className="panel">
            <h2>Model</h2>
            <dl className="rows">
              <div><dt>Size</dt><dd>{formatDims(manifest.sizeMeters) || '–'}</dd></div>
              <div><dt>GLB</dt><dd>{formatBytes(scan.glbBytes)}</dd></div>
              <div><dt>Triangles</dt><dd>{report?.model?.triangles?.toLocaleString() ?? '–'}</dd></div>
              <div><dt>Rescaled</dt><dd>{cleanup?.scaleFactor ? `× ${cleanup.scaleFactor}` : 'no'}</dd></div>
              <div><dt>Source</dt><dd>{report?.source ?? '–'}</dd></div>
              <div><dt>Photos used</dt><dd>{report?.capture?.images ?? '–'}</dd></div>
              <div><dt>Processing</dt><dd>{report?.seconds != null ? `${report.seconds} s` : '–'}</dd></div>
            </dl>
          </section>

          {report?.quality && (
            <section className="panel">
              <h2>Quality checks</h2>
              <ul className="checks">
                {report.quality.checks.map((check) => (
                  <li key={check.name}>
                    <span className={check.pass ? 'ok' : 'bad'}>{check.pass ? '✓' : '✕'} {check.name}</span>
                    <span className="muted">{check.limit === true ? '' : String(check.limit)}</span>
                  </li>
                ))}
              </ul>
            </section>
          )}

          {manifest.video && (
            <section className="panel">
              <h2>Spin video</h2>
              <video src={`${scan.base}/${manifest.video}`} autoPlay loop muted playsInline />
            </section>
          )}

          <section className="panel">
            <h2>Files</h2>
            <ul className="files">
              {scan.files.map((file) => (
                <li key={file.name}>
                  <a href={`${scan.base}/${file.name}`} download={file.name.endsWith('.json') ? undefined : file.name}>{file.name}</a>
                  <span className="muted">{formatBytes(file.bytes)}</span>
                </li>
              ))}
            </ul>
          </section>
        </aside>
      </div>
    </main>
  );
}
