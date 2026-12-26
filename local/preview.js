const canvas = document.querySelector("#screen");
const statusElement = document.querySelector("#status");
const pauseButton = document.querySelector("#pause");
const stepButton = document.querySelector("#step");
const resetButton = document.querySelector("#reset");
const romInput = document.querySelector("#rom");

const gl = canvas.getContext("webgl2", {
  alpha: false,
  antialias: false,
  depth: false,
  stencil: false,
});

if (!gl) {
  fail(new Error("WebGL2 is unavailable. Enable hardware acceleration or use a WebGL2-capable browser."));
  throw new Error("WebGL2 unavailable");
}

const ROM_WIDTH = 1024;
const params = new URLSearchParams(location.search);
const profileElement = document.querySelector("#profile");
const gpuTimer = params.has("profile") ? gl.getExtension("EXT_disjoint_timer_query_webgl2") : null;
const gpuQueries = [];
const gpuSamples = new Map();
profileElement.hidden = !params.has("profile");
profileElement.textContent = gpuTimer
  ? "GPU profiling: warming up..."
  : "GPU profiling unavailable: EXT_disjoint_timer_query_webgl2 is not supported.";
// ShaderToy buffers are viewport-sized; these cover every texel the passes use.
const BUFFER_SIZES = {
  a: [513, 37],
  b: [256, 16],
  c: [160, 144],
};
const keyboardData = new Uint8Array(256 * 3 * 4);
const keyboardTexture = makeTexture(256, 3, keyboardData);
const keyboardCodes = new Map([
  ["ArrowRight", 39], ["ArrowLeft", 37], ["ArrowUp", 38], ["ArrowDown", 40],
  ["KeyX", 88], ["KeyZ", 90], ["ShiftLeft", 16], ["ShiftRight", 16], ["Enter", 13],
]);
const pressedKeys = new Set();

function uploadKeyboard() {
  gl.bindTexture(gl.TEXTURE_2D, keyboardTexture);
  gl.texSubImage2D(gl.TEXTURE_2D, 0, 0, 0, 256, 3, gl.RGBA, gl.UNSIGNED_BYTE, keyboardData);
}

function setKey(event, pressed) {
  const key = keyboardCodes.get(event.code);
  if (key === undefined) return;
  if (pressed && event.target instanceof Element &&
      event.target.closest("input,select,textarea")) return;
  event.preventDefault();
  if (pressed) pressedKeys.add(event.code);
  else pressedKeys.delete(event.code);
  keyboardData[key * 4] = Array.from(pressedKeys)
    .some(code => keyboardCodes.get(code) === key) ? 255 : 0;
  uploadKeyboard();
}

window.addEventListener("keydown", event => setKey(event, true));
window.addEventListener("keyup", event => setKey(event, false));
window.addEventListener("blur", () => {
  pressedKeys.clear();
  keyboardData.fill(0);
  uploadKeyboard();
});

const vertexSource = `#version 300 es
precision highp float;
const vec2 POSITIONS[3] = vec2[3](
    vec2(-1.0, -1.0),
    vec2( 3.0, -1.0),
    vec2(-1.0,  3.0)
);
void main() {
    gl_Position = vec4(POSITIONS[gl_VertexID], 0.0, 1.0);
}`;

let running = false;
let frame = 0;
let lastRenderTime = 0;
let romTexture = null;
let buffers = null;
let programs = null;
const initialRomName = new URLSearchParams(location.search).get("rom") || "cgb_acid2_rom.png";
let currentRomName = initialRomName;
let requestedFrames = Number.POSITIVE_INFINITY;

function setStatus(message, error = false) {
  statusElement.textContent = message;
  statusElement.classList.toggle("error", error);
}

function fail(error) {
  console.error(error);
  setStatus(error instanceof Error ? error.message : String(error), true);
}

function compileShader(type, source, label) {
  const shader = gl.createShader(type);
  gl.shaderSource(shader, source);
  gl.compileShader(shader);
  if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS)) {
    const log = gl.getShaderInfoLog(shader) || "Unknown shader compiler error";
    gl.deleteShader(shader);
    throw new Error(`${label} compilation failed:\n${log}`);
  }
  return shader;
}

function linkProgram(fragmentSource, label) {
  const vertexShader = compileShader(gl.VERTEX_SHADER, vertexSource, "Vertex shader");
  const fragmentShader = compileShader(gl.FRAGMENT_SHADER, fragmentSource, label);
  const program = gl.createProgram();
  gl.attachShader(program, vertexShader);
  gl.attachShader(program, fragmentShader);
  gl.linkProgram(program);
  gl.deleteShader(vertexShader);
  gl.deleteShader(fragmentShader);
  if (!gl.getProgramParameter(program, gl.LINK_STATUS)) {
    const log = gl.getProgramInfoLog(program) || "Unknown shader linker error";
    gl.deleteProgram(program);
    throw new Error(`${label} link failed:\n${log}`);
  }
  return program;
}

function makeFragmentSource(common, body, channels) {
  return `#version 300 es
precision highp float;
precision highp int;
uniform vec3 iResolution;
uniform int iFrame;
uniform float iTime;
${channels.map((channel) => `uniform highp sampler2D iChannel${channel};`).join("\n")}
out vec4 fragOutput;
${common}
${body}
void main() {
    mainImage(fragOutput, gl_FragCoord.xy);
}`;
}

function makeTexture(width, height, data = null, internalFormat = gl.RGBA8) {
  const texture = gl.createTexture();
  gl.bindTexture(gl.TEXTURE_2D, texture);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
  gl.texImage2D(
    gl.TEXTURE_2D,
    0,
    internalFormat,
    width,
    height,
    0,
    gl.RGBA,
    internalFormat === gl.RGBA32F ? gl.FLOAT : gl.UNSIGNED_BYTE,
    data,
  );
  return texture;
}

function destroyTexturePair(pair) {
  for (const target of pair.targets) {
    gl.deleteFramebuffer(target.framebuffer);
    gl.deleteTexture(target.texture);
  }
}

function makeTexturePair(width, height, internalFormat = gl.RGBA8) {
  const targets = [];
  for (let index = 0; index < 2; index += 1) {
    const texture = makeTexture(width, height, null, internalFormat);
    const framebuffer = gl.createFramebuffer();
    gl.bindFramebuffer(gl.FRAMEBUFFER, framebuffer);
    gl.framebufferTexture2D(
      gl.FRAMEBUFFER,
      gl.COLOR_ATTACHMENT0,
      gl.TEXTURE_2D,
      texture,
      0,
    );
    if (gl.checkFramebufferStatus(gl.FRAMEBUFFER) !== gl.FRAMEBUFFER_COMPLETE) {
      throw new Error(`Framebuffer ${width}x${height} is incomplete`);
    }
    targets.push({ framebuffer, texture });
  }
  gl.bindFramebuffer(gl.FRAMEBUFFER, null);
  return { width, height, targets, current: 0 };
}

function createRenderBuffers() {
  if (!gl.getExtension("EXT_color_buffer_float")) {
    throw new Error("GameToy requires EXT_color_buffer_float for ShaderToy-compatible 32-bit buffers.");
  }
  return {
    a: makeTexturePair(...BUFFER_SIZES.a, gl.RGBA32F),
    b: makeTexturePair(...BUFFER_SIZES.b),
    c: makeTexturePair(...BUFFER_SIZES.c),
  };
}

function resetBuffers() {
  clearGpuTimings();
  if (buffers) {
    destroyTexturePair(buffers.a);
    destroyTexturePair(buffers.b);
    destroyTexturePair(buffers.c);
  }
  buffers = createRenderBuffers();
  frame = 0;
  updateButtonLabels();
  renderOnce();
}

function bindTexture(unit, texture) {
  gl.activeTexture(gl.TEXTURE0 + unit);
  gl.bindTexture(gl.TEXTURE_2D, texture);
}

function clearGpuTimings() {
  for (const { query } of gpuQueries) gl.deleteQuery(query);
  gpuQueries.length = 0;
  gpuSamples.clear();
  if (gpuTimer) profileElement.textContent = "GPU profiling: warming up...";
}

function collectGpuTimings() {
  if (!gpuTimer) return;
  if (gl.getParameter(gpuTimer.GPU_DISJOINT_EXT)) {
    clearGpuTimings();
    profileElement.textContent = "GPU clock changed; invalid timing samples discarded.";
    return;
  }
  for (let index = gpuQueries.length - 1; index >= 0; index -= 1) {
    const { query, label } = gpuQueries[index];
    if (!gl.getQueryParameter(query, gl.QUERY_RESULT_AVAILABLE)) continue;
    const milliseconds = gl.getQueryParameter(query, gl.QUERY_RESULT) / 1e6;
    gl.deleteQuery(query);
    gpuQueries.splice(index, 1);
    const sample = gpuSamples.get(label) || { total: 0, count: 0 };
    sample.total += milliseconds;
    sample.count += 1;
    gpuSamples.set(label, sample);
  }
  if (gpuSamples.size > 0) {
    profileElement.textContent = "GPU per-pass averages: " +
      ["A", "B", "C", "Image"].filter(label => gpuSamples.has(label)).map(label => {
        const { total, count } = gpuSamples.get(label);
        return `${label}: ${(total / count).toFixed(3)} ms (${count} samples)`;
      }).join(" | ");
  }
}

function draw(program, width, height, framebuffer, channels, label, emulationFrame = frame) {
  gl.bindFramebuffer(gl.FRAMEBUFFER, framebuffer);
  gl.viewport(0, 0, width, height);
  gl.useProgram(program);
  for (let unit = 0; unit < channels.length; unit += 1) {
    bindTexture(unit, channels[unit]);
  }
  gl.uniform1i(gl.getUniformLocation(program, "iChannel0"), 0);
  gl.uniform1i(gl.getUniformLocation(program, "iChannel1"), 1);
  gl.uniform1i(gl.getUniformLocation(program, "iChannel2"), 2);
  gl.uniform1i(gl.getUniformLocation(program, "iChannel3"), 3);
  gl.uniform3f(gl.getUniformLocation(program, "iResolution"), width, height, 1);
  gl.uniform1i(gl.getUniformLocation(program, "iFrame"), emulationFrame);
  gl.uniform1f(gl.getUniformLocation(program, "iTime"), emulationFrame / 60);
  let query = null;
  if (gpuTimer && emulationFrame >= 20 && emulationFrame % 10 === 0 && gpuQueries.length < 16) {
    query = gl.createQuery();
    if (!query) throw new Error(`Could not create GPU timing query for ${label}`);
    gl.beginQuery(gpuTimer.TIME_ELAPSED_EXT, query);
  }
  gl.drawArrays(gl.TRIANGLES, 0, 3);
  if (query) {
    gl.endQuery(gpuTimer.TIME_ELAPSED_EXT);
    gpuQueries.push({ query, label });
  }
}

function target(pair, offset = 0) {
  return pair.targets[(pair.current + offset) & 1];
}

function renderPasses() {
  const oldA = target(buffers.a);
  const oldB = target(buffers.b);
  const oldC = target(buffers.c);
  const newA = target(buffers.a, 1);
  const newB = target(buffers.b, 1);
  const newC = target(buffers.c, 1);
  const fallback = oldA.texture;

  draw(programs.a, buffers.a.width, buffers.a.height, newA.framebuffer, [
    romTexture,
    oldA.texture,
    oldB.texture,
    keyboardTexture,
  ], "A");
  buffers.a.current = (buffers.a.current + 1) & 1;

  draw(programs.b, buffers.b.width, buffers.b.height, newB.framebuffer, [
    newA.texture,
    oldB.texture,
    fallback,
    fallback,
  ], "B");
  buffers.b.current = (buffers.b.current + 1) & 1;

  draw(programs.c, buffers.c.width, buffers.c.height, newC.framebuffer, [
    newA.texture,
    newB.texture,
    oldC.texture,
    fallback,
  ], "C");
  buffers.c.current = (buffers.c.current + 1) & 1;

  draw(programs.image, canvas.width, canvas.height, null, [
    newC.texture,
    newA.texture,
    newB.texture,
    fallback,
  ], "Image");

  frame += 1;
}

function readProgramCounter() {
  gl.bindFramebuffer(gl.FRAMEBUFFER, target(buffers.a).framebuffer);
  const pixel = new Float32Array(4);
  gl.readPixels(2, 0, 1, 1, gl.RGBA, gl.FLOAT, pixel);
  gl.bindFramebuffer(gl.FRAMEBUFFER, null);
  return ((Math.round(pixel[3] * 255) << 8) | Math.round(pixel[2] * 255))
    .toString(16).toUpperCase().padStart(4, "0");
}

function readStateByte(statePixel, channel) {
  gl.bindFramebuffer(gl.FRAMEBUFFER, target(buffers.a).framebuffer);
  const pixel = new Float32Array(4);
  gl.readPixels(statePixel, 0, 1, 1, gl.RGBA, gl.FLOAT, pixel);
  gl.bindFramebuffer(gl.FRAMEBUFFER, null);
  return Math.round(pixel[channel] * 255);
}

function renderOnce() {
  if (!programs || !buffers || !romTexture) return;
  renderPasses();
  const programCounter = readProgramCounter();
  const ly = readStateByte(5, 2);
  const lcdc = readStateByte(5, 0);
  setStatus(
    `ROM: ${currentRomName} | frame: ${frame} | PC: 0x${programCounter}` +
    ` | LY: 0x${ly.toString(16).padStart(2, "0")}` +
    ` | LCDC: 0x${lcdc.toString(16).padStart(2, "0")}`,
  );
  if (requestedFrames !== Number.POSITIVE_INFINITY && frame >= requestedFrames) {
    running = false;
  }
  updateButtonLabels();
}

function updateButtonLabels() {
  pauseButton.textContent = running ? "Pause" : "Run";
  pauseButton.disabled = !programs;
  stepButton.disabled = !programs || running;
  resetButton.disabled = !programs;
}

function tick(timestamp) {
  collectGpuTimings();
  if (running && timestamp - lastRenderTime >= 50) {
    lastRenderTime = timestamp;
    try {
      renderOnce();
    } catch (error) {
      running = false;
      fail(error);
    }
  }
  requestAnimationFrame(tick);
}

async function loadImageRom(url) {
  const image = new Image();
  image.src = url;
  await image.decode();
  const texture = gl.createTexture();
  gl.bindTexture(gl.TEXTURE_2D, texture);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
  gl.texImage2D(
    gl.TEXTURE_2D,
    0,
    gl.RGBA8,
    gl.RGBA,
    gl.UNSIGNED_BYTE,
    image,
  );
  return { texture, width: image.width, height: image.height };
}

function padRom(bytes) {
  const height = Math.max(1, Math.ceil(bytes.length / (ROM_WIDTH * 4)));
  const padded = new Uint8Array(ROM_WIDTH * height * 4);
  padded.fill(0xff);
  padded.set(bytes);
  return { data: padded, width: ROM_WIDTH, height };
}

async function loadRawRom(file) {
  const bytes = new Uint8Array(await file.arrayBuffer());
  if (bytes.length === 0) throw new Error("The selected ROM is empty.");
  const encoded = padRom(bytes);
  return {
    texture: makeTexture(encoded.width, encoded.height, encoded.data),
    width: encoded.width,
    height: encoded.height,
  };
}

function replaceRomTexture(loaded) {
  if (romTexture) gl.deleteTexture(romTexture);
  romTexture = loaded.texture;
  if (loaded.width !== ROM_WIDTH) {
    running = false;
    throw new Error(
      `ROM image width is ${loaded.width}; expected ${ROM_WIDTH}. ` +
      "Use rom_to_png.py to create a ShaderToy-compatible image.",
    );
  }
}

async function loadPrograms(baseURL = "./") {
  const names = [
    "common.glsl",
    "buf_a.glsl",
    "buf_b.glsl",
    "buf_c.glsl",
    "image.glsl",
  ];
  const [common, a, b, c, image] = await Promise.all(
    names.map(async (name) => {
      const response = await fetch(new URL(name, new URL(baseURL, location.href)));
      if (!response.ok) throw new Error(`Could not load ${name}: HTTP ${response.status}`);
      return response.text();
    }),
  );
  const commonShader = compileShader(
    gl.FRAGMENT_SHADER,
    makeFragmentSource(common, "void mainImage(out vec4 color, in vec2 coord) { color = vec4(0.0); }", []),
    "Common",
  );
  gl.deleteShader(commonShader);
  return {
    a: linkProgram(makeFragmentSource(common, a, [0, 1, 2, 3]), "Buffer A"),
    b: linkProgram(makeFragmentSource(common, b, [0, 1]), "Buffer B"),
    c: linkProgram(makeFragmentSource(common, c, [0, 1, 2]), "Buffer C"),
    image: linkProgram(makeFragmentSource(common, image, [0, 1, 2]), "Image"),
  };
}

pauseButton.addEventListener("click", () => {
  running = !running;
  updateButtonLabels();
});

stepButton.addEventListener("click", () => {
  try {
    renderOnce();
  } catch (error) {
    fail(error);
  }
});

resetButton.addEventListener("click", () => {
  try {
    resetBuffers();
  } catch (error) {
    fail(error);
  }
});

romInput.addEventListener("change", async () => {
  const [file] = romInput.files;
  if (!file) return;
  running = false;
  setStatus(`Loading ${file.name}...`);
  try {
    const loaded = file.type === "image/png" || file.name.toLowerCase().endsWith(".png")
      ? await loadImageRom(URL.createObjectURL(file))
      : await loadRawRom(file);
    currentRomName = file.name;
    replaceRomTexture(loaded);
    resetBuffers();
  } catch (error) {
    fail(error);
  }
});

try {
  programs = await loadPrograms();
  replaceRomTexture(await loadImageRom(`./${encodeURIComponent(initialRomName)}`));
  buffers = createRenderBuffers();
  requestedFrames = params.has("frames")
    ? Math.max(0, Number.parseInt(params.get("frames"), 10) || 0)
    : Number.POSITIVE_INFINITY;
  running = requestedFrames !== 0;
  updateButtonLabels();
  if (requestedFrames !== Number.POSITIVE_INFINITY) {
    while (running && frame < requestedFrames) renderOnce();
  } else if (requestedFrames !== 0) {
    renderOnce();
  }
  requestAnimationFrame(tick);
} catch (error) {
  running = false;
  updateButtonLabels();
  fail(error);
}

export { gl, loadPrograms, makeTexturePair, destroyTexturePair, draw, target, loadImageRom, keyboardTexture };
