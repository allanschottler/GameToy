// ============================================================
// Image Pass -- Display the GBC screen + buffer debug panels
//   iChannel0 = Buffer C (160x144 GBC framebuffer)
//   iChannel1 = Buffer A (CPU state, WRAM, VWLOG)   ← ADD THIS CHANNEL
//   iChannel2 = Buffer B (VRAM tile data)             ← ADD THIS CHANNEL
// ============================================================
// Scales the 160x144 GBC display to the viewport using nearest-neighbor.
// Left border shows Buffer B (VRAM) top and Buffer A (WRAM) bottom.
// Right border shows a 2x scale of the raw Buffer B VRAM rows.
#define GRID_DIM 0.85

void mainImage(out vec4 fragColor, in vec2 fragCoord){
    vec2 uv = fragCoord / iResolution.xy;

    float gbc_aspect  = 160.0 / 144.0;
    float view_aspect = iResolution.x / iResolution.y;

    vec2 smin = vec2(0.0), smax = vec2(1.0);
    if(view_aspect > gbc_aspect){
        float w = gbc_aspect / view_aspect;
        smin.x = 0.5 - w*0.5; smax.x = 0.5 + w*0.5;
    } else {
        float h = view_aspect / gbc_aspect;
        smin.y = 0.5 - h*0.5; smax.y = 0.5 + h*0.5;
    }

    // Border / panel areas
    if(uv.x < smin.x || uv.x > smax.x || uv.y < smin.y || uv.y > smax.y){
        fragColor = vec4(0.05, 0.05, 0.08, 1.0);

        // ── Left panel: Buffer B (VRAM top) + Buffer A WRAM (bottom) ──────
        if(uv.x < smin.x && smin.x > 0.01){
            float px = uv.x / smin.x;       // 0=left edge, 1=lcd left edge
            float py = 1.0 - uv.y;           // 0=top of screen, 1=bottom

            // Top 25%: Buffer B VRAM raw (256 cols × 16 rows = 16KB)
            // Each pixel is 4 VRAM bytes. If tile data is present → colored pixels
            if(py < 0.25){
                int vx = clamp(int(px * 256.0), 0, 255);
                int vy = clamp(int(py * 4.0 * 16.0), 0, 15);  // py/0.25 * 16
                vec4 v = texelFetch(iChannel2, ivec2(vx, vy), 0);
                // Amplify: VRAM bytes are small (tile data ≠ visual colors)
                fragColor = vec4(clamp(v.rgb * 3.0, 0.0, 1.0), 1.0);
                return;
            }
            // Divider
            if(py < 0.27){
                fragColor = vec4(0.3, 0.5, 0.8, 1.0);
                return;
            }
            // Next 23%: Buffer A state row 0 (state pixels) + row 1 (HRAM) + row 34 (VWLOG)
            // Show as 3 thin strips
            if(py < 0.30){
                // Row 0: state pixels (cols 0-88)
                int ax = clamp(int(px * 89.0), 0, 88);
                fragColor = vec4(clamp(texelFetch(iChannel1, ivec2(ax, 0), 0).rgb * 2.0, 0.0, 1.0), 1.0);
                return;
            }
            if(py < 0.33){
                // Row 34: VWLOG (cols 0-511, shows VRAM write entries as colored dots)
                int ax = clamp(int(px * 512.0), 0, 511);
                uvec2 entry = readWrite(iChannel1, ax);
                fragColor = pk4(entry.x&255u,(entry.x>>8u)&255u,entry.y,entry.x>>16u);
                return;
            }
            if(py < 0.36){
                fragColor = vec4(0.3, 0.5, 0.8, 1.0); // divider
                return;
            }
            // Bottom 64%: Buffer A WRAM rows 2-33 (32 rows × 256 cols)
            // Shows all 32KB WRAM as a color image — non-black = data written
            {
                int ax = clamp(int(px * 256.0), 0, 255);
                int ay = 2 + clamp(int((py - 0.36) / 0.64 * 32.0), 0, 31);
                vec4 w = texelFetch(iChannel1, ivec2(ax, ay), 0);
                // Amplify since WRAM bytes are often small
                fragColor = vec4(clamp(w.rgb * 3.0, 0.0, 1.0), 1.0);
                return;
            }
        }

        // ── Right panel: Buffer B enlarged (see tile patterns) ─────────────
        if(uv.x > smax.x && smax.x < 0.99){
            float px = (uv.x - smax.x) / (1.0 - smax.x);
            float py = 1.0 - uv.y;
            // Show Buffer B rows 0-7 (VRAM bank 0 tile data) across right panel
            int vx = clamp(int(px * 256.0), 0, 255);
            int vy = clamp(int(py * 8.0), 0, 7);
            vec4 v = texelFetch(iChannel2, ivec2(vx, vy), 0);
            fragColor = vec4(clamp(v.rgb * 3.0, 0.0, 1.0), 1.0);
            return;
        }

        return;
    }

    // ── Main GBC LCD display ───────────────────────────────────────────────
    vec2 gbc_uv = (uv - smin) / (smax - smin);
    gbc_uv.y    = 1.0 - gbc_uv.y;

    vec2 gbc_px = gbc_uv * vec2(160.0, 144.0);
    ivec2 spx   = clamp(ivec2(gbc_px), ivec2(0), ivec2(159, 143));

    vec3 col = texelFetch(iChannel0, spx, 0).rgb;

#ifdef LCD_GRID
    vec2 frac = fract(gbc_px);
    float sx  = iResolution.x * (smax.x - smin.x) / 160.0;
    float sy  = iResolution.y * (smax.y - smin.y) / 144.0;
    if(sx >= 3.0 && sy >= 3.0){
        float gw = 1.5 / sx;
        float gh = 1.5 / sy;
        if(frac.x > 1.0 - gw || frac.y > 1.0 - gh)
            col *= GRID_DIM;
    }
#endif

    fragColor = vec4(col, 1.0);
}
