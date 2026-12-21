import { statSync } from 'node:fs';
import { installerSize } from './src/installer-size.js';

export default {
  plugins: [{
    name: 'potato-installer-size',
    transformIndexHtml(html) {
      const file = new URL('./public/potato.dmg', import.meta.url);
      const bytes = statSync(file, { throwIfNoEntry: false })?.size;
      return html.replace('<!--installer-size-->', bytes ? installerSize(bytes) : 'Installer unavailable');
    }
  }]
};
