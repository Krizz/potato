// Orthographic view of the user's MacBook model. The mesh contains the
// authentic lid, panel, bezel and camera geometry extracted from the GLB.
// The still image remains as a reliable fallback when WebGL is unavailable.
const figure = document.querySelector('.display');
const canvas = figure.querySelector('canvas');
const gl = canvas.getContext('webgl', {
  alpha: false, antialias: true, depth: true, preserveDrawingBuffer: true,
  powerPreference: 'low-power'
});
if (gl) initialize().catch(() => { figure.dataset.ready = 'false'; });

async function initialize() {
  const vertexSource = `
    attribute vec3 position;
    attribute vec3 normal;
    attribute float material;
    varying vec3 vNormal;
    varying vec3 vPosition;
    varying float vMaterial;
    void main() {
      gl_Position = vec4(position.x / 18.9, position.y / (18.9 * 740.0 / 2200.0), position.z / 30.0, 1.0);
      vNormal = normal;
      vPosition = position;
      vMaterial = material;
    }
  `;
  const fragmentSource = `
    precision highp float;
    varying vec3 vNormal;
    varying vec3 vPosition;
    varying float vMaterial;
    const vec3 page = vec3(8.0, 9.0, 11.0);

    // Low-amplitude ordered stochastic rounding: prevents 8-bit near-black
    // luminance steps from appearing as wide horizontal stripes.
    float noise(vec2 p) {
      return fract(52.9829189 * fract(dot(p, vec2(0.06711056, 0.00583715))));
    }

    // Reflection rays intersect finite light-bearing surfaces in a virtual
    // studio. Window and wall lights have position, orientation and extent;
    // curved aluminium and planar glass consequently reflect different parts
    // of the same room.
    float roomCard(vec3 origin, vec3 ray, vec2 center, float depth,
                   vec2 extent, float angle, float blur) {
      if (ray.z <= 0.04) return 0.0;
      float hitT = (depth - origin.z) / ray.z;
      if (hitT <= 0.0) return 0.0;
      vec2 p = origin.xy + ray.xy * hitT - center;
      float a = angle * 0.0174532925;
      float c = cos(a), s = sin(a);
      vec2 local = mat2(c, -s, s, c) * p;
      vec2 margin = extent - abs(local);
      vec2 falloff = smoothstep(vec2(-blur), extent*0.24 + blur, margin);
      return falloff.x * falloff.y;
    }

    vec3 studioReflection(vec3 origin, vec3 ray, float blur) {
      vec3 room = vec3(0.0);
      room += roomCard(origin,ray,vec2(-13.0,5.0),12.0,vec2(4.0,5.25),-11.0,blur)
          * vec3(0.80,0.88,1.0)*0.83;
      room += roomCard(origin,ray,vec2(-5.0,6.6),12.0,vec2(3.0,5.0),-11.0,blur)
          * vec3(0.80,0.88,1.0)*0.56;
      room += roomCard(origin,ray,vec2(14.0,3.4),16.0,vec2(1.5,6.0),8.0,blur)
          * vec3(0.75,0.84,0.96)*0.47;
      room += roomCard(origin,ray,vec2(2.0,10.0),19.0,vec2(15.0,1.05),0.0,blur)
          * vec3(0.86,0.91,1.0)*1.35;
      return room;
    }

    vec3 toLinear(vec3 rgb) {
      rgb = rgb / 255.0;
      return mix(rgb / 12.92, pow((rgb + 0.055) / 1.055, vec3(2.4)),
                 step(vec3(0.04045),rgb));
    }

    vec3 toRGB(vec3 light) {
      light = max(light,vec3(0.0));
      return 255.0 * mix(light*12.92, 1.055*pow(light,vec3(1.0/2.4))-0.055,
                         step(vec3(0.0031308),light));
    }

    void main() {
      float across = vPosition.x / 18.9;
      float down = 0.5 - vPosition.y / (37.8 * 740.0 / 2200.0);
      vec3 n = normalize(vNormal);
      vec3 origin = vec3(vPosition.xy,-vPosition.z);
      vec3 ray = reflect(vec3(0.0,0.0,-1.0),n);
      vec3 room = studioReflection(origin,ray,1.3);
      vec3 color = vec3(8.0,9.0,11.0);
      if (vMaterial > 0.5 && vMaterial < 1.5) {
        vec3 key = normalize(vec3(-0.15,0.78,0.61));
        vec3 halfVector = normalize(key + vec3(0.0,0.0,1.0));
        float diffuse = pow(max(dot(n,key),0.0),1.6);
        float polished = pow(max(dot(n,halfVector),0.0),22.0);
        float sweep = 0.58 + 0.42 * exp(-pow(abs((across+0.33)/0.75),2.0));
        vec3 base=vec3(15.0,17.0,20.0) +
            sweep*(diffuse*vec3(17.0,20.0,23.0) + polished*vec3(30.0,34.0,39.0));
        color=toRGB(toLinear(base)+room*vec3(0.04,0.044,0.05));
      } else if (vMaterial > 1.5 && vMaterial < 2.5) {
        // Black glass: an almost imperceptible room reflection preserves
        // the unlit, near-matte appearance of the glass.
        vec3 glassRoom=studioReflection(origin,ray,2.7);
        color=toRGB(toLinear(vec3(12.0,13.0,16.0))+glassRoom*0.0027);
      } else if (vMaterial > 2.5 && vMaterial < 3.5) {
        color=toRGB(toLinear(vec3(9.0,10.0,12.0))+room*0.0018);
      } else if (vMaterial > 3.5) {
        color=vec3(13.0,14.0,17.0);
      }

      // Quintic smootherstep: both ends have zero slope. Blend directly
      // against the final page color, rather than a quantized alpha mask.
      float t = clamp((down - 0.13) / 0.83, 0.0, 1.0);
      float fade = 1.0 - t*t*t*(t*(t*6.0 - 15.0) + 10.0);
      vec3 rgb = mix(page, color, fade);
      rgb = floor(rgb + noise(gl_FragCoord.xy));
      gl_FragColor = vec4(rgb / 255.0, 1.0);
    }
  `;
  function shader(type, source) {
    const s = gl.createShader(type);
    gl.shaderSource(s, source);
    gl.compileShader(s);
    if (!gl.getShaderParameter(s, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(s));
    return s;
  }
  const program = gl.createProgram();
  gl.attachShader(program, shader(gl.VERTEX_SHADER, vertexSource));
  gl.attachShader(program, shader(gl.FRAGMENT_SHADER, fragmentSource));
  gl.linkProgram(program);
  if (!gl.getProgramParameter(program, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(program));
  gl.useProgram(program);

  const response = await fetch(new URL('../assets/display-mesh.bin', import.meta.url));
  if (!response.ok) throw new Error('Mesh unavailable');
  const data = new Float32Array(await response.arrayBuffer());
  if (!data.length || data.length % 21 !== 0) throw new Error('Invalid mesh');
  const buffer = gl.createBuffer();
  gl.bindBuffer(gl.ARRAY_BUFFER, buffer);
  gl.bufferData(gl.ARRAY_BUFFER, data, gl.STATIC_DRAW);
  for (const [name, size, offset] of [['position',3,0],['normal',3,12],['material',1,24]]) {
    const location = gl.getAttribLocation(program, name);
    gl.enableVertexAttribArray(location);
    gl.vertexAttribPointer(location, size, gl.FLOAT, false, 28, offset);
  }
  gl.enable(gl.DEPTH_TEST);
  gl.depthFunc(gl.LEQUAL);
  gl.clearColor(8 / 255, 9 / 255, 11 / 255, 1);
  function draw() {
    if (gl.isContextLost()) return;
    const rect = figure.getBoundingClientRect();
    const scale = Math.min(window.devicePixelRatio || 1, 2.5);
    canvas.width = Math.max(1, Math.round(rect.width * scale));
    canvas.height = Math.max(1, Math.round(rect.height * scale));
    gl.viewport(0, 0, canvas.width, canvas.height);
    gl.clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT);
    gl.drawArrays(gl.TRIANGLES, 0, data.length / 7);
    if (gl.getError() === gl.NO_ERROR) figure.dataset.ready = 'true';
  }
  canvas.addEventListener('webglcontextlost', () => { figure.dataset.ready = 'false'; });
  if ('ResizeObserver' in window) new ResizeObserver(draw).observe(figure);
  else window.addEventListener('resize', draw);
  draw();
}
