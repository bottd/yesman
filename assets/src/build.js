// Builds the Yesman logo files and the one-page site.
//
//   node assets/src/build.js
//
// Reads the wordmark from words-out.svg (its outlines) and words-out.csv
// (their measurements), both written by `render.sh --text`, and the page from
// site.template.html. Writes:
//   assets/yesman-logo{,-light,-dark}.svg, assets/yesman-icon-light.svg
//   site/favicon.svg, site/index.html
// The head is drawn here from fixed coordinates; edit head() to change it.
const fs = require('fs');
const path = require('path');
const here = __dirname;
const repo = path.resolve(here, '..', '..');
const read = (name) => fs.readFileSync(path.join(here, name), 'utf8');

function attr(xml, id, name) {
  const tag = xml.match(new RegExp(`<[^<>]*\\bid="${id}"[^<>]*>`));
  const value = tag && tag[0].match(new RegExp(`\\b${name}="([^"]*)"`));
  if (!value) throw new Error(`no ${name} found for "${id}"`);
  return value[1];
}

// Each word of the wordmark: its outline, the box Inkscape measured around
// it, and the baseline it was set on in words.svg.
const words = {};
for (const line of read('words-out.csv').trim().split('\n')) {
  const [id, x, y, w, h] = line.split(',');
  words[id] = {
    d: attr(read('words-out.svg'), id, 'd').replace(/\s+/g, ' ').trim(),
    box: { x: +x, y: +y, w: +w, h: +h },
    baseline: +attr(read('words.svg'), id, 'y'),
  };
}
const { yesman, lgtm, forever } = words;
if (!yesman || !lgtm || !forever) {
  throw new Error('words-out.csv must list yesman, lgtm and forever; run render.sh --text');
}

const PALETTES = {
  light: { ink: '#16161A', acc: '#D62839' },
  dark: { ink: '#EDEDEF', acc: '#EF4352' },
};

// Where colours must follow the viewer's light or dark mode (the 'auto' files
// and the site), elements carry classes instead of colours: .i and .a fill
// with ink and accent, .is and .as stroke with them.
const CLASS = { ink: 'i', acc: 'a' };
const rules = (colours, scope = '') =>
  Object.entries(CLASS)
    .map(([role, c]) => `${scope}.${c}{fill:${colours[role]}}${scope}.${c}s{stroke:${colours[role]}}`)
    .join('');
const autoStyle = () =>
  `<style>${rules(PALETTES.light)}@media (prefers-color-scheme: dark){${rules(PALETTES.dark)}}</style>`;

// painter(mode) returns paint({ fill, stroke }), which gives the paint
// attributes for one element; each of fill and stroke is 'ink', 'acc' or left out.
function painter(mode) {
  const palette = PALETTES[mode]; // none for 'auto'
  return ({ fill, stroke }) =>
    palette
      ? [fill && `fill="${palette[fill]}"`, stroke && `stroke="${palette[stroke]}"`].filter(Boolean).join(' ')
      : `class="${[fill && CLASS[fill], stroke && CLASS[stroke] + 's'].filter(Boolean).join(' ')}"`;
}

const HAIR = 'M98 138 C92 96 124 76 160 78 C196 78 228 96 230 120 C222 114 212 112 204 117 C196 106 178 101 162 105 C140 110 118 120 98 138 Z';
const SHINE = 'M174 88 C187 89 198 94 206 101';

// Head in the canvas's own coordinates (head centred at 160,148).
function head(mode, idp, { shine = true } = {}) {
  const paint = painter(mode);
  const band = paint({ fill: 'acc', stroke: 'ink' });
  const mask = shine
    ? `<mask id="${idp}-shine" maskUnits="userSpaceOnUse" x="0" y="0" width="300" height="300">` +
      `<rect x="0" y="0" width="300" height="300" fill="#fff"/>` +
      `<path d="${SHINE}" fill="none" stroke="#000" stroke-width="4" stroke-linecap="round"/></mask>`
    : '';
  return [
    mask,
    `<circle cx="160" cy="148" r="62" fill="none" ${paint({ stroke: 'ink' })} stroke-width="8"/>`,
    `<path d="${HAIR}" ${paint({ fill: 'ink' })}${shine ? ` mask="url(#${idp}-shine)"` : ''}/>`,
    `<path d="M98 146 C80 140 66 128 50 114 L44 130 C60 144 78 152 96 154 Z" ${band} stroke-width="5" stroke-linejoin="round"/>`,
    `<path d="M98 152 C80 160 68 172 58 190 L72 196 C80 180 90 168 100 158 Z" ${band} stroke-width="5" stroke-linejoin="round"/>`,
    `<path d="M96 131 C130 122 192 122 224 131 L222 163 C190 155 130 155 98 163 Z" ${band} stroke-width="6" stroke-linejoin="round"/>`,
    `<circle cx="100" cy="148" r="9" ${band} stroke-width="5"/>`,
    `<path d="M144 181 Q172 209 202 179" fill="none" ${paint({ stroke: 'ink' })} stroke-width="7" stroke-linecap="round"/>`,
  ].join('\n');
}

// Lockup layout: the head (200 wide), "yesman" beside it, and under that the
// [LGTM] stamp followed by "forever". Everything that depends on the words is
// worked out from their measurements, so new text in words.svg still fits.
const TAGLINE_SCALE = 0.32; // size of the stamp row relative to "yesman"
const STAMP_PAD = { x: 12, y: 9 };
const stamp = {
  x: 230,
  y: 128,
  w: lgtm.box.w * TAGLINE_SCALE + 2 * STAMP_PAD.x,
  h: lgtm.box.h * TAGLINE_SCALE + 2 * STAMP_PAD.y,
};
// Where each word's own origin goes.
const at = {
  yesman: { x: 226 - yesman.box.x, y: 30 - yesman.box.y }, // left edge at 226, top at 30
  lgtm: {
    x: stamp.x + STAMP_PAD.x - lgtm.box.x * TAGLINE_SCALE,
    y: stamp.y + STAMP_PAD.y - lgtm.box.y * TAGLINE_SCALE,
  },
};
at.forever = {
  x: stamp.x + stamp.w + 16 - forever.box.x * TAGLINE_SCALE,
  y: at.lgtm.y + (lgtm.baseline - forever.baseline) * TAGLINE_SCALE, // same baseline as LGTM
};
const lockupRight = Math.max(
  at.yesman.x + yesman.box.x + yesman.box.w,
  at.forever.x + (forever.box.x + forever.box.w) * TAGLINE_SCALE,
);
const LOCKUP_VB = `0 20 ${Math.ceil(lockupRight + 7)} 164`;
const ICON_VB = '37 45 200 200';
const LOCKUP_LABEL = 'Yesman. LGTM forever.';
const ICON_LABEL = 'Yesman';

function lockup(mode, idp) {
  const paint = painter(mode);
  const f = (n) => +n.toFixed(2);
  const move = (p) => `translate(${f(p.x)} ${f(p.y)})`;
  return [
    `<g transform="translate(-38 -48)">`,
    head(mode, idp),
    `</g>`,
    `<path transform="${move(at.yesman)}" d="${yesman.d}" ${paint({ fill: 'ink' })}/>`,
    `<g transform="rotate(-6 ${f(stamp.x + stamp.w / 2)} ${f(stamp.y + stamp.h / 2)})">`,
    `<rect x="${stamp.x}" y="${stamp.y}" width="${f(stamp.w)}" height="${f(stamp.h)}" rx="5" fill="none" ${paint({ stroke: 'acc' })} stroke-width="4"/>`,
    `<path transform="${move(at.lgtm)} scale(${TAGLINE_SCALE})" d="${lgtm.d}" ${paint({ fill: 'acc' })}/>`,
    `</g>`,
    `<path transform="${move(at.forever)} scale(${TAGLINE_SCALE})" d="${forever.d}" ${paint({ fill: 'ink' })}/>`,
  ].join('\n');
}

const svgOpen = (viewBox, label, attrs) =>
  `<svg xmlns="http://www.w3.org/2000/svg" viewBox="${viewBox}" ${attrs} role="img" aria-label="${label}">`;

// A standalone SVG file, shown at twice its viewBox size by default.
function svgFile(viewBox, label, body, mode) {
  const [, , w, h] = viewBox.split(' ').map(Number);
  return `${svgOpen(viewBox, label, `width="${w * 2}" height="${h * 2}"`)}\n<title>${label}</title>\n` +
    (mode === 'auto' ? autoStyle() + '\n' : '') + body + '\n</svg>\n';
}

// Fills each {{name}} in the template. A name the template uses but values
// lacks, or the other way round, is an error.
function fill(template, values) {
  const unused = new Set(Object.keys(values));
  const html = template.replace(/\{\{([\w.]+)\}\}/g, (placeholder, name) => {
    if (!(name in values)) throw new Error(`site.template.html: nothing to fill ${placeholder} with`);
    unused.delete(name);
    return values[name];
  });
  if (unused.size) throw new Error(`site.template.html: no placeholder for ${[...unused].join(', ')}`);
  return html;
}

const out = {};
for (const mode of ['auto', 'light', 'dark']) {
  const suffix = mode === 'auto' ? '' : '-' + mode;
  out[`assets/yesman-logo${suffix}.svg`] = svgFile(LOCKUP_VB, LOCKUP_LABEL, lockup(mode, 'ym' + mode), mode);
}
// render.sh draws the PNG plugin icon from this one.
out['assets/yesman-icon-light.svg'] = svgFile(ICON_VB, ICON_LABEL, head('light', 'yilight'), 'light');
out['site/favicon.svg'] = svgFile(ICON_VB, ICON_LABEL, head('auto', 'fav', { shine: false }), 'auto');

// Where the site is published, with a trailing slash. The page's link-preview
// tags need it, because a preview image must be given as an absolute URL.
const SITE_URL = 'https://yesman.drake.dev/';

// The site inlines the lockup, so it needs no other files. The page takes its
// ink and accent colours from PALETTES ({{light.ink}} and so on), and colours
// the logo's classes from them.
const siteValues = {
  LOGO: `${svgOpen(LOCKUP_VB, LOCKUP_LABEL, 'class="logo"')}\n${lockup('auto', 'site')}\n</svg>`,
  LOGO_RULES: rules({ ink: 'var(--ink)', acc: 'var(--acc)' }, '.logo '),
  SITE_URL,
};
for (const [mode, palette] of Object.entries(PALETTES)) {
  for (const [role, colour] of Object.entries(palette)) siteValues[`${mode}.${role}`] = colour;
}
out['site/index.html'] = fill(read('site.template.html'), siteValues);

for (const [rel, text] of Object.entries(out)) {
  const p = path.join(repo, rel);
  fs.mkdirSync(path.dirname(p), { recursive: true });
  fs.writeFileSync(p, text);
  console.log(rel);
}
