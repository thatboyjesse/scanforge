import 'dotenv/config';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const pipelineRoot = path.resolve(here, '..', '..');

const env = (name, fallback) => process.env[name] ?? fallback;
const num = (name, fallback) => Number(process.env[name] ?? fallback);

export const config = {
  tools: {
    scanforge: env('SCANFORGE_BIN', path.join(pipelineRoot, 'photogrammetry', '.build', 'release', 'scanforge')),
    blender: env('BLENDER_BIN', '/Applications/Blender.app/Contents/MacOS/Blender'),
    ffmpeg: env('FFMPEG_BIN', 'ffmpeg'),
    ffprobe: env('FFPROBE_BIN', 'ffprobe'),
    cleanupScript: path.join(pipelineRoot, 'blender', 'cleanup.py'),
  },
  output: {
    targetTriangles: num('TARGET_TRIANGLES', 100_000),
    textureSize: num('TEXTURE_SIZE', 4096), // Object Capture bakes 4096; 2048 visibly blurs fine surface detail
    turntableFrames: num('TURNTABLE_FRAMES', 36),
    previewResolution: num('PREVIEW_RESOLUTION', 1024),
  },
  video: {
    // Frames kept from a capture video. 60-80 suits most products; raise for large or detailed items.
    targetFrames: num('VIDEO_TARGET_FRAMES', 70),
  },
  quality: {
    minTriangles: num('QC_MIN_TRIANGLES', 2_000),
    maxBytes: num('QC_MAX_BYTES', 8 * 1024 * 1024),
    minSizeMeters: num('QC_MIN_SIZE_M', 0.005),
    maxSizeMeters: num('QC_MAX_SIZE_M', 5),
    minImages: num('QC_MIN_IMAGES', 20),
    maxRejectedImageRatio: num('QC_MAX_REJECTED_RATIO', 0.3),
    // After --remove-base, the model must keep at least this share of the original height.
    minKeptHeightRatio: num('QC_MIN_KEPT_HEIGHT_RATIO', 0.3),
    // With an expected size, the longest side must be within this fraction of it.
    sizeTolerance: num('QC_SIZE_TOLERANCE', 0.25),
  },
  supabase: {
    url: env('SUPABASE_URL'),
    serviceKey: env('SUPABASE_SERVICE_ROLE_KEY'),
    capturesBucket: env('CAPTURES_BUCKET', 'captures'),
    modelsBucket: env('MODELS_BUCKET', 'models'),
  },
  worker: {
    id: env('WORKER_ID', `mac-${process.pid}`),
    pollSeconds: num('POLL_SECONDS', 15),
    workDir: env('WORK_DIR', path.resolve(pipelineRoot, '..', 'work')),
  },
};
