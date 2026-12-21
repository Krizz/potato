import { texturedQuad } from './textured-quad.js';

const logo = document.querySelector('.potato-logo');
const image = logo.querySelector('img');
const canvas = logo.querySelector('canvas');
const reduced = matchMedia('(prefers-reduced-motion: reduce)');
const fragment = `
  precision highp float;
  varying vec2 vUV;
  uniform sampler2D model;
  uniform float time;

  void main() {
    float mask = texture2D(model, vUV).a;
    vec2 p = (vUV - 0.5) * 4.0;
    float radius = length(p);
    vec2 direction = p / max(radius, 0.3);
    float angle = time * 0.94 + 0.32 * sin(time * 1.4);
    float sweep = dot(direction, vec2(cos(angle), sin(angle)));
    float glint = pow(max(0.0, sweep), 20.0) * smoothstep(0.28, 0.56, radius);
    float wave = sin(2.6 * p.y + time * 1.3 + sin(3.0 * p.x - time));
    float hue = 0.5 + 0.57 * p.x + 0.21 * wave + 0.12 * sweep;
    vec3 cyan = vec3(0.16, 0.73, 1.0);
    vec3 color = mix(vec3(0.26, 1.0, 0.83), cyan, smoothstep(0.0, 0.54, hue));
    color = mix(color, vec3(0.53, 0.47, 1.0), smoothstep(0.5, 1.0, hue));
    float core = smoothstep(0.52, 1.0, mask);
    float halo = mask * (0.50 + 0.22 * wave + 0.78 * glint) * (1.0 - smoothstep(1.0, 1.8, radius));
    color = mix(color, vec3(0.90, 1.0, 1.0), core * glint * 0.85);
    gl_FragColor = vec4(color, mix(halo, 1.0, core));
  }
`;

async function start() {
  const gl = canvas.getContext('webgl', {
    antialias: false, depth: false, premultipliedAlpha: false, powerPreference: 'low-power'
  });
  if (!gl) return;
  await image.decode();
  // Bake the halo once so the shader only samples one texture per pixel.
  const mask = document.createElement('canvas');
  const size = canvas.width;
  mask.width = mask.height = size;
  const source = mask.cloneNode();
  source.getContext('2d').drawImage(image, size / 4, size / 4, size / 2, size / 2);
  const ctx = mask.getContext('2d');
  ctx.shadowColor = '#000a';
  for (const blur of [80, 36, 12]) {
    ctx.shadowBlur = blur;
    ctx.drawImage(source, 0, 0);
  }
  const program = texturedQuad(gl, fragment, mask);
  const time = gl.getUniformLocation(program, 'time');
  let frame, last = -Infinity;
  function draw(now) {
    if (logo.hidden || logo.inert || document.hidden || gl.isContextLost()) return;
    if (now - last >= 1000 / 30 - 1) {
      gl.uniform1f(time, reduced.matches ? 0 : now / 1000);
      gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
      last = now;
      if (!logo.hasAttribute('data-ready')) {
        if (gl.getError() !== gl.NO_ERROR) return;
        logo.dataset.ready = '';
      }
    }
    if (!reduced.matches) frame = requestAnimationFrame(draw);
  }
  function refresh() {
    cancelAnimationFrame(frame);
    last = -Infinity;
    draw(performance.now());
  }
  new MutationObserver(refresh).observe(logo, { attributeFilter: ['hidden', 'inert'] });
  document.addEventListener('visibilitychange', refresh);
  reduced.addEventListener('change', refresh);
  canvas.addEventListener('webglcontextlost', () => { delete logo.dataset.ready; });
  refresh();
}

const observer = new IntersectionObserver(([entry]) => {
  if (!entry.isIntersecting) return;
  observer.disconnect();
  start().catch(() => { delete logo.dataset.ready; });
});
observer.observe(logo);
