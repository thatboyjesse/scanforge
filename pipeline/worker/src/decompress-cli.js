#!/usr/bin/env node
// node src/decompress-cli.js <model.glb> <out.glb>   (used by the web bench for Blender downloads)
import { decompress } from './steps.js';

const [input, output] = process.argv.slice(2);
if (!input || !output) {
  console.error('Usage: node src/decompress-cli.js <model.glb> <out.glb>');
  process.exit(1);
}
const bytes = await decompress(input, output);
console.log(`${output} ${bytes}`);
