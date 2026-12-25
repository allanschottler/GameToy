// ============================================================
// Buffer B -- VRAM (Video RAM)
//   iChannel0 = Buffer A (CPU state + VRAM write log at row 34)
//   iChannel1 = Buffer B (self, previous frame = previous VRAM state)
// ============================================================
// VRAM layout in this buffer:
//   Bank 0 (8KB): rows 0..7,  cols 0..255  (8 rows * 256 cols * 4 bytes = 8192 bytes)
//   Bank 1 (8KB): rows 8..15, cols 0..255
//
// VRAM byte addr (bank-relative, 0x0000..0x1FFF):
//   pixel = ((bank*0x2000 + off) >> 2) -> row = pixel/256, col = pixel%256
//   channel = (bank*0x2000 + off) & 3
//
// GBC address 0x8000..0x9FFF (bank from VBK register read from Buffer A state):
//   off = addr - 0x8000
//   pixel_index = (VBK*0x2000 + off) >> 2
//   row = pixel_index / 256, col = pixel_index % 256

void mainImage(out vec4 fragColor, in vec2 fragCoord){
    ivec2 pos = ivec2(fragCoord);
    int px = pos.x, py = pos.y;

    // Default: copy previous VRAM state
    fragColor = texelFetch(iChannel1, pos, 0);

    // Only handle the VRAM region: rows 0-15, cols 0-255
    if(px >= 256 || py >= 16) return;

    // This pixel's "owned" VRAM byte offset (bank-relative address space)
    // pixel_index = py*256 + px
    // Each pixel holds 4 bytes: byte_offset = pixel_index*4 + chan (0-3)
    uint pix_idx = uint(py * 256 + px);
    uint base_off = pix_idx << 2u; // first of 4 bytes this pixel owns

    // Read the serialized CPU write log from Buffer A row VWLOG_ROW.
    // Entries are encoded keys; only VRAM_KEY_BASE+physical_offset belongs here.

    vec4 cur = texelFetch(iChannel1, pos, 0);
    bool changed = false;

    // Read the actual write count stored by buf_a at col MAX_WRITES row 34.
    // Using a NON-CONSTANT loop bound prevents GPU driver from unrolling all
    // MAX_WRITES iterations (which caused WebGL crashes in earlier builds).
    vec4 cnt_px = texelFetch(iChannel0, ivec2(MAX_WRITES, 34), 0);
    int wcnt = int(cnt_px.r * 255.0 + 0.5) | (int(cnt_px.g * 255.0 + 0.5) << 8);

    for(int i = 0; i < wcnt; i++){
        vec4 log = texelFetch(iChannel0, ivec2(i, 34), 0);
        uint addr = uint(log.r * 255.0 + 0.5) | (uint(log.g * 255.0 + 0.5) << 8u) |
            (uint(log.a * 255.0 + 0.5) << 16u);
        if(addr < VRAM_KEY_BASE || addr >= VRAM_KEY_BASE + 0x4000u) continue;
        uint vram_off = addr - VRAM_KEY_BASE;
        uint val      = uint(log.b * 255.0 + 0.5);
        uint w_pix    = vram_off >> 2u;
        uint w_chan    = vram_off & 3u;
        if(w_pix == pix_idx){
            cur[w_chan] = float(val) / 255.0;
            changed = true;
        }
    }

    if(changed) fragColor = cur;

    // On frame 0, initialize VRAM to 0x00 (all zeros = blank tiles)
    if(iFrame == 0) fragColor = vec4(0.0);
}
