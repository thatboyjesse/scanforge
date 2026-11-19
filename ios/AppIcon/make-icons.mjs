// Renders the ScanForge Capture app icon (light, dark, tinted) into the asset catalog.
//   node ios/AppIcon/make-icons.mjs        (uses sharp from pipeline/worker/node_modules)
import { createRequire } from 'node:module';
import fs from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const require = createRequire(path.join(here, '../../pipeline/worker/package.json'));
const sharp = require('sharp');
const out = path.join(here, '../ScanForgeCapture/Assets.xcassets/AppIcon.appiconset');

// Isometric cube (the product) inside viewfinder corners (the capture), crossed by a scan line.
function icon({ background, corners, top, left, right, edge, beam, glow }) {
  return `<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
  <defs>
    ${background ? `<linearGradient id="bg" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0" stop-color="${background[0]}"/><stop offset="1" stop-color="${background[1]}"/>
    </linearGradient>` : ''}
    <linearGradient id="beam" x1="0" y1="0" x2="1" y2="0">
      <stop offset="0" stop-color="${beam}" stop-opacity="0"/>
      <stop offset=".5" stop-color="${beam}"/>
      <stop offset="1" stop-color="${beam}" stop-opacity="0"/>
    </linearGradient>
    <filter id="glow" x="-20%" y="-400%" width="140%" height="900%"><feGaussianBlur stdDeviation="14"/></filter>
  </defs>
  ${background ? '<rect width="1024" height="1024" fill="url(#bg)"/>' : ''}
  <g fill="none" stroke="${corners}" stroke-width="40" stroke-linecap="round" stroke-linejoin="round">
    <path d="M222 372 V292 a70 70 0 0 1 70 -70 H372"/>
    <path d="M652 222 H732 a70 70 0 0 1 70 70 V372"/>
    <path d="M802 652 V732 a70 70 0 0 1 -70 70 H652"/>
    <path d="M372 802 H292 a70 70 0 0 1 -70 -70 V652"/>
  </g>
  <g stroke="${edge}" stroke-width="10" stroke-linejoin="round">
    <path d="M512 318 L686 418 L512 518 L338 418 Z" fill="${top}"/>
    <path d="M338 418 L512 518 L512 718 L338 618 Z" fill="${left}"/>
    <path d="M686 418 L512 518 L512 718 L686 618 Z" fill="${right}"/>
  </g>
  ${glow ? `<rect x="292" y="548" width="440" height="22" rx="11" fill="${beam}" opacity=".55" filter="url(#glow)"/>` : ''}
  <rect x="292" y="550" width="440" height="18" rx="9" fill="url(#beam)"/>
</svg>`;
}

const variants = {
  // Opaque, as iOS requires for the default icon.
  'AppIcon.png': icon({
    background: ['#2f9a6d', '#0e3b2b'], corners: '#ffffff', edge: '#0e3b2b',
    top: '#ffffff', left: '#dcebe3', right: '#a9cdbb', beam: '#f6c453', glow: true,
  }),
  // Dark mode: the system draws its dark background behind transparent areas.
  'AppIcon-dark.png': icon({
    background: null, corners: '#43b685', edge: '#0b1f16',
    top: '#e9f5ef', left: '#8fc7ac', right: '#4f9a78', beam: '#f6c453', glow: true,
  }),
  // Tinted: grayscale on transparent; iOS applies the user's tint colour.
  'AppIcon-tinted.png': icon({
    background: null, corners: '#d9d9d9', edge: '#1a1a1a',
    top: '#ffffff', left: '#b3b3b3', right: '#808080', beam: '#ffffff', glow: false,
  }),
};

await fs.mkdir(out, { recursive: true });
for (const [file, svg] of Object.entries(variants)) {
  let image = sharp(Buffer.from(svg)).resize(1024, 1024);
  if (file === 'AppIcon.png') image = image.flatten({ background: '#0e3b2b' });
  await image.png().toFile(path.join(out, file));
  console.log(file);
}
await fs.writeFile(path.join(out, 'Contents.json'), JSON.stringify({
  images: [
    { filename: 'AppIcon.png', idiom: 'universal', platform: 'ios', size: '1024x1024' },
    { appearances: [{ appearance: 'luminosity', value: 'dark' }], filename: 'AppIcon-dark.png', idiom: 'universal', platform: 'ios', size: '1024x1024' },
    { appearances: [{ appearance: 'luminosity', value: 'tinted' }], filename: 'AppIcon-tinted.png', idiom: 'universal', platform: 'ios', size: '1024x1024' },
  ],
  info: { author: 'xcode', version: 1 },
}, null, 2));
await fs.writeFile(path.join(out, '../Contents.json'), JSON.stringify({ info: { author: 'xcode', version: 1 } }, null, 2));
