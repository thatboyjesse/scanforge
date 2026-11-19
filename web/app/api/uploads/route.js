import { listUploads, macName, receiveUpload, validId } from '../../../lib/uploads.js';

// TEMPORARY phone -> Mac transfer (see lib/uploads.js).
//   GET  /api/uploads           -> { ok, name, uploads }  (the app's "Test connection")
//   POST /api/uploads?id=<id>&kind=model|photos   body: application/zip   -> 202 { ok, id, state }
export const dynamic = 'force-dynamic';

export async function GET() {
  return Response.json({ ok: true, name: macName(), uploads: await listUploads() });
}

export async function POST(request) {
  const params = new URL(request.url).searchParams;
  const id = params.get('id');
  const kind = params.get('kind') ?? 'model';
  if (!validId(id)) return Response.json({ error: 'Missing or invalid id.' }, { status: 400 });
  if (kind !== 'model' && kind !== 'photos') return Response.json({ error: 'kind must be model or photos.' }, { status: 400 });
  try {
    const { status, body } = await receiveUpload(id, kind, request);
    return Response.json(body, { status });
  } catch (err) {
    return Response.json({ error: err.message }, { status: 500 });
  }
}
