// ============================================================
// GBC Emulator -- Common (all passes)
// ============================================================

// ── State pixel positions (all row 0 of Buffer A) ────────────────────────────
#define SP_AFBC   0  // A,F,B,C
#define SP_DEHL   1  // D,E,H,L
#define SP_SPPC   2  // SP_lo,SP_hi,PC_lo,PC_hi
#define SP_CTRL   3  // IME,halted,ei_pending,halt_bug
#define SP_MBC    4  // rom_bank_lo,rom_bank_hi,ram_bank,ram_en
#define SP_LCDC   5  // LCDC,STAT,LY,LYC
#define SP_SCR    6  // SCX,SCY,WX,WY
#define SP_PAL    7  // BGP,OBP0,OBP1,DMA_src
#define SP_TMR    8  // DIV_lo,DIV_hi,TIMA,TMA
#define SP_TMR2   9  // TAC,IF,IE,timer_of
#define SP_CGB   10  // BCPS,OCPS,VBK,SVBK
#define SP_PPU   11  // dot_lo,dot_hi,ppu_mode,window_line
#define SP_DMA   12  // dma_active,dma_remain,dma_cycles,timer_of_c
#define SP_FRAME 13  // win_trig,unused,frame_lo,frame_hi
#define SP_HDMA  14  // hdma_len_lo,hdma_len_hi,hdma_src_lo,hdma_src_hi
#define SP_HDMA2 15  // hdma_dst_lo,hdma_dst_hi,cgb_cartridge,joyp
// OAM: pixels 16..55, row 0  (40 sprites * 4 bytes = 40 RGBA pixels)
#define OAM_X0   16
// CGB BG palette RAM: pixels 56..71, row 0  (64 bytes = 16 RGBA pixels)
#define BGPAL_X0 56
// CGB OBJ palette RAM: pixels 72..87, row 0  (64 bytes = 16 RGBA pixels)
#define OBPAL_X0 72
// HRAM: row 1, cols 0..31  (128 bytes = 32 RGBA pixels)
#define HRAM_ROW 1
// WRAM: rows 2..33, cols 0..255  (32 rows * 256 cols * 4 bytes = 32KB)
#define WRAM_ROW0 2
// Serialized CPU write log: row 34, cols 0..N-1
// Two encoded entries per float pixel, two components each.
// Count remains at col MAX_WRITES.
#define VWLOG_ROW 34
// Per-scanline registers (x = LY 0..143), packed into four half-exact floats:
//   row 35: LCDC,SCX,SCY / WX,WY,window_line,valid
// Row 36 is reserved for compatibility with the previous buffer dimensions.
#define LINE_ROW0 35
#define LINE_ROW1 36

// ── Per-invocation CPU state (global variables) ───────────────────────────────
uint gA,gF,gB,gC,gD,gE,gH,gL;
uint gSP,gPC;
uint gIME,gHalt,gEI,gHaltBug;
uint gDIV; // 16-bit internal timer counter (DIV register = gDIV>>8)
uint gTIMA,gTMA,gTAC;
uint gTOF,gTOFC;  // timer overflow pending, overflow cycle count
uint gIF,gIE;
uint gJoyp,gButtons;
uint gRomBank,gRamBank,gRamEn;
uint gLCDC,gSTAT,gLY,gLYC;
uint gSCX,gSCY,gWX,gWY;
uint gBGP,gOBP0,gOBP1,gDMAsrc;
uint gDMAact,gDMArem,gDMAcyc;
uint gVBK,gSVBK,gBCPS,gOCPS;
// HDMA registers (frame-local)
uint gHDMAsrc; // source address
uint gHDMAdst; // destination VRAM address
uint gHDMAlen; // bytes to transfer this frame (0=none pending)
uint gDot,gMode,gWinLine,gWinTrig;
uint gFLo,gFHi; // frame counter (lo/hi byte each)
// Scanline register capture (Buffer A rows LINE_ROW0/1): line recorded by this fragment
int  gCapLine;
bool gCapValid;
uint gCapLCDC,gCapSCX,gCapSCY,gCapWX,gCapWY,gCapWin;

// Write log: 512 entries to hold the full VBlank handler's stack + WRAM writes
// (~300 writes in 6000 cycles). WRAM[0xCEEA]=0 at 0x01CB must land in the log.
#define MAX_WRITES 512
#define WLOG_PIXELS ((MAX_WRITES+1)/2)
int  gWCnt;
uint gWLog[MAX_WRITES];
uint gReadCache[32];
uint gReadCacheValid;
uint gWrittenPages;
bool gPreviousWritesLoaded=false;
int gPreviousWriteCount;
uint gPreviousWrittenPages;
// VRAM writes use the main write log with key prefix 0x20000+physical_offset
// (no separate arrays -- avoids allocating large per-pixel arrays in all passes)
#define VRAM_KEY_BASE 0x20000u

// CGB palette RAM shadows (indexed by palette_index 0..63)
// Stored in iChannel1 pixels (BGPAL_X0..BGPAL_X0+15, 0) etc.
// We read from texture; writes go through wlog (addr=special)

// ── Byte / texture helpers ────────────────────────────────────────────────────
uint byt(vec4 t, uint ch) { return uint(t[ch]*255.0+0.5); }
vec4 pk4(uint a,uint b,uint c,uint d){
    return vec4(float(a&255u),float(b&255u),float(c&255u),float(d&255u))/255.0;
}
uint sp0(sampler2D ch, int x) { return byt(texelFetch(ch,ivec2(x,0),0),0u); }
// Split 26 bits into chunks using ten mantissa bits and three exponent bits.
// Both floats are exactly half-precision representable, with no NaNs/subnormals.
vec2 packWrite(uint addr, uint value){
    uint entry=addr|(value<<18u);
    uvec2 chunks=uvec2(entry&8191u,entry>>13u);
    return uintBitsToFloat(uvec2(0x3F800000u)+(chunks<<13u));
}
uint unpackWrite(vec2 pair){
    if(pair.x==0.0) return 0u;
    uvec2 chunks=(floatBitsToUint(pair)-uvec2(0x3F800000u))>>13u;
    return chunks.x|(chunks.y<<13u);
}
vec4 packScanline(uint lcdc,uint scx,uint scy,uint wx,uint wy,uint win){
    uint first=lcdc|(scx<<8u)|(scy<<16u);
    uint second=wx|(wy<<8u)|(win<<16u)|(1u<<24u);
    return vec4(packWrite(first&0x3FFFFu,first>>18u),
                packWrite(second&0x3FFFFu,second>>18u));
}
uvec2 readWrite(highp sampler2D channel, int index){
    vec4 pixel=texelFetch(channel,ivec2(index>>1,VWLOG_ROW),0);
    uint entry=unpackWrite((index&1)==0?pixel.rg:pixel.ba);
    return uvec2(entry&0x3FFFFu,entry>>18u);
}

// ── Flag helpers ──────────────────────────────────────────────────────────────
bool fZ(){return(gF&0x80u)!=0u;} bool fN(){return(gF&0x40u)!=0u;}
bool fH(){return(gF&0x20u)!=0u;} bool fC(){return(gF&0x10u)!=0u;}
void setF(bool z,bool n,bool h,bool c){
    gF=(z?0x80u:0u)|(n?0x40u:0u)|(h?0x20u:0u)|(c?0x10u:0u);
}

// ── Register pairs ────────────────────────────────────────────────────────────
uint BC(){return(gB<<8u)|gC;} uint DE(){return(gD<<8u)|gE;}
uint HL(){return(gH<<8u)|gL;} uint AF(){return(gA<<8u)|gF;}
void setBC(uint v){gB=v>>8u;gC=v&255u;} void setDE(uint v){gD=v>>8u;gE=v&255u;}
void setHL(uint v){gH=v>>8u;gL=v&255u;} void setAF(uint v){gA=v>>8u;gF=v&0xF0u;}

uint getRPsp(uint rp){
    if(rp==0u)return BC(); if(rp==1u)return DE(); if(rp==2u)return HL(); return gSP;
}
void setRPsp(uint rp,uint v){
    v&=0xFFFFu;
    if(rp==0u)setBC(v); else if(rp==1u)setDE(v); else if(rp==2u)setHL(v); else gSP=v;
}
uint getRPaf(uint rp){
    if(rp==0u)return BC(); if(rp==1u)return DE(); if(rp==2u)return HL(); return AF();
}
void setRPaf(uint rp,uint v){
    if(rp==0u)setBC(v); else if(rp==1u)setDE(v); else if(rp==2u)setHL(v); else setAF(v);
}

// r8 index: 0=B,1=C,2=D,3=E,4=H,5=L,7=A  (6=(HL) handled by callers)
uint getR8r(uint r){
    if(r==0u)return gB; if(r==1u)return gC; if(r==2u)return gD;
    if(r==3u)return gE; if(r==4u)return gH; if(r==5u)return gL; return gA;
}
void setR8r(uint r,uint v){
    if(r==0u)gB=v; else if(r==1u)gC=v; else if(r==2u)gD=v;
    else if(r==3u)gE=v; else if(r==4u)gH=v; else if(r==5u)gL=v; else gA=v;
}

// ── Stack helpers (forward decl, implementations reference busRead/busWrite) ──
// push16/pop16 defined after busRead/busWrite

// ── ALU ───────────────────────────────────────────────────────────────────────
uint aluAdd(uint a,uint b,uint cin){
    uint full=a+b+cin; uint res=full&255u;
    bool h=((a&15u)+(b&15u)+cin)>15u;
    setF(res==0u,false,h,full>255u); return res;
}
uint aluSub(uint a,uint b,uint bin){
    uint borrow=b+bin; uint res=(a-borrow)&255u;
    bool h=(a&15u)<((b&15u)+bin);
    setF(res==0u,true,h,a<borrow); return res;
}
uint aluAnd(uint a,uint b){uint r=a&b;setF(r==0u,false,true,false);return r;}
uint aluOr (uint a,uint b){uint r=a|b;setF(r==0u,false,false,false);return r;}
uint aluXor(uint a,uint b){uint r=a^b;setF(r==0u,false,false,false);return r;}
void aluCp (uint a,uint b){aluSub(a,b,0u);}
uint aluInc(uint a){
    uint r=(a+1u)&255u; bool h=(a&15u)==15u;
    gF=(r==0u?0x80u:0u)|(h?0x20u:0u)|(gF&0x10u); return r;
}
uint aluDec(uint a){
    uint r=(a-1u)&255u; bool h=(a&15u)==0u;
    gF=0x40u|(r==0u?0x80u:0u)|(h?0x20u:0u)|(gF&0x10u); return r;
}
void aluAddHL(uint rr){
    uint hl=HL(); uint full=hl+rr;
    bool h=((hl&0xFFFu)+(rr&0xFFFu))>0xFFFu;
    setHL(full&0xFFFFu);
    gF=(gF&0x80u)|(h?0x20u:0u)|(full>0xFFFFu?0x10u:0u);
}

// ALU dispatch (op 0-7 = ADD/ADC/SUB/SBC/AND/XOR/OR/CP)
void doALU(uint op,uint v){
    if(op==0u)gA=aluAdd(gA,v,0u);
    else if(op==1u)gA=aluAdd(gA,v,fC()?1u:0u);
    else if(op==2u)gA=aluSub(gA,v,0u);
    else if(op==3u)gA=aluSub(gA,v,fC()?1u:0u);
    else if(op==4u)gA=aluAnd(gA,v);
    else if(op==5u)gA=aluXor(gA,v);
    else if(op==6u)gA=aluOr(gA,v);
    else aluCp(gA,v);
}

// ── Rotate / Shift ────────────────────────────────────────────────────────────
uint doRLC(uint v,bool clrZ){
    bool c=(v>>7u)!=0u; uint r=((v<<1u)|(c?1u:0u))&255u;
    setF(clrZ?false:r==0u,false,false,c); return r;
}
uint doRRC(uint v,bool clrZ){
    bool c=(v&1u)!=0u; uint r=(v>>1u)|(c?128u:0u);
    setF(clrZ?false:r==0u,false,false,c); return r;
}
uint doRL(uint v,bool clrZ){
    bool oc=fC(),nc=(v>>7u)!=0u; uint r=((v<<1u)|(oc?1u:0u))&255u;
    setF(clrZ?false:r==0u,false,false,nc); return r;
}
uint doRR(uint v,bool clrZ){
    bool oc=fC(),nc=(v&1u)!=0u; uint r=(v>>1u)|(oc?128u:0u);
    setF(clrZ?false:r==0u,false,false,nc); return r;
}
uint doSLA(uint v){bool c=(v>>7u)!=0u;uint r=(v<<1u)&255u;setF(r==0u,false,false,c);return r;}
uint doSRA(uint v){bool c=(v&1u)!=0u;uint r=(v>>1u)|(v&128u);setF(r==0u,false,false,c);return r;}
uint doSRL(uint v){bool c=(v&1u)!=0u;uint r=v>>1u;setF(r==0u,false,false,c);return r;}
uint doSwap(uint v){uint r=((v&15u)<<4u)|((v>>4u)&15u);setF(r==0u,false,false,false);return r;}

// CB shift dispatch (op 0-7)
uint cbShift(uint op,uint v){
    if(op==0u)return doRLC(v,false); if(op==1u)return doRRC(v,false);
    if(op==2u)return doRL(v,false);  if(op==3u)return doRR(v,false);
    if(op==4u)return doSLA(v);       if(op==5u)return doSRA(v);
    if(op==6u)return doSwap(v);      return doSRL(v);
}

// ── WRAM / HRAM / VRAM pixel coordinate helpers ───────────────────────────────
// WRAM byte offset 'wa' (0..32767) -> pixel
ivec2 wramPx(uint wa){uint pi=wa>>2u;return ivec2(int(pi&255u),int(pi>>8u)+WRAM_ROW0);}
uint  wramCh(uint wa){return wa&3u;}
// HRAM offset 'ho' (0..126) -> pixel
ivec2 hramPx(uint ho){return ivec2(int(ho>>2u),HRAM_ROW);}
uint  hramCh(uint ho){return ho&3u;}
// OAM byte offset 'oo' (0..159) -> pixel
ivec2 oamPx(uint oo){return ivec2(int(oo>>2u)+OAM_X0,0);}
uint  oamCh(uint oo){return oo&3u;}
// VRAM: bank-selected, uses Buffer B (caller provides channel)
ivec2 vramPx(uint addr){
    uint bo=(addr-0x8000u)+(gVBK&1u)*0x2000u;
    uint pi=bo>>2u; return ivec2(int(pi&255u),int(pi>>8u));
}
uint vramCh(uint addr){return addr&3u;}

// ── Write log ─────────────────────────────────────────────────────────────────
// The count pixel's spare pair holds 26 conservative page-coverage bits.
uint writePageBit(uint addr){
    // OAM and HRAM each fit one page; keep them out of the banked-memory hash.
    if(addr<0x10000u) return 1u<<(addr<0xFF80u?24u:25u);
    return 1u<<(((addr>>8u)^(addr>>9u))%24u);
}
uint readCacheSlot(uint addr){return(addr^(addr>>8u))&31u;}
void cacheLogValue(uint addr,uint val){
    uint slot=readCacheSlot(addr);
    gReadCache[slot]=addr|(val<<18u);
    gReadCacheValid|=1u<<slot;
}
void wlog(uint addr,uint val){
    uint entry=addr|(val<<18u);
    if(gWCnt<MAX_WRITES){gWLog[gWCnt]=entry;gWCnt++;}
    // Priority slots (never dropped even when log is full):
    // Slot MAX-1: WRAM[0xCEEA] = VBlank sync flag (unblocks HALT at 0x0333)
    // Slot MAX-2: HRAM[0xFF9D] = VBlank frame counter (drives game state machine)
    //             written by handler first line: INC [0xFF9D] at 0x0183
    else if(addr==0x10EEAu){
        gReadCacheValid&=~(1u<<readCacheSlot(gWLog[MAX_WRITES-1]&0x3FFFFu));
        gWLog[MAX_WRITES-1]=entry;
    }
    else if(addr==0xFF9Du){
        gReadCacheValid&=~(1u<<readCacheSlot(gWLog[MAX_WRITES-2]&0x3FFFFu));
        gWLog[MAX_WRITES-2]=entry;
    }
    else return;
    gWrittenPages|=writePageBit(addr);
    cacheLogValue(addr,val);
}
void vwlog(uint phys_off,uint val){ wlog(VRAM_KEY_BASE+phys_off,val); }

uint keyboardKey(highp sampler2D keyboard,uint code){
    return texelFetch(keyboard,ivec2(int(code),0),0).r>0.5?1u:0u;
}
uint joypadButtons(highp sampler2D keyboard){
    return keyboardKey(keyboard,39u)|(keyboardKey(keyboard,37u)<<1u)|
        (keyboardKey(keyboard,38u)<<2u)|(keyboardKey(keyboard,40u)<<3u)|
        (keyboardKey(keyboard,88u)<<4u)|(keyboardKey(keyboard,90u)<<5u)|
        (keyboardKey(keyboard,16u)<<6u)|(keyboardKey(keyboard,13u)<<7u);
}
void updateJoypad(uint selection){
    uint low=15u;
    if((selection&0x10u)==0u) low&=~gButtons;
    if((selection&0x20u)==0u) low&=~(gButtons>>4u);
    uint next=0xC0u|(selection&0x30u)|(low&15u);
    if((gJoyp&~next&15u)!=0u) gIF|=0x10u;
    gJoyp=next;
}

// ── IO register read/write (uses global CPU state) ────────────────────────────
uint readIO(uint addr){
    if(addr==0xFF00u) return gJoyp;
    if(addr==0xFF01u) return 0xFFu; // SB serial
    if(addr==0xFF02u) return 0x7Eu; // SC
    if(addr==0xFF04u) return gDIV>>8u; // DIV
    if(addr==0xFF05u) return gTIMA;
    if(addr==0xFF06u) return gTMA;
    if(addr==0xFF07u) return gTAC|0xF8u;
    if(addr==0xFF0Fu) return gIF|0xE0u;
    // APU stub
    if(addr>=0xFF10u&&addr<=0xFF3Fu) return 0xFFu;
    if(addr==0xFF40u) return gLCDC;
    if(addr==0xFF41u) return (gSTAT&0xFCu)|(gMode&3u)|((gLY==gLYC)?0x04u:0u);
    if(addr==0xFF42u) return gSCY;
    if(addr==0xFF43u) return gSCX;
    if(addr==0xFF44u) return gLY;
    if(addr==0xFF45u) return gLYC;
    if(addr==0xFF46u) return gDMAsrc;
    if(addr==0xFF47u) return gBGP;
    if(addr==0xFF48u) return gOBP0;
    if(addr==0xFF49u) return gOBP1;
    if(addr==0xFF4Au) return gWY;
    if(addr==0xFF4Bu) return gWX;
    if(addr==0xFF4Du) return 0xFEu; // KEY1 (speed, stub=single speed)
    if(addr==0xFF4Fu) return 0xFEu|(gVBK&1u); // VBK
    if(addr==0xFF68u) return gBCPS;
    if(addr==0xFF6Au) return gOCPS;
    if(addr==0xFF70u) return gSVBK|0xF8u; // SVBK
    return 0xFFu;
}

// CGB palette RAM access (uses iChannel1 = Buffer A prev frame in Buffer A pass)
// We use a separate palette write log to handle within-frame palette updates.
#define MAX_PALWRITES 128
int  gPWCnt;
uint gPWIdx[MAX_PALWRITES]; // palette byte index (0-63=BG, 64-127=OBJ)
uint gPWVal[MAX_PALWRITES];
void palwlog(uint idx,uint val){
    if(gPWCnt<MAX_PALWRITES){gPWIdx[gPWCnt]=idx;gPWVal[gPWCnt]=val;gPWCnt++;}
}

void writeIO(uint addr,uint val){
    if(addr==0xFF00u) updateJoypad(val);
    else if(addr==0xFF04u){gDIV=0u;}    // DIV reset
    else if(addr==0xFF05u){
        gTOF=0u; gTOFC=0u; gTIMA=val;   // TIMA write (cancel overflow if pending)
    }
    else if(addr==0xFF06u) gTMA=val;
    else if(addr==0xFF07u){
        bool wasEn=(gTAC&4u)!=0u; uint oldMask=0u;
        if((gTAC&3u)==0u)oldMask=512u; else if((gTAC&3u)==1u)oldMask=8u;
        else if((gTAC&3u)==2u)oldMask=32u; else oldMask=128u;
        gTAC=val&7u;
        bool nowEn=(gTAC&4u)!=0u; uint newMask=0u;
        if((gTAC&3u)==0u)newMask=512u; else if((gTAC&3u)==1u)newMask=8u;
        else if((gTAC&3u)==2u)newMask=32u; else newMask=128u;
        bool oldBit=wasEn&&(gDIV&oldMask)!=0u;
        bool newBit=nowEn&&(gDIV&newMask)!=0u;
        if(oldBit&&!newBit) gTIMA=(gTIMA+1u)&255u; // falling edge glitch
    }
    else if(addr==0xFF0Fu) gIF=val&0x1Fu;
    // APU stub: ignore
    else if(addr==0xFF40u){
        bool wasOn=(gLCDC&0x80u)!=0u;
        gLCDC=val;
        if(wasOn&&(gLCDC&0x80u)==0u){gLY=0u;gDot=0u;gMode=0u;}
        else if(!wasOn&&(gLCDC&0x80u)!=0u){gLY=0u;gDot=0u;gMode=2u;}
    }
    else if(addr==0xFF41u) gSTAT=(gSTAT&7u)|(val&0xF8u);
    else if(addr==0xFF42u) gSCY=val;
    else if(addr==0xFF43u) gSCX=val;
    else if(addr==0xFF45u) gLYC=val;
    else if(addr==0xFF46u){gDMAsrc=val;gDMAact=1u;gDMArem=160u;gDMAcyc=0u;}
    else if(addr==0xFF47u) gBGP=val;
    else if(addr==0xFF48u) gOBP0=val;
    else if(addr==0xFF49u) gOBP1=val;
    else if(addr==0xFF4Au) gWY=val;
    else if(addr==0xFF4Bu) gWX=val;
    else if(addr==0xFF4Fu) gVBK=val&1u;
    // HDMA source address (0xFF51=hi, 0xFF52=lo with lower nibble masked)
    else if(addr==0xFF51u) gHDMAsrc=(gHDMAsrc&0x00FFu)|((val&0xFFu)<<8u);
    else if(addr==0xFF52u) gHDMAsrc=(gHDMAsrc&0xFF00u)|(val&0xF0u);
    // HDMA dest address (0xFF53=hi masked to VRAM, 0xFF54=lo with lower nibble masked)
    else if(addr==0xFF53u) gHDMAdst=0x8000u|((uint(val)&0x1Fu)<<8u)|(gHDMAdst&0xF0u);
    else if(addr==0xFF54u) gHDMAdst=(gHDMAdst&0xFF00u)|(val&0xF0u);
    else if(addr==0xFF55u){
        // Record pending HDMA; actual ROM copy happens in buf_a.glsl (needs iChannel0)
        gHDMAlen=((uint(val)&0x7Fu)+1u)*16u;
    }
    else if(addr==0xFF68u) gBCPS=val;
    else if(addr==0xFF69u){
        // BCPD write: write to BG palette RAM
        uint idx=gBCPS&0x3Fu;
        palwlog(idx,val);
        if((gBCPS&0x80u)!=0u) gBCPS=((gBCPS+1u)&0x3Fu)|0x80u;
    }
    else if(addr==0xFF6Au) gOCPS=val;
    else if(addr==0xFF6Bu){
        // OCPD write: write to OBJ palette RAM
        uint idx=(gOCPS&0x3Fu)+64u;
        palwlog(idx,val);
        if((gOCPS&0x80u)!=0u) gOCPS=((gOCPS+1u)&0x3Fu)|0x80u;
    }
    else if(addr==0xFF70u) gSVBK=max(1u,val&7u);
}

// ── Bus read (forward decl; body uses iChannel0/1/2 specific to each pass) ───
// Implemented differently per pass; declared here as prototype only.
// Each pass defines: uint busRead(uint addr)  void busWrite(uint addr,uint val)

// ── Timer step ────────────────────────────────────────────────────────────────
void timerTick(){
    // DIV always advances every T-cycle, even during timer overflow delay
    uint oldDIV=gDIV;
    gDIV=(gDIV+1u)&0xFFFFu;
    // Overflow delay: 4 cycles after TIMA overflows, reload from TMA and fire IRQ
    if(gTOF!=0u){
        gTOFC++;
        if(gTOFC>=4u){
            gTIMA=gTMA; gIF|=4u; // Timer interrupt bit 2
            gTOF=0u; gTOFC=0u;
        }
        return;
    }
    if((gTAC&4u)!=0u){
        // Select bit from DIV counter based on TAC frequency
        uint bit;
        uint f=gTAC&3u;
        if(f==0u)bit=512u; else if(f==1u)bit=8u; else if(f==2u)bit=32u; else bit=128u;
        // TIMA increments on falling edge of selected DIV bit
        if((oldDIV&bit)!=0u&&(gDIV&bit)==0u){
            gTIMA=(gTIMA+1u)&255u;
            if(gTIMA==0u){gTOF=1u;gTOFC=0u;} // overflow
        }
    }
}
uint timerPeriod(){
    uint frequency=gTAC&3u;
    return frequency==0u?1024u:frequency==1u?16u:frequency==2u?64u:256u;
}
void stepTimer(uint cyc){
    uint period=timerPeriod();
    if(gTOF==0u&&((gTAC&4u)==0u||cyc<period-(gDIV&(period-1u)))){
        gDIV=(gDIV+cyc)&0xFFFFu;
        return;
    }
    while(cyc>0u){
        if(gTOF!=0u){
            // The reload cycle suppresses a simultaneous falling edge.
            uint delay=gTOFC<4u?4u-gTOFC:1u;
            uint advance=min(cyc,delay);
            gDIV=(gDIV+advance)&0xFFFFu;
            gTOFC+=advance;
            cyc-=advance;
            if(gTOFC>=4u){
                gTIMA=gTMA;gIF|=4u;gTOF=0u;gTOFC=0u;
            }
            continue;
        }
        if((gTAC&4u)==0u){
            gDIV=(gDIV+cyc)&0xFFFFu;
            return;
        }
        uint nextEdge=period-(gDIV&(period-1u));
        uint advance=min(cyc,nextEdge);
        gDIV=(gDIV+advance)&0xFFFFu;
        cyc-=advance;
        if(advance==nextEdge){
            gTIMA=(gTIMA+1u)&255u;
            if(gTIMA==0u){gTOF=1u;gTOFC=0u;}
        }
    }
}

// ── OAM DMA step ─────────────────────────────────────────────────────────────
// busRead is defined per-pass, so DMA body is in each pass
// Here we just declare the signature; DMA is stepped in each pass's runCPU
// (see stepDMA in buf_a.glsl)

// ── PPU mode step (simplified: tracks LY/dot/mode, fires VBlank IRQ) ─────────
void stepPPU(uint cyc){
    if((gLCDC&0x80u)==0u) return;
    gDot+=cyc;
    // LY advance loop
    for(int lc=0;lc<200&&gDot>=456u;lc++){
        gDot-=456u;
        if((gLCDC&0x20u)!=0u && gLY>=gWY && gWX<=166u) {
            gWinLine++;
        }
        gLY=(gLY+1u)%154u;
        if(gLY==144u){
            gIF|=1u; // VBlank IRQ
            if((gSTAT&0x10u)!=0u) gIF|=2u; // STAT VBlank interrupt
            // Increment frame counter
            gFLo=(gFLo+1u)&255u;
            if(gFLo==0u) gFHi=(gFHi+1u)&255u;
            gWinTrig=0u; gWinLine=0u; // reset window line counter
        }
        // LYC=LY interrupt
        if(gLY==gLYC&&(gSTAT&0x40u)!=0u) gIF|=2u;
    }
    // Update mode based on dot+LY
    if(gLY>=144u){
        gMode=1u;
    } else if(gDot<80u){
        uint prevMode=gMode;
        gMode=2u;
        if(prevMode!=2u&&(gSTAT&0x20u)!=0u) gIF|=2u; // OAMScan STAT
    } else if(gDot<252u){
        gMode=3u;
    } else {
        uint prevMode=gMode;
        gMode=0u;
        if(prevMode!=0u&&(gSTAT&0x08u)!=0u) gIF|=2u; // HBlank STAT
    }
    // Update STAT bits (mode bits)
    gSTAT=(gSTAT&0xFCu)|(gMode&3u);
    if(gLY==gLYC) gSTAT|=4u; else gSTAT&=~4u;
    // The PPU samples these registers while drawing the line (mode 3)
    if(gMode==3u && int(gLY)==gCapLine){
        gCapValid=true;
        gCapLCDC=gLCDC; gCapSCX=gSCX; gCapSCY=gSCY;
        gCapWX=gWX; gCapWY=gWY; gCapWin=gWinLine;
    }
}

// ── Interrupt dispatch ────────────────────────────────────────────────────────
// Forward declared; body in buf_a.glsl (requires busWrite for stack)
// Returns T-cycles consumed (20)

// ── Fetch helpers ─────────────────────────────────────────────────────────────
// busRead must be defined before these are called
// We use macros to allow per-pass definition; actual fetch is in buf_a.glsl

// ── CB opcode executor (parametric) ──────────────────────────────────────────
// Called from executeOp after 0xCB prefix consumed
// Returns T-cycles
uint execCB(uint cb,uint br){
    uint reg=cb&7u;
    uint op=cb>>3u;
    uint val=(reg==6u)?br:getR8r(reg);
    uint cyc=(reg==6u)?16u:8u;
    if(op<8u){
        uint res=cbShift(op,val);
        if(reg==6u) return cyc; // caller writes result via busWrite
        setR8r(reg,res); return cyc;
    }
    if(op<16u){
        // BIT n,r
        uint n=op-8u;
        bool z=(val&(1u<<n))==0u;
        gF=(z?0x80u:0u)|0x20u|(gF&0x10u);
        return(reg==6u)?12u:8u;
    }
    if(op<24u){
        uint res=val&~(1u<<(op-16u)); // RES
        if(reg==6u) return cyc; // caller writes
        setR8r(reg,res); return cyc;
    }
    {
        uint res=val|(1u<<(op-24u)); // SET
        if(reg==6u) return cyc;
        setR8r(reg,res); return cyc;
    }
}
// Helper: get CB result for (HL) case
uint cbResult(uint cb,uint val){
    uint op=cb>>3u;
    if(op<8u)return cbShift(op,val);
    if(op<16u)return val; // BIT doesn't write
    if(op<24u)return val&~(1u<<(op-16u));
    return val|(1u<<(op-24u));
}

// ── Condition code helper ─────────────────────────────────────────────────────
bool checkCC(uint cc){
    if(cc==0u)return !fZ(); if(cc==1u)return fZ();
    if(cc==2u)return !fC(); return fC();
}

// ── DAA ───────────────────────────────────────────────────────────────────────
void daa(){
    uint a=gA; bool n=fN(),h=fH(),c=fC(); bool nc=c;
    if(!n){
        if(h||(a&15u)>9u) a+=6u;
        if(c||a>0x9Fu){a+=0x60u;nc=true;}
    } else {
        if(h) a=(a-6u)&255u;
        if(c) a=(a-0x60u)&255u;
    }
    gA=a&255u;
    gF=(gA==0u?0x80u:0u)|(n?0x40u:0u)|(nc?0x10u:0u);
}
