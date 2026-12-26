// ============================================================
// Buffer A -- CPU + WRAM + HRAM + OAM + CGB Palettes
//   iChannel0 = ROM PNG (1024 pixels wide, four bytes per pixel)
//   iChannel1 = Buffer A (self, previous frame)
//   iChannel2 = Buffer B (VRAM, previous frame)
//   iChannel3 = ShaderToy Keyboard
// ============================================================

// 15000 CPU cycles per emulation step. VBlank handlers may span multiple steps.
#define CPU_CYCLES_PER_FRAME 15000

// Check the current and previous write logs; return 0xFFFF if not found.
uint wlogReadUncached(uint addr){
    uint pageBit=writePageBit(addr);
    if((gWrittenPages&pageBit)!=0u){
        for(int i=gWCnt-1;i>=0;i--){
            uint entry=gWLog[i];
            if((entry&0x3FFFFu)==addr) return entry>>18u;
        }
    }
    if(iFrame==0) return 0xFFFFu;
    if(!gPreviousWritesLoaded){
        vec4 countPixel=texelFetch(iChannel1,ivec2(MAX_WRITES,VWLOG_ROW),0);
        gPreviousWrittenPages=unpackWrite(countPixel.ba);
        gPreviousWriteCount=int(countPixel.r*255.0+0.5)|(int(countPixel.g*255.0+0.5)<<8);
        gPreviousWritesLoaded=true;
    }
    if((gPreviousWrittenPages&pageBit)==0u) return 0xFFFFu;
    for(int i=gPreviousWriteCount-1;i>=0;i--){
        uvec2 entry=readWrite(iChannel1,i);
        if(entry.x==addr) return entry.y;
    }
    return 0xFFFFu;
}
uint wlogRead(uint addr){
    uint slot=readCacheSlot(addr);
    if((gReadCacheValid&(1u<<slot))!=0u){
        uint entry=gReadCache[slot];
        if((entry&0x3FFFFu)==addr){
            uint value=entry>>18u;
            return value==256u?0xFFFFu:value;
        }
    }
    uint value=wlogReadUncached(addr);
    // Cache misses as well: both backing textures are immutable during a slice.
    cacheLogValue(addr,value==0xFFFFu?256u:value);
    return value;
}
uint vwlogRead(uint phys_off){ return wlogRead(VRAM_KEY_BASE+phys_off); }

void applyPreviousWrites(uint baseAddr, inout vec4 pixel){
    if(iFrame==0) return;
    vec4 countPixel=texelFetch(iChannel1,ivec2(MAX_WRITES,VWLOG_ROW),0);
    if((unpackWrite(countPixel.ba)&writePageBit(baseAddr))==0u) return;
    int count=int(countPixel.r*255.0+0.5)|(int(countPixel.g*255.0+0.5)<<8);
    for(int i=0;i<count;i++){
        uvec2 entry=readWrite(iChannel1,i);
        uint addr=entry.x;
        if(addr>=baseAddr&&addr<baseAddr+4u){
            pixel[int(addr-baseAddr)]=float(entry.y)/255.0;
        }
    }
}

// ── ROM read (iChannel0 = RGBA, four ROM bytes per pixel) ──────────────────
// Pixel (x,y): ROM bytes [(y*1024+x)*4 .. +3] (up to a 2MB cartridge).
uint romRead(uint addr){
    addr&=0x1FFFFFu;
    uint pi=addr>>2u;
    ivec2 uv=ivec2(int(pi&1023u),int(pi>>10u));
    return byt(texelFetch(iChannel0,uv,0),addr&3u);
}

// ── Bus read ──────────────────────────────────────────────────────────────────
uint busRead(uint addr){
    addr&=0xFFFFu;
    // ROM bank 0
    if(addr<=0x3FFFu) return romRead(addr);
    // ROM bank N (MBC3: rom_bank 1-127, effective addr bits 13:0 from addr)
    if(addr<=0x7FFFu) return romRead((gRomBank<<14u)|(addr&0x3FFFu));
    // VRAM: look up by absolute bank-adjusted offset (bank baked in at write time)
    if(addr<=0x9FFFu){
        uint voff=(addr-0x8000u)+(gVBK&1u)*0x2000u;
        uint r=vwlogRead(voff); if(r!=0xFFFFu) return r;
        ivec2 vc=ivec2(int((voff>>2u)&255u),int(voff>>10u));
        return byt(texelFetch(iChannel2,vc,0),voff&3u);
    }
    // Cart RAM stub (0xA000-0xBFFF)
    if(addr<=0xBFFFu) return 0xFFu;
    // WRAM bank 0: check write log (same-frame read-after-write correctness)
    if(addr<=0xCFFFu){
        uint wa=addr-0xC000u;
        uint r=wlogRead(0x10000u+wa); if(r!=0xFFFFu) return r;
        return byt(texelFetch(iChannel1,wramPx(wa),0),wramCh(wa));
    }
    // WRAM bank N (1-7 via SVBK)
    if(addr<=0xDFFFu){
        uint bank=max(1u,gSVBK&7u);
        uint wa=(addr-0xD000u)+bank*0x1000u;
        uint r=wlogRead(0x10000u+wa); if(r!=0xFFFFu) return r;
        return byt(texelFetch(iChannel1,wramPx(wa),0),wramCh(wa));
    }
    // Echo RAM -> WRAM
    if(addr<=0xFDFFu){
        uint ea=addr-0x2000u;
        uint wa=ea-0xC000u;
        if(ea>=0xD000u){uint bank=max(1u,gSVBK&7u);wa=(ea-0xD000u)+bank*0x1000u;}
        uint r=wlogRead(0x10000u+wa); if(r!=0xFFFFu) return r;
        return byt(texelFetch(iChannel1,wramPx(wa),0),wramCh(wa));
    }
    // OAM
    if(addr<=0xFE9Fu){
        uint r=wlogRead(addr); if(r!=0xFFFFu) return r;
        uint oo=addr-0xFE00u;
        return byt(texelFetch(iChannel1,oamPx(oo),0),oamCh(oo));
    }
    // Unusable
    if(addr<=0xFEFFu) return 0xFFu;
    // IO
    if(addr<=0xFF7Fu) return readIO(addr);
    // HRAM
    if(addr<=0xFFFEu){
        uint r=wlogRead(addr); if(r!=0xFFFFu) return r;
        uint ho=addr-0xFF80u;
        return byt(texelFetch(iChannel1,hramPx(ho),0),hramCh(ho));
    }
    return gIE; // 0xFFFF
}

// ── Bus write ─────────────────────────────────────────────────────────────────
void busWrite(uint addr,uint val){
    addr&=0xFFFFu; val&=255u;
    // ROM/MBC control
    if(addr<=0x7FFFu){
        if(addr<=0x1FFFu) gRamEn=((val&0xFu)==0xAu)?1u:0u;
        else if(addr<=0x3FFFu){gRomBank=val&0x7Fu;if(gRomBank==0u)gRomBank=1u;}
        else if(addr<=0x5FFFu) gRamBank=val;
        // 0x6000-0x7FFF: RTC latch (stub, ignore)
        return;
    }
    // VRAM: bake the current VBK into the stored offset so Buffer B
    // doesn't need to re-apply VBK (fixes VBK-change-mid-frame corruption)
    if(addr<=0x9FFFu){vwlog((addr-0x8000u)+(gVBK&1u)*0x2000u,val);return;}
    // Cart RAM (stub)
    if(addr<=0xBFFFu) return;
    // WRAM: encode absolute_wa in 0x10000+ space so the pixel lookup
    // uses the bank that was active AT TIME OF WRITE, not at frame end
    if(addr<=0xCFFFu){wlog(0x10000u+(addr-0xC000u),val);return;}
    if(addr<=0xDFFFu){wlog(0x10000u+(addr-0xD000u)+max(1u,gSVBK&7u)*0x1000u,val);return;}
    // Echo (same encoding)
    if(addr>=0xE000u&&addr<=0xFDFFu){
        uint ea=addr-0x2000u;
        if(ea<0xD000u) wlog(0x10000u+(ea-0xC000u),val);
        else wlog(0x10000u+(ea-0xD000u)+max(1u,gSVBK&7u)*0x1000u,val);
        return;
    }
    // OAM (blocked during DMA)
    if(addr<=0xFE9Fu){if(gDMAact==0u)wlog(addr,val);return;}
    if(addr<=0xFEFFu) return; // unusable
    // IO
    if(addr<=0xFF7Fu){writeIO(addr,val);return;}
    // HRAM
    if(addr<=0xFFFEu){wlog(addr,val);return;}
    // IE
    gIE=val;
}

// ── Stack ─────────────────────────────────────────────────────────────────────
void push16(uint v){
    gSP=(gSP-2u)&0xFFFFu;
    busWrite(gSP,v&255u); busWrite(gSP+1u,v>>8u);
}
uint pop16(){
    uint lo=busRead(gSP),hi=busRead(gSP+1u);
    gSP=(gSP+2u)&0xFFFFu; return(hi<<8u)|lo;
}

// ── Fetch ─────────────────────────────────────────────────────────────────────
uint f8() {uint v=busRead(gPC);gPC=(gPC+1u)&0xFFFFu;return v;}
uint f16(){uint lo=f8(),hi=f8();return(hi<<8u)|lo;}

// ── ADD SP, e8 / LD HL, SP+e8 flag helper ────────────────────────────────────
// Flags: Z=0, N=0, H=carry from bit3, C=carry from bit7 (unsigned 8-bit add)
void spOffsetFlags(uint sp, uint ue){ // ue = e8 as unsigned
    bool h=((sp&15u)+(ue&15u))>15u;
    bool c=((sp&255u)+ue)>255u;
    setF(false,false,h,c);
}

// ── OAM DMA step (called from runCPU) ────────────────────────────────────────
void stepDMA(uint cyc){
    if(gDMAact==0u) return;
    gDMAcyc+=cyc;
    for(;gDMAcyc>=4u&&gDMArem>0u;gDMAcyc-=4u,gDMArem--){
        uint srcAddr=(gDMAsrc<<8u)+(160u-gDMArem);
        uint dstAddr=0xFE00u+(160u-gDMArem);
        uint v=busRead(srcAddr);
        wlog(dstAddr,v); // write to OAM via write log
    }
    if(gDMArem==0u) gDMAact=0u;
}

// ── Interrupt dispatch ────────────────────────────────────────────────────────
// Returns cycles consumed (20)
uint dispatchIRQ(){
    gIME=0u; gHalt=0u;
    // Find highest priority pending interrupt (bit 0 = highest)
    uint pending=gIF&gIE&0x1Fu;
    uint bit=0u;
    if((pending&1u)!=0u)bit=0u;
    else if((pending&2u)!=0u)bit=1u;
    else if((pending&4u)!=0u)bit=2u;
    else if((pending&8u)!=0u)bit=3u;
    else bit=4u;
    gIF&=~(1u<<bit); // acknowledge
    push16(gPC);
    gPC=0x0040u+(bit<<3u); // vector: 0x40, 0x48, 0x50, 0x58, 0x60
    return 20u;
}

// ── Main opcode executor ──────────────────────────────────────────────────────
// Returns T-cycles consumed
uint executeOp(uint op){
    // Handle large blocks first with patterns to save code space
    // 0x40-0x7F: LD r,r' (except 0x76=HALT)
    if(op>=0x40u&&op<=0x7Fu){
        if(op==0x76u){
            // Halt bug: IME=0 with pending interrupt -> skip halt, duplicate next fetch
            if(gIME==0u&&(gIF&gIE&0x1Fu)!=0u) gHaltBug=1u;
            else gHalt=1u;
            return 4u;
        }
        uint dst=(op>>3u)&7u,src=op&7u;
        uint val=(src==6u)?busRead(HL()):getR8r(src);
        if(dst==6u) busWrite(HL(),val); else setR8r(dst,val);
        return(src==6u||dst==6u)?8u:4u;
    }
    // 0x80-0xBF: ALU A,r
    if(op>=0x80u&&op<=0xBFu){
        uint r=op&7u;
        uint val=(r==6u)?busRead(HL()):getR8r(r);
        doALU((op>>3u)&7u,val);
        return(r==6u)?8u:4u;
    }
    // Conditional branches (JR cc, JP cc, CALL cc, RET cc)
    // JR cc: 0x20,0x28,0x30,0x38  -> (op&0xE7)==0x20
    if((op&0xE7u)==0x20u){
        int e=int(f8()); if(e>=128)e-=256;
        bool tk=checkCC((op>>3u)&3u);
        if(tk){gPC=uint(int(gPC)+e)&0xFFFFu;return 12u;} return 8u;
    }
    // JP cc: 0xC2,0xCA,0xD2,0xDA -> (op&0xE7)==0xC2
    if((op&0xE7u)==0xC2u){
        uint a16=f16(); bool tk=checkCC((op>>3u)&3u);
        if(tk){gPC=a16;return 16u;} return 12u;
    }
    // CALL cc: 0xC4,0xCC,0xD4,0xDC -> (op&0xE7)==0xC4
    if((op&0xE7u)==0xC4u){
        uint a16=f16(); bool tk=checkCC((op>>3u)&3u);
        if(tk){push16(gPC);gPC=a16;return 24u;} return 12u;
    }
    // RET cc: 0xC0,0xC8,0xD0,0xD8 -> (op&0xE7)==0xC0
    if((op&0xE7u)==0xC0u){
        bool tk=checkCC((op>>3u)&3u);
        if(tk){gPC=pop16();return 20u;} return 8u;
    }
    // LD rp,d16: 0x01,0x11,0x21,0x31 -> (op&0xCF)==0x01
    if((op&0xCFu)==0x01u){setRPsp((op>>4u)&3u,f16());return 12u;}
    // INC rp: 0x03,0x13,0x23,0x33
    if((op&0xCFu)==0x03u){setRPsp((op>>4u)&3u,(getRPsp((op>>4u)&3u)+1u)&0xFFFFu);return 8u;}
    // DEC rp: 0x0B,0x1B,0x2B,0x3B
    if((op&0xCFu)==0x0Bu){setRPsp((op>>4u)&3u,(getRPsp((op>>4u)&3u)-1u)&0xFFFFu);return 8u;}
    // ADD HL,rp: 0x09,0x19,0x29,0x39
    if((op&0xCFu)==0x09u){aluAddHL(getRPsp((op>>4u)&3u));return 8u;}
    // PUSH rp: 0xC5,0xD5,0xE5,0xF5
    if((op&0xCFu)==0xC5u){push16(getRPaf((op>>4u)&3u));return 16u;}
    // POP rp: 0xC1,0xD1,0xE1,0xF1
    if((op&0xCFu)==0xC1u){setRPaf((op>>4u)&3u,pop16());return 12u;}
    // INC r (0x04,0x14,0x24,0x34): bit pattern (op&0xC7)==0x04
    if((op&0xC7u)==0x04u){
        uint r=(op>>3u)&7u;
        if(r==6u){busWrite(HL(),aluInc(busRead(HL())));return 12u;}
        setR8r(r,aluInc(getR8r(r)));return 4u;
    }
    // DEC r (0x05,0x15,0x25,0x35): (op&0xC7)==0x05
    if((op&0xC7u)==0x05u){
        uint r=(op>>3u)&7u;
        if(r==6u){busWrite(HL(),aluDec(busRead(HL())));return 12u;}
        setR8r(r,aluDec(getR8r(r)));return 4u;
    }
    // LD r,d8 (0x06,0x16,0x26,0x36): (op&0xC7)==0x06
    if((op&0xC7u)==0x06u){
        uint r=(op>>3u)&7u,v=f8();
        if(r==6u){busWrite(HL(),v);return 12u;}
        setR8r(r,v);return 8u;
    }
    // ALU A,d8 (0xC6,0xCE,0xD6,0xDE,0xE6,0xEE,0xF6,0xFE): (op&0xC7)==0xC6
    if((op&0xC7u)==0xC6u){doALU((op>>3u)&7u,f8());return 8u;}
    // RST n (0xC7,0xCF,...0xFF): (op&0xC7)==0xC7
    if((op&0xC7u)==0xC7u){push16(gPC);gPC=op&0x38u;return 16u;}

    // Explicit cases
    switch(op){
    case 0x00u: return 4u; // NOP
    case 0x02u: busWrite(BC(),gA);return 8u;
    case 0x07u: gA=doRLC(gA,true);return 4u; // RLCA
    case 0x08u: {uint a=f16();busWrite(a,gSP&255u);busWrite(a+1u,gSP>>8u);return 20u;}
    case 0x0Au: gA=busRead(BC());return 8u;
    case 0x0Fu: gA=doRRC(gA,true);return 4u; // RRCA
    case 0x10u: f8(); return 4u; // STOP (skip operand)
    case 0x12u: busWrite(DE(),gA);return 8u;
    case 0x17u: gA=doRL(gA,true);return 4u;  // RLA
    case 0x18u: {int e=int(f8());if(e>=128)e-=256;gPC=uint(int(gPC)+e)&0xFFFFu;return 12u;}
    case 0x1Au: gA=busRead(DE());return 8u;
    case 0x1Fu: gA=doRR(gA,true);return 4u;  // RRA
    case 0x22u: {uint hl=HL();busWrite(hl,gA);setHL((hl+1u)&0xFFFFu);return 8u;} // LD (HL+),A
    case 0x27u: daa();return 4u;
    case 0x2Au: {uint hl=HL();gA=busRead(hl);setHL((hl+1u)&0xFFFFu);return 8u;} // LD A,(HL+)
    case 0x2Fu: gA=~gA&255u;gF|=0x60u;return 4u; // CPL (set N and H)
    case 0x32u: {uint hl=HL();busWrite(hl,gA);setHL((hl-1u)&0xFFFFu);return 8u;} // LD (HL-),A
    case 0x37u: gF=(gF&0x80u)|0x10u;return 4u; // SCF
    case 0x3Au: {uint hl=HL();gA=busRead(hl);setHL((hl-1u)&0xFFFFu);return 8u;} // LD A,(HL-)
    case 0x3Fu: gF=(gF&0x80u)|(fC()?0u:0x10u);return 4u; // CCF
    case 0xC3u: gPC=f16();return 16u; // JP a16
    case 0xC9u: gPC=pop16();return 16u; // RET
    case 0xCBu: {
        // CB prefix: fetch next byte, execute CB opcode
        uint cb=f8();
        uint r=cb&7u;
        uint op2=cb>>3u;
        if(r==6u){
            uint hl=HL();
            uint val=busRead(hl);
            if(op2<8u){uint res=cbShift(op2,val);busWrite(hl,res);return 16u;}
            if(op2<16u){// BIT
                uint n=op2-8u; bool z=(val&(1u<<n))==0u;
                gF=(z?0x80u:0u)|0x20u|(gF&0x10u);return 12u;
            }
            if(op2<24u){busWrite(hl,val&~(1u<<(op2-16u)));return 16u;} // RES
            busWrite(hl,val|(1u<<(op2-24u)));return 16u; // SET
        } else {
            uint val=getR8r(r);
            if(op2<8u){setR8r(r,cbShift(op2,val));return 8u;}
            if(op2<16u){uint n=op2-8u;bool z=(val&(1u<<n))==0u;gF=(z?0x80u:0u)|0x20u|(gF&0x10u);return 8u;}
            if(op2<24u){setR8r(r,val&~(1u<<(op2-16u)));return 8u;}
            setR8r(r,val|(1u<<(op2-24u)));return 8u;
        }
    }
    case 0xCDu: {uint a=f16();push16(gPC);gPC=a;return 24u;} // CALL a16
    case 0xD9u: gPC=pop16();gIME=1u;return 16u; // RETI
    case 0xE0u: busWrite(0xFF00u+f8(),gA);return 12u;   // LDH (n),A
    case 0xE2u: busWrite(0xFF00u+gC,gA);return 8u;      // LD (C),A
    case 0xE8u: {
        uint ue=f8(); spOffsetFlags(gSP,ue);
        gSP=uint(int(gSP)+int(ue>=128u?ue-256u:ue))&0xFFFFu;
        return 16u;
    }
    case 0xE9u: gPC=HL();return 4u; // JP (HL)
    case 0xEAu: busWrite(f16(),gA);return 16u;          // LD (a16),A
    case 0xF0u: gA=busRead(0xFF00u+f8());return 12u;    // LDH A,(n)
    case 0xF2u: gA=busRead(0xFF00u+gC);return 8u;       // LD A,(C)
    case 0xF3u: gIME=0u;gEI=0u;return 4u;               // DI
    case 0xF8u: {
        uint ue=f8(); spOffsetFlags(gSP,ue);
        setHL(uint(int(gSP)+int(ue>=128u?ue-256u:ue))&0xFFFFu);
        return 12u;
    }
    case 0xF9u: gSP=HL();return 8u;                     // LD SP,HL
    case 0xFAu: gA=busRead(f16());return 16u;           // LD A,(a16)
    case 0xFBu: gEI=1u;return 4u;                       // EI
    // Undocumented / illegal -> treat as NOP
    default: return 4u;
    }
}

// ── CPU execution loop ────────────────────────────────────────────────────────
void runCPU(int totalCyc){
    gReadCacheValid=0u;
    gWrittenPages=0u;
    gPreviousWritesLoaded=false;
    for(int iter=0;iter<CPU_CYCLES_PER_FRAME*4&&totalCyc>0;iter++){
        // An instruction can write two bytes and advance OAM DMA by six.
        // End the slice before either can overflow the materialization journal.
        if(gWCnt>MAX_WRITES-8) break;
        uint cyc;
        // Interrupt check
        if(gIME!=0u&&(gIF&gIE&0x1Fu)!=0u){
            cyc=dispatchIRQ(); // 20 cycles
        } else if(gHalt!=0u){
            if((gIF&gIE&0x1Fu)!=0u) gHalt=0u;
            cyc=4u;
            // HALT cannot change memory here. Stop at the first hardware event,
            // on the same four-cycle boundary as repeated idle iterations.
            if(gHalt!=0u&&gDMAact==0u&&gHDMAlen==0u&&gTOF==0u&&
               (gCapLine!=int(gLY)||gMode!=3u)){
                cyc=uint((totalCyc+3)/4)*4u;
                if((gLCDC&0x80u)!=0u){
                    uint boundary=gDot<80u?80u:gDot<252u?252u:456u;
                    cyc=min(cyc,((boundary-gDot+3u)/4u)*4u);
                }
                if((gTAC&4u)!=0u){
                    uint period=timerPeriod();
                    uint nextEdge=period-(gDIV&(period-1u));
                    cyc=min(cyc,((nextEdge+3u)/4u)*4u);
                }
            }
        } else {
            // EI delay: enable IME AFTER this instruction
            bool eiThisInstr=(gEI!=0u);
            if(gEI!=0u){gEI=0u;} // clear ei_pending before executing
            // Fetch + execute
            uint op;
            if(gHaltBug!=0u){
                op=busRead(gPC); // don't advance PC (halt bug)
                gHaltBug=0u;
            } else {
                op=f8();
            }
            cyc=executeOp(op);
            if(eiThisInstr) gIME=1u; // EI takes effect after the instruction that follows EI
        }
        // Execute pending HDMA (triggered by writeIO 0xFF55); copy ROM->VRAM
        // Spread across frames if transfer > MAX_WRITES: advance pointer by
        // actual bytes written, leave remainder for next frame(s).
        if(gHDMAlen>0u){
            int dmaWrites=gDMAact!=0u?int(min(gDMArem,(gDMAcyc+cyc)/4u)):0;
            int avail=MAX_WRITES-gWCnt-dmaWrites;
            if(avail>0){
                uint xfer=(gHDMAlen<uint(avail))?gHDMAlen:uint(avail);
                for(uint b=0u;b<xfer;b++){
                    uint sa=(gHDMAsrc+b)&0xFFFFu;
                    uint da=(gHDMAdst+b)&0xFFFFu;
                    uint bv=busRead(sa);
                    uint voff=(da-0x8000u)+(gVBK&1u)*0x2000u;
                    vwlog(voff,bv); // calls wlog(VRAM_KEY_BASE+voff,bv)
                }
                gHDMAsrc=(gHDMAsrc+xfer)&0xFFFFu;
                gHDMAdst=0x8000u|((gHDMAdst+xfer)&0x1FFFu);
                gHDMAlen-=xfer;
            }
        }
        stepTimer(cyc);
        stepPPU(cyc);
        stepDMA(cyc);
        totalCyc-=int(cyc);
    }
}

// ── State load from iChannel1 ─────────────────────────────────────────────────
void loadState(){
    vec4 t;
    // Post-boot initial state (iFrame==0)
    if(iFrame==0){
        gA=0x11u;gF=0x80u;gB=0u;gC=0u;gD=0xFFu;gE=0x56u;gH=0u;gL=0x0Du;
        gSP=0xFFFEu;gPC=0x0100u;
        gIME=0u;gHalt=0u;gEI=0u;gHaltBug=0u;
        gDIV=0xABCCu;gTIMA=0u;gTMA=0u;gTAC=0xF8u;
        gTOF=0u;gTOFC=0u;
        gIF=0xE1u;gIE=0u;
        gJoyp=0xCFu;
        gRomBank=1u;gRamBank=0u;gRamEn=0u;
        gLCDC=0x91u;gSTAT=0x85u;gLY=0u;gLYC=0u;
        gSCX=0u;gSCY=0u;gWX=0u;gWY=0u;
        gBGP=0xFCu;gOBP0=0xFFu;gOBP1=0xFFu;gDMAsrc=0u;
        gDMAact=0u;gDMArem=0u;gDMAcyc=0u;
        gVBK=0u;gSVBK=1u;gBCPS=0xFFu;gOCPS=0xFFu;
        gHDMAsrc=0u;gHDMAdst=0x8000u;gHDMAlen=0u;
        gDot=0u;gMode=2u;gWinLine=0u;gWinTrig=0u;
        gFLo=0u;gFHi=0u;
        return;
    }
    t=texelFetch(iChannel1,ivec2(SP_AFBC,0),0);
    gA=byt(t,0u);gF=byt(t,1u);gB=byt(t,2u);gC=byt(t,3u);
    t=texelFetch(iChannel1,ivec2(SP_DEHL,0),0);
    gD=byt(t,0u);gE=byt(t,1u);gH=byt(t,2u);gL=byt(t,3u);
    t=texelFetch(iChannel1,ivec2(SP_SPPC,0),0);
    gSP=byt(t,0u)|(byt(t,1u)<<8u);gPC=byt(t,2u)|(byt(t,3u)<<8u);
    t=texelFetch(iChannel1,ivec2(SP_CTRL,0),0);
    gIME=byt(t,0u);gHalt=byt(t,1u);gEI=byt(t,2u);gHaltBug=byt(t,3u);
    t=texelFetch(iChannel1,ivec2(SP_MBC,0),0);
    gRomBank=byt(t,0u)|(byt(t,1u)<<8u);gRamBank=byt(t,2u);gRamEn=byt(t,3u);
    t=texelFetch(iChannel1,ivec2(SP_LCDC,0),0);
    gLCDC=byt(t,0u);gSTAT=byt(t,1u);gLY=byt(t,2u);gLYC=byt(t,3u);
    t=texelFetch(iChannel1,ivec2(SP_SCR,0),0);
    gSCX=byt(t,0u);gSCY=byt(t,1u);gWX=byt(t,2u);gWY=byt(t,3u);
    t=texelFetch(iChannel1,ivec2(SP_PAL,0),0);
    gBGP=byt(t,0u);gOBP0=byt(t,1u);gOBP1=byt(t,2u);gDMAsrc=byt(t,3u);
    t=texelFetch(iChannel1,ivec2(SP_TMR,0),0);
    gDIV=byt(t,0u)|(byt(t,1u)<<8u);gTIMA=byt(t,2u);gTMA=byt(t,3u);
    t=texelFetch(iChannel1,ivec2(SP_TMR2,0),0);
    gTAC=byt(t,0u);gIF=byt(t,1u)&0x1Fu;gIE=byt(t,2u);gTOF=byt(t,3u);
    t=texelFetch(iChannel1,ivec2(SP_CGB,0),0);
    gBCPS=byt(t,0u);gOCPS=byt(t,1u);gVBK=byt(t,2u);gSVBK=byt(t,3u);
    t=texelFetch(iChannel1,ivec2(SP_PPU,0),0);
    gDot=byt(t,0u)|(byt(t,1u)<<8u);gMode=byt(t,2u);gWinLine=byt(t,3u);
    t=texelFetch(iChannel1,ivec2(SP_DMA,0),0);
    gDMAact=byt(t,0u);gDMArem=byt(t,1u);gDMAcyc=byt(t,2u);gTOFC=byt(t,3u);
    t=texelFetch(iChannel1,ivec2(SP_FRAME,0),0);
    gWinTrig=byt(t,0u);
    gFLo=byt(t,2u);gFHi=byt(t,3u);
    // HDMA continuation state
    t=texelFetch(iChannel1,ivec2(SP_HDMA,0),0);
    gHDMAlen=byt(t,0u)|(byt(t,1u)<<8u);
    gHDMAsrc=byt(t,2u)|(byt(t,3u)<<8u);
    // Restore gHDMAdst as full 16-bit value from SP_HDMA2 (was truncated to 8 bits before)
    t=texelFetch(iChannel1,ivec2(SP_HDMA2,0),0);
    gHDMAdst=byt(t,0u)|(byt(t,1u)<<8u);
    gJoyp=byt(t,3u);
    if(iFrame==0||gHDMAdst<0x8000u||gHDMAdst>0x9FFFu) gHDMAdst=0x8000u;
}

// ── Main image ────────────────────────────────────────────────────────────────
void mainImage(out vec4 fragColor, in vec2 fragCoord){
    ivec2 pos=ivec2(fragCoord);
    int px=pos.x, py=pos.y;

    fragColor=texelFetch(iChannel1,pos,0);

    // Memory pixels consume the previous frame's serialized write log. The CPU
    // can still read that log through wlogRead, so writes remain visible across
    // frame boundaries without running the serial CPU once per memory pixel.
    if(py==0&&px>=OAM_X0&&px<OAM_X0+40){
        uint base=0xFE00u+uint(px-OAM_X0)*4u;
        applyPreviousWrites(base,fragColor);
        return;
    }
    if(py==HRAM_ROW&&px<32){
        applyPreviousWrites(0xFF80u+uint(px)*4u,fragColor);
        return;
    }
    if(py>=WRAM_ROW0&&py<WRAM_ROW0+32&&px<256){
        uint wa=uint((py-WRAM_ROW0)*256+px)*4u;
        applyPreviousWrites(0x10000u+wa,fragColor);
        return;
    }

    // Only output pixels that need a serial CPU result execute runCPU.
    // Everything above/below this set is persistent data or a copied pixel.
    bool statePixel=py==0&&px>=SP_AFBC&&px<=SP_HDMA2;
    bool palettePixel=py==0&&
        ((px>=BGPAL_X0&&px<BGPAL_X0+16)||(px>=OBPAL_X0&&px<OBPAL_X0+16));
    bool writeLogPixel=py==VWLOG_ROW&&(px<WLOG_PIXELS||px==MAX_WRITES);
    bool lineCapturePixel=py==LINE_ROW0&&px<144;
    if(!statePixel&&!palettePixel&&!writeLogPixel&&!lineCapturePixel) return;
    if(palettePixel&&(romRead(0x143u)&0x80u)==0u){
        if(iFrame==0) fragColor=vec4(1.0,float(0x7Fu)/255.0,1.0,float(0x7Fu)/255.0);
        return;
    }

    // Init write logs
    gWCnt=0; gPWCnt=0;
    gCapLine=lineCapturePixel?px:-1;
    gCapValid=false;

    // Load CPU state
    loadState();
    gButtons=joypadButtons(iChannel3);
    updateJoypad(gJoyp);

    // Run CPU
    runCPU(CPU_CYCLES_PER_FRAME);

    if(py==0){
        // State pixels (row 0)
        if(px==SP_AFBC){fragColor=pk4(gA,gF,gB,gC);return;}
        if(px==SP_DEHL){fragColor=pk4(gD,gE,gH,gL);return;}
        if(px==SP_SPPC){fragColor=pk4(gSP&255u,gSP>>8u,gPC&255u,gPC>>8u);return;}
        if(px==SP_CTRL){fragColor=pk4(gIME,gHalt,gEI,gHaltBug);return;}
        if(px==SP_MBC) {fragColor=pk4(gRomBank&255u,gRomBank>>8u,gRamBank,gRamEn);return;}
        if(px==SP_LCDC){fragColor=pk4(gLCDC,gSTAT,gLY,gLYC);return;}
        if(px==SP_SCR) {fragColor=pk4(gSCX,gSCY,gWX,gWY);return;}
        if(px==SP_PAL) {fragColor=pk4(gBGP,gOBP0,gOBP1,gDMAsrc);return;}
        if(px==SP_TMR) {fragColor=pk4(gDIV&255u,gDIV>>8u,gTIMA,gTMA);return;}
        if(px==SP_TMR2){fragColor=pk4(gTAC,gIF,gIE,gTOF);return;}
        if(px==SP_CGB) {fragColor=pk4(gBCPS,gOCPS,gVBK,gSVBK);return;}
        if(px==SP_PPU) {fragColor=pk4(gDot&255u,gDot>>8u,gMode,gWinLine);return;}
        if(px==SP_DMA) {fragColor=pk4(gDMAact,gDMArem,gDMAcyc,gTOFC);return;}
        if(px==SP_FRAME){fragColor=pk4(gWinTrig,0u,gFLo,gFHi);return;}
        if(px==SP_HDMA){fragColor=pk4(gHDMAlen&255u,gHDMAlen>>8u,gHDMAsrc&255u,gHDMAsrc>>8u);return;}
        if(px==SP_HDMA2){
            fragColor=pk4(gHDMAdst&255u,gHDMAdst>>8u,(romRead(0x143u)>>7u)&1u,gJoyp);
            return;
        }

        // BG palette pixels (56..71)
        if(px>=BGPAL_X0&&px<BGPAL_X0+16){
            if(iFrame==0){fragColor=vec4(1.0,float(0x7Fu)/255.0,1.0,float(0x7Fu)/255.0);return;}
            uint pidx=uint(px-BGPAL_X0)*4u;
            vec4 prev=texelFetch(iChannel1,pos,0);
            for(int i=0;i<gPWCnt;i++){
                uint idx=gPWIdx[i];
                if(idx>=pidx&&idx<pidx+4u){
                    float v=float(gPWVal[i])/255.0;
                    uint ch=idx-pidx;
                    if(ch==0u)prev.r=v; else if(ch==1u)prev.g=v;
                    else if(ch==2u)prev.b=v; else prev.a=v;
                }
            }
            fragColor=prev; return;
        }

        // OBJ palette pixels (72..87)
        if(px>=OBPAL_X0&&px<OBPAL_X0+16){
            if(iFrame==0){fragColor=vec4(1.0,float(0x7Fu)/255.0,1.0,float(0x7Fu)/255.0);return;}
            uint pidx=uint(px-OBPAL_X0)*4u+64u;
            vec4 prev=texelFetch(iChannel1,pos,0);
            for(int i=0;i<gPWCnt;i++){
                uint idx=gPWIdx[i];
                if(idx>=pidx&&idx<pidx+4u){
                    float v=float(gPWVal[i])/255.0;
                    uint ch=idx-pidx;
                    if(ch==0u)prev.r=v; else if(ch==1u)prev.g=v;
                    else if(ch==2u)prev.b=v; else prev.a=v;
                }
            }
            fragColor=prev; return;
        }

        return; // other row 0 pixels: keep prev
    }

    // Scanline registers: keep the previous capture for lines not drawn this frame
    if(lineCapturePixel){
        if(gCapValid){
            fragColor=packScanline(gCapLCDC,gCapSCX,gCapSCY,gCapWX,gCapWY,gCapWin);
        }
        return;
    }

    // Two entries per pixel; the count pixel also records page coverage.
    if(py==VWLOG_ROW){
        if(px==MAX_WRITES){
            uint count=uint(gWCnt);
            fragColor=vec4(float(count&255u)/255.0,float(count>>8u)/255.0,
                packWrite(gWrittenPages&0x3FFFFu,gWrittenPages>>18u));
        } else {
            fragColor=vec4(0.0);
            int first=px*2;
            // A runtime bound keeps drivers from duplicating the large array
            // indexing code for each of the two serialized entries.
            int entries=min(2,gWCnt-first);
            for(int slot=0;slot<entries;slot++){
                int index=first+slot;
                uint entry=gWLog[index];
                vec2 pair=packWrite(entry&0x3FFFFu,entry>>18u);
                fragColor[slot*2]=pair.x;
                fragColor[slot*2+1]=pair.y;
            }
        }
        return;
    }
    // Other pixels: keep previous
}
