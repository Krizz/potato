import assert from 'node:assert/strict';
import { revealFrame, SCREEN_BOTTOM_RATIO } from '../src/scroll-reveal.js';
for (const [w,h] of [[1440,900],[1280,720],[760,400],[568,320],[390,844],[320,568]]) {
  const opening=revealFrame(w,h,0);
  const end=revealFrame(w,h,1);
  assert.equal(opening.scrollDistance, Math.round(h / 2));
  assert.equal(opening.reveal,0);
  assert.equal(opening.hintsHidden,false);
  assert.ok(opening.quoteCenter + 24 <= opening.rim);
  assert.equal(end.reveal,1);
  assert.ok(end.width<=w);
  assert.equal(end.width,opening.width);
  assert.ok(end.top<opening.top);
  if (!end.endCrop) assert.ok(Math.abs(end.top+end.width*SCREEN_BOTTOM_RATIO-h*1.025)<1e-8);
  else assert.ok(end.top+end.width*SCREEN_BOTTOM_RATIO<h*1.01);
  assert.equal(end.hintsHidden,true);
  assert.ok(end.keyCenter>end.rim);
  for (let i=0;i<=100;i++) {
    const f=revealFrame(w,h,i/100);
    assert.equal(f.atBottom,i===100);
    assert.equal(f.width,opening.width);
    assert.ok(f.reveal>=0&&f.reveal<=1);
    if(i>0) assert.ok(f.reveal>=revealFrame(w,h,(i-1)/100).reveal);
    assert.equal(f.keyCenter,opening.keyCenter);
    const glassTop = Math.max(0, f.top + f.width * 90 / 2200);
    const glassBottom = Math.min(h, f.top + f.width * SCREEN_BOTTOM_RATIO);
    assert.ok(Math.abs(f.top + f.downloadCenter - (glassTop + glassBottom) / 2) < 1e-8);
    assert.ok(Math.abs((opening.top-f.top)-(opening.top-end.top)*i/100)<1e-8);
  }
  assert.equal(revealFrame(w,h,0).hintsHidden,false);
}
assert.equal(revealFrame(1200,800,.3,{reduced:true}).progress,0);
assert.equal(revealFrame(1200,800,.7,{reduced:true}).progress,1);
assert.equal(revealFrame(1200,800,.999,{reduced:true}).atBottom,false);
assert.equal(revealFrame(1200,800,1,{reduced:true}).atBottom,true);
console.log('Fixed-scale vertical pan and download spacing passed for six viewport sizes and reduced motion.');
