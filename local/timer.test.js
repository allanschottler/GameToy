export async function runTimerTests() {
  const response = await fetch("./common.glsl");
  if (!response.ok) throw new Error(`Could not load Common: HTTP ${response.status}`);
  const common = await response.text();
  const canvas = document.createElement("canvas");
  canvas.width = canvas.height = 256;
  const gl = canvas.getContext("webgl2", { antialias: false, depth: false });
  if (!gl) throw new Error("Timer tests require WebGL2");

  const program = gl.createProgram();
  function attach(type, source) {
    const shader = gl.createShader(type);
    gl.shaderSource(shader, source);
    gl.compileShader(shader);
    if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS)) {
      const log = gl.getShaderInfoLog(shader);
      gl.deleteShader(shader);
      throw new Error(`Timer test compilation failed: ${log}`);
    }
    gl.attachShader(program, shader);
    gl.deleteShader(shader);
  }

  try {
    attach(gl.VERTEX_SHADER, `#version 300 es
void main(){
    vec2 pos=vec2(gl_VertexID==1?3.0:-1.0,gl_VertexID==2?3.0:-1.0);
    gl_Position=vec4(pos,0.0,1.0);
}`);
    attach(gl.FRAGMENT_SHADER, `#version 300 es
precision highp float;
precision highp int;
uniform uint cycles;
uniform uint control;
uniform uint pending;
out vec4 result;
${common}
void main(){
    uint div=uint(gl_FragCoord.x)+uint(gl_FragCoord.y)*256u;
    uint tima=(div&1u)==0u?255u:((div&2u)==0u?254u:(div>>8u));
    uint overflowCycles=div&3u;
    gDIV=div; gTIMA=tima; gTMA=(div>>4u)&255u;
    gTAC=control; gTOF=pending; gTOFC=overflowCycles; gIF=0x11u;
    for(uint i=0u;i<cycles;i++) timerTick();
    uint expectedDIV=gDIV,expectedTIMA=gTIMA,expectedTOF=gTOF;
    uint expectedTOFC=gTOFC,expectedIF=gIF;
    gDIV=div; gTIMA=tima; gTOF=pending; gTOFC=overflowCycles; gIF=0x11u;
    stepTimer(cycles);
    bool matches=gDIV==expectedDIV&&gTIMA==expectedTIMA&&gTOF==expectedTOF
        &&gTOFC==expectedTOFC&&gIF==expectedIF;
    result=vec4(matches?0.0:1.0,0.0,0.0,1.0);
}`);
    gl.linkProgram(program);
    if (!gl.getProgramParameter(program, gl.LINK_STATUS)) {
      throw new Error(`Timer test link failed: ${gl.getProgramInfoLog(program)}`);
    }
    gl.useProgram(program);
    gl.viewport(0, 0, 256, 256);
    const cycleLocation = gl.getUniformLocation(program, "cycles");
    const controlLocation = gl.getUniformLocation(program, "control");
    const pendingLocation = gl.getUniformLocation(program, "pending");
    const pixels = new Uint8Array(256 * 256 * 4);
    let cases = 0;
    for (const pending of [0, 1]) {
      gl.uniform1ui(pendingLocation, pending);
      for (let control = 0; control < 8; control += 1) {
        gl.uniform1ui(controlLocation, control);
        for (const cycles of [0, 1, 3, 4, 5, 8, 12, 16, 20, 24, 64, 256, 1024]) {
          gl.uniform1ui(cycleLocation, cycles);
          gl.drawArrays(gl.TRIANGLES, 0, 3);
          gl.readPixels(0, 0, 256, 256, gl.RGBA, gl.UNSIGNED_BYTE, pixels);
          const error = gl.getError();
          if (error !== gl.NO_ERROR) throw new Error(`Timer test WebGL error: ${error}`);
          for (let offset = 0; offset < pixels.length; offset += 4) {
            if (pixels[offset + 3] !== 255) {
              throw new Error(`Timer test pixel was not rendered: DIV=${offset / 4}`);
            }
            if (pixels[offset] !== 0) {
              throw new Error(
                `Timer mismatch: DIV=${offset / 4}, TAC=${control}, ` +
                `pending=${pending}, cycles=${cycles}`,
              );
            }
          }
          cases += 65536;
        }
      }
    }
    return { cases, result: "All timer states match the per-cycle reference" };
  } finally {
    gl.deleteProgram(program);
    gl.getExtension("WEBGL_lose_context")?.loseContext();
  }
}
