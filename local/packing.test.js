export async function runPackingTests() {
  const response = await fetch("./common.glsl");
  if (!response.ok) throw new Error(`Could not load Common: HTTP ${response.status}`);
  const common = await response.text();
  const canvas = document.createElement("canvas");
  canvas.width = 513;
  canvas.height = 1;
  const gl = canvas.getContext("webgl2", { antialias: false, depth: false });
  if (!gl || !gl.getExtension("EXT_color_buffer_float")) {
    throw new Error("Packing tests require WebGL2 with 32-bit float render targets");
  }
  const programs = [];
  const texture = gl.createTexture();
  const framebuffer = gl.createFramebuffer();
  function program(body) {
    const program = gl.createProgram();
    programs.push(program);
    for (const [type, source] of [
      [gl.VERTEX_SHADER, `#version 300 es
void main(){
    vec2 pos=vec2(gl_VertexID==1?3.0:-1.0,gl_VertexID==2?3.0:-1.0);
    gl_Position=vec4(pos,0.0,1.0);
}`],
      [gl.FRAGMENT_SHADER, `#version 300 es
precision highp float;
precision highp int;
uniform lowp sampler2D iChannel0;
out vec4 result;
${common}
${body}`],
    ]) {
      const shader = gl.createShader(type);
      gl.shaderSource(shader, source);
      gl.compileShader(shader);
      if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS)) {
        const log = gl.getShaderInfoLog(shader);
        gl.deleteShader(shader);
        throw new Error(`Packing test compilation failed: ${log}`);
      }
      gl.attachShader(program, shader);
      gl.deleteShader(shader);
    }
    gl.linkProgram(program);
    if (!gl.getProgramParameter(program, gl.LINK_STATUS)) {
      throw new Error(`Packing test link failed: ${gl.getProgramInfoLog(program)}`);
    }
    return program;
  }
  const address = index => index === 511 ? 0x3FFFF : (index * 31337) & 0x3FFFF;
  const value = index => (index * 47) & 255;
  try {
    const write = program(`
uint address(uint index){return index==511u?0x3FFFFu:(index*31337u)&0x3FFFFu;}
uint value(uint index){return(index*47u)&255u;}
uniform uint entryCount;
uniform uint pageMask;
void main(){
    ivec2 pos=ivec2(gl_FragCoord.xy);
    result=vec4(0.0);
    if(pos.y!=VWLOG_ROW)return;
    if(pos.x==MAX_WRITES){
        result=vec4(float(entryCount&255u)/255.0,float(entryCount>>8u)/255.0,
            packWrite(pageMask&0x3FFFFu,pageMask>>18u));
        return;
    }
    if(pos.x>=WLOG_PIXELS)return;
    uint first=uint(pos.x)*2u;
    if(first<entryCount)result.rg=packWrite(address(first),value(first));
    if(first+1u<entryCount)result.ba=packWrite(address(first+1u),value(first+1u));
}`);
    const read = program(`
uniform uint pageMask;
uniform uint entryCount;
void main(){
    uvec2 entry=readWrite(iChannel0,int(gl_FragCoord.x));
    result=pk4(entry.x&255u,(entry.x>>8u)&255u,entry.y,entry.x>>16u);
    vec4 meta=texelFetch(iChannel0,ivec2(MAX_WRITES,VWLOG_ROW),0);
    uint count=byt(meta,0u)|(byt(meta,1u)<<8u);
    if(unpackWrite(meta.ba)!=pageMask||count!=entryCount)result=vec4(1.0);
}`);
    const writeLines = program(`
void main(){
    uint line=uint(gl_FragCoord.x);
    result=vec4(0.0);
    if(int(gl_FragCoord.y)!=LINE_ROW0||line>=144u)return;
    uint value=line==0u?0u:line==143u?255u:(line*47u)&255u;
    result=packScanline(value,value^255u,value,value^255u,value,value^255u);
}`);
    const readLines = program(`
void main(){
    int index=int(gl_FragCoord.x);
    vec4 pixel=texelFetch(iChannel0,ivec2(index%144,LINE_ROW0),0);
    uint entry=unpackWrite(index<144?pixel.rg:pixel.ba);
    result=pk4(entry&255u,(entry>>8u)&255u,(entry>>16u)&255u,entry>>24u);
}`);
    gl.bindTexture(gl.TEXTURE_2D, texture);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA32F, 513, 37, 0, gl.RGBA, gl.FLOAT, null);
    gl.bindFramebuffer(gl.FRAMEBUFFER, framebuffer);
    gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, texture, 0);
    if (gl.checkFramebufferStatus(gl.FRAMEBUFFER) !== gl.FRAMEBUFFER_COMPLETE) {
      throw new Error("Packing test float framebuffer is incomplete");
    }
    const counts = [1, 511, 512];
    const masks = [0, 1 << 25, 0x3FFFFFF];
    for (const count of counts) {
      gl.bindFramebuffer(gl.FRAMEBUFFER, framebuffer);
      gl.viewport(0, 0, 513, 37);
      gl.useProgram(write);
      gl.uniform1ui(gl.getUniformLocation(write, "entryCount"), count);
      gl.uniform1ui(gl.getUniformLocation(write, "pageMask"), masks[counts.indexOf(count)]);
      gl.drawArrays(gl.TRIANGLES, 0, 3);
      gl.bindFramebuffer(gl.FRAMEBUFFER, null);
      gl.viewport(0, 0, 513, 1);
      gl.useProgram(read);
      gl.uniform1ui(gl.getUniformLocation(read, "entryCount"), count);
      gl.uniform1ui(gl.getUniformLocation(read, "pageMask"), masks[counts.indexOf(count)]);
      gl.drawArrays(gl.TRIANGLES, 0, 3);
      const pixels = new Uint8Array(513 * 4);
      gl.readPixels(0, 0, 513, 1, gl.RGBA, gl.UNSIGNED_BYTE, pixels);
      const error = gl.getError();
      if (error !== gl.NO_ERROR || gl.isContextLost()) {
        throw new Error(`Packing test WebGL error: ${error}`);
      }
      for (let index = 0; index < 513; index += 1) {
        const offset = index * 4;
        const actualAddress = pixels[offset] | (pixels[offset + 1] << 8) | (pixels[offset + 3] << 16);
        const expectedAddress = index < count ? address(index) : 0;
        const expectedValue = index < count ? value(index) : 0;
        if (actualAddress !== expectedAddress || pixels[offset + 2] !== expectedValue) {
          throw new Error(`Count ${count}, packed entry ${index}: address ${actualAddress}/${expectedAddress}, ` +
            `value ${pixels[offset + 2]}/${expectedValue}`);
        }
      }
    }
    gl.bindFramebuffer(gl.FRAMEBUFFER, framebuffer);
    gl.viewport(0, 0, 513, 37);
    gl.useProgram(writeLines);
    gl.drawArrays(gl.TRIANGLES, 0, 3);
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    gl.viewport(0, 0, 288, 1);
    gl.useProgram(readLines);
    gl.drawArrays(gl.TRIANGLES, 0, 3);
    const lines = new Uint8Array(288 * 4);
    gl.readPixels(0, 0, 288, 1, gl.RGBA, gl.UNSIGNED_BYTE, lines);
    if (gl.getError() !== gl.NO_ERROR || gl.isContextLost()) throw new Error("Scanline packing readback failed");
    for (let index = 0; index < 288; index++) {
      const line = index % 144;
      const value = line === 0 ? 0 : line === 143 ? 255 : (line * 47) & 255;
      const expected = index < 144 ? [value, value ^ 255, value, 0] : [value ^ 255, value, value ^ 255, 1];
      if (expected.some((value, channel) => lines[index * 4 + channel] !== value)) {
        throw new Error(`Scanline ${line}, half ${Math.floor(index / 144)} did not round-trip`);
      }
    }
    return { entries: 512, counts, masks, scanlines: 144,
      result: "Journals, page masks and scanline registers round-trip exactly through a lowp sampler" };
  } finally {
    gl.deleteFramebuffer(framebuffer);
    gl.deleteTexture(texture);
    for (const program of programs) gl.deleteProgram(program);
    gl.getExtension("WEBGL_lose_context")?.loseContext();
  }
}
