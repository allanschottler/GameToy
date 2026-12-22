"use strict";

(() => {
  if (window.__gametoyTextureLoader) return;
  window.__gametoyTextureLoader = true;

  // ShaderToy only accepts whitelisted media inputs, so the custom image rides
  // on a built-in texture whose image load is swapped for the selected file.
  const CARRIER_ID = "4sf3zn";
  const CARRIER_SRC = "/media/a/32405eb234ec607dc883db7f5f354822fd453a79aca95107c01cfb140b4c9a2a.png";
  const STORAGE_KEY = "gametoy-custom-texture";
  const PASS_NAMES = ["Buffer A", "Buffer B", "Buffer C", "Buffer D", "Image", "Cube A"];
  const ROM_WIDTH = 1024;
  const MAX_ROM_SIZE = 2 * 1024 * 1024;

  const effects = [];
  let replacement = null;
  let storageError = false;
  try { replacement = localStorage.getItem(STORAGE_KEY); } catch (error) { storageError = true; }

  function remember(candidate) {
    if (candidate && typeof candidate.NewTexture === "function" && !effects.includes(candidate)) {
      effects.push(candidate);
    }
  }

  // The editor instance lives in a closure; capture it when Effect is created.
  function wrapEffect() {
    const original = window.Effect;
    if (typeof original !== "function") return false;
    if (original.__gametoyTextureLoaderWrapped) return true;
    const proxy = new Proxy(original, {
      construct(target, args, newTarget) {
        const instance = Reflect.construct(target, args, newTarget === proxy ? target : newTarget);
        remember(instance);
        return instance;
      },
      apply(target, self, args) {
        const result = Reflect.apply(target, self, args);
        remember(result);
        remember(self);
        return result;
      },
      get(target, key, receiver) {
        return key === "__gametoyTextureLoaderWrapped" ? true : Reflect.get(target, key, receiver);
      }
    });
    window.Effect = proxy;
    return true;
  }

  if (!wrapEffect()) {
    const observer = new MutationObserver(() => {
      if (wrapEffect()) observer.disconnect();
    });
    observer.observe(document, { childList: true, subtree: true });
  }

  const srcProperty = Object.getOwnPropertyDescriptor(HTMLImageElement.prototype, "src");
  Object.defineProperty(HTMLImageElement.prototype, "src", {
    configurable: true,
    enumerable: srcProperty.enumerable,
    get: srcProperty.get,
    set(value) {
      const swap = replacement && String(value).includes(CARRIER_SRC);
      srcProperty.set.call(this, swap ? replacement : value);
    }
  });

  function findPass(passName) {
    for (let index = effects.length - 1; index >= 0; index -= 1) {
      const effect = effects[index];
      for (let pass = 0; pass < effect.GetNumPasses(); pass += 1) {
        if (effect.GetPassName(pass) === passName) return { effect, pass };
      }
    }
    return null;
  }

  function install(passName, channel, dataUrl) {
    if (effects.length === 0) {
      throw new Error("Editor not captured. Reload this ShaderToy page with the addon enabled.");
    }
    const target = findPass(passName);
    if (!target) throw new Error('This shader has no "' + passName + '" pass.');

    replacement = dataUrl;
    let persisted = true;
    try { localStorage.setItem(STORAGE_KEY, dataUrl); } catch (error) { persisted = false; }

    // Clearing first forces a reload when the channel already uses the carrier.
    const cleared = target.effect.NewTexture(target.pass, channel, null);
    const result = target.effect.NewTexture(target.pass, channel, {
      mType: "texture",
      mID: CARRIER_ID,
      mSrc: CARRIER_SRC,
      mSampler: { filter: "nearest", wrap: "clamp", vflip: "false", srgb: "false", internal: "byte" }
    });
    if (result && result.mFailed) throw new Error("ShaderToy rejected the texture input.");

    // ShaderToy's own UI recompiles when a channel changes type; do the same.
    const needsCompile = (cleared && cleared.mNeedsShaderCompile) || (result && result.mNeedsShaderCompile);
    const compileButton = document.getElementById("sCompile");
    if (needsCompile && compileButton) compileButton.click();
    return persisted;
  }

  function readFile(file) {
    return new Promise((resolve, reject) => {
      const reader = new FileReader();
      reader.onload = () => resolve(reader.result);
      reader.onerror = () => reject(reader.error);
      reader.readAsDataURL(file);
    });
  }

  function pngChunk(type, data) {
    const bytes = new Uint8Array(12 + data.length);
    const view = new DataView(bytes.buffer);
    view.setUint32(0, data.length);
    for (let i = 0; i < 4; i += 1) bytes[4 + i] = type.charCodeAt(i);
    bytes.set(data, 8);
    let crc = 0xffffffff;
    for (let i = 4; i < bytes.length - 4; i += 1) {
      crc ^= bytes[i];
      for (let bit = 0; bit < 8; bit += 1) {
        crc = (crc >>> 1) ^ (0xedb88320 & -(crc & 1));
      }
    }
    view.setUint32(bytes.length - 4, (crc ^ 0xffffffff) >>> 0);
    return bytes;
  }

  async function romToPng(file) {
    if (file.size === 0) throw new Error("The ROM is empty.");
    if (file.size > MAX_ROM_SIZE) {
      throw new Error("This shader supports ROMs up to 2 MiB.");
    }
    const rom = new Uint8Array(await file.arrayBuffer());
    const rowBytes = ROM_WIDTH * 4;
    const height = Math.ceil(rom.length / rowBytes);
    const scanlines = new Uint8Array(height * (rowBytes + 1));
    for (let y = 0; y < height; y += 1) {
      const start = y * (rowBytes + 1) + 1;
      scanlines.fill(255, start, start + rowBytes);
      scanlines.set(rom.subarray(y * rowBytes, (y + 1) * rowBytes), start);
    }
    const header = new Uint8Array(13);
    const headerView = new DataView(header.buffer);
    headerView.setUint32(0, ROM_WIDTH);
    headerView.setUint32(4, height);
    header[8] = 8;
    header[9] = 6;
    const compressed = new Uint8Array(await new Response(
      new Blob([scanlines]).stream().pipeThrough(new CompressionStream("deflate"))
    ).arrayBuffer());
    // Canvas encoding premultiplies alpha and can corrupt the ROM bytes.
    return new Blob([
      new Uint8Array([137, 80, 78, 71, 13, 10, 26, 10]),
      pngChunk("IHDR", header),
      pngChunk("IDAT", compressed),
      pngChunk("IEND", new Uint8Array())
    ], { type: "image/png" });
  }

  function channelUnderPointer(event) {
    for (let channel = 0; channel < 4; channel += 1) {
      const canvas = document.getElementById("myIChannelCanvas" + channel);
      const elements = [
        canvas,
        canvas && canvas.parentElement,
        document.getElementById("myNoInput" + channel),
        document.getElementById("myUnitText" + channel)
      ];
      for (const element of elements) {
        if (!element) continue;
        const rect = element.getBoundingClientRect();
        if (rect.width > 0 && event.clientX >= rect.left && event.clientX <= rect.right &&
            event.clientY >= rect.top && event.clientY <= rect.bottom) {
          return channel;
        }
      }
    }
    return -1;
  }

  function buildPanel() {
    const panel = document.createElement("div");
    panel.id = "gametoyTexturePanel";
    panel.style.cssText =
      "position:fixed;right:12px;bottom:12px;z-index:2147483647;display:flex;flex-direction:column;gap:6px;" +
      "padding:10px 12px;border:1px solid #48f;border-radius:6px;background:#111;color:#fff;" +
      "font:13px sans-serif;box-shadow:0 4px 18px #0008";

    const title = document.createElement("b");
    title.textContent = "GameToy ROM loader";

    const passSelect = document.createElement("select");
    PASS_NAMES.forEach(name => passSelect.add(new Option(name, name)));

    const channelSelect = document.createElement("select");
    for (let channel = 0; channel < 4; channel += 1) {
      channelSelect.add(new Option("iChannel" + channel, String(channel)));
    }

    const fileInput = document.createElement("input");
    fileInput.type = "file";
    fileInput.accept = ".gb,.gbc,.png,image/png";
    fileInput.hidden = true;

    const loadButton = document.createElement("button");
    loadButton.type = "button";
    loadButton.textContent = "Load ROM or PNG";

    const forgetButton = document.createElement("button");
    forgetButton.type = "button";
    forgetButton.textContent = "Forget";

    const status = document.createElement("div");
    status.style.cssText = "max-width:260px;color:#9cf";
    status.textContent = storageError ? "Browser storage unavailable; ROMs won't be remembered." :
      replacement ? "Remembered texture active" : "Select Buffer A / iChannel0, then load a ROM or PNG";

    const row = document.createElement("div");
    row.style.cssText = "display:flex;gap:6px";
    row.append(passSelect, channelSelect);
    const buttons = document.createElement("div");
    buttons.style.cssText = "display:flex;gap:6px";
    buttons.append(loadButton, forgetButton);
    panel.append(title, row, buttons, status, fileInput);

    async function load(file, channel) {
      status.textContent = "Loading " + file.name + "...";
      try {
        const passName = passSelect.value;
        const name = file.name.toLowerCase();
        let texture;
        if (name.endsWith(".gb") || name.endsWith(".gbc")) {
          texture = await romToPng(file);
        } else if (name.endsWith(".png")) {
          texture = file;
        } else {
          throw new Error("Choose a .gb, .gbc, or PNG file.");
        }
        const dataUrl = await readFile(texture);
        const persisted = install(passName, channel, dataUrl);
        status.textContent = file.name + " → " + passName + " iChannel" + channel +
          (persisted ? "" : " (could not save for reload)");
      } catch (error) {
        status.textContent = "Error: " + (error && error.message ? error.message : error);
      }
    }

    loadButton.addEventListener("click", () => fileInput.click());
    fileInput.addEventListener("change", () => {
      const file = fileInput.files[0];
      fileInput.value = "";
      if (file) load(file, Number(channelSelect.value));
    });
    forgetButton.addEventListener("click", () => {
      replacement = null;
      try {
        localStorage.removeItem(STORAGE_KEY);
        status.textContent = "Forgotten. Reload to restore the built-in texture.";
      } catch (error) {
        status.textContent = "Error: could not clear browser storage. Clear the site's storage manually.";
      }
    });

    // Without this, dropping a file anywhere makes Firefox navigate to it.
    document.addEventListener("dragover", event => {
      if (!event.dataTransfer || !Array.from(event.dataTransfer.types).includes("Files")) return;
      event.preventDefault();
      event.dataTransfer.dropEffect = "copy";
    }, true);
    document.addEventListener("drop", event => {
      if (!event.dataTransfer || event.dataTransfer.files.length === 0) return;
      event.preventDefault();
      event.stopPropagation();
      const channel = channelUnderPointer(event);
      if (channel < 0) {
        status.textContent = "Drop the ROM or PNG onto an iChannel box.";
        return;
      }
      channelSelect.value = String(channel);
      load(event.dataTransfer.files[0], channel);
    }, true);

    document.body.appendChild(panel);
  }

  if (document.body) buildPanel();
  else document.addEventListener("DOMContentLoaded", buildPanel, { once: true });
})();
