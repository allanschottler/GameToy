import {gl, loadPrograms, makeTexturePair, destroyTexturePair, draw, target} from "./preview.js";

export async function runDmgTests() {
  const programs = await loadPrograms();
  const a = makeTexturePair(513, 37, gl.RGBA32F);
  const b = makeTexturePair(256, 16);
  const c = makeTexturePair(4, 1);
  const rom = makeTexturePair(1024, 8);
  const keyboard = makeTexturePair(256, 3);
  const state = new Float32Array(513 * 37 * 4);
  const vram = new Uint8Array(256 * 16 * 4);
  function upload(pair, raw, type) {
    gl.bindTexture(gl.TEXTURE_2D, target(pair).texture);
    gl.texSubImage2D(gl.TEXTURE_2D, 0, 0, 0, pair.width, pair.height, gl.RGBA, type, raw);
  }
  function reset() {
    state.fill(0);
    vram.fill(0);
    state[5 * 4] = 0x93 / 255;
    state[6 * 4 + 3] = 250 / 255;
    state[7 * 4] = 0xE4 / 255;
    state[7 * 4 + 1] = 0xE4 / 255;
    state[7 * 4 + 2] = 0xE4 / 255;
  }
  function sprite(index, x, tile, attr = 0) {
    state.set([16, x, tile, attr].map(value => value / 255), (16 + index) * 4);
  }
  function render(name, pixel, expected) {
    upload(a, state, gl.FLOAT);
    upload(b, vram, gl.UNSIGNED_BYTE);
    draw(programs.c, 4, 1, target(c).framebuffer,
      [target(a).texture, target(b).texture, target(c, 1).texture], "C", 1);
    const actual = new Uint8Array(4);
    gl.readPixels(pixel, 0, 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, actual);
    if (gl.getError() !== gl.NO_ERROR || gl.isContextLost()) throw new Error(`${name}: GPU readback failed`);
    if (actual.some((value, index) => value !== expected[index])) {
      throw new Error(`${name}: expected ${expected}, got ${actual}`);
    }
  }
  try {
    for (const flag of [0, 0x80]) {
      const bytes = new Uint8Array(1024 * 8 * 4);
      bytes[0x143] = flag;
      upload(rom, bytes, gl.UNSIGNED_BYTE);
      draw(programs.a, 16, 1, target(a).framebuffer,
        [target(rom).texture, target(a, 1).texture, target(b).texture, target(keyboard).texture], "A", 0);
      const meta = new Float32Array(4);
      gl.readPixels(15, 0, 1, 1, gl.RGBA, gl.FLOAT, meta);
      if (gl.getError() !== gl.NO_ERROR || gl.isContextLost()) throw new Error("Cartridge metadata readback failed");
      if (Math.round(meta[2] * 255) !== flag >>> 7 || Math.round(meta[3] * 255) !== 0xCF) {
        throw new Error(`Cartridge header ${flag}: incorrect mode/JOYP metadata`);
      }
    }
    reset();
    vram[0] = 0x80;
    vram[0x3800] = 0xFF;
    render("DMG ignores banked BG attributes", 0, [170, 170, 170, 255]);

    reset();
    state[15 * 4 + 2] = 1 / 255;
    state[56 * 4 + 2] = 31 / 255;
    vram[0] = 0x80;
    render("CGB keeps color palettes", 0, [255, 0, 0, 255]);

    reset();
    state[7 * 4 + 1] = 0x1B / 255;
    sprite(0, 8, 1, 0x18);
    vram[16] = 0x80;
    render("DMG OBJ palette and bank selection", 0, [170, 170, 170, 255]);

    reset();
    sprite(0, 9, 1);
    sprite(1, 8, 2);
    vram[16] = 255;
    vram[33] = 255;
    render("DMG lower X wins", 1, [85, 85, 85, 255]);
    sprite(0, 8, 1);
    render("DMG equal X keeps OAM order", 1, [170, 170, 170, 255]);

    reset();
    state[5 * 4] = 0xB0 / 255;
    state[6 * 4 + 3] = 0;
    vram[0] = 0x80;
    render("DMG BG disable also disables window", 0, [255, 255, 255, 255]);

    reset();
    vram[0] = 255;
    sprite(0, 9, 2);
    sprite(1, 8, 3, 0x80);
    vram[33] = 255;
    vram[48] = 255;
    vram[49] = 255;
    render("DMG winning sprite stays behind BG", 1, [170, 170, 170, 255]);
    return {cases: 9, result: "Cartridge mode, DMG palettes, banking, window and sprite priorities match"};
  } finally {
    for (const pair of [a, b, c, rom, keyboard]) destroyTexturePair(pair);
    for (const program of Object.values(programs)) gl.deleteProgram(program);
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
  }
}
