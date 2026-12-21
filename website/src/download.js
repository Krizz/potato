import { installerSize } from './installer-size.js';

const link = document.querySelector('.download-cta');
const size = link.querySelector('.download-size');
// A notarized release can replace the DMG between website builds.
fetch(link.href, { method: 'HEAD', cache: 'no-cache' })
  .then(response => {
    const bytes = Number(response.headers.get('content-length'));
    if (response.status === 404 || (response.ok && response.headers.get('content-type')?.includes('text/html'))) {
      link.removeAttribute('href');
      link.setAttribute('aria-disabled', 'true');
      size.textContent = 'Installer unavailable';
    } else if (response.ok && Number.isSafeInteger(bytes) && bytes > 0) {
      size.textContent = installerSize(bytes);
    }
  })
  .catch(() => {});
