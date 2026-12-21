import { renderExample } from './render-example.js';

const landing = document.querySelector('.landing');
const canvas = document.querySelector('.notch-glow');
const card = document.querySelector('.notification');
const device = document.querySelector('.device-stack');
const message = card.querySelector('[role="status"]');
const close = card.querySelector('button');
const download = document.querySelector('.download-cta');
const intro = document.querySelector('.intro');
const logo = document.querySelector('.potato-logo');
const reduced = matchMedia('(prefers-reduced-motion: reduce)');
const ctx = canvas.getContext('2d');
ctx.scale(3, 3);

// Match NotchGlow.swift in the laptop render's 2200-unit coordinate space.
const outline = new Path2D();
outline.moveTo(22, -3);
outline.arcTo(22, 38.5, 130, 38.5, 9);
outline.arcTo(238, 38.5, 238, -3, 9);
outline.lineTo(238, -3);
const passes = [[14, .18], [7, .4], [2.5, 1]];
const listening = [[94,235,212], [56,189,247], [130,140,247], [56,189,247]];
const thinking = [[191,90,242], [255,55,95], [255,159,10], [10,132,255]];
const mix = (a, b, t) => a + (b - a) * t;
const ease = t => t * t * (3 - 2 * t);

function gradient(elapsed, blend) {
  const period = 257 * 1.4;
  const phase = (elapsed / 3000 % 1) * period;
  const flow = ctx.createLinearGradient(phase - period, 0, phase + period, 0);
  const colors = listening.map((rgb, i) => rgb.map((v, j) => mix(v, thinking[i][j], blend)));
  for (let step = 0; step < 24; step++) {
    const i = Math.floor(step / 6);
    const t = ease(step % 6 / 6);
    const rgb = colors[i].map((v, j) => Math.round(mix(v, colors[(i + 1) % 4][j], t)));
    const color = 'rgb(' + rgb.join(',') + ')';
    flow.addColorStop(step / 48, color);
    flow.addColorStop(.5 + step / 48, color);
    if (!step) flow.addColorStop(1, color);
  }
  return flow;
}

let size = 0, velocity = 0;
function spring(target, seconds) {
  const offset = size - target;
  const slope = (velocity + 13 * offset) / 22;
  const sin = Math.sin(22 * seconds), cos = Math.cos(22 * seconds);
  const envelope = Math.exp(-13 * seconds);
  const next = envelope * (offset * cos + slope * sin);
  velocity = 22 * envelope * (slope * cos - offset * sin) - 13 * next;
  size = target + next;
  return Math.min(2, Math.max(0, size));
}

let demoPlayed = false;
function updateDownload() {
  const end = card.inert ? 0 : card.offsetTop + card.offsetHeight + 16;
  download.style.setProperty('--clearance', end + download.offsetHeight / 2 + 'px');
  const room = landing.clientHeight - device.offsetTop;
  const bottom = landing.dataset.endCrop === 'true' ? room - 12 : Math.min(room, device.offsetWidth * .61);
  download.inert = !demoPlayed || (end > 0 && end + download.offsetHeight > bottom);
}
new ResizeObserver(updateDownload).observe(card);

let strokeScale = 1;
window.addEventListener('macbooklayout', ({ detail }) => {
  strokeScale = Math.min(2.5, Math.max(1, 900 / detail.width));
  if (!card.inert) updateDownload();
});

let started, previous, released, frame, timer;
function draw(now) {
  const elapsed = reduced.matches ? 0 : Math.max(0, now - started);
  const blend = released == null ? 0 : reduced.matches ? 1 : ease(Math.min(1, Math.max(0, now - released) / 600));
  const level = .45 + .28 * Math.sin(elapsed / 110) + .17 * Math.sin(elapsed / 55);
  const target = released == null ? 1 + .7 * level : .85;
  const strength = reduced.matches ? 1 : spring(target, Math.max(0, now - previous) / 1000);
  previous = now;
  const breath = mix(.8 + .2 * Math.cos(elapsed * Math.PI / 1600), 1, blend);
  ctx.clearRect(0, 0, 260, 64);
  ctx.strokeStyle = gradient(elapsed, blend);
  for (const [width, opacity] of passes) {
    const scale = width === 2.5 ? .65 + .35 * strength : strength + .8 * Math.max(0, strength - 1);
    ctx.lineWidth = Math.max(.01, width * scale * strokeScale);
    ctx.globalAlpha = opacity * breath;
    ctx.stroke(outline);
  }
  if (!reduced.matches) frame = requestAnimationFrame(draw);
}

function setPhase(phase) {
  clearTimeout(timer);
  cancelAnimationFrame(frame);
  landing.dataset.demo = phase;
  card.inert = phase !== 'reply';
  if (phase === 'thinking') demoPlayed = true;
  intro.inert = demoPlayed || phase === 'listening';
  logo.inert = intro.inert;
  updateDownload();
  if (phase !== 'listening' && phase !== 'thinking') return;
  const now = performance.now();
  if (phase === 'listening') {
    started = previous = now;
    released = null;
    size = velocity = 0;
  } else {
    released = now;
  }
  draw(now);
}

function dismiss() {
  if (card.contains(document.activeElement)) document.querySelector('.option-key').focus({ preventScroll: true });
  setPhase('idle');
}

function showReply(example) {
  renderExample(message, example);
  setPhase('reply');
  timer = setTimeout(dismiss, example.layout === 'answer' && !example.copy ? 8000 : 20000);
}

window.addEventListener('optiondemo', ({ detail: { phase, example } }) => {
  setPhase(phase);
  if (phase === 'thinking') timer = setTimeout(() => showReply(example), 800);
});
close.addEventListener('click', dismiss);
card.addEventListener('pointerenter', () => clearTimeout(timer));
card.addEventListener('focusin', () => clearTimeout(timer));
card.addEventListener('pointerleave', () => {
  if (!card.inert && !card.contains(document.activeElement)) timer = setTimeout(dismiss, 8000);
});
window.addEventListener('keydown', event => {
  if (event.key === 'Escape' && !card.inert) dismiss();
});
