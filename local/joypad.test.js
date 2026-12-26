export async function runJoypadTests() {
  const response = await fetch("./common.glsl");
  if (!response.ok) throw new Error(`Could not load Common: HTTP ${response.status}`);
  const common = await response.text();
  const canvas = document.createElement("canvas");
  canvas.width = 6;
  canvas.height = 1;
  const gl = canvas.getContext("webgl2", {antialias: false, depth: false});
  if (!gl) throw new Error("Joypad tests require WebGL2");
  const program = gl.createProgram();
  const keyboard = gl.createTexture();
  try {
    for (const [type, source] of [
      [gl.VERTEX_SHADER, `#version 300 es
void main(){
    vec2 pos=vec2(gl_VertexID==1?3.0:-1.0,gl_VertexID==2?3.0:-1.0);
    gl_Position=vec4(pos,0.0,1.0);
}`],
      [gl.FRAGMENT_SHADER, `#version 300 es
precision highp float;
precision highp int;
uniform highp sampler2D keyboard;
out vec4 result;
${common}
bool check(uint value,uint irq){return readIO(0xFF00u)==value&&gIF==irq;}
void main(){
    gJoyp=0xFFu;gIF=0u;gButtons=joypadButtons(keyboard);
    bool ok=gButtons==0x55u;
    int test=int(gl_FragCoord.x);
    if(test==0){
        writeIO(0xFF00u,0xFFu);ok=ok&&check(0xFFu,0u);
    } else if(test==1){
        writeIO(0xFF00u,0x20u);ok=ok&&check(0xEAu,0x10u);
        gIF=0u;updateJoypad(gJoyp);ok=ok&&check(0xEAu,0u);
    } else if(test==2){
        writeIO(0xFF00u,0x10u);ok=ok&&check(0xDAu,0x10u);
        gIF=0u;gButtons=0u;updateJoypad(gJoyp);ok=ok&&check(0xDFu,0u);
    } else if(test==3){
        writeIO(0xFF00u,0u);ok=ok&&check(0xCAu,0x10u);
        gIF=0u;gButtons=0u;updateJoypad(gJoyp);ok=ok&&check(0xCFu,0u);
        gButtons=0x11u;updateJoypad(gJoyp);ok=ok&&check(0xCEu,0x10u);
        gIF=0u;gButtons=0x10u;updateJoypad(gJoyp);ok=ok&&check(0xCEu,0u);
    } else if(test==4){
        gButtons=0x80u;writeIO(0xFF00u,0x20u);ok=ok&&check(0xEFu,0u);
        writeIO(0xFF00u,0x10u);ok=ok&&check(0xD7u,0x10u);
    } else {
        gButtons=1u;writeIO(0xFF00u,0x20u);ok=ok&&check(0xEEu,0x10u);
        gIF=0u;gButtons=0u;updateJoypad(gJoyp);ok=ok&&check(0xEFu,0u);
        gButtons=1u;updateJoypad(gJoyp);ok=ok&&check(0xEEu,0x10u);
    }

    result=vec4(ok?0.0:1.0,0.0,0.0,1.0);
}`],
    ]) {
      const shader = gl.createShader(type);
      gl.shaderSource(shader, source);
      gl.compileShader(shader);
      if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS)) {
        const log = gl.getShaderInfoLog(shader);
        gl.deleteShader(shader);
        throw new Error(`Joypad test compilation failed: ${log}`);
      }
      gl.attachShader(program, shader);
      gl.deleteShader(shader);
    }
    gl.linkProgram(program);
    if (!gl.getProgramParameter(program, gl.LINK_STATUS)) {
      throw new Error(`Joypad test link failed: ${gl.getProgramInfoLog(program)}`);
    }
    const keys = new Uint8Array(256 * 3 * 4);
    for (const code of [39, 38, 88, 16]) keys[code * 4] = 255;
    gl.bindTexture(gl.TEXTURE_2D, keyboard);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, 256, 3, 0, gl.RGBA, gl.UNSIGNED_BYTE, keys);
    gl.useProgram(program);
    gl.viewport(0, 0, 6, 1);
    gl.drawArrays(gl.TRIANGLES, 0, 3);
    const pixels = new Uint8Array(24);
    gl.readPixels(0, 0, 6, 1, gl.RGBA, gl.UNSIGNED_BYTE, pixels);
    if (gl.getError() !== gl.NO_ERROR || gl.isContextLost()) throw new Error("Joypad readback failed");
    for (let index = 0; index < 6; index++) {
      if (pixels[index * 4] !== 0 || pixels[index * 4 + 3] !== 255) {
        throw new Error(`Joypad selection/interrupt case ${index} failed`);
      }
    }
    return {cases: 6, result: "Keyboard mapping, active-low rows and falling-edge interrupts match"};
  } finally {
    gl.deleteTexture(keyboard);
    gl.deleteProgram(program);
    gl.getExtension("WEBGL_lose_context")?.loseContext();
  }
}

export async function runKeyboardTests() {
  const {gl, keyboardTexture} = await import("./preview.js");
  if (document.querySelector("#pause").textContent !== "Run") {
    throw new Error("Pause the preview before testing keyboard events");
  }
  const previous = gl.getParameter(gl.FRAMEBUFFER_BINDING);
  const framebuffer = gl.createFramebuffer();
  function key(code, pressed) {
    window.dispatchEvent(new KeyboardEvent(pressed ? "keydown" : "keyup", {code, bubbles: true}));
  }
  function check(code, expected) {
    gl.bindFramebuffer(gl.FRAMEBUFFER, framebuffer);
    gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, keyboardTexture, 0);
    const pixel = new Uint8Array(4);
    gl.readPixels(code, 0, 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, pixel);
    if (gl.getError() !== gl.NO_ERROR || gl.isContextLost()) throw new Error("Keyboard texture readback failed");
    if (pixel[0] !== expected) throw new Error(`Keyboard key ${code}: expected ${expected}, got ${pixel[0]}`);
  }
  try {
    key("ArrowRight", true);check(39, 255);
    key("ArrowRight", false);check(39, 0);
    key("ShiftLeft", true);key("ShiftRight", true);
    key("ShiftLeft", false);check(16, 255);
    key("ShiftRight", false);check(16, 0);
    key("KeyX", true);
    window.dispatchEvent(new Event("blur"));check(88, 0);
    document.querySelector("#rom").dispatchEvent(new KeyboardEvent("keydown", {code: "KeyX", bubbles: true}));
    check(88, 0);
    return {cases: 6, result: "Press/release, shared Shift keys, blur and form focus update the keyboard texture correctly"};
  } finally {
    window.dispatchEvent(new Event("blur"));
    gl.bindFramebuffer(gl.FRAMEBUFFER, previous);
    gl.deleteFramebuffer(framebuffer);
  }
}
