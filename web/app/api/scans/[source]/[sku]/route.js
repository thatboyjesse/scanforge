import { MAX_NAME, cleanLighting, deleteScan, renameScan, setScanLighting } from '../../../../../lib/scans.js';
import { deleteUpload } from '../../../../../lib/uploads.js';

// Bench edits to a local scan. Same trust model as /api/uploads: the dev server is on the LAN with no auth.
//   PATCH  /api/scans/<source>/<sku>   { name }       rename the product (manifest.json)
//   PATCH  /api/scans/<source>/<sku>   { lighting }   viewer lighting (see viewer.js); null resets it
//   DELETE /api/scans/<source>/<sku>              delete output/<sku>/ and its iPhone upload record
export const dynamic = 'force-dynamic';

export async function PATCH(request, { params }) {
  const { source, sku } = await params;
  const body = await request.json().catch(() => ({}));
  if ('lighting' in body) {
    const lighting = body.lighting === null ? null : cleanLighting(body.lighting);
    if (body.lighting !== null && !lighting) return Response.json({ error: 'Invalid lighting.' }, { status: 400 });
    if (!(await setScanLighting(source, sku, lighting))) return Response.json({ error: 'Scan not found.' }, { status: 404 });
    return Response.json({ ok: true, lighting });
  }
  const name = typeof body.name === 'string' ? body.name.trim() : '';
  if (!name || name.length > MAX_NAME) {
    return Response.json({ error: `Name must be 1–${MAX_NAME} characters.` }, { status: 400 });
  }
  if (!(await renameScan(source, sku, name))) return Response.json({ error: 'Scan not found.' }, { status: 404 });
  return Response.json({ ok: true, name });
}

export async function DELETE(request, { params }) {
  const { source, sku } = await params;
  if (!(await deleteScan(source, sku))) return Response.json({ error: 'Scan not found.' }, { status: 404 });
  if (source === 'output') await deleteUpload(sku);
  return Response.json({ ok: true });
}
