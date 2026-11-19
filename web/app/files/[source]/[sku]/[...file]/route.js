import { safeJoin, sources } from '../../../../../lib/scans.js';
import { notFound, serveFile } from '../../../../../lib/serve.js';

// Pipeline output (manifest.json, model.glb, model.usdz, poster.webp, spin.mp4) for one scan.
export const dynamic = 'force-dynamic';

export async function GET(request, { params }) {
  const { source, sku, file } = await params;
  const root = sources[source];
  const target = root && safeJoin(root, sku, ...file);
  return target ? serveFile(target, request) : notFound();
}
