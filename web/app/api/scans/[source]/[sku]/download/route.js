import { createReadStream } from 'node:fs';
import fs from 'node:fs/promises';
import path from 'node:path';
import { Readable } from 'node:stream';
import { FORMATS, downloadName, fullModel, makeZip } from '../../../../../../lib/downloads.js';
import { getScan } from '../../../../../../lib/scans.js';
import { attachment, notFound, serveFile } from '../../../../../../lib/serve.js';

// GET /api/scans/<source>/<sku>/download?format=zip|full|glb|usdz  (see lib/downloads.js)
export const dynamic = 'force-dynamic';

export async function GET(request, { params }) {
  const { source, sku } = await params;
  const format = new URL(request.url).searchParams.get('format') ?? 'zip';
  if (!FORMATS[format]) return Response.json({ error: `format must be one of ${Object.keys(FORMATS).join(', ')}` }, { status: 400 });
  const scan = await getScan(source, sku);
  if (!scan) return notFound();
  const name = downloadName(scan);

  try {
    switch (format) {
      case 'glb':
        return serveFile(path.join(scan.dir, scan.manifest.glb), request, attachment(`${name}.glb`));
      case 'usdz':
        if (!scan.manifest.usdz) return notFound();
        return serveFile(path.join(scan.dir, scan.manifest.usdz), request, attachment(`${name}.usdz`));
      case 'full':
        return serveFile(await fullModel(scan), request, attachment(`${name} (Blender).glb`));
      case 'zip': {
        const { zip, cleanup } = await makeZip(scan);
        const { size } = await fs.stat(zip);
        const stream = createReadStream(zip);
        stream.on('close', cleanup);
        return new Response(Readable.toWeb(stream), {
          headers: { 'Content-Type': 'application/zip', 'Content-Length': String(size), ...attachment(`${name}.zip`) },
        });
      }
    }
  } catch (err) {
    return Response.json({ error: `Could not prepare the download: ${err.message}` }, { status: 500 });
  }
}
