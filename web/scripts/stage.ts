/**
 * Copies the Godot export (../build/web, from `make export`) into public/ for
 * Workers static assets, swapping index.wasm for a gzipped index.wasm.gz, and
 * adds the music tracks (music/, from tools/encode-music.py) and the ambience beds
 * (ambient/, listed in ../data/ambient.json) beside it. Long audio lives here, never
 * in the .pck (see scripts/autoload/sfx.gd).
 *
 * Static assets are served before the Worker runs, so their caching is set in
 * public/_headers: a track's or bed's name is a hash of its bytes, so browsers keep
 * it for good and a returning player downloads none.
 */
import { cpSync, existsSync, readFileSync, rmSync, writeFileSync, statSync } from 'node:fs';
import { gzipSync, constants } from 'node:zlib';
import { basename, join } from 'node:path';

const src = new URL('../../build/web/', import.meta.url).pathname;
const out = new URL('../public/', import.meta.url).pathname;
const music = new URL('../music/', import.meta.url).pathname;
const ambient = new URL('../ambient/', import.meta.url).pathname;

if (!existsSync(join(src, 'index.html'))) {
  throw new Error(`no web export at ${src}; run \`make export\` from the repo root first`);
}
rmSync(out, { recursive: true, force: true });
cpSync(src, out, { recursive: true });
rmSync(join(out, 'index.wasm'));
const wasm = readFileSync(join(src, 'index.wasm'));
writeFileSync(join(out, 'index.wasm.gz'), gzipSync(wasm, { level: constants.Z_BEST_COMPRESSION }));
cpSync(music, join(out, 'music'), { recursive: true });
// ambient/ may hold no beds yet (only its .gitkeep); dotfiles are never served.
if (existsSync(ambient)) {
  cpSync(ambient, join(out, 'ambient'), { recursive: true, filter: (p) => !basename(p).startsWith('.') });
}
const forever = '  Cache-Control: public, max-age=31536000, immutable\n';
writeFileSync(join(out, '_headers'), `/music/*\n${forever}/ambient/*\n${forever}`);
const mb = (p: string) => (statSync(p).size / 1048576).toFixed(1);
console.log(`staged ${out}: index.wasm ${mb(join(src, 'index.wasm'))} MB -> index.wasm.gz ${mb(join(out, 'index.wasm.gz'))} MB`);
