import { safeJoin, viewerDir } from '../../../lib/scans.js';
import { notFound, serveFile } from '../../../lib/serve.js';

// Serves the real viewer/ page unchanged, so the bench tests exactly what gets hosted.
// Same origin as /files, so the viewer's ?manifest= allow-list accepts local scans.
export const dynamic = 'force-dynamic';

export async function GET(request, { params }) {
  const { path = ['index.html'] } = await params;
  const file = safeJoin(viewerDir, ...path);
  return file ? serveFile(file, request) : notFound();
}
