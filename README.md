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

When copying the shaders to ShaderToy, update Common, Buffer A, and Buffer B
together: Buffer A serializes a shared write log, and Buffer B decodes its
bank-adjusted VRAM entries. Memory pixels apply the previous log while CPU
reads overlay it, avoiding CPU execution for every memory pixel. Channel-dependent
helpers belong in Buffer A, not Common.

The timer advances DIV directly when the timer is disabled or no falling edge
can occur. Falling edges and pending overflow reloads retain per-cycle stepping.
To check all DIV values, timer frequencies, and overflow-delay boundaries,
run `await (await import("./timer.test.js")).runTimerTests()` in the preview
page's browser console.

HALT periods are batched only up to the next timer or PPU boundary, aligned to
the original four-cycle idle steps. Active DMA, pending timer reloads, and
mode-3 capture of the current scanline keep four-cycle stepping. Check these
boundaries with `await (await import("./halt.test.js")).runHaltTests()`.

Add `&profile=1` to the preview URL for asynchronous, per-pass GPU timings.
These exclude the preview's 20 FPS scheduling cap and CPU readbacks. The
preview reports unsupported timer queries and discards GPU-clock-disjoint
samples instead of treating them as valid measurements.

## Current limitations

This is an experimental emulator, not a fully compatible Game Boy. The current
shader has a 2 MiB ROM addressing limit, incomplete cartridge banking, no
working joypad input, and no cartridge save RAM or RTC. Some ROMs may show
graphics glitches, fail tests, or not run. ShaderToy performance depends on
the GPU and viewport size.
