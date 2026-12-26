export async function runJournalTests() {
  const sources = await Promise.all(["common.glsl", "buf_a.glsl"].map(async name => {
    const response = await fetch(`./${name}`);
    if (!response.ok) throw new Error(`Could not load ${name}: HTTP ${response.status}`);
    return response.text();
  }));
  const canvas = document.createElement("canvas");
  canvas.width = 6;
  canvas.height = 1;
  const gl = canvas.getContext("webgl2", {antialias: false, depth: false});
  if (!gl) throw new Error("Journal tests require WebGL2");
  const program = gl.createProgram();
  const rom = gl.createTexture();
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
uniform highp sampler2D iChannel0,iChannel1,iChannel2,iChannel3;
uniform int iFrame;
uniform vec3 iResolution;
out vec4 result;
${sources.join("\n")}
void main(){
    int test=int(gl_FragCoord.x);
    loadState();gPC=0x0110u;gSP=0xD000u;
    gDIV=0u;gTAC=0u;gLCDC=0u;gIF=0u;gIE=0u;
    gCapLine=-1;gCapValid=false;gPWCnt=0;
    gDMAact=0u;gDMAcyc=0u;gDMArem=160u;gDMAsrc=2u;
    gWCnt=test==0?512:test==1||test==4?504:test==2?500:0;
    for(int i=0;i<gWCnt;i++){gWAddr[i]=0x10000u;gWVal[i]=0u;}
    if(test==0)gPC=0x0100u;
    if(test==1){gPC=0x0100u;gDMAact=1u;}
    if(test==2||test==3){
        gDMAact=1u;gDMArem=test==2?160u:159u;
        gHDMAsrc=test==2?0x0200u:0x020Bu;
        gHDMAdst=test==2?0x8000u:0x800Bu;
        gHDMAlen=test==2?16u:5u;
    }
    if(test==4){gIME=1u;gIF=1u;gIE=1u;gDMAact=1u;}
    runCPU(test==2||test==3?4:40);
    bool ok=true;
    if(test==0)ok=gWCnt==512&&gPC==0x0100u&&gSP==0xD000u&&gDIV==0u;
    if(test==1){
        ok=gWCnt==512&&gPC==0x0108u&&gSP==0xCFFEu&&gDIV==24u&&gDMArem==154u;
        ok=ok&&gWAddr[504]==0x10FFEu&&gWVal[504]==3u&&gWAddr[505]==0x10FFFu&&gWVal[505]==1u;
        for(int i=506;i<512;i++)ok=ok&&gWAddr[i]==0xFE00u+uint(i-506)&&gWVal[i]==42u;
    }
    if(test==2){
        ok=gWCnt==512&&gPC==0x0111u&&gDIV==4u&&gHDMAlen==5u&&gDMArem==159u;
        for(int i=500;i<511;i++)ok=ok&&gWAddr[i]==0x20000u+uint(i-500)&&gWVal[i]==42u;
        ok=ok&&gWAddr[511]==0xFE00u&&gWVal[511]==42u&&gHDMAsrc==0x020Bu&&gHDMAdst==0x800Bu;
    }
    if(test==3){
        ok=gWCnt==6&&gPC==0x0111u&&gDIV==4u&&gHDMAlen==0u&&gDMArem==158u;
        for(int i=0;i<5;i++)ok=ok&&gWAddr[i]==0x2000Bu+uint(i)&&gWVal[i]==42u;
        ok=ok&&gWAddr[5]==0xFE01u&&gWVal[5]==42u&&gHDMAsrc==0x0210u&&gHDMAdst==0x8010u;
    }
    if(test==4)ok=gWCnt==511&&gPC==0x40u&&gSP==0xCFFEu&&gDIV==20u&&gDMArem==155u;
    if(test==5)ok=gWCnt==0&&gPC==0x011Au&&gDIV==40u;
    result=vec4(ok?0.0:1.0,0.0,0.0,1.0);
}`],
    ]) {
      const shader = gl.createShader(type);
      gl.shaderSource(shader, source);
      gl.compileShader(shader);
      if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS)) {
        const log = gl.getShaderInfoLog(shader);
        gl.deleteShader(shader);
        throw new Error(`Journal test compilation failed: ${log}`);
      }
      gl.attachShader(program, shader);
      gl.deleteShader(shader);
    }
    gl.linkProgram(program);
    if (!gl.getProgramParameter(program, gl.LINK_STATUS)) {
      throw new Error(`Journal test link failed: ${gl.getProgramInfoLog(program)}`);
    }
    const bytes = new Uint8Array(1024 * 4);
    bytes.set([0xCD, 0x08, 0x01], 0x100);
    bytes.fill(42, 0x200, 0x210);
    gl.bindTexture(gl.TEXTURE_2D, rom);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, 1024, 1, 0, gl.RGBA, gl.UNSIGNED_BYTE, bytes);
    gl.useProgram(program);
    gl.viewport(0, 0, 6, 1);
    gl.drawArrays(gl.TRIANGLES, 0, 3);
    const pixels = new Uint8Array(24);
    gl.readPixels(0, 0, 6, 1, gl.RGBA, gl.UNSIGNED_BYTE, pixels);
    if (gl.getError() !== gl.NO_ERROR || gl.isContextLost()) throw new Error("Journal test readback failed");
    for (let index = 0; index < 6; index++) {
      if (pixels[index * 4] !== 0 || pixels[index * 4 + 3] !== 255) {
        throw new Error(`Journal capacity/continuation case ${index} failed`);
      }
    }
    return {cases: 6, result: "Instruction, IRQ and DMA writes fit; transfers resume without losing writes"};
  } finally {
    gl.deleteTexture(rom);
    gl.deleteProgram(program);
    gl.getExtension("WEBGL_lose_context")?.loseContext();
  }
}
