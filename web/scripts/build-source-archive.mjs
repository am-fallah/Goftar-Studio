#!/usr/bin/env node
// Generates the GPL corresponding-source archives. `npm run build` also runs this automatically into dist/source/.
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { writeSourceArchives } from './source-archive.mjs';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const outDir = path.join(root, 'dist/source');
const written = writeSourceArchives(root, outDir);
console.log(`Source archives written to ${path.relative(root, outDir)}/`);
for (const w of written) console.log(`  ${w.name} (${(w.bytes / 1e6).toFixed(2)} MB)`);
