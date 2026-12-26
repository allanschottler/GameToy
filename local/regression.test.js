import {
  gl, loadPrograms, makeTexturePair, destroyTexturePair, draw, target, loadImageRom,
} from "./preview.js";

function createMachine(programs, packed, packedLines = false) {
  return {
    programs, packed, packedLines,
    a: makeTexturePair(513, 37, packed ? gl.RGBA32F : gl.RGBA8),
    b: makeTexturePair(256, 16),
    c: makeTexturePair(160, 144),
  };
}

function renderMachine(machine, rom, frame, keyboard) {
  const oldA = target(machine.a), oldB = target(machine.b), oldC = target(machine.c);
  const newA = target(machine.a, 1), newB = target(machine.b, 1), newC = target(machine.c, 1);
  draw(machine.programs.a, 513, 37, newA.framebuffer,
    [rom, oldA.texture, oldB.texture, keyboard], "A", frame);
  draw(machine.programs.b, 256, 16, newB.framebuffer,
    [newA.texture, oldB.texture], "B", frame);
  draw(machine.programs.c, 160, 144, newC.framebuffer,
    [newA.texture, newB.texture, oldC.texture], "C", frame);
  for (const name of ["a", "b", "c"]) machine[name].current ^= 1;
}

async function finishFrame(context) {
  const sync = gl.fenceSync(gl.SYNC_GPU_COMMANDS_COMPLETE, 0);
  if (!sync) throw new Error(`${context}: could not create GPU fence`);
  gl.flush();
  const deadline = performance.now() + 10000;
  try {
    while (true) {
      const status = gl.clientWaitSync(sync, 0, 0);
      if (status === gl.ALREADY_SIGNALED || status === gl.CONDITION_SATISFIED) return;
      if (status === gl.WAIT_FAILED || gl.isContextLost()) {
        throw new Error(`${context}: GPU fence failed, WebGL error ${gl.getError()}`);
      }
      if (performance.now() >= deadline) throw new Error(`${context}: GPU frame timed out`);
      await new Promise(resolve => setTimeout(resolve, 1));
    }
  } finally {
    gl.deleteSync(sync);
  }
}

async function snapshot(machine, context, validateCoverage = false) {
  gl.bindFramebuffer(gl.FRAMEBUFFER, target(machine.a).framebuffer);
  const raw = machine.packed ? new Float32Array(513 * 37 * 4) : new Uint8Array(513 * 37 * 4);
  gl.readPixels(0, 0, 513, 37, gl.RGBA, machine.packed ? gl.FLOAT : gl.UNSIGNED_BYTE, raw);
  const byte = offset => {
    const value = machine.packed ? Math.round(raw[offset] * 255) : raw[offset];
    if (!Number.isInteger(value) || value < 0 || value > 255) {
      throw new Error(`${context}: invalid state byte at ${offset}: ${raw[offset]}`);
    }
    return value;
  };
  const countOffset = (34 * 513 + 512) * 4;
  const count = byte(countOffset) | (byte(countOffset + 1) << 8);
  if (count > 512) throw new Error(`Invalid journal count: ${count}`);
  const journal = new Uint32Array(count * 2);
  const bits = machine.packed ? new Uint32Array(raw.buffer) : null;
  const unpack = offset => raw[offset] === 0 ? 0 :
    ((bits[offset] - 0x3F800000) >>> 13) |
    (((bits[offset + 1] - 0x3F800000) >>> 13) << 13);
  for (let index = 0; index < count; index += 1) {
    if (machine.packed) {
      const offset = (34 * 513 + (index >> 1)) * 4 + (index & 1) * 2;
      const low = (bits[offset] - 0x3F800000) >>> 13;
      const high = (bits[offset + 1] - 0x3F800000) >>> 13;
      const entry = low | (high << 13);
      journal[index * 2] = entry & 0x3FFFF;
      journal[index * 2 + 1] = entry >>> 18;
    } else {
      const offset = (34 * 513 + index) * 4;
      journal[index * 2] = raw[offset] | (raw[offset + 1] << 8) | (raw[offset + 3] << 16);
      journal[index * 2 + 1] = raw[offset + 2];
    }
  }
  if (machine.packed && validateCoverage) {
    const pages = ((bits[countOffset + 2] - 0x3F800000) >>> 13) |
      (((bits[countOffset + 3] - 0x3F800000) >>> 13) << 13);
    let required = 0;
    for (let index = 0; index < count; index += 1) {
      const key = journal[index * 2];
      required |= 1 << (key < 0x10000
        ? (key < 0xFF80 ? 24 : 25) : ((key >>> 8) ^ (key >>> 9)) % 24);
    }
    if ((pages & required) !== required) {
      throw new Error(`${context}: journal page coverage has a false negative`);
    }
  }
  const state = new Uint8Array(513 * 36 * 4);
  let output = 0;
  for (let row = 0; row < 37; row += 1) {
    if (row === 34) continue;
    for (let index = row * 513 * 4; index < (row + 1) * 513 * 4; index += 1) {
      // Older baselines left cartridge/JOYP metadata unused.
      let value;
      const column = Math.floor(index / 4) % 513;
      if (machine.packedLines && (row === 35 || row === 36) && column < 144) {
        const offset = (35 * 513 + column) * 4;
        const first = unpack(offset), second = unpack(offset + 2);
        const channel = index % 4;
        value = row === 35
          ? channel < 3 ? (first >>> (channel * 8)) & 255 : second & 255
          : channel < 3 ? (second >>> ((channel + 1) * 8)) & 255 : 0;
      } else {
        value = byte(index);
      }
      state[output++] = index === 62 || index === 63 ? 0 : value;
    }
  }
  const result = { state, journal };
  for (const [name, pair] of [["vram", machine.b], ["framebuffer", machine.c]]) {
    gl.bindFramebuffer(gl.FRAMEBUFFER, target(pair).framebuffer);
    const bytes = new Uint8Array(pair.width * pair.height * 4);
    gl.readPixels(0, 0, pair.width, pair.height, gl.RGBA, gl.UNSIGNED_BYTE, bytes);
    result[name] = bytes;
  }
  const error = gl.getError();
  if (error !== gl.NO_ERROR || gl.isContextLost()) {
    throw new Error(`${context}: readback failed, WebGL error ${error}, context lost ${gl.isContextLost()}`);
  }
  gl.bindFramebuffer(gl.FRAMEBUFFER, null);
  await finishFrame(`${context}, readback`);
  return result;
}

function compare(expected, actual, rom, frame) {
  for (const name of Object.keys(expected)) {
    if (expected[name].length !== actual[name].length) {
      throw new Error(`${rom}, frame ${frame}: ${name} length differs`);
    }
    for (let index = 0; index < expected[name].length; index += 1) {
      if (expected[name][index] !== actual[name][index]) {
        throw new Error(`${rom}, frame ${frame}: ${name}[${index}] ` +
          `expected ${expected[name][index]}, got ${actual[name][index]}; ` +
          `CPU expected ${Array.from(expected.state.slice(0, 64))}, ` +
          `actual ${Array.from(actual.state.slice(0, 64))}`);
      }
    }
  }
}

export async function runRegressionTests({
  roms = [
    "cgb_acid2_rom.png",
    "test_roms/blargg_cpu_instrs_01_special.png",
    "test_roms/blargg_cpu_instrs_02_interrupts.png",
    "test_roms/blargg_cpu_instrs_03_op_sp_hl.png",
    "test_roms/blargg_cpu_instrs_09_op_r_r.png",
    "test_roms/blargg_instr_timing.png",
  ],
  checkpoints = [1, 2, 3, 5, 10, 20, 50, 100, 200],
  baselinePacked = false,
  baselinePackedLines = false,
} = {}) {
  if (document.querySelector("#pause").textContent !== "Run") {
    throw new Error("Pause the preview before running regression tests");
  }
  if (!roms.length || !checkpoints.length ||
      checkpoints.some(frame => !Number.isInteger(frame) || frame < 1)) {
    throw new Error("Regression tests need ROMs and positive integer frame checkpoints");
  }
  const expectedPrograms = await loadPrograms("./baseline/");
  const keyboard = makeTexturePair(256, 3);
  let actualPrograms = null;
  const results = [];
  try {
    actualPrograms = await loadPrograms();
    for (const romName of roms) {
      const rom = await loadImageRom(`./${encodeURIComponent(romName)}`);
      let expected = null, actual = null;
      try {
        if (rom.width !== 1024) throw new Error(`Invalid regression ROM width: ${rom.width}`);
        expected = createMachine(expectedPrograms, baselinePacked, baselinePackedLines);
        const snapshots = new Map();
        for (let frame = 0; frame < Math.max(...checkpoints); frame += 1) {
          renderMachine(expected, rom.texture, frame, target(keyboard).texture);
          await finishFrame(`${romName}, frame ${frame + 1}, baseline`);
          if (checkpoints.includes(frame + 1)) {
            snapshots.set(frame + 1, await snapshot(expected, `${romName}, frame ${frame + 1}, baseline`));
          }
        }
        for (const name of ["a", "b", "c"]) destroyTexturePair(expected[name]);
        expected = null;
        actual = createMachine(actualPrograms, true, true);
        let checked = 0;
        for (let frame = 0; frame < Math.max(...checkpoints); frame += 1) {
          renderMachine(actual, rom.texture, frame, target(keyboard).texture);
          await finishFrame(`${romName}, frame ${frame + 1}, packed`);
          if (checkpoints.includes(frame + 1)) {
            compare(snapshots.get(frame + 1),
              await snapshot(actual, `${romName}, frame ${frame + 1}, packed`, true), romName, frame + 1);
            checked += 1;
          }
        }
        results.push({ rom: romName, checkedFrames: checked, result: "identical" });
      } finally {
        for (const machine of [expected, actual]) {
          if (machine) for (const name of ["a", "b", "c"]) destroyTexturePair(machine[name]);
        }
        gl.deleteTexture(rom.texture);
        gl.bindFramebuffer(gl.FRAMEBUFFER, null);
      }
    }
    return results;
  } finally {
    destroyTexturePair(keyboard);
    for (const programs of [expectedPrograms, actualPrograms]) {
      if (programs) for (const program of Object.values(programs)) gl.deleteProgram(program);
    }
  }
}
