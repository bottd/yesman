// Draws the link-preview card, site/og.png: the logo with the headline under
// it, on white, at the 1200x630 that social sites expect.
//
//   pnpm install && pnpm card
//
// Uses takumi, which lays out the HTML below and renders it without a
// browser. `pnpm card` runs build.js first, because the card shows the logo
// file that build.js writes.
import { readFile, writeFile } from 'node:fs/promises';
import path from 'node:path';
import { Renderer } from '@takumi-rs/core';

const here = import.meta.dirname;
const repo = path.resolve(here, '..', '..');

// The size and the headline are repeated in site.template.html's og:image
// tags, and the ink colour is the light palette's in build.js.
const SIZE = { width: 1200, height: 630 };
const INK = '#16161A';

const html = `
<div style="width: 100%; height: 100%; display: flex; align-items: center; justify-content: center; background: #FFFFFF;">
  <div style="display: flex; flex-direction: column; align-items: flex-start; gap: 56px;">
    <img src="logo.svg" style="width: 560px;">
    <div style="display: flex; flex-direction: column; font-family: 'Archivo Black'; font-size: 70px; line-height: 86px; color: ${INK};">
      <span>Stop being a yesman.</span>
      <span>Install one instead.</span>
    </div>
  </div>
</div>`;

const png = await new Renderer().render(html, {
  ...SIZE,
  fonts: [await readFile(path.join(here, 'fonts', 'ArchivoBlack-Regular.ttf'))],
  images: [{ src: 'logo.svg', data: await readFile(path.join(repo, 'assets', 'yesman-logo-light.svg')) }],
});
await writeFile(path.join(repo, 'site', 'og.png'), png);
console.log('site/og.png');
