// Vertical pan over one continuous original-model render. Scrolling
// never changes the camera distance or switches between separate crops.
const clamp = (x,lo,hi) => Math.min(hi,Math.max(lo,x));
const smooth = (a,b,x) => {
  const t=clamp((x-a)/(b-a),0,1);
  return t*t*(3-2*t);
};
const RIM_RATIO = 58 / 2200;
// Bottom of the active glass panel in the original full 1540x1470 render.
export const SCREEN_BOTTOM_RATIO = 968 / 1540;

export function revealFrame(w,h,progress,{mobile=w<=600,short=h<=480&&w>h,reduced=false}={}) {
  const p = reduced ? (progress < .5 ? 0 : 1) : clamp(progress,0,1);
  const initialWidth = Math.min(w * (short ? .92 : mobile ? 1 : .94), short || !mobile ? 1550 : w);
  const initialTop = short ? Math.max(144, h * .32) : h * (mobile ? .42 : .37);
  const keyHeight = short ? 48 : clamp(w*.04,50,56);
  const initialRim = initialTop + initialWidth*RIM_RATIO;
  const initialKey = initialRim * (short ? .28 : .34);
  const initialQuote = (initialKey + keyHeight*.5 + initialRim)*.5;

  // End just before the bottom of the display comes into view. Retain the
  // opening camera scale and let the keys disappear fully behind the rim.
  // Extremely tall viewports cannot fill the screen at that fixed scale;
  // there the lower chassis feathers out while the keys clear the rim.
  const screenStop = h*1.025-initialWidth*SCREEN_BOTTOM_RATIO;
  const clearHints = initialKey-keyHeight*.5-initialWidth*RIM_RATIO-12;
  const finalTop = Math.min(screenStop, clearHints);
  const endCrop = finalTop+initialWidth*SCREEN_BOTTOM_RATIO < h*1.01;
  const scrollDistance = Math.max(1, Math.round(h / 2));
  const width = initialWidth;
  const top = initialTop + (finalTop - initialTop) * p;
  const rim = top+width*RIM_RATIO;
  const screenTop = Math.max(width * 90 / 2200, -top);
  const screenBottom = Math.min(width * SCREEN_BOTTOM_RATIO, h - top);
  const downloadCenter = (screenTop + screenBottom) / 2;

  // The keyboard cues remain in place while the laptop moves upward over
  // them. Clipping at the lid edge, not artificial opacity, creates occlusion.
  const keyCenter = initialKey;
  const quoteCenter = initialQuote;
  const hintsHidden = rim <= initialKey-keyHeight*.5;
  const full = smooth(.015,.58,p);
  return {
    width,top,rim,keyCenter,quoteCenter,downloadCenter,scrollDistance,
    reveal:full,
    hintsOpacity:1,
    hintsHidden,
    atBottom:progress>=1,
    progress:p,endCrop
  };
}

if (typeof document !== 'undefined') {
  const scene=document.querySelector('.scroll-scene');
  const stage=document.querySelector('.landing');
  const hints=document.querySelector('.hint-layer');
  const logo=document.querySelector('.potato-logo');
  const fullImage=document.querySelector('.full-mac');
  const reducedQuery=window.matchMedia('(prefers-reduced-motion: reduce)');
  const mobileQuery=window.matchMedia('(max-width: 600px)');
  const shortQuery=window.matchMedia('(max-height: 480px) and (orientation: landscape)');
  let scheduled=false;
  let previousHeight=0;
  function update() {
    scheduled=false;
    const options={mobile:mobileQuery.matches,short:shortQuery.matches,reduced:reducedQuery.matches};
    const layout=revealFrame(stage.clientWidth,stage.clientHeight,0,options);
    const height=stage.clientHeight+layout.scrollDistance;
    if (Math.abs(height-previousHeight)>.25) {
      previousHeight=height;
      scene.style.height=height+'px';
    }
    const distance=Math.max(1,height-document.documentElement.clientHeight);
    const p=clamp(-scene.getBoundingClientRect().top/distance,0,1);
    const loaded=fullImage.complete&&fullImage.naturalWidth>0;
    const frame=revealFrame(stage.clientWidth,stage.clientHeight,loaded?p:0,options);
    const set=(name,value)=>stage.style.setProperty(name,value);
    set('--model-width',frame.width+'px');
    set('--model-top',frame.top+'px');
    set('--rim-edge',frame.rim+'px');
    set('--key-center',frame.keyCenter+'px');
    set('--quote-center',frame.quoteCenter+'px');
    set('--download-center',frame.downloadCenter+'px');
    set('--reveal',String(frame.reveal));
    stage.dataset.endCrop=String(frame.endCrop);
    stage.dataset.footerVisible=String(frame.atBottom);
    logo.toggleAttribute('hidden',!frame.atBottom);
    window.dispatchEvent(new CustomEvent('macbooklayout',{detail:frame}));
    window.dispatchEvent(new CustomEvent('macbookreveal',{detail:frame.reveal}));
    set('--hints-opacity',String(frame.hintsOpacity));
    stage.dataset.hintsHidden=String(frame.hintsHidden);
    hints.inert=frame.hintsHidden;
  }
  function schedule() {
    if (!scheduled) {
      scheduled=true;
      requestAnimationFrame(update);
    }
  }
  window.addEventListener('scroll',schedule,{passive:true});
  window.addEventListener('resize',schedule,{passive:true});
  fullImage.addEventListener('load',schedule);
  for (const media of [reducedQuery,mobileQuery,shortQuery]) {
    media.addEventListener?.('change',schedule);
  }
  update();
}
