export async function runHaltTests() {
  const sources = await Promise.all(["common.glsl", "buf_a.glsl"].map(async name => {
    const response = await fetch(`./${name}`);
    if (!response.ok) throw new Error(`Could not load ${name}: HTTP ${response.status}`);
    return response.text();
  }));
  const condition = "if(gHalt!=0u&&gDMAact==0u";
  if (!sources[1].includes(condition)) throw new Error("HALT batching condition not found");
  const body = sources[1].replace(condition, "if(!reference&&gHalt!=0u&&gDMAact==0u");
  const canvas = document.createElement("canvas");
  canvas.width = 16;
  canvas.height = 128;
  const gl = canvas.getContext("webgl2", { antialias: false, depth: false });
  if (!gl) throw new Error("HALT tests require WebGL2");
  const program = gl.createProgram();
  const rom = gl.createTexture();
  function attach(type, source) {
    const shader = gl.createShader(type);
    gl.shaderSource(shader, source);
    gl.compileShader(shader);
    if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS)) {
      const log = gl.getShaderInfoLog(shader);
      gl.deleteShader(shader);
      throw new Error(`HALT test compilation failed: ${log}`);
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
uniform sampler2D iChannel0,iChannel1,iChannel2,iChannel3;
uniform int iFrame;
uniform bool reference;
uniform int budget;
uniform uint dot;
${sources[0]}
${body}
out vec4 result;
void main(){
    uint id=uint(gl_FragCoord.y);
    int column=int(gl_FragCoord.x);
    loadState();
    gHalt=1u;gIME=(id>>3u)&1u;
    gIE=(id>>4u)&7u;gIF=id%13u==0u?gIE:0u;
    gTAC=id&7u;gTIMA=255u;gTMA=0x80u;
    gDIV=(id&1u)==0u?65535u:((id*997u)&65535u);
    gTOF=(id>>6u)&1u;gTOFC=id&3u;
    gLCDC=id%7u==0u?0u:0xB1u;gSTAT=0x78u;
    gLY=id%4u==0u?0u:id%4u==1u?143u:id%4u==2u?144u:153u;
    gLYC=(gLY+1u)%154u;gDot=dot;
    gMode=gLY>=144u?1u:dot<80u?2u:dot<252u?3u:0u;
    gCapLine=id%3u==0u?int(gLY):id%3u==1u?int(gLYC):-1;
    gCapValid=false;
    gCapLCDC=0u;gCapSCX=0u;gCapSCY=0u;gCapWX=0u;gCapWY=0u;gCapWin=0u;
    gDMAact=id%17u==0u?1u:0u;gDMArem=160u;gDMAcyc=0u;gDMAsrc=1u;
    gHDMAlen=id%19u==0u?16u:0u;gHDMAsrc=0x100u;gHDMAdst=0x8000u;
    gWCnt=0;gPWCnt=0;
    runCPU(budget);
    if(column==0)result=pk4(gDIV&255u,gDIV>>8u,gTIMA,gTMA);
    if(column==1)result=pk4(gTOF,gTOFC,gIF,gIE);
    if(column==2)result=pk4(gLY,gDot&255u,gDot>>8u,gMode);
    if(column==3)result=pk4(gSTAT,gWinLine,gWinTrig,gHalt);
    if(column==4)result=pk4(gPC&255u,gPC>>8u,gSP&255u,gSP>>8u);
    if(column==5)result=pk4(gIME,gEI,gFLo,gFHi);
    if(column==6)result=pk4(gDMAact,gDMArem,gDMAcyc,gHDMAlen&255u);
    if(column==7)result=pk4(gHDMAsrc&255u,gHDMAsrc>>8u,gHDMAdst&255u,gHDMAdst>>8u);
    if(column==8)result=pk4(gCapValid?1u:0u,gCapLCDC,gCapSCX,gCapSCY);
    if(column==9)result=pk4(gCapWX,gCapWY,gCapWin,gHaltBug);
    if(column==10)result=pk4(gA,gF,gB,gC);
    if(column==11)result=pk4(gD,gE,gH,gL);
    if(column==12)result=pk4(uint(gWCnt)&255u,uint(gWCnt)>>8u,gHDMAlen>>8u,gLCDC);
    if(column==13){
        uint entry=gWCnt>0?gWLog[gWCnt-1]:0u;
        uint addr=entry&0x3FFFFu;
        result=pk4(addr&255u,(addr>>8u)&255u,entry>>18u,addr>>16u);
    }
    if(column==14)result=pk4(gDMAsrc,gBCPS,gOCPS,gVBK);
    if(column==15)result=pk4(gSCX,gSCY,gWX,gWY);
}`);
    gl.linkProgram(program);
    if (!gl.getProgramParameter(program, gl.LINK_STATUS)) {
      throw new Error(`HALT test link failed: ${gl.getProgramInfoLog(program)}`);
    }
    gl.useProgram(program);
    gl.bindTexture(gl.TEXTURE_2D, rom);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, 1024, 16, 0, gl.RGBA, gl.UNSIGNED_BYTE,
      new Uint8Array(1024 * 16 * 4));
    gl.viewport(0, 0, 16, 128);
    const referenceLocation = gl.getUniformLocation(program, "reference");
    const budgetLocation = gl.getUniformLocation(program, "budget");
    const dotLocation = gl.getUniformLocation(program, "dot");
    const expected = new Uint8Array(16 * 128 * 4);
    const actual = new Uint8Array(expected.length);
    let cases = 0;
    for (const dot of [0, 76, 80, 248, 252, 452, 455]) {
      gl.uniform1ui(dotLocation, dot);
      for (const budget of [1, 5, 80, 456, 1000, 15000]) {
        gl.uniform1i(budgetLocation, budget);
        for (const reference of [true, false]) {
          gl.uniform1i(referenceLocation, reference ? 1 : 0);
          gl.drawArrays(gl.TRIANGLES, 0, 3);
          gl.readPixels(0, 0, 16, 128, gl.RGBA, gl.UNSIGNED_BYTE,
            reference ? expected : actual);
          const error = gl.getError();
          if (error !== gl.NO_ERROR) throw new Error(`HALT test WebGL error: ${error}`);
        }
        if (expected[3] !== 0x80 || actual[3] !== 0x80) {
          throw new Error("HALT test output was not rendered");
        }
        for (let offset = 0; offset < actual.length; offset += 1) {
          if (actual[offset] !== expected[offset]) {
            throw new Error(`HALT mismatch: case=${Math.floor(offset / 64)}, ` +
              `field=${Math.floor(offset / 4) % 16}, dot=${dot}, budget=${budget}`);
          }
        }
        cases += 128;
      }
    }
    return { cases, result: "HALT batching matches four-cycle stepping" };
  } finally {
    gl.deleteTexture(rom);
    gl.deleteProgram(program);
    gl.getExtension("WEBGL_lose_context")?.loseContext();
  }
}
