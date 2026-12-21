import { examples } from './examples.js';

const landing = document.querySelector('.landing');
const keycap = document.querySelector('.option-key');
const hint = document.querySelector('.option-hint');
const quote = document.querySelector('.held-quote');
let promptBag = [];
let lastPrompt = null;
let optionWasHeld = false;
function nextPrompt() {
  if (promptBag.length === 0) {
    promptBag = [...examples];
    // Shuffle without replacement; a new cycle cannot repeat its predecessor.
    for (let i=promptBag.length-1;i>0;i--) {
      const j=Math.floor(Math.random()*(i+1));
      [promptBag[i],promptBag[j]]=[promptBag[j],promptBag[i]];
    }
    const tail=promptBag.length-1;
    if (!lastPrompt) {
      const first = examples.find(example => '#' + example.id === window.location.hash) ?? examples[0];
      const index = promptBag.indexOf(first);
      [promptBag[index], promptBag[tail]] = [promptBag[tail], promptBag[index]];
    } else if (promptBag[tail]===lastPrompt) {
      [promptBag[0],promptBag[tail]]=[promptBag[tail],promptBag[0]];
    }
  }
  lastPrompt=promptBag.pop();
  return lastPrompt;
}
let keyboardHeld = false;
let nextHold;
let hintTimeout;
let missedOption = false;
let focusedKey = null;
let pointerId = null;
let commandHeld = false;
let arrowHeld = false;

function optionSide(event) {
  if (event.code === 'AltLeft') return 1;
  if (event.code === 'AltRight') return 2;
  if ((!event.code || event.code === 'Unidentified') && (event.key === 'Alt' || event.key === 'AltGraph')) {
    return event.location;
  }
}
function resetHint() {
  clearTimeout(hintTimeout);
  missedOption = false;
  hint.textContent = '';
}
function isRightCommand(event) {
  return event.code === 'MetaRight' || event.code === 'OSRight' ||
    ((!event.code || event.code === 'Unidentified') && event.location === 2 &&
      (event.key === 'Meta' || event.key === 'OS'));
}
function isLeftArrow(event) {
  return event.code === 'ArrowLeft' || event.key === 'ArrowLeft';
}
function update(cancelled = false) {
  const optionHeld = keyboardHeld || focusedKey !== null || pointerId !== null;
  if (optionHeld !== optionWasHeld || (cancelled && !optionHeld)) {
    if (optionHeld) {
      resetHint();
      quote.textContent = '“' + nextPrompt().prompt + '”';
    }
    const phase = optionHeld ? 'listening' : cancelled ? 'idle' : 'thinking';
    window.dispatchEvent(new CustomEvent('optiondemo', { detail: { phase, example: lastPrompt } }));
  }
  optionWasHeld=optionHeld;
  landing.dataset.optionHeld = String(optionHeld);
  landing.dataset.commandHeld = String(commandHeld);
  landing.dataset.arrowHeld = String(arrowHeld);
}
function releaseAll() {
  resetHint();
  clearTimeout(nextHold);
  keyboardHeld = false;
  focusedKey = null;
  pointerId = null;
  commandHeld = false;
  arrowHeld = false;
  update(true);
}
window.addEventListener('keydown', event => {
  const side = optionSide(event);
  if (side === 1) {
    if (!event.repeat && !optionWasHeld) {
      clearTimeout(hintTimeout);
      hint.dataset.side = missedOption ? 'right' : 'left';
      hint.textContent = missedOption ? 'This one!' : 'NOT this one';
      missedOption = true;
    }
    return;
  }
  if (side === 2) {
    event.preventDefault();
    if (event.repeat) return;
    if (landing.dataset.demo === 'reply') {
      resetHint();
      window.dispatchEvent(new CustomEvent('optiondemo', { detail: { phase: 'idle' } }));
      nextHold = setTimeout(() => {
        keyboardHeld = true;
        update();
      }, 300);
      return;
    }
    keyboardHeld = true;
  } else if (isRightCommand(event)) {
    commandHeld = true;
  } else if (isLeftArrow(event)) {
    arrowHeld = true;
  } else {
    return;
  }
  update();
}, true);
window.addEventListener('keyup', event => {
  const side = optionSide(event);
  if (side === 1) {
    if (hint.textContent) hintTimeout = setTimeout(() => { hint.textContent = ''; }, 1800);
    return;
  }
  if (side === 2) {
    event.preventDefault();
    clearTimeout(nextHold);
    keyboardHeld = false;
  } else if (isRightCommand(event)) {
    commandHeld = false;
  } else if (isLeftArrow(event)) {
    arrowHeld = false;
  } else {
    return;
  }
  update();
}, true);

// Press and hold the visual key with a mouse, pen, or touch.
keycap.addEventListener('pointerdown', event => {
  if (event.button !== 0 || pointerId !== null) return;
  event.preventDefault();
  pointerId = event.pointerId;
  try { keycap.setPointerCapture(event.pointerId); } catch {}
  update();
});
function releasePointer(event) {
  if (event.pointerId === pointerId) {
    pointerId = null;
    update(event.type !== 'pointerup');
  }
}
window.addEventListener('pointerup', releasePointer, true);
window.addEventListener('pointercancel', releasePointer, true);
keycap.addEventListener('lostpointercapture', releasePointer);
keycap.addEventListener('contextmenu', event => event.preventDefault());

// Keyboard accessibility for users who focus the on-screen keycap.
keycap.addEventListener('keydown', event => {
  if (event.code !== 'Space' && event.code !== 'Enter') return;
  event.preventDefault();
  if (focusedKey === null) focusedKey = event.code;
  update();
});
window.addEventListener('keyup', event => {
  if (event.code !== focusedKey) return;
  focusedKey = null;
  update();
});
keycap.addEventListener('blur', () => {
  if (!focusedKey) return;
  focusedKey = null;
  update(true);
});
window.addEventListener('blur', releaseAll);
document.addEventListener('visibilitychange', () => {
  if (document.hidden) releaseAll();
});
