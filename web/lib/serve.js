import { createReadStream } from 'node:fs';
import fs from 'node:fs/promises';
import path from 'node:path';
import { Readable } from 'node:stream';

// iOS AR Quick Look only opens .usdz served as model/vnd.usdz+zip.
const types = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.svg': 'image/svg+xml',
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.webp': 'image/webp',
  '.mp4': 'video/mp4',
  '.glb': 'model/gltf-binary',
  '.gltf': 'model/gltf+json',
  '.usdz': 'model/vnd.usdz+zip',
};

const notFound = () => new Response('Not found', { status: 404 });

/** Stream a file, with Range support (Safari won't play mp4 without it). */
export async function serveFile(file, request, extraHeaders = {}) {
  const stat = await fs.stat(file).catch(() => null);
  if (!stat?.isFile()) return notFound();

  const headers = {
    'Content-Type': types[path.extname(file).toLowerCase()] ?? 'application/octet-stream',
    'Accept-Ranges': 'bytes',
    'Cache-Control': 'no-cache', // scans get re-run under the same name
    ...extraHeaders,
  };

  const range = request.headers.get('range')?.match(/^bytes=(\d*)-(\d*)$/);
  if (range && (range[1] || range[2])) {
    const start = range[1] ? Number(range[1]) : Math.max(0, stat.size - Number(range[2]));
    const end = range[1] && range[2] ? Math.min(Number(range[2]), stat.size - 1) : stat.size - 1;
    if (start > end) {
      return new Response(null, { status: 416, headers: { 'Content-Range': `bytes */${stat.size}` } });
    }
    return new Response(Readable.toWeb(createReadStream(file, { start, end })), {
      status: 206,
      headers: { ...headers, 'Content-Range': `bytes ${start}-${end}/${stat.size}`, 'Content-Length': String(end - start + 1) },
    });
  }

  return new Response(Readable.toWeb(createReadStream(file)), {
    headers: { ...headers, 'Content-Length': String(stat.size) },
  });
}

/** Content-Disposition for a download, with a UTF-8 filename for names like "Café chair". */
export function attachment(filename) {
  const ascii = filename.replace(/[^\x20-\x7e]|"/g, '_');
  return { 'Content-Disposition': `attachment; filename="${ascii}"; filename*=UTF-8''${encodeURIComponent(filename)}` };
}

export { notFound };
