import assert from 'node:assert/strict';
import { test } from 'node:test';
import { chooseRoute, deviceCapability, shouldEscalate } from '../src/routing.js';

const goodPhone = {
  platform: 'ios', hasLiDAR: true, osMajor: 18, thermalState: 'nominal',
  batteryLevel: 0.8, charging: false, freeStorageMB: 10_000,
};

test('capable LiDAR iPhone on self-serve processes on device', () => {
  assert.equal(chooseRoute({ tier: 'self_serve', device: goodPhone }).route, 'device');
});

test('capable device on standard tier goes hybrid', () => {
  assert.equal(chooseRoute({ tier: 'standard', device: goodPhone }).route, 'hybrid');
});

test('premium always goes to the server', () => {
  assert.equal(chooseRoute({ tier: 'premium', device: goodPhone }).route, 'server');
});

test('Android, non-LiDAR, old iOS, hot, low battery and full storage fall back to server', () => {
  const cases = [
    { platform: 'android' },
    { hasLiDAR: false },
    { osMajor: 16 },
    { thermalState: 'serious' },
    { batteryLevel: 0.1 },
    { freeStorageMB: 500 },
  ];
  for (const change of cases) {
    const result = chooseRoute({ tier: 'self_serve', device: { ...goodPhone, ...change } });
    assert.equal(result.route, 'server', JSON.stringify(change));
    assert.ok(result.reasons.length > 0);
  }
});

test('low battery is fine while charging', () => {
  assert.ok(deviceCapability({ ...goodPhone, batteryLevel: 0.1, charging: true }).capable);
});

test('studio uploads with no device report go to server', () => {
  assert.equal(chooseRoute({ tier: 'standard' }).route, 'server');
});

test('escalate only failed device models that have photos', () => {
  assert.equal(shouldEscalate({ route: 'device', qualityPassed: false, photosAvailable: true }), true);
  assert.equal(shouldEscalate({ route: 'device', qualityPassed: false, photosAvailable: false }), false);
  assert.equal(shouldEscalate({ route: 'device', qualityPassed: true, photosAvailable: true }), false);
  assert.equal(shouldEscalate({ route: 'server', qualityPassed: false, photosAvailable: true }), false);
});
