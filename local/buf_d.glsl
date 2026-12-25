// ============================================================
// Buffer D -- Debug Text Display
//   iChannel0 = Buffer A (CPU state)
//   iChannel1 = Font texture  (ShaderToy: click iChannel1 -> Font)
// ============================================================
// Font: 512x16 px, ASCII 32-95, each glyph 8x16 px.

// Read state byte from Buffer A
uint st(int spix, int c){ return uint(texelFetch(iChannel0,ivec2(spix,0),0)[c]*255.0+0.5); }

// Sample one pixel of ASCII glyph lx=0..7, ly=0..15
float glyph(int ascii, int lx, int ly){
    if(lx<0||lx>7||ly<0||ly>15) return 0.0;
    return texelFetch(iChannel1, ivec2((clamp(ascii,32,95)-32)*8+lx, ly), 0).r;
}
// Is pixel fc lit by char 'ascii' placed at screen (ox,oy)?
float drawC(vec2 fc, int ox, int oy, int ascii){
    return glyph(ascii, int(fc.x)-ox, int(fc.y)-oy);
}
// hex nibble -> ASCII digit
int hx(uint v){ v&=15u; return int(v)<10 ? 48+int(v) : 55+int(v); }

float hex2(vec2 fc, int ox, int oy, uint v){
    return max(drawC(fc,ox,oy,hx(v>>4u)), drawC(fc,ox+8,oy,hx(v&15u)));
}
float hex4(vec2 fc, int ox, int oy, uint v){
    return max(max(drawC(fc,ox,   oy,hx(v>>12u)),       drawC(fc,ox+8, oy,hx((v>>8u)&15u))),
               max(drawC(fc,ox+16,oy,hx((v>>4u)&15u)),  drawC(fc,ox+24,oy,hx(v&15u))));
}

void mainImage(out vec4 fragColor, in vec2 fragCoord){
    vec2 fc = fragCoord;
    fragColor = vec4(0.05, 0.05, 0.08, 1.0);

    // Read CPU state
    uint PC  = st(2,2)|(st(2,3)<<8u);
    uint SP  = st(2,0)|(st(2,1)<<8u);
    uint A=st(0,0),F=st(0,1),B=st(0,2),C_=st(0,3);
    uint D=st(1,0),E=st(1,1),H=st(1,2),L=st(1,3);
    uint IME=st(3,0),HALT=st(3,1);
    uint ROMBANK=st(4,0)|(st(4,1)<<8u);
    uint LCDC=st(5,0),LY=st(5,2);
    uint IF_=st(9,1),IE_=st(9,2);
    uint TIMA=st(8,2),DIV_hi=st(8,1);
    uint FRAME=st(13,2)|(st(13,3)<<8u);
    uint PPU_MODE=st(11,2),PPU_DOT=st(11,0)|(st(11,1)<<8u);

    float t=0.0;
    int X=4;
    // ASCII codes for letters used below:
    // A=65 B=66 C=67 D=68 E=69 F=70 H=72 I=73 L=76 M=77
    // N=78 O=79 P=80 R=82 S=83 T=84 U=85 V=86 Y=89 colon=58

    #define DC(ox,oy,a) t=max(t,drawC(fc,X+(ox),oy,a))
    #define H2(ox,oy,v) t=max(t,hex2(fc,X+(ox),oy,v))
    #define H4(ox,oy,v) t=max(t,hex4(fc,X+(ox),oy,v))

    // y=4   PC:XXXX  ROM:XX
    DC(  0, 4,80); DC(  8, 4,67); DC( 16, 4,58); H4( 24, 4,PC);
    DC( 72, 4,82); DC( 80, 4,79); DC( 88, 4,77); DC( 96, 4,58); H2(104, 4,ROMBANK&255u);

    // y=24  SP:XXXX  FR:XXXX
    DC(  0,24,83); DC(  8,24,80); DC( 16,24,58); H4( 24,24,SP);
    DC( 72,24,70); DC( 80,24,82); DC( 88,24,58); H4( 96,24,FRAME);

    // y=44  A:XX F:XX B:XX C:XX
    DC(  0,44,65); DC(  8,44,58); H2( 16,44,A);
    DC( 40,44,70); DC( 48,44,58); H2( 56,44,F);
    DC( 80,44,66); DC( 88,44,58); H2( 96,44,B);
    DC(120,44,67); DC(128,44,58); H2(136,44,C_);

    // y=64  D:XX E:XX H:XX L:XX
    DC(  0,64,68); DC(  8,64,58); H2( 16,64,D);
    DC( 40,64,69); DC( 48,64,58); H2( 56,64,E);
    DC( 80,64,72); DC( 88,64,58); H2( 96,64,H);
    DC(120,64,76); DC(128,64,58); H2(136,64,L);

    // y=84  LCDC:XX LY:XX IME:X HLT:X
    DC(  0,84,76); DC(  8,84,67); DC( 16,84,68); DC( 24,84,67); DC( 32,84,58); H2( 40,84,LCDC);
    DC( 64,84,76); DC( 72,84,89); DC( 80,84,58); H2( 88,84,LY);
    DC(112,84,73); DC(120,84,77); DC(128,84,69); DC(136,84,58); DC(144,84,48+int(IME&1u));
    DC(160,84,72); DC(168,84,76); DC(176,84,84); DC(184,84,58); DC(192,84,48+int(HALT&1u));

    // y=104 IF:XX IE:XX DIV:XX
    DC(  0,104,73); DC(  8,104,70); DC( 16,104,58); H2( 24,104,IF_);
    DC( 48,104,73); DC( 56,104,69); DC( 64,104,58); H2( 72,104,IE_);
    DC( 96,104,68); DC(104,104,73); DC(112,104,86); DC(120,104,58); H2(128,104,DIV_hi);

    // y=124 PPU:X DOT:XXXX TIMA:XX
    DC(  0,124,80); DC(  8,124,80); DC( 16,124,85); DC( 24,124,58); DC(32,124,48+int(PPU_MODE&3u));
    DC( 48,124,68); DC( 56,124,79); DC( 64,124,84); DC( 72,124,58); H4( 80,124,PPU_DOT);
    DC(128,124,84); DC(136,124,73); DC(144,124,77); DC(152,124,65); DC(160,124,58); H2(168,124,TIMA);

    #undef DC
    #undef H2
    #undef H4

    if(t>0.3) fragColor=vec4(0.2,1.0,0.3,1.0);
}
