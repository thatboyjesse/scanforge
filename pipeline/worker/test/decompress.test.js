import assert from 'node:assert/strict';
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { after, test } from 'node:test';
import { Document, NodeIO } from '@gltf-transform/core';
import { ALL_EXTENSIONS } from '@gltf-transform/extensions';
import { MeshoptDecoder } from 'meshoptimizer';
import sharp from 'sharp';
import { decompress, optimize } from '../src/steps.js';

const tmp = await fs.mkdtemp(path.join(os.tmpdir(), 'scanforge-decompress-test-'));
after(() => fs.rm(tmp, { recursive: true, force: true }));

/** One textured triangle, like a (very) small scan. */
async function makeGlb(file) {
  const doc = new Document();
  const buffer = doc.createBuffer();
  const position = doc.createAccessor().setType('VEC3').setBuffer(buffer)
    .setArray(new Float32Array([0, 0, 0, 1, 0, 0, 0, 1, 0]));
  const uv = doc.createAccessor().setType('VEC2').setBuffer(buffer).setArray(new Float32Array([0, 0, 1, 0, 0, 1]));
  // Not one flat colour: optimize()'s prune() swaps solid-colour textures for a plain material colour.
  const pixels = Buffer.alloc(64 * 64 * 3, 0).map((_, i) => (i * 37) % 256);
  const png = await sharp(pixels, { raw: { width: 64, height: 64, channels: 3 } }).png().toBuffer();
  const texture = doc.createTexture('tex').setImage(png).setMimeType('image/png');
  const material = doc.createMaterial('mat').setBaseColorTexture(texture);
  const prim = doc.createPrimitive().setAttribute('POSITION', position).setAttribute('TEXCOORD_0', uv).setMaterial(material);
  doc.createScene().addChild(doc.createNode().setMesh(doc.createMesh().addPrimitive(prim)));
  await new NodeIO().write(file, doc);
}

test('decompress turns a web GLB (Meshopt + WebP) into a plain GLB with PNG textures', async () => {
  const source = path.join(tmp, 'source.glb');
  const web = path.join(tmp, 'web.glb');
  const full = path.join(tmp, 'full.glb');
  await makeGlb(source);
  await optimize(source, web, { textureSize: 64 });

  await MeshoptDecoder.ready;
  const io = new NodeIO().registerExtensions(ALL_EXTENSIONS).registerDependencies({ 'meshopt.decoder': MeshoptDecoder });
  const used = async (file) => (await io.read(file)).getRoot().listExtensionsUsed().map((e) => e.extensionName);
  assert.ok((await used(web)).includes('EXT_meshopt_compression'));

  await decompress(web, full);
  // Readable without any extension support, as Blender or an older importer would.
  const plain = await new NodeIO().read(full);
  assert.deepEqual(plain.getRoot().listExtensionsUsed().map((e) => e.extensionName), []);
  const [texture] = plain.getRoot().listTextures();
  assert.equal(texture.getMimeType(), 'image/png');
  assert.deepEqual(texture.getSize(), [64, 64]);
  assert.equal(plain.getRoot().listMeshes()[0].listPrimitives()[0].getAttribute('POSITION').getCount(), 3);
});
