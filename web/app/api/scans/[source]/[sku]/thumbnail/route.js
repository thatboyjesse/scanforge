import { MAX_THUMBNAIL_BYTES, setThumbnail } from '../../../../../../lib/scans.js';

// PUT /api/scans/<source>/<sku>/thumbnail[?orbit=<camera orbit>|&orbit=]   body: image/png
// The lit product shot from the viewer (bench after a lighting save, or the iOS app's Lighting screen).
export const dynamic = 'force-dynamic';

export async function PUT(request, { params }) {
  const { source, sku } = await params;
  const length = Number(request.headers.get('content-length') ?? 0);
  if (length > MAX_THUMBNAIL_BYTES) return Response.json({ error: 'Thumbnail too large.' }, { status: 413 });
  const png = Buffer.from(await request.arrayBuffer());
  if (png.length > MAX_THUMBNAIL_BYTES) return Response.json({ error: 'Thumbnail too large.' }, { status: 413 });

  const query = new URL(request.url).searchParams;
  // ?orbit=<value> remembers the angle, ?orbit= (empty) clears it, no orbit keeps the saved one.
  const orbit = query.has('orbit') ? (query.get('orbit') || null) : undefined;
  if (orbit && !/^[-\d.]+(rad|deg) [-\d.]+(rad|deg) [-\d.]+(m|%)$/.test(orbit)) {
    return Response.json({ error: 'Invalid orbit.' }, { status: 400 });
  }

  const result = await setThumbnail(source, sku, png, orbit);
  if (result === 'not-png') return Response.json({ error: 'Thumbnail must be a PNG.' }, { status: 400 });
  if (result === 'not-found') return Response.json({ error: 'Scan not found.' }, { status: 404 });
  return Response.json({ ok: true, thumbnail: 'thumbnail.png' });
}
