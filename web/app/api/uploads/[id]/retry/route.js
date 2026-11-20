import { retryUpload } from '../../../../../lib/uploads.js';

// POST /api/uploads/<id>/retry   { detail?: preview|reduced|medium|full|raw, sensitivity?: normal|high }
// Re-runs the pipeline on an upload's files with other settings (see lib/uploads.js).
export const dynamic = 'force-dynamic';

export async function POST(request, { params }) {
  const { id } = await params;
  const body = await request.json().catch(() => ({}));
  const { status, body: result } = await retryUpload(id, body);
  return Response.json(result, { status });
}
