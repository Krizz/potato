import { texturedQuad } from './textured-quad.js';

// Display the one full model render using a fragment shader. The opening fade
// and scrolling reveal are evaluated on every pixel of the same surface;
// there is no cropped layer, crossfade seam, or change in camera scale.
const stage = document.querySelector('.landing');
const stack = document.querySelector('.device-stack');
const image = stack.querySelector('.full-mac');
const canvas = stack.querySelector('.scene-canvas');
const gl = canvas.getContext('webgl', {
  alpha: false, antialias: false, depth: false,
  preserveDrawingBuffer: true, powerPreference: 'low-power'
});
if (gl) initialize().catch(() => { stack.dataset.renderReady = 'false'; });
else stack.dataset.renderReady = 'false';

async function initialize() {
  if (!image.complete) await new Promise((resolve,reject) => {
    image.addEventListener('load',resolve,{once:true});
    image.addEventListener('error',reject,{once:true});
  });
  if (!image.naturalWidth) throw new Error('Model texture unavailable');
  const fragment = `
    precision highp float;
    varying vec2 vUV;
    uniform sampler2D model;
    uniform float reveal;
    float noise(vec2 p) {
      return fract(52.9829189*fract(dot(p,vec2(0.06711056,0.00583715))));
    }
    void main() {
      vec4 texel=texture2D(model,vUV);
      float start=0.13*740.0/2100.0;
      float end=0.96*740.0/2100.0;
      float t=clamp((vUV.y-start)/(end-start),0.0,1.0);
      float opening=1.0-t*t*t*(t*(t*6.0-15.0)+10.0);
      float alpha=texel.a*mix(opening,1.0,reveal);
      vec3 rgb=mix(vec3(8.0,9.0,11.0),texel.rgb*255.0,alpha);
      // Dither the final screen-space luminance, not separate cropped layers.
      rgb=floor(rgb+noise(gl_FragCoord.xy));
      gl_FragColor=vec4(rgb/255.0,1.0);
    }
  `;
  const program=texturedQuad(gl,fragment,image);
  const revealLocation=gl.getUniformLocation(program,'reveal');
  let scheduled=false,previousReveal=-1;
  function draw() {
    scheduled=false;
    if (gl.isContextLost()) return;
    // The projected bounds change during yaw; rasterize at the unchanged
    // layout dimensions so a swipe never resizes the backing texture.
    const rect={width:stack.clientWidth,height:stack.clientHeight};
    const scale=Math.min(window.devicePixelRatio||1,2,Math.sqrt(4e6/Math.max(1,rect.width*rect.height)));
    const width=Math.max(1,Math.round(rect.width*scale));
    const height=Math.max(1,Math.round(rect.height*scale));
    const reveal=Math.max(0,Math.min(1,Number(stage.style.getPropertyValue('--reveal'))||0));
    if (width===canvas.width&&height===canvas.height&&reveal===previousReveal) return;
    if (width!==canvas.width||height!==canvas.height) {
      canvas.width=width;
      canvas.height=height;
      gl.viewport(0,0,width,height);
    }
    gl.uniform1f(revealLocation,reveal);
    gl.drawArrays(gl.TRIANGLE_STRIP,0,4);
    if (gl.getError() === gl.NO_ERROR) {
      previousReveal=reveal;
      stack.dataset.renderReady='true';
    } else {
      stack.dataset.renderReady='false';
    }
  }
  function schedule() {
    if (!scheduled) {
      scheduled=true;
      requestAnimationFrame(draw);
    }
  }
  canvas.addEventListener('webglcontextlost',()=>{stack.dataset.renderReady='false';});
  window.addEventListener('macbookreveal',schedule);
  window.addEventListener('resize',schedule,{passive:true});
  if ('ResizeObserver' in window) new ResizeObserver(schedule).observe(stack);
  draw();
}
