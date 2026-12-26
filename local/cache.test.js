export async function runCacheTests() {
  const sources = await Promise.all(["common.glsl", "buf_a.glsl"].map(async name => {
    const response = await fetch(name);
    if (!response.ok) throw new Error(`Could not load ${name}: HTTP ${response.status}`);
    return response.text();
  }));
  const canvas = document.createElement("canvas");
  canvas.width = 7;
  canvas.height = 1;
  const gl = canvas.getContext("webgl2", {antialias: false, depth: false});
  if (!gl || !gl.getExtension("EXT_color_buffer_float")) {
    throw new Error("Cache tests require WebGL2 with float textures");
  }
  const program = gl.createProgram();
  const texture = gl.createTexture();
  const raw = new Float32Array(513 * 37 * 4);
  const bits = new Uint32Array(raw.buffer);
  for (const [index, key, value] of [[0, 0x1C005, 51], [1, 0x101FF, 17]]) {
    const entry = key | (value << 18);
    const offset = 34 * 513 * 4 + index * 2;
    bits[offset] = 0x3F800000 + ((entry & 8191) << 13);
    bits[offset + 1] = 0x3F800000 + ((entry >>> 13) << 13);
  }
  raw[(34 * 513 + 512) * 4] = 2 / 255;
  const pageBit = key => 1 << (key < 0x10000
    ? (key < 0xFF80 ? 24 : 25) : ((key >>> 8) ^ (key >>> 9)) % 24);
  const pages = pageBit(0x1C005) | pageBit(0x101FF);
  const countOffset = (34 * 513 + 512) * 4;
  bits[countOffset + 2] = 0x3F800000 + ((pages & 8191) << 13);
  bits[countOffset + 3] = 0x3F800000 + ((pages >>> 13) << 13);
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
uniform highp sampler2D iChannel0;
uniform highp sampler2D iChannel1;
uniform highp sampler2D iChannel2;
uniform highp sampler2D iChannel3;
uniform int iFrame;
uniform vec3 iResolution;
out vec4 result;
${sources.join("\n")}
bool check(uint key,uint expected){
    uint first=wlogRead(key),second=wlogRead(key);
    return first==expected&&second==expected&&wlogReadUncached(key)==expected;
}
void main(){
    gWCnt=0;gReadCacheValid=0u;gWrittenPages=0u;
    int test=int(gl_FragCoord.x);
    bool ok=true;
    if(test==0){
        ok=check(0x1C005u,51u)&&check(0x1C015u,0xFFFFu)&&check(0x1C005u,51u);
        wlog(0x1C005u,66u);
        ok=ok&&check(0x1C005u,66u);
        wlog(0x1C005u,67u);
        ok=ok&&check(0x1C005u,67u);
    } else if(test==1){
        ok=check(0x10005u,0xFFFFu);
        wlog(0x10005u,42u);
        ok=ok&&check(0x10005u,42u)&&check(0x20005u,0xFFFFu)&&check(0x10005u,42u);
    } else if(test==5){
        wlog(0x10000u,9u);
        ok=writePageBit(0x10000u)==writePageBit(0x11000u)
            &&check(0x10000u,9u)&&check(0x11000u,0xFFFFu)
            &&writePageBit(0x101FFu)==writePageBit(0x111FFu)
            &&check(0x101FFu,17u)&&check(0x111FFu,0xFFFFu);
    } else if(test==6){
        wlog(0xFF80u,42u);wlog(0xFE00u,43u);
        ok=check(0xFF80u,42u)&&check(0xFE00u,43u);
        for(uint key=0x10000u;key<0x24000u;key+=256u){
            ok=ok&&(gWrittenPages&writePageBit(key))==0u&&check(key,0xFFFFu);
        }
    } else {
        for(int i=0;i<MAX_WRITES;i++){
            uint addr=0x10000u+uint(i);
            gWLog[i]=addr|((uint(i)&255u)<<18u);
            gWrittenPages|=writePageBit(addr);
        }
        gWCnt=MAX_WRITES;
        if(test==2){
            ok=check(0x101FFu,255u)&&check(0x101FEu,254u);
            wlog(0x10EEAu,77u);
            ok=ok&&check(0x101FFu,17u)&&check(0x10EEAu,77u);
            wlog(0xFF9Du,78u);
            ok=ok&&check(0x101FEu,0xFFFFu)&&check(0xFF9Du,78u)&&check(0x10001u,1u);
        } else if(test==3){
            ok=check(0x10001u,1u)&&check(0x1ABC0u,0xFFFFu);
            wlog(0x10001u,88u);wlog(0x1ABC0u,99u);
            ok=ok&&check(0x10001u,1u)&&check(0x1ABC0u,0xFFFFu)&&gWCnt==MAX_WRITES;
        } else {
            gWLog[0]=0x1C005u|(1u<<18u);
            gWLog[MAX_WRITES-1]=0x1C005u|(2u<<18u);
            gWrittenPages|=writePageBit(0x1C005u);
            ok=check(0x1C005u,2u);
            wlog(0x10EEAu,77u);
            ok=ok&&check(0x1C005u,1u);
        }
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
        throw new Error(`Cache test compilation failed: ${log}`);
      }
      gl.attachShader(program, shader);
      gl.deleteShader(shader);
    }
    gl.linkProgram(program);
    if (!gl.getProgramParameter(program, gl.LINK_STATUS)) {
      throw new Error(`Cache test link failed: ${gl.getProgramInfoLog(program)}`);
    }
    gl.bindTexture(gl.TEXTURE_2D, texture);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA32F, 513, 37, 0, gl.RGBA, gl.FLOAT, raw);
    gl.useProgram(program);
    gl.uniform1i(gl.getUniformLocation(program, "iFrame"), 1);
    gl.uniform1i(gl.getUniformLocation(program, "iChannel1"), 0);
    gl.viewport(0, 0, 7, 1);
    gl.drawArrays(gl.TRIANGLES, 0, 3);
    const pixels = new Uint8Array(28);
    gl.readPixels(0, 0, 7, 1, gl.RGBA, gl.UNSIGNED_BYTE, pixels);
    if (gl.getError() !== gl.NO_ERROR || gl.isContextLost()) {
      throw new Error("Cache test GPU readback failed");
    }
    for (let index = 0; index < 7; index++) {
      if (pixels[index * 4] !== 0 || pixels[index * 4 + 3] !== 255) {
        throw new Error(`Cache case ${index} differs from uncached journal reads`);
      }
    }
    return {cases: 7, result: "Cache and page-mask collisions, memory-region isolation, writes and overflow replacement preserve reads"};
  } finally {
    gl.deleteTexture(texture);
    gl.deleteProgram(program);
    gl.getExtension("WEBGL_lose_context")?.loseContext();
  }
}
