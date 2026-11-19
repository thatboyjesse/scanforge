// Downloads of a finished product (bench and iOS app): the web GLB, a Blender/editing GLB, Apple's
// USDZ, or everything zipped with the product's name and saved lighting.
import { execFile } from 'node:child_process';
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { promisify } from 'node:util';

const run = promisify(execFile);
const workerDir = path.resolve(process.cwd(), '..', 'pipeline', 'worker');

export const FORMATS = {
  zip: { label: 'Everything (.zip)', detail: 'Web and Blender models, USDZ, poster, spin video, lighting' },
  full: { label: 'For Blender / editing (.glb)', detail: 'Cleaned model, full-quality uncompressed textures' },
  glb: { label: 'Web model (.glb)', detail: 'The compressed file shoppers load' },
  usdz: { label: 'Apple USDZ (.usdz)', detail: "Apple's raw model for iOS AR (not cleaned up)" },
};

/** Safe file name from the product name ("Gold controller"), falling back to the SKU. */
export function downloadName(scan) {
  const name = (scan.manifest.name || scan.sku).replace(/[/\\:*?"<>|\x00-\x1f]/g, '').trim().slice(0, 80);
  return name || scan.sku;
}

/**
 * The Blender copy: model-full.glb, which the pipeline keeps for new scans. Older scans get one made
 * from model.glb (unpacked geometry, PNG textures) on first request, then reused.
 */
export async function fullModel(scan) {
  const file = path.join(scan.dir, 'model-full.glb');
  const exists = await fs.stat(file).then(() => true, () => false);
  if (!exists) {
    // Must end in .glb: gltf-transform picks the format from the extension (anything else
    // writes a .gltf with loose .bin/.png files next to it).
    const tmp = path.join(scan.dir, `model-full.${process.pid}.tmp.glb`);
    await run(process.execPath, ['src/decompress-cli.js', path.join(scan.dir, scan.manifest.glb), tmp], { cwd: workerDir });
    await fs.rename(tmp, file);
  }
  return file;
}

/** Zip everything into a temp folder; returns { zip, cleanup }. */
export async function makeZip(scan) {
  const name = downloadName(scan);
  const tmp = await fs.mkdtemp(path.join(os.tmpdir(), 'scanforge-download-'));
  const folder = path.join(tmp, name);
  await fs.mkdir(folder);
  const copy = async (from, to) => {
    if (!from) return;
    await fs.link(from, path.join(folder, to)).catch(() => fs.copyFile(from, path.join(folder, to)));
  };
  const { manifest, dir } = scan;
  const src = (file) => (file ? path.join(dir, file) : null);
  await copy(src(manifest.glb), `${name}.glb`);
  await copy(await fullModel(scan), `${name} (Blender).glb`);
  await copy(src(manifest.usdz), `${name}.usdz`);
  await copy(src(manifest.poster), `poster${path.extname(manifest.poster ?? '')}`);
  await copy(src(manifest.video), `spin${path.extname(manifest.video ?? '')}`);
  await fs.writeFile(path.join(folder, 'product.json'), JSON.stringify(manifest, null, 2));
  await fs.writeFile(path.join(folder, 'README.txt'), readme(name, manifest));

  const zip = path.join(tmp, `${name}.zip`);
  // No resource forks/extended attributes, or the zip gets ._ files next to each model.
  await run('ditto', ['-c', '-k', '--norsrc', '--noextattr', '--keepParent', folder, zip]);
  return { zip, cleanup: () => fs.rm(tmp, { recursive: true, force: true }) };
}

function readme(name, manifest) {
  const size = manifest.sizeMeters;
  const lighting = manifest.lighting
    ? Object.entries(manifest.lighting).map(([k, v]) => `  ${k}: ${v}`).join('\n')
    : '  default (Studio)';
  return `${name}
${'='.repeat(name.length)}

${name}.glb            Web model (compressed: Meshopt geometry, WebP textures). What shoppers load.
${name} (Blender).glb  Same cleaned model, uncompressed with PNG textures. Open in Blender:
                       File > Import > glTF 2.0. Best for editing and rendering.
${name}.usdz           Apple's raw reconstruction (iOS AR Quick Look). Not cleaned up.
poster / spin          Product image and 360° video for WhatsApp/Instagram.
product.json           Name, SKU, size and viewer settings.
${size ? `\nReal size: ${Math.round(size.width * 1000) / 10} x ${Math.round(size.depth * 1000) / 10} x ${Math.round(size.height * 1000) / 10} cm (W x D x H)\n` : ''}
Viewer lighting (a web viewer setting, not part of the 3D files):
${lighting}
`;
}
