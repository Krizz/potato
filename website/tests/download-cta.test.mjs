import assert from 'node:assert/strict';
import { existsSync, readFileSync, statSync } from 'node:fs';
import { installerSize } from '../src/installer-size.js';
import config from '../vite.config.js';

const html = readFileSync(new URL('../index.html', import.meta.url), 'utf8');
assert.match(html, /<a class="download-cta" href="\.\/potato\.dmg" download="potato\.dmg" inert>/);
assert.equal(installerSize(599277), 'Only 599 KB');
assert.equal(installerSize(1024000), 'Only 1.02 MB');
const staged = new URL('../public/potato.dmg', import.meta.url);
const bytes = statSync(staged, { throwIfNoEntry: false })?.size;
const rendered = config.plugins[0].transformIndexHtml(html);
const expected = bytes ? installerSize(bytes) : 'Installer unavailable';
assert.ok(rendered.includes('<small class="download-size">' + expected + '</small>'));
const installer = new URL('../../build/release/potato.dmg', import.meta.url);
if (existsSync(installer)) {
  assert.ok(readFileSync(installer).equals(readFileSync(staged)));
}
