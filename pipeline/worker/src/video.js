import fs from 'node:fs/promises';
import path from 'node:path';
import sharp from 'sharp';
import { config } from './config.js';
import { run } from './run.js';

export const VIDEO_EXTENSIONS = new Set(['.mov', '.mp4', '.m4v']);
export const isVideo = (file) => VIDEO_EXTENSIONS.has(path.extname(file).toLowerCase());

/** Duration, frame rate and HDR flag of a video, via ffprobe. */
export async function probeVideo(file) {
  const { stdout } = await run(config.tools.ffprobe, [
    '-v', 'error', '-select_streams', 'v:0',
    '-show_entries', 'stream=avg_frame_rate,color_transfer:format=duration',
    '-of', 'json', file,
  ]);
  const info = JSON.parse(stdout);
  const stream = info.streams?.[0] ?? {};
  const [num, den] = String(stream.avg_frame_rate ?? '30/1').split('/').map(Number);
  return {
    duration: Number(info.format?.duration ?? 0),
    fps: den ? num / den : 30,
    // iPhone "HDR Video" (Dolby Vision / HLG) turns washed-out when converted to JPG.
    hdr: ['arib-std-b67', 'smpte2084'].includes(stream.color_transfer),
  };
}

/**
 * Sharpness score: variance of the Laplacian on a small greyscale copy.
 * Blurry frames (motion blur, missed focus) score low.
 */
export async function sharpness(file) {
  const { data } = await sharp(file)
    .greyscale()
    .resize({ width: 640, withoutEnlargement: true })
    .convolve({ width: 3, height: 3, kernel: [0, 1, 0, 1, -4, 1, 0, 1, 0], offset: 128 })
    .raw()
    .toBuffer({ resolveWithObject: true });
  let sum = 0;
  let sumSq = 0;
  for (const v of data) { sum += v; sumSq += v * v; }
  const mean = sum / data.length;
  return sumSq / data.length - mean * mean;
}

/**
 * Pick up to `target` frames spread evenly through the video: split the candidates into
 * `target` time buckets and keep the sharpest frame in each. Buckets whose best frame is far
 * blurrier than typical are dropped rather than feeding a bad image to reconstruction.
 *
 * candidates: [{ file, time, sharpness }] in time order
 */
export function selectFrames(candidates, target, { minRelativeSharpness = 0.35 } = {}) {
  if (!candidates.length) return [];
  const sorted = [...candidates].map((c) => c.sharpness).sort((a, b) => a - b);
  const median = sorted[Math.floor(sorted.length / 2)];
  const floor = median * minRelativeSharpness;

  const buckets = Math.min(target, candidates.length);
  const chosen = [];
  for (let b = 0; b < buckets; b++) {
    const start = Math.floor((b * candidates.length) / buckets);
    const end = Math.floor(((b + 1) * candidates.length) / buckets);
    let best = null;
    for (let i = start; i < end; i++) {
      if (!best || candidates[i].sharpness > best.sharpness) best = candidates[i];
    }
    if (best && best.sharpness >= floor) chosen.push(best);
  }
  return chosen;
}

const IMAGE_EXTENSIONS = new Set(['.heic', '.heif', '.jpg', '.jpeg', '.png', '.tif', '.tiff']);

/**
 * Turn whatever the user captured into one folder of images for reconstruction.
 * Accepts a folder of photos, one or more videos (e.g. a second pass with the product
 * flipped over), or a folder holding both. Returns { imagesDir, ordering, video }.
 */
export async function prepareImages({ imagesDir, videos = [], workDir, log = () => {} }) {
  const found = imagesDir ? await fs.readdir(imagesDir) : [];
  const allVideos = [...videos, ...found.filter(isVideo).map((f) => path.join(imagesDir, f))];
  if (!allVideos.length) return { imagesDir, ordering: 'unordered', video: null };

  const outDir = path.join(workDir, 'images');
  await fs.mkdir(outDir, { recursive: true });

  const stills = found.filter((f) => IMAGE_EXTENSIONS.has(path.extname(f).toLowerCase()));
  for (const f of stills) await fs.copyFile(path.join(imagesDir, f), path.join(outDir, f));

  const passes = [];
  for (const [i, file] of allVideos.entries()) {
    log(`Extracting frames from ${path.basename(file)}`);
    const result = await extractFrames(file, outDir, { prefix: `pass${i + 1}`, log });
    log(`  kept ${result.frames} sharp frames of ${result.candidates} (${result.duration}s video${result.dropped ? `, ${result.dropped} blurry stretches skipped` : ''})`);
    passes.push({ file: path.basename(file), ...result });
  }

  // One continuous video is a sequence; Object Capture uses that to match neighbours faster.
  const ordering = allVideos.length === 1 && !stills.length ? 'sequential' : 'unordered';
  return { imagesDir: outDir, ordering, video: { passes, stills: stills.length } };
}

/**
 * Video -> folder of sharp, evenly spaced JPG frames ready for Object Capture.
 * Returns { frames, candidates, dropped, duration, hdr }.
 */
export async function extractFrames(videoFile, outDir, {
  targetFrames = config.video.targetFrames,
  prefix = 'frame',
  candidatesPerFrame = 3,
  maxCandidateFps = 10,
  log = () => {},
} = {}) {
  const info = await probeVideo(videoFile);
  if (!info.duration) throw new Error(`Could not read video duration: ${videoFile}`);
  if (info.hdr) {
    log('  warning: HDR video detected; colours may look washed out. Turn off Settings > Camera > Record Video > HDR Video.');
  }

  const fps = Math.min(maxCandidateFps, info.fps, Math.max(0.5, (targetFrames * candidatesPerFrame) / info.duration));
  const candidatesDir = path.join(outDir, `.candidates-${prefix}`);
  await fs.mkdir(candidatesDir, { recursive: true });

  await run(config.tools.ffmpeg, [
    '-hide_banner', '-loglevel', 'error', '-y',
    '-i', videoFile,
    '-vf', `fps=${fps.toFixed(4)}`,
    '-q:v', '2',
    path.join(candidatesDir, 'cand_%05d.jpg'),
  ]);

  const files = (await fs.readdir(candidatesDir)).filter((f) => f.endsWith('.jpg')).sort();
  if (!files.length) throw new Error('No frames could be extracted from the video');

  const candidates = [];
  for (const [i, name] of files.entries()) {
    const file = path.join(candidatesDir, name);
    candidates.push({ file, time: i / fps, sharpness: await sharpness(file) });
  }

  const chosen = selectFrames(candidates, targetFrames);
  for (const [i, frame] of chosen.entries()) {
    await fs.rename(frame.file, path.join(outDir, `${prefix}_${String(i).padStart(4, '0')}.jpg`));
  }
  await fs.rm(candidatesDir, { recursive: true, force: true });

  const buckets = Math.min(targetFrames, candidates.length);
  return {
    frames: chosen.length,
    candidates: candidates.length,
    dropped: buckets - chosen.length,
    duration: Number(info.duration.toFixed(1)),
    hdr: info.hdr,
  };
}
