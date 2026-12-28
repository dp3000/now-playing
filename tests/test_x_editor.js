// Run with node --test tests/test_x_editor.js. No network or real browser is used.
const assert = require("node:assert/strict");
const { readFileSync } = require("node:fs");
const test = require("node:test");
const vm = require("node:vm");

const source = readFileSync(require.resolve("../x_editor.js"), "utf8");

function hiddenTab() {
  const listeners = new Map();
  const timers = new Set();
  const native = { requestAnimationFrame: () => 1, cancelAnimationFrame: () => {} };
  const window = { ...native };
  const location = { origin: "https://x.com", pathname: "/test" };
  const document = {
    hidden: true,
    querySelector(selector) {
      if (selector.startsWith("nav ")) return { pathname: "/test" };
      if (selector.includes("/settings/profile")) return { click() {} };
      if (selector.includes("/header_photo")) return { src: "https://pbs.twimg.com/profile_banners/2/3" };
      if (selector.includes("/photo")) return { src: "https://pbs.twimg.com/profile_images/1/avatar.jpg" };
    },
    querySelectorAll: () => [],
    addEventListener(type, fn) {
      if (!listeners.has(type)) listeners.set(type, new Set());
      listeners.get(type).add(fn);
    },
    removeEventListener: (type, fn) => listeners.get(type).delete(fn),
  };
  const editor = vm.runInNewContext(`(${source})`, {
    document, window, URL, location,
    setTimeout(fn) { timers.add(fn); return fn; },
    clearTimeout: fn => timers.delete(fn),
  });
  const call = (session, action) => JSON.parse(editor({
    handle: "test", session, action, before: { avatar: "1", header: "2/3" },
  }));
  function assertClean() {
    for (const handlers of listeners.values()) assert.equal(handlers.size, 0);
    assert.equal(timers.size, 0);
    assert.equal(window.requestAnimationFrame, native.requestAnimationFrame);
    assert.equal(window.cancelAnimationFrame, native.cancelAnimationFrame);
  }
  return { call, assertClean, listeners, timers, window, document, location };
}

test("a new edit cleans up an abandoned hidden-tab edit before installing its guards", () => {
  const { call, assertClean, listeners, timers, window } = hiddenTab();
  assert.ok(call("abandoned", "open").ok);
  window.requestAnimationFrame(() => {});
  assert.equal(timers.size, 2); // Frame fallback and expiry
  assert.ok(call("replacement", "open").ok);
  for (const type of ["pointerdown", "keydown", "paste", "visibilitychange"]) {
    assert.equal(listeners.get(type).size, 1, type);
  }
  assert.equal(timers.size, 1);
  assert.match(call("abandoned", "ready").error, /Lost the X edit session/);

  // The replacement must still notice user input and restore the native frame functions.
  for (const fn of listeners.get("keydown")) fn({ isTrusted: true, target: { closest: () => true } });
  assert.match(call("replacement", "ready").error, /User took over/);
  assertClean();
});

test("a rejected stage releases listeners and frame hooks immediately", () => {
  const { call, assertClean, document, location } = hiddenTab();
  assert.ok(call("edit", "open").ok);
  const save = {
    innerText: "Save", disabled: true,
    getBoundingClientRect: () => ({ width: 40 }), getAttribute: () => null,
  };
  const dialog = {
    querySelector: () => ({}),
    querySelectorAll: selector => selector === "button" ? [save] : [],
  };
  location.pathname = "/settings/profile";
  document.querySelectorAll = () => [dialog];
  assert.ok(call("edit", "ready").ok);
  save.disabled = false;
  assert.match(call("edit", "staged").error, /Incorrect X images staged/);
  assertClean();
  assert.match(call("edit", "save").error, /Lost the X edit session/);
});
