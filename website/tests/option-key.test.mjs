import assert from 'node:assert/strict';
import { examples } from '../src/examples.js';

const landing = { dataset: { optionHeld: 'false' } };
const keycap = new EventTarget();
const quote = {textContent:''};
const hint = {textContent:'', dataset:{}};
keycap.setPointerCapture = () => {};
const win = new EventTarget();
win.location = { hash: '' };
const phases = [];
win.addEventListener('optiondemo', e => phases.push(e.detail));
const doc = new EventTarget();
doc.hidden = false;
doc.querySelector = query => ({'.landing': landing, '.option-key': keycap, '.held-quote': quote, '.option-hint': hint})[query];
Object.assign(globalThis, { document: doc, window: win });
await import('../src/option-key.js');
function event(target, type, props = {}) {
  const e = new Event(type, { cancelable: true });
  for (const [k,v] of Object.entries(props)) Object.defineProperty(e, k, { value: v });
  target.dispatchEvent(e);
}
function held(expected) { assert.equal(landing.dataset.optionHeld, String(expected)); }
const right = { code:'AltRight', key:'Alt', location:2 };
const left = { code:'AltLeft', key:'Alt', location:1 };

event(win,'keydown',left); held(false);
assert.equal(hint.textContent, 'NOT this one');
event(win,'keydown',{...left,repeat:true});
assert.equal(hint.dataset.side, 'left');
event(win,'keyup',left);
event(win,'keydown',left); held(false);
assert.equal(hint.textContent, 'This one!');
assert.equal(hint.dataset.side, 'right');
event(win,'keyup',left);
assert.equal(phases.length, 0);
event(win,'keydown',right); held(true);
assert.equal(hint.textContent, '');
event(win,'keydown',left);
assert.equal(hint.textContent, '');
event(win,'keydown',{...right,repeat:true}); held(true);
event(win,'keyup',left); held(true);
event(win,'keyup',right); held(false);
const order = phases.at(-1).example;
event(win,'keydown',left);
assert.equal(hint.dataset.side, 'left');
event(win,'keyup',left);
assert.equal(quote.textContent, '“Install Uber Eats on my Android phone and order food”');
assert.equal(order.id, 'uber-eats');
assert.deepEqual(order.choices, ['Cancel', 'Place order']);
assert.equal(order.demoResult, 'No order was placed.');

// Mouse/touch hold and cancellation.
event(keycap,'pointerdown',{button:0,pointerId:1}); held(true);
event(win,'pointerup',{pointerId:1}); held(false);
event(keycap,'pointerdown',{button:0,pointerId:2}); held(true);
event(win,'pointercancel',{pointerId:2}); held(false);
assert.deepEqual(phases.map(e => e.phase), ['listening','thinking','listening','thinking','listening','idle']);

// Independent simultaneous sources; neither can prematurely release the other.
event(win,'keydown',right); held(true);
event(keycap,'pointerdown',{button:0,pointerId:3}); held(true);
event(win,'keyup',right); held(true);
event(win,'pointerup',{pointerId:3}); held(false);

// Focused on-screen key and state recovery.
event(keycap,'keydown',{code:'Space'}); held(true);
event(win,'keyup',{code:'Space'}); held(false);
event(win,'keydown',right); held(true);
event(win,'blur'); held(false);
event(win,'keydown',right); held(true);
doc.hidden=true; event(doc,'visibilitychange'); held(false);
assert.equal(phases.at(-1).phase, 'idle');
// Adjacent keys brighten independently without turning on the notch.
doc.hidden = false;
const cmdRight = {code:'MetaRight', key:'Meta', location:2};
const cmdLeft = {code:'MetaLeft', key:'Meta', location:1};
const arrowLeft = {code:'ArrowLeft', key:'ArrowLeft'};
const states = (option, command, arrow) => {
  held(option);
  assert.equal(landing.dataset.commandHeld, String(command));
  assert.equal(landing.dataset.arrowHeld, String(arrow));
};
event(win,'keydown',cmdLeft); states(false,false,false);
event(win,'keydown',cmdRight); states(false,true,false);
event(win,'keyup',cmdRight); states(false,false,false);
event(win,'keyup',cmdLeft); states(false,false,false);
event(win,'keydown',{...cmdLeft,code:'Unidentified'}); states(false,false,false);
event(win,'keydown',{...cmdRight,code:'Unidentified'}); states(false,true,false);
event(win,'keyup',cmdLeft); states(false,true,false);
event(win,'keyup',{...cmdRight,code:'Unidentified'}); states(false,false,false);
event(win,'keydown',arrowLeft); states(false,false,true);
event(win,'keydown',right); states(true,false,true);
event(win,'keyup',right); states(false,false,true);
event(win,'keyup',arrowLeft); states(false,false,false);
event(win,'keydown',cmdRight); event(win,'keydown',arrowLeft); states(false,true,true);
event(win,'blur'); states(false,false,false);
event(win,'keydown',{...left,code:'Unidentified'});
assert.ok(hint.textContent);
event(win,'blur');
assert.equal(hint.textContent, '');
// Quotes change on distinct correct holds, remain stable during a hold, and
// cannot repeat immediately, including when a shuffled cycle rolls over.
const before = quote.textContent;
event(win,'keydown',cmdRight); event(win,'keyup',cmdRight);
assert.equal(quote.textContent,before);
let prior=before;
const pairs = new Map();
for (let i=0;i<examples.length * 2 + 1;i++) {
  const count = phases.length;
  event(win,'keydown',right);
  const current=quote.textContent;
  assert.ok(current.startsWith('“')&&current.endsWith('”'));
  assert.notEqual(current,prior);
  event(win,'keydown',{...right,repeat:true});
  event(win,'keydown',arrowLeft); event(win,'keyup',arrowLeft);
  assert.equal(quote.textContent,current);
  event(win,'keyup',right); held(false);
  assert.equal(phases.length, count + 2);
  const { phase, example } = phases.at(-1);
  assert.equal(phase, 'thinking');
  assert.equal(current, '“' + example.prompt + '”');
  assert.ok(example.title && (example.text || example.items?.length));
  if (pairs.has(current)) assert.equal(pairs.get(current), example);
  pairs.set(current, example);
  prior=current;
}
assert.equal(pairs.size, examples.length);
assert.equal(new Set(pairs.values()).size, examples.length);
const menu = pairs.get('“Show me La Mesa’s menu on Wolt.”');
assert.match(menu.subtitle, /Wolt/);
assert.equal(menu.items.length, 4);
for (const {label, value, detail} of menu.items) {
  assert.ok(label && detail);
  assert.match(value, /^€\d+\.\d{2}$/);
}
assert.match(pairs.get('“Come up with a better app name than potato.”').title, /potato is already perfect/);
assert.equal(new Set(examples.map(e => e.id)).size, examples.length);
assert.deepEqual(new Set(examples.map(e => e.layout)), new Set(['answer','code','comparison','list','media','menu','steps']));
landing.dataset.demo = 'reply';
event(win,'keydown',right);
event(win,'keyup',right);
held(false);
assert.equal(phases.at(-1).phase, 'idle');
console.log('All Option, adjacent-key, and randomized quote tests passed.');
