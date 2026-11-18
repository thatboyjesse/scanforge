/**
 * Hybrid routing: decide where a scan gets reconstructed.
 *
 *   device  - the capturing iPhone/iPad builds the model and uploads it (small upload, instant).
 *   hybrid  - device builds a quick preview; the server rebuilds the final model from the photos.
 *   server  - photos are uploaded and a Mac (or cloud GPU) does all the work.
 *
 * The same function should run in the iOS app (to decide whether to process locally)
 * and on the backend (to validate the app's choice).
 */

export const MIN_IOS_FOR_ON_DEVICE = 17;
export const MIN_FREE_STORAGE_MB = 2_000;
export const MIN_BATTERY = 0.3;

/** Can this device run Object Capture reconstruction itself? Returns { capable, reasons }. */
export function deviceCapability(device = {}) {
  const reasons = [];
  if (device.platform !== 'ios') reasons.push('not an iOS device');
  if (!device.hasLiDAR) reasons.push('no LiDAR sensor');
  if (!(Number(device.osMajor) >= MIN_IOS_FOR_ON_DEVICE)) reasons.push(`iOS ${MIN_IOS_FOR_ON_DEVICE}+ required`);
  if (device.supportsObjectCapture === false) reasons.push('Object Capture not supported on this model');
  if (['serious', 'critical'].includes(device.thermalState)) reasons.push('device is too hot');
  if (!device.charging && Number(device.batteryLevel ?? 1) < MIN_BATTERY) reasons.push('battery too low');
  if (Number(device.freeStorageMB ?? Infinity) < MIN_FREE_STORAGE_MB) reasons.push('not enough free storage');
  return { capable: reasons.length === 0, reasons };
}

/**
 * tier: 'self_serve' | 'standard' | 'premium'
 * device: capability report from the capture app (may be empty for studio uploads)
 */
export function chooseRoute({ tier = 'standard', device = {} } = {}) {
  if (tier === 'premium') {
    return { route: 'server', reasons: ['premium tier always uses full server processing'] };
  }
  const { capable, reasons } = deviceCapability(device);
  if (!capable) return { route: 'server', reasons };
  if (tier === 'self_serve') return { route: 'device', reasons: ['device capable; self-serve tier'] };
  return { route: 'hybrid', reasons: ['device preview now, server builds the final model'] };
}

/**
 * After a device-built model fails quality checks, should the server take over?
 * Only possible when the raw photos were (or will be) uploaded.
 */
export function shouldEscalate({ route, qualityPassed, photosAvailable }) {
  return route === 'device' && !qualityPassed && Boolean(photosAvailable);
}
