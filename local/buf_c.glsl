// ============================================================
// Buffer C -- PPU / Framebuffer
//   iChannel0 = Buffer A (CPU state: IO registers, OAM, CGB palettes)
//   iChannel1 = Buffer B (VRAM)
//   iChannel2 = Buffer C (self, previous frame -- for persistence)
// ============================================================
// Pixel (px, py) where 0<=px<160, 0<=py<144 renders one GBC display pixel.
// Pixels outside this region copy from previous frame (black initially).
//
// Rendering is "full-frame" from current VRAM/OAM state every shader frame.
// The PPU doesn't simulate scanline-by-scanline here; instead we render all
// 160x144 pixels simultaneously using the GPU's parallelism.

// ── State read helpers (from Buffer A iChannel0) ─────────────────────────────
uint stByte(int spix, uint ch){
    return uint(texelFetch(iChannel0, ivec2(spix,0), 0)[ch] * 255.0 + 0.5);
}

// ── VRAM read (from Buffer B iChannel1) ──────────────────────────────────────
// addr: GBC VRAM address 0x8000..0x9FFF
// bank: 0 or 1 (CGB VRAM bank, from VBK register)
uint vramByte(uint addr, uint bank){
    uint off = (addr - 0x8000u) + bank * 0x2000u;
    uint pi  = off >> 2u;
    ivec2 vc = ivec2(int(pi & 255u), int(pi >> 8u));
    return uint(texelFetch(iChannel1, vc, 0)[off & 3u] * 255.0 + 0.5);
}

// ── OAM entry read (from Buffer A iChannel0, pixels OAM_X0..OAM_X0+39) ──────
// sprite: 0..39, byte: 0=Y, 1=X, 2=tile, 3=attr
uint oamByte(int sprite, uint byte_off){
    int px_idx = sprite + 16; // OAM_X0 = 16
    return uint(texelFetch(iChannel0, ivec2(px_idx, 0), 0)[byte_off] * 255.0 + 0.5);
}

// ── CGB BG palette color (2 bytes BGR555) ────────────────────────────────────
// palette: 0..7, color_idx: 0..3  -> RGB triplet in [0,1]
vec3 bgPalColor(uint palette, uint color_idx){
    uint byte_idx = palette * 8u + color_idx * 2u; // 0..63
    uint pix_off  = byte_idx >> 2u;                // 0..15
    uint chan0     = byte_idx & 3u;
    uint chan1     = (byte_idx + 1u) & 3u;
    int  ppx       = int(pix_off) + 56; // BGPAL_X0 = 56
    // If chan wraps to next pixel
    uint lo, hi;
    if(chan1 > chan0){ // same pixel
        lo = uint(texelFetch(iChannel0, ivec2(ppx, 0), 0)[chan0] * 255.0 + 0.5);
        hi = uint(texelFetch(iChannel0, ivec2(ppx, 0), 0)[chan1] * 255.0 + 0.5);
    } else {
        lo = uint(texelFetch(iChannel0, ivec2(ppx,   0), 0)[chan0] * 255.0 + 0.5);
        hi = uint(texelFetch(iChannel0, ivec2(ppx+1, 0), 0)[0]    * 255.0 + 0.5);
    }
    uint bgr555 = lo | (hi << 8u);
    uint r5 = bgr555 & 0x1Fu;
    uint g5 = (bgr555 >> 5u) & 0x1Fu;
    uint b5 = (bgr555 >> 10u) & 0x1Fu;
    float r = float((r5 << 3u) | (r5 >> 2u)) / 255.0;
    float g = float((g5 << 3u) | (g5 >> 2u)) / 255.0;
    float b = float((b5 << 3u) | (b5 >> 2u)) / 255.0;
    return vec3(r, g, b);
}

// ── CGB OBJ palette color ─────────────────────────────────────────────────────
vec3 objPalColor(uint palette, uint color_idx){
    uint byte_idx = palette * 8u + color_idx * 2u; // 0..63
    uint pix_off  = byte_idx >> 2u;
    uint chan0     = byte_idx & 3u;
    uint chan1     = (byte_idx + 1u) & 3u;
    int  ppx       = int(pix_off) + 72; // OBPAL_X0 = 72
    uint lo, hi;
    if(chan1 > chan0){
        lo = uint(texelFetch(iChannel0, ivec2(ppx, 0), 0)[chan0] * 255.0 + 0.5);
        hi = uint(texelFetch(iChannel0, ivec2(ppx, 0), 0)[chan1] * 255.0 + 0.5);
    } else {
        lo = uint(texelFetch(iChannel0, ivec2(ppx,   0), 0)[chan0] * 255.0 + 0.5);
        hi = uint(texelFetch(iChannel0, ivec2(ppx+1, 0), 0)[0]    * 255.0 + 0.5);
    }
    uint bgr555 = lo | (hi << 8u);
    uint r5 = bgr555 & 0x1Fu;
    uint g5 = (bgr555 >> 5u) & 0x1Fu;
    uint b5 = (bgr555 >> 10u) & 0x1Fu;
    float r = float((r5 << 3u) | (r5 >> 2u)) / 255.0;
    float g = float((g5 << 3u) | (g5 >> 2u)) / 255.0;
    float b = float((b5 << 3u) | (b5 >> 2u)) / 255.0;
    return vec3(r, g, b);
}

// ── DMG palette lookup (4-shade grayscale from BGP/OBP0/OBP1) ─────────────────
vec3 dmgColor(uint shade){ // shade 0=white..3=black
    float v = 1.0 - float(shade) * (1.0/3.0);
    return vec3(v);
}
uint dmgPalShade(uint reg, uint color_idx){ return (reg >> (color_idx*2u)) & 3u; }

// ── Tile pixel extraction ─────────────────────────────────────────────────────
// tile_base: address of first byte of 16-byte tile data (row 0)
// tx: pixel column in tile (0-7), ty: pixel row in tile (0-7)
// flip_x, flip_y: mirror flags
// returns: 2-bit color index (0-3)
uint tilePixel(uint tile_base, uint tx, uint ty, bool flip_x, bool flip_y, uint vram_bank){
    if(flip_y) ty = 7u - ty;
    if(flip_x) tx = 7u - tx;
    uint row_addr = tile_base + ty * 2u;
    uint lo = vramByte(row_addr,     vram_bank);
    uint hi = vramByte(row_addr + 1u, vram_bank);
    uint bit = 7u - tx;
    return ((lo >> bit) & 1u) | (((hi >> bit) & 1u) << 1u);
}

// ── Main PPU render ───────────────────────────────────────────────────────────
void mainImage(out vec4 fragColor, in vec2 fragCoord){
    ivec2 pos = ivec2(fragCoord);
    int px = pos.x, py = pos.y;

    // Only render GBC pixels in 160x144 region
    if(px >= 160 || py >= 144){
        fragColor = texelFetch(iChannel2, pos, 0);
        if(iFrame == 0) fragColor = vec4(0.0);
        return;
    }

    // Each row uses the registers captured while that scanline was drawn, so
    // mid-frame changes (LYC/STAT raster effects) render like the hardware.
    vec4 lineA = texelFetch(iChannel0, ivec2(py, LINE_ROW0), 0);
    uint lineFirst = unpackWrite(lineA.rg);
    uint lineSecond = unpackWrite(lineA.ba);
    bool line_valid = (lineSecond & (1u << 24u)) != 0u;

    uint LCDC_NOW = stByte(5, 0u); // SP_LCDC pixel, byte 0
    uint LCDC  = line_valid ? lineFirst & 255u : LCDC_NOW;
    uint SCX   = line_valid ? (lineFirst >> 8u) & 255u : stByte(6, 0u);
    uint SCY   = line_valid ? (lineFirst >> 16u) & 255u : stByte(6, 1u);
    uint WX    = line_valid ? lineSecond & 255u : stByte(6, 2u);
    uint WY    = line_valid ? (lineSecond >> 8u) & 255u : stByte(6, 3u);
    uint BGP   = stByte(7, 0u);
    uint OBP0  = stByte(7, 1u);
    uint OBP1  = stByte(7, 2u);
    bool is_cgb = stByte(SP_HDMA2, 2u) != 0u;

    uint screen_py = uint(py);
    uint screen_px = uint(px);
    uint WIN_LINE = line_valid ? (lineSecond >> 16u) & 255u : screen_py - WY;

    // LCD off: dark screen with animated frame-counter dot to show emulator is running
    if((LCDC_NOW & 0x80u) == 0u){
        // Dark greenish (real GBC screen when off)
        fragColor = vec4(0.06, 0.09, 0.07, 1.0);
        // Blink a single bright pixel at top-left corner using frame count
        // Frame counter from Buffer A SP_FRAME pixel
        uint flo = uint(texelFetch(iChannel0,ivec2(13,0),0).b*255.0+0.5);
        uint fhi = uint(texelFetch(iChannel0,ivec2(13,0),0).a*255.0+0.5);
        uint fc  = flo|(fhi<<8u);
        // Checkerboard 4x4 block of pixels at top-left, cycling through brightness
        if(screen_px<12u && screen_py<4u){
            float phase = float(fc & 63u) / 63.0;
            float blink = 0.4 + 0.6*phase;
            fragColor = vec4(0.1*blink, 0.8*blink, 0.3*blink, 1.0);
        }
        return;
    }

    bool bg_master_priority = (LCDC & 0x01u) != 0u;
    bool bg_en = is_cgb || bg_master_priority;
    vec3 bg_color = vec3(1.0); // default white
    uint bg_color_idx = 0u;
    uint bg_palette = 0u;
    bool bg_priority = false; // CGB BG-to-OBJ priority

    if(bg_en){
        uint map_base = ((LCDC & 0x08u) != 0u) ? 0x9C00u : 0x9800u;
        bool unsigned_tile = (LCDC & 0x10u) != 0u;

        uint bgY = (screen_py + SCY) & 255u;
        uint bgX = (screen_px + SCX) & 255u;

        uint tileRow = bgY >> 3u; // 0..31
        uint tileCol = bgX >> 3u; // 0..31
        uint ty = bgY & 7u;
        uint tx = bgX & 7u;

        uint map_addr = map_base + tileRow * 32u + tileCol;

        uint tile_num = vramByte(map_addr, 0u);

        // CGB: also read tile attributes from VRAM bank 1
        uint attr = is_cgb ? vramByte(map_addr, 1u) : 0u;
        uint pal_num  = attr & 7u;        // CGB: BG palette 0-7
        uint tile_vbank = (attr >> 3u) & 1u; // CGB: VRAM bank for tile data
        bool flip_x   = (attr & 0x20u) != 0u;
        bool flip_y   = (attr & 0x40u) != 0u;
        bg_priority   = (attr & 0x80u) != 0u; // BG priority over sprites

        // Tile data address
        uint tile_base;
        if(unsigned_tile){
            tile_base = 0x8000u + tile_num * 16u;
        } else {
            // Signed: tile index 0x00-0x7F -> 0x9000-0x97F0, 0x80-0xFF -> 0x8800-0x8FF0
            int signed_tile = int(tile_num);
            if(signed_tile >= 128) signed_tile -= 256;
            tile_base = uint(int(0x9000) + signed_tile * 16);
        }

        bg_color_idx = tilePixel(tile_base, tx, ty, flip_x, flip_y, tile_vbank);
        bg_palette   = pal_num;

        if(is_cgb){
            bg_color = bgPalColor(pal_num, bg_color_idx);
        } else {
            bg_color = dmgColor(dmgPalShade(BGP, bg_color_idx));
        }
    }

    // ── Window layer ──────────────────────────────────────────────────────────
    bool win_en = bg_en && (LCDC & 0x20u) != 0u;
    bool on_window = false;
    if(win_en && screen_px + 7u >= WX && screen_py >= WY){
        on_window = true;
        uint win_map_base = ((LCDC & 0x40u) != 0u) ? 0x9C00u : 0x9800u;
        bool unsigned_tile = (LCDC & 0x10u) != 0u;
        // Window pixel coords
        uint wx_px = screen_px - (WX >= 7u ? WX - 7u : 0u);
        uint wy_py = WIN_LINE;
        uint tileRow = wy_py >> 3u;
        uint tileCol = wx_px >> 3u;
        uint ty = wy_py & 7u;
        uint tx = wx_px & 7u;
        uint map_addr = win_map_base + tileRow * 32u + tileCol;
        uint tile_num = vramByte(map_addr, 0u);
        uint attr     = is_cgb ? vramByte(map_addr, 1u) : 0u;
        uint pal_num  = attr & 7u;
        uint tile_vbank = (attr >> 3u) & 1u;
        bool flip_x   = (attr & 0x20u) != 0u;
        bool flip_y   = (attr & 0x40u) != 0u;
        bg_priority   = (attr & 0x80u) != 0u;
        uint tile_base;
        if(unsigned_tile){
            tile_base = 0x8000u + tile_num * 16u;
        } else {
            int signed_tile = int(tile_num);
            if(signed_tile >= 128) signed_tile -= 256;
            tile_base = uint(int(0x9000) + signed_tile * 16);
        }
        bg_color_idx = tilePixel(tile_base, tx, ty, flip_x, flip_y, tile_vbank);
        bg_palette   = pal_num;
        if(is_cgb){
            bg_color = bgPalColor(pal_num, bg_color_idx);
        } else {
            bg_color = dmgColor(dmgPalShade(BGP, bg_color_idx));
        }
    }

    vec3 final_color = bg_color;

    // ── Sprite layer ──────────────────────────────────────────────────────────
    bool obj_en = (LCDC & 0x02u) != 0u;
    if(obj_en){
        bool big_sprites = (LCDC & 0x04u) != 0u; // 8x16 mode
        uint sprite_h = big_sprites ? 16u : 8u;

        // Scan OAM for sprites that cover this pixel
        // GBC: up to 10 sprites per scanline, priority by OAM index (lower = higher)
        // CGB uses OAM order; DMG uses X first, then OAM order.
        bool sprite_drawn = false;
        uint best_sprite_x = 256u;
        int line_sprites = 0;
        for(int s = 0; s < 40 && (is_cgb ? !sprite_drawn : true) && line_sprites < 10; s++){
            uint sy   = oamByte(s, 0u); // Y + 16
            uint sx   = oamByte(s, 1u); // X + 8
            uint stile= oamByte(s, 2u);
            uint sattr= oamByte(s, 3u);

            if(sy < 16u || sx < 8u) continue; // off-screen
            uint sY = sy - 16u; // top screen row
            uint sX = sx - 8u;  // left screen col

            if(screen_py < sY || screen_py >= sY + sprite_h) continue;
            line_sprites += 1;

            if(screen_px < sX || screen_px >= sX + 8u) continue;
            if(!is_cgb && sx >= best_sprite_x) continue;

            // This sprite covers our pixel
            bool sflip_x = (sattr & 0x20u) != 0u;
            bool sflip_y = (sattr & 0x40u) != 0u;
            bool s_priority = (sattr & 0x80u) != 0u; // 0=over BG, 1=behind BG non-zero
            uint spal_cgb = sattr & 7u;
            uint spal_dmg = (sattr >> 4u) & 1u;
            uint svbank   = is_cgb ? (sattr >> 3u) & 1u : 0u;

            uint stx = screen_px - sX;
            uint sty = screen_py - sY;

            // 8x16: upper tile has bit 0 cleared, lower tile = stile|1
            uint effective_tile = stile;
            if(big_sprites){
                if(sflip_y) sty = 15u - sty;
                effective_tile &= 0xFEu;
                if(sty >= 8u){ effective_tile |= 1u; sty -= 8u; }
            }

            uint tile_base = 0x8000u + effective_tile * 16u;
            uint cidx = tilePixel(
                tile_base,
                stx,
                sty,
                sflip_x,
                sflip_y && !big_sprites,
                svbank
            );

            if(cidx == 0u) continue; // transparent

            // CGB priority: if BG priority AND bg_color_idx != 0, sprite is behind
            bool behind_bg =
                bg_master_priority &&
                (s_priority || bg_priority) &&
                bg_color_idx != 0u;
            if(behind_bg){
                if(!is_cgb){best_sprite_x=sx;final_color=bg_color;}
                continue;
            }

            if(is_cgb){
                final_color = objPalColor(spal_cgb, cidx);
            } else {
                uint pal_reg = (spal_dmg == 0u) ? OBP0 : OBP1;
                final_color = dmgColor(dmgPalShade(pal_reg, cidx));
            }
            best_sprite_x = sx;
            sprite_drawn = true;
        }
    }

    fragColor = vec4(final_color, 1.0);
}
