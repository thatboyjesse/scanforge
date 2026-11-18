import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { after, test } from 'node:test';
import sharp from 'sharp';
import { config } from '../src/config.js';
import { extractFrames, prepareImages, selectFrames, sharpness } from '../src/video.js';

const tmp = await fs.mkdtemp(path.join(os.tmpdir(), 'scanforge-video-'));
after(() => fs.rm(tmp, { recursive: true, force: true }));

const hasFfmpeg = (() => {
  try {
    execFileSync(config.tools.ffmpeg, ['-version'], { stdio: 'ignore' });
    execFileSync(config.tools.ffprobe, ['-version'], { stdio: 'ignore' });
    return true;
  } catch {
    return false;
  }
})();

const frame = (time, s) => ({ file: `f${time}`, time, sharpness: s });

test('selectFrames keeps the sharpest frame in each time bucket', () => {
  const candidates = [frame(0, 10), frame(1, 50), frame(2, 40), frame(3, 45), frame(4, 60), frame(5, 30)];
  assert.deepEqual(selectFrames(candidates, 3).map((f) => f.time), [1, 3, 4]);
});

test('selectFrames drops buckets that are all blurry', () => {
  const candidates = [frame(0, 100), frame(1, 90), frame(2, 5), frame(3, 4), frame(4, 95), frame(5, 98)];
  assert.deepEqual(selectFrames(candidates, 3).map((f) => f.time), [0, 5]);
});

test('selectFrames never returns more frames than candidates', () => {
  assert.equal(selectFrames([frame(0, 1), frame(1, 1)], 10).length, 2);
  assert.equal(selectFrames([], 10).length, 0);
});

test('sharpness scores a blurred image lower than the original', async () => {
  const pixels = Buffer.alloc(256 * 256 * 3);
  for (let i = 0; i < 256 * 256; i++) {
    const v = ((i % 256) >> 4 ^ (i >> 12)) & 1 ? 255 : 0; // checkerboard
    pixels.fill(v, i * 3, i * 3 + 3);
  }
  const crisp = path.join(tmp, 'crisp.png');
  const soft = path.join(tmp, 'soft.png');
  await sharp(pixels, { raw: { width: 256, height: 256, channels: 3 } }).png().toFile(crisp);
  await sharp(crisp).blur(6).toFile(soft);
  assert.ok((await sharpness(crisp)) > (await sharpness(soft)) * 5);
});

test('extractFrames pulls evenly spaced frames and skips a blurry stretch', { skip: !hasFfmpeg && 'ffmpeg not installed' }, async () => {
  const video = path.join(tmp, 'capture.mp4');
  execFileSync(config.tools.ffmpeg, [
    '-loglevel', 'error', '-y', '-f', 'lavfi', '-i', 'testsrc2=size=640x360:rate=30', '-t', '6',
    '-vf', "boxblur=luma_radius=20:chroma_radius=10:enable='between(t,2,3.1)'",
    '-pix_fmt', 'yuv420p', video,
  ]);
  const outDir = path.join(tmp, 'frames');
  const result = await extractFrames(video, outDir, { targetFrames: 12 });

  const files = (await fs.readdir(outDir)).filter((f) => f.endsWith('.jpg'));
  assert.equal(files.length, result.frames);
  assert.ok(result.dropped >= 1, `expected a blurry bucket to be dropped, got ${JSON.stringify(result)}`);
  assert.ok(result.frames >= 8 && result.frames <= 11, `frames ${result.frames}`);
  assert.equal(result.duration, 6);
  assert.ok(!(await fs.readdir(outDir)).some((f) => f.startsWith('.candidates')), 'candidates cleaned up');
});

test('prepareImages mixes photos and videos and picks ordering', { skip: !hasFfmpeg && 'ffmpeg not installed' }, async () => {
  const capture = path.join(tmp, 'capture');
  await fs.mkdir(capture, { recursive: true });
  execFileSync(config.tools.ffmpeg, [
    '-loglevel', 'error', '-y', '-f', 'lavfi', '-i', 'testsrc2=size=320x240:rate=30', '-t', '3',
    '-pix_fmt', 'yuv420p', path.join(capture, 'pass.mov'),
  ]);

  // Video only -> sequential
  const onlyVideo = await prepareImages({ videos: [path.join(capture, 'pass.mov')], workDir: path.join(tmp, 'w1') });
  assert.equal(onlyVideo.ordering, 'sequential');
  assert.ok(onlyVideo.video.passes[0].frames > 0);

  // Folder with a video and a still photo -> unordered, both included
  await sharp({ create: { width: 64, height: 64, channels: 3, background: '#888' } }).jpeg().toFile(path.join(capture, 'extra.jpg'));
  const mixed = await prepareImages({ imagesDir: capture, workDir: path.join(tmp, 'w2') });
  assert.equal(mixed.ordering, 'unordered');
  const files = await fs.readdir(mixed.imagesDir);
  assert.ok(files.includes('extra.jpg'));
  assert.ok(files.some((f) => f.startsWith('pass1_')));

  // Photos only -> untouched folder
  const photosOnly = path.join(tmp, 'photos');
  await fs.mkdir(photosOnly);
  const plain = await prepareImages({ imagesDir: photosOnly, workDir: path.join(tmp, 'w3') });
  assert.equal(plain.imagesDir, photosOnly);
  assert.equal(plain.video, null);
});
