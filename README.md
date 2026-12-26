# GameToy

GameToy is an experimental Game Boy Color emulator running in
[ShaderToy](https://www.shadertoy.com/view/N32XWc). 
You need a legally obtained `.gb` or `.gbc` ROM.
No ROMs are included.

## Install the ROM loader

Disable any older ShaderToy custom-texture extension
first, then reload the shader page after installing.

### Firefox 128 or later

1. Open `about:debugging#/runtime/this-firefox`.
2. Select **Load Temporary Add-on**, then select
   `addons/firefox/manifest.json` from this project.
3. This is an unsigned development add-on: Firefox removes it on browser exit,
   so repeat these steps after restarting Firefox.

### Chrome 111 or later

1. Open `chrome://extensions` and enable **Developer mode**.
2. Choose **Load unpacked** and select the `addons/chrome` folder.

## Load a ROM

1. Open the shader in ShaderToy, and **PAUSE IMMEDIATELY**. 
   The **GameToy ROM loader** panel should appear.   
2. In the loader panel, select **Buffer A** and **iChannel0**, then select
   **Load ROM or PNG** and choose your `.gb` or `.gbc` file. The extension
   converts it locally to a 1024-pixel-wide RGBA texture. You may instead
   select an already converted PNG or drop a file on the channel box.
3. Restart the shader using ShaderToy's restart control so it starts the new
   ROM from the beginning. Reducing the viewport size will speed up the entire 
   process proportionally. Keep it at least **513 x 144 pixels**; 
   Making it smaller can break the emulator.  
4. Set **Buffer A iChannel3** to ShaderToy's **Keyboard** texture.
   Controls: arrows = D-pad, **X** = A, **Z** = B, **Shift** = Select,
   **Enter** = Start.

The loader remembers the most recently
loaded texture in ShaderToy's browser storage when space permits; if it cannot,
you will need to load it again after reloading. The carrier replacement can
also affect other shaders using that same built-in texture. Use **Forget** and
reload the page to clear it.

If the loader panel does not appear, check that the extension is
enabled and that you opened a `/view/` or `/new` ShaderToy page.

## Free test ROMs

These homebrew ROMs are useful for checking emulator behavior. Download them
from their authors' pages; they are not included in this project.

| Test ROM | What it tests | Link |
| --- | --- | --- |
| **Recommended: `cgb-acid2`** | CGB graphics and PPU behavior | [Download ROM](https://github.com/mattcurrie/cgb-acid2/releases/download/v1.1/cgb-acid2.gbc) |
| `dmg-acid2` | DMG graphics and PPU behavior | [Download ROM](https://github.com/mattcurrie/dmg-acid2/releases/download/v1.0/dmg-acid2.gb) |
| Blargg's tests | CPU instructions, interrupts, memory behavior, and timing | [Download the test-ROM collection](https://github.com/c-sp/game-boy-test-roms/releases) |
| Mooneye Test Suite | CPU and hardware edge cases, with individual pass/fail tests | [Prebuilt ROMs](https://gekkio.fi/files/mooneye-test-suite/) · [Project and test notes](https://github.com/Gekkio/mooneye-test-suite) |
| Mealybug Tearoom Tests | Detailed PPU rendering and timing edge cases | [ROMs and instructions](https://github.com/mattcurrie/mealybug-tearoom-tests) |

Some tests expect hardware features or test-reporting support that GameToy
does not yet implement, so a failed test does not always indicate a regression
in the shader.

## Python conversion alternative

Requires Python 3 and [Pillow](https://pillow.readthedocs.io/):

```sh
python3 -m pip install Pillow
python3 rom_to_png.py path/to/game.gbc
```

This writes `game_rom.png` beside the ROM. Select that PNG with the extension
as above. The default width must remain **1024** for this shader. Use
`python3 rom_to_png.py --help` for conversion options; changing the width
produces an image incompatible with this shader.

## Local shader preview

The shader sources and WebGL2 preview are in `local/`. Run
`python3 local/preview_server.py`. Place a converted ROM PNG in `local/`, then
open `http://127.0.0.1:8000/?rom=your_rom.png`. The ROM picker can switch ROMs
after startup.

When copying the shaders to ShaderToy, update **Common, Buffer A, Buffer B,
Buffer C, and Image together**, then restart the shader. Buffer A serializes a shared
write log, and Buffer B decodes its bank-adjusted VRAM entries. Memory pixels
apply the previous log while CPU reads overlay it, avoiding CPU execution for
every memory pixel.

Monochrome cartridges use their BGP/OBP palettes, ignore CGB tile/bank
attributes, and use DMG sprite X priority. The cartridge header selects the
graphics mode; there are no game-specific checks. DMG cartridges also skip CPU
execution in the 32 unused CGB palette pixels, reducing CPU fan-out to **417**.
The two formerly unused bytes in state pixel 15 store cartridge mode and JOYP.
Joypad reads honor row selection, and falling input edges request the joypad
interrupt. Input is sampled from ShaderToy's Keyboard texture once per step;
the local preview supplies the same key layout and releases keys on blur.

The log packs two entries per RGBA float pixel, reducing CPU-running pixels
from 849 to 593 per step without reducing the 512-entry capacity or changing
write order. Each entry uses two half-precision-exact, finite floats to preserve
its 18-bit physical-memory key and byte value even with low-precision samplers.
The local preview requires `EXT_color_buffer_float` and stores Buffer A as
RGBA32F; byte-oriented buffers remain RGBA8. Shared sampling helpers take explicit
samplers, so Common still compiles without channel uniforms.

Scanline captures pack six register bytes and a validity bit into one pixel,
using the same half-precision-exact encoding. Removing the second CPU-running
capture row reduces fan-out further to **449** pixels per CGB step (417 for DMG).
Buffer C decodes those registers without changing their sampling time.
Row 36 remains reserved; Buffer A's dimensions are unchanged.

CPU reads memoize journal lookups in a 32-entry direct-mapped cache, including
misses. Accepted writes update it; priority-slot replacement invalidates the
displaced key. The cache resets for every CPU slice and does not change write
order, overflow policy, or the cycle budget. This avoids repeated journal scans
for code executing from RAM as well as ordinary memory reads.
The fragment-private journal stores each address/value pair in one 26-bit
integer instead of two arrays. CPU reads also load the immutable previous
journal's count and page mask only once per slice, on the first lookup that
needs them; write ordering and the serialized texture format are unchanged.

CPU slices now stop at instruction boundaries before the journal can overflow.
The next step materializes those writes and resumes execution; timers and the
PPU advance only for cycles actually executed. HDMA reserves room for the
instruction's pending OAM DMA bytes. The 15,000-cycle budget is a maximum:
write-heavy slices may end earlier, rather than losing ordinary or stack writes.
Check these boundaries with
`await (await import("./journal.test.js")).runJournalTests()`.

The count pixel's unused components encode a conservative 26-bit hashed-page
mask. CPU reads and memory/VRAM pixels skip a journal only when that mask proves
the page was not written. Hash collisions merely cause an extra scan; they never
change lookup results. OAM and HRAM have dedicated bits, while banked WRAM and
VRAM share 24 hashed bits, so small-memory writes cannot trigger scans for code
or tables in banked memory. This avoids repeatedly scanning hundreds of stack and
checksum writes for unrelated, read-only RAM tables. Displaced priority entries
can leave extra coverage bits, so the mask remains conservative.

The timer advances directly between falling edges and four-cycle overflow
reload deadlines, rather than ticking every cycle. Reloads still suppress a
simultaneous falling edge, preserving interrupt timing.
To check all DIV values, timer frequencies, and overflow-delay boundaries,
run `await (await import("./timer.test.js")).runTimerTests()` in the preview
page's browser console.

HALT periods are batched only up to the next timer or PPU boundary, aligned to
the original four-cycle idle steps. Active DMA, pending timer reloads, and
mode-3 capture of the current scanline keep four-cycle stepping. Check these
boundaries with `await (await import("./halt.test.js")).runHaltTests()`.

For packing and multi-ROM regression tests, start
`python3 local/preview_server.py --baseline c2b5016` and open a paused preview
with `?rom=your_rom.png&frames=0`. In its browser console, run:

```js
await (await import("./packing.test.js")).runPackingTests();
await (await import("./cache.test.js")).runCacheTests();
await (await import("./joypad.test.js")).runJoypadTests();
await (await import("./joypad.test.js")).runKeyboardTests();
await (await import("./dmg.test.js")).runDmgTests();
await (await import("./regression.test.js")).runRegressionTests();
```

The packing test checks all 512 entries, every byte value, 18-bit keys, and
odd-count padding through an intentionally low-precision sampler. The cache
test checks hits, misses, cache/page hash collisions, accepted and dropped writes, and
priority-slot eviction against uncached journal reads. Regression
tests compare exact CPU state, WRAM, HRAM/OAM, palettes, scanline captures,
ordered decoded journals, VRAM, and framebuffer pixels at frames
1, 2, 3, 5, 10, 20, 50, 100, and 200. Baseline and candidate run sequentially
with GPU completion fences between steps, using the maximum 15,000-cycle
budget. Supply `roms` and `checkpoints` to `runRegressionTests` to customize the
comparison. Its defaults require converted CGB-acid2, Blargg CPU 01_special,
CPU 02_interrupts, CPU 03_op_sp_hl, CPU 09_op_r_r, and
instruction-timing ROM PNGs in `local/` and
`local/test_roms/`; ROMs are not distributed with this repository.
For a baseline that already uses packed journals, such as `833be5b`, start the
server with that revision and pass `{baselinePacked: true}`.
For baselines with single-row packed scanline captures, also pass
`{baselinePackedLines: true}`. The regression harness decodes both layouts into
the same six register bytes and validity byte before comparing them.
The comparison excludes the two new cartridge/JOYP metadata bytes; input and
DMG rendering have separate focused checks.
Older baselines that dropped writes can differ in both state and execution
progress for overflowing workloads. Those differences require inspection;
matching fixed shader-frame checkpoints is not an accuracy oracle there.
Matching a baseline is a regression check, not proof that a ROM passes its
hardware-accuracy tests.
The default checkpoints cover startup and early execution, not the entire
individual tests. For CPU-heavy performance checks, wait for standalone
`test_roms/blargg_cpu_instrs_03_op_sp_hl.png` and
`test_roms/blargg_cpu_instrs_09_op_r_r.png` to report `Passed`.
Do not judge sustained performance from the first 100 or 200 steps alone.

Add `&profile=1` to the preview URL for asynchronous, per-pass GPU timings.
These exclude the preview's 20 FPS scheduling cap and CPU readbacks. The
preview reports unsupported timer queries and discards GPU-clock-disjoint
samples instead of treating them as valid measurements.

## Current limitations

This is an experimental emulator, not a fully compatible Game Boy. The current
shader has a 2 MiB ROM addressing limit, incomplete cartridge banking, and no
audio, cartridge save RAM, or RTC. The 15,000-cycle budget per ShaderToy step
is unchanged, so a high shader FPS is not full-speed Game Boy timing. Some ROMs may show
graphics glitches, fail tests, or not run. ShaderToy performance depends on
the GPU and viewport size.
