import assert from 'node:assert/strict';
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { after, test } from 'node:test';
import { Document, NodeIO } from '@gltf-transform/core';
import sharp from 'sharp';
import { evaluateQuality, inspectGlb } from '../src/quality.js';
import { optimize } from '../src/steps.js';

const tmp = await fs.mkdtemp(path.join(os.tmpdir(), 'scanforge-test-'));
after(() => fs.rm(tmp, { recursive: true, force: true }));

/** Build a textured grid GLB: `n` x `n` quads over a 0.3 m square, 0.1 m tall bump. */
async function makeGlb(file, n = 60, textureSize = 1024) {
  const doc = new Document();
  const buffer = doc.createBuffer();
  const positions = [];
  const uvs = [];
  const indices = [];
  for (let y = 0; y <= n; y++) {
    for (let x = 0; x <= n; x++) {
      const u = x / n;
      const v = y / n;
      positions.push(u * 0.3, Math.sin(u * Math.PI) * Math.sin(v * Math.PI) * 0.1, v * 0.3);
      uvs.push(u, v);
    }
  }
  for (let y = 0; y < n; y++) {
    for (let x = 0; x < n; x++) {
      const i = y * (n + 1) + x;
      indices.push(i, i + 1, i + n + 1, i + 1, i + n + 2, i + n + 1);
    }
  }
  // Gradient, not a solid colour: prune() replaces solid-colour textures with a plain factor.
  const pixels = Buffer.alloc(textureSize * textureSize * 3);
  for (let i = 0; i < textureSize * textureSize; i++) {
    pixels[i * 3] = (i % textureSize) & 255;
    pixels[i * 3 + 1] = Math.floor(i / textureSize) & 255;
    pixels[i * 3 + 2] = 40;
  }
  const png = await sharp(pixels, { raw: { width: textureSize, height: textureSize, channels: 3 } }).png().toBuffer();
  const texture = doc.createTexture('base').setImage(png).setMimeType('image/png');
  const material = doc.createMaterial('mat').setBaseColorTexture(texture);
  const prim = doc.createPrimitive()
    .setAttribute('POSITION', doc.createAccessor().setType('VEC3').setArray(new Float32Array(positions)).setBuffer(buffer))
    .setAttribute('TEXCOORD_0', doc.createAccessor().setType('VEC2').setArray(new Float32Array(uvs)).setBuffer(buffer))
    .setIndices(doc.createAccessor().setType('SCALAR').setArray(new Uint32Array(indices)).setBuffer(buffer))
    .setMaterial(material);
  const node = doc.createNode('product').setMesh(doc.createMesh('scan').addPrimitive(prim));
  doc.createScene('scene').addChild(node);
  await new NodeIO().write(file, doc);
}

test('optimize shrinks a GLB and keeps it inspectable', async () => {
  const raw = path.join(tmp, 'raw.glb');
  const out = path.join(tmp, 'out.glb');
  await makeGlb(raw);
  const before = (await fs.stat(raw)).size;
  const after = await optimize(raw, out, { textureSize: 512 });
  assert.ok(after < before, `expected ${after} < ${before}`);

  const facts = await inspectGlb(out);
  assert.equal(facts.triangles, 60 * 60 * 2);
  assert.equal(facts.hasBaseColorTexture, true);
  assert.ok(Math.abs(facts.sizeMeters[0] - 0.3) < 0.01, `width ${facts.sizeMeters[0]}`);

  const q = evaluateQuality(facts, { images: 80, invalidSamples: 4, skippedSamples: 2 });
  assert.equal(q.pass, true, JSON.stringify(q.failed));
});

test('quality check flags bad scans', () => {
  const facts = { triangles: 500, hasBaseColorTexture: false, sizeMeters: [0.3, 0.001, 0.3], bytes: 20e6 };
  const q = evaluateQuality(facts, { images: 12, invalidSamples: 6, skippedSamples: 0 });
  assert.equal(q.pass, false);
  assert.deepEqual(q.failed.sort(), [
    'enoughImages', 'enoughTriangles', 'fileSize', 'hasTexture', 'imagesUsable', 'notTooSmall',
  ]);
  assert.equal(q.score, 0.14);
});

test('quality check flags a base cut that kept only a sliver of the model', () => {
  // Real runs of the same video: good cuts kept ~half the height, the bad one cut the product in half.
  const good = { triangles: 4456, hasBaseColorTexture: true, sizeMeters: [0.18, 0.329, 0.212], bytes: 240e3 };
  const bad = { triangles: 2718, hasBaseColorTexture: true, sizeMeters: [0.217, 0.157, 0.129], bytes: 230e3 };
  const okQ = evaluateQuality(good, null, { cleanup: { supportRemovedMeters: 0.3425 } });
  const badQ = evaluateQuality(bad, null, { cleanup: { supportRemovedMeters: 0.592 } });
  assert.equal(okQ.pass, true, JSON.stringify(okQ.failed));
  assert.deepEqual(badQ.failed, ['baseCutKeptProduct']);
  // No base cut: no check.
  assert.ok(!evaluateQuality(bad, null, { cleanup: { supportRemovedMeters: null } }).checks
    .some((c) => c.name === 'baseCutKeptProduct'));
});

test('quality check compares scale with the expected size when given', () => {
  // A ~15 cm power bank that came out 0.33 m tall from a video without depth data.
  const facts = { triangles: 4456, hasBaseColorTexture: true, sizeMeters: [0.18, 0.329, 0.212], bytes: 240e3 };
  assert.deepEqual(evaluateQuality(facts, null, { expectedSizeM: 0.15 }).failed, ['matchesExpectedSize']);
  assert.equal(evaluateQuality(facts, null, { expectedSizeM: 0.3 }).pass, true);
  assert.ok(!evaluateQuality(facts).checks.some((c) => c.name === 'matchesExpectedSize'));
});
