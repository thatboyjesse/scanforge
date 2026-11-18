/**
 * The public manifest the viewer page reads. File paths are relative to the manifest,
 * so the same manifest works from Supabase storage, a CDN, or a local folder.
 *
 * GLB is Y-up: x = width, y = height, z = depth (metres).
 */
export function buildManifest({ sku, product_name: name, id }, files, report) {
  const [x, y, z] = report?.model?.sizeMeters ?? [];
  return {
    version: 1,
    id,
    sku,
    name: name || sku,
    glb: files.glb,
    usdz: files.usdz,
    poster: files.poster ?? null,
    video: files.video ?? null,
    sizeMeters: x === undefined ? null : { width: round(x), height: round(y), depth: round(z) },
    updatedAt: new Date().toISOString(),
  };
}

const round = (n) => Math.round(n * 1000) / 1000;
