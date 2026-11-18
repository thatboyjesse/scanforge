#!/usr/bin/env node
// Builds a procedural textured vase, runs it through the real optimise step, and writes
// viewer/demo/{model.glb, manifest.json} so the viewer can be tested without a Mac scan.
//   node scripts/make-demo.js
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { Document, NodeIO } from '@gltf-transform/core';
import sharp from 'sharp';
import { buildManifest } from '../src/manifest.js';
import { inspectGlb } from '../src/quality.js';
import { optimize } from '../src/steps.js';

const here = path.dirname(fileURLToPath(import.meta.url));
const outDir = path.resolve(here, '..', '..', '..', 'viewer', 'demo');

// Vase profile: radius (m) by height (m), revolved around the Y axis.
const smoothstep = (a, b, x) => { const k = Math.min(1, Math.max(0, (x - a) / (b - a))); return k * k * (3 - 2 * k); };
const profile = (t) => 0.045 + 0.04 * Math.sin(Math.PI * t * 1.1) + 0.022 * smoothstep(0.82, 1, t);
const HEIGHT = 0.24;
const RINGS = 96;
const SEGMENTS = 128;

async function texture(size = 1024) {
  // Terracotta with glazed bands and a little noise.
  const px = Buffer.alloc(size * size * 3);
  for (let y = 0; y < size; y++) {
    const v = y / size;
    const band = Math.sin(v * Math.PI * 14) > 0.75 ? 1 : 0;
    for (let x = 0; x < size; x++) {
      const noise = ((x * 73856093) ^ (y * 19349663)) % 17;
      const i = (y * size + x) * 3;
      px[i] = band ? 34 : 176 + noise;
      px[i + 1] = band ? 82 : 92 + noise / 2;
      px[i + 2] = band ? 78 : 58;
    }
  }
  return sharp(px, { raw: { width: size, height: size, channels: 3 } }).png().toBuffer();
}

async function buildVase(file) {
  const doc = new Document();
  const buffer = doc.createBuffer();
  const pos = [];
  const nrm = [];
  const uv = [];
  const idx = [];

  for (let r = 0; r <= RINGS; r++) {
    const t = r / RINGS;
    const radius = profile(t);
    const slope = (profile(Math.min(1, t + 1e-3)) - profile(Math.max(0, t - 1e-3))) / (2e-3 * HEIGHT);
    for (let s = 0; s <= SEGMENTS; s++) {
      const a = (s / SEGMENTS) * Math.PI * 2;
      const [c, sn] = [Math.cos(a), Math.sin(a)];
      pos.push(radius * c, t * HEIGHT, radius * sn);
      const len = Math.hypot(1, slope);
      nrm.push(c / len, -slope / len, sn / len);
      uv.push(s / SEGMENTS, 1 - t);
    }
  }
  for (let r = 0; r < RINGS; r++) {
    for (let s = 0; s < SEGMENTS; s++) {
      const a = r * (SEGMENTS + 1) + s;
      const b = a + SEGMENTS + 1;
      idx.push(a, a + 1, b, a + 1, b + 1, b);
    }
  }
  // Base disc
  const center = pos.length / 3;
  pos.push(0, 0, 0); nrm.push(0, -1, 0); uv.push(0.5, 1);
  for (let s = 0; s < SEGMENTS; s++) idx.push(center, s, s + 1);

  const tex = doc.createTexture('albedo').setImage(await texture()).setMimeType('image/png');
  const mat = doc.createMaterial('glaze').setBaseColorTexture(tex).setRoughnessFactor(0.55).setMetallicFactor(0).setDoubleSided(true);
  const acc = (type, arr) => doc.createAccessor().setType(type).setArray(arr).setBuffer(buffer);
  const prim = doc.createPrimitive()
    .setAttribute('POSITION', acc('VEC3', new Float32Array(pos)))
    .setAttribute('NORMAL', acc('VEC3', new Float32Array(nrm)))
    .setAttribute('TEXCOORD_0', acc('VEC2', new Float32Array(uv)))
    .setIndices(acc('SCALAR', new Uint32Array(idx)))
    .setMaterial(mat);
  doc.createScene('scene').addChild(doc.createNode('vase').setMesh(doc.createMesh('vase').addPrimitive(prim)));
  await new NodeIO().write(file, doc);
}

await fs.mkdir(outDir, { recursive: true });
const raw = path.join(os.tmpdir(), `demo-vase-${process.pid}.glb`);
await buildVase(raw);
const glb = path.join(outDir, 'model.glb');
const bytes = await optimize(raw, glb, { textureSize: 1024 });
await fs.rm(raw, { force: true });

const facts = await inspectGlb(glb);
const manifest = buildManifest(
  { id: 'demo', sku: 'DEMO-VASE-01', product_name: 'Terracotta Vase (demo)' },
  { glb: 'model.glb' },
  { model: facts },
);
await fs.writeFile(path.join(outDir, 'manifest.json'), JSON.stringify(manifest, null, 2));
console.log(`Wrote ${glb} (${(bytes / 1024).toFixed(0)} KB, ${facts.triangles} triangles)`);
