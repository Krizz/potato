// A restrained perspective yaw of the continuous, original model render.
// Horizontal trackpad momentum drives the angle; vertical scrolling stays native.
export const MAX_YAW = 6;
const clamp = (x,lo,hi) => Math.min(hi,Math.max(lo,x));
export function wheelYawDelta({deltaX=0,deltaY=0,deltaMode=0,shiftKey=false,ctrlKey=false}, viewportWidth=1000) {
  // Mac pinch gestures are delivered as ctrl+wheel. Never consume them.
  if (ctrlKey) return null;
  let x=deltaX, y=deltaY;
  // Shift-wheel is a useful alternative for ordinary wheel mice.
  if (shiftKey && Math.abs(x)<.01) { x=y; y=0; }
  if (Math.abs(x)<.01 || Math.abs(x)<=Math.abs(y)*1.12) return null;
  const factor=deltaMode===1?16:deltaMode===2?viewportWidth:1;
  return clamp(x*factor,-120,120)*.024;
}
export function nextYaw(current,delta) {
  return clamp(current+delta,-MAX_YAW,MAX_YAW);
}
export function rimSkew(width,stageWidth,perspective,yaw) {
  const rimFromPivot=width*(58/2200-.35*2100/2200);
  return -rimFromPivot*Math.tan(yaw*Math.PI/180)*stageWidth/(2*perspective);
}

if (typeof document !== 'undefined') {
  const stage=document.querySelector('.landing');
  const stack=stage.querySelector('.device-stack');
  const reduced=window.matchMedia('(prefers-reduced-motion: reduce)');
  let target=0, current=0, scheduled=false, lastTime=0;
  let gesture=null;
  function apply() {
    const w=stack.clientWidth;
    const perspective=Math.max(700,w*2.6);
    stage.style.setProperty('--model-perspective',perspective+'px');
    stage.style.setProperty('--model-yaw',current.toFixed(4)+'deg');
    stage.style.setProperty('--rim-skew',rimSkew(w,stage.clientWidth,perspective,current).toFixed(3)+'px');
  }
  function step(now) {
    scheduled=false;
    const dt=lastTime ? Math.min(50,now-lastTime) : 16;
    lastTime=now;
    // Frame-rate-independent easing preserves momentum without oscillation.
    current+=(target-current)*(1-Math.exp(-dt/65));
    if (Math.abs(target-current)<.012) {
      current=target;lastTime=0;apply();return;
    }
    apply();schedule();
  }
  function schedule() {
    if (!scheduled) { scheduled=true;requestAnimationFrame(step); }
  }
  function tilt(delta) {
    if (reduced.matches) return;
    target=nextYaw(target,delta);
    schedule();
  }
  stage.addEventListener('wheel',e=>{
    const delta=wheelYawDelta(e,stage.clientWidth);
    if (delta===null || reduced.matches) return;
    if (e.cancelable) e.preventDefault();
    tilt(delta);
  },{passive:false});
  // Touchscreens can use the same horizontal swipe, without interfering
  // with vertical panning or with the Option button's hold interaction.
  stage.addEventListener('pointerdown',e=>{
    if (e.pointerType!=='touch' || e.target.closest('.option-control, .download-cta, .notification, .site-footer') || reduced.matches) return;
    gesture={id:e.pointerId,x:e.clientX,y:e.clientY,lastX:e.clientX,axis:null};
  });
  stage.addEventListener('pointermove',e=>{
    if (!gesture || gesture.id!==e.pointerId) return;
    const dx=e.clientX-gesture.x,dy=e.clientY-gesture.y;
    if (!gesture.axis && Math.hypot(dx,dy)>9) {
      gesture.axis=Math.abs(dx)>Math.abs(dy)*1.12?'x':'y';
      if (gesture.axis==='x') stage.setPointerCapture?.(e.pointerId);
    }
    if (gesture.axis==='x') {tilt((gesture.lastX-e.clientX)*.045);gesture.lastX=e.clientX;}
  });
  for (const event of ['pointerup','pointercancel','lostpointercapture']) {
    stage.addEventListener(event,e=>{if(gesture?.id===e.pointerId)gesture=null;});
  }
  reduced.addEventListener?.('change',()=>{
    if (reduced.matches) {target=0;current=0;apply();}
  });
  window.addEventListener('macbooklayout',apply);
  window.addEventListener('resize',apply,{passive:true});
  apply();
}
