// Electron loads this before Obsidian (`electron -r`): the main window is created see-through, so
// that Hyprland can blur what is behind it. The plugin obsidian-hey-computer looks for the flag,
// clears the color that Obsidian paints behind the page and turns the glass of its theme on.
const Module = require("node:module");

// Obsidian takes every path in its arguments for a file to open.
process.argv = process.argv.filter((arg) => arg !== "-r" && arg !== __filename);

const seeThrough = (options) => ({
  ...options,
  transparent: true,
  webPreferences: {
    ...options.webPreferences,
    additionalArguments: [...(options.webPreferences.additionalArguments ?? []), "--obsidian-glass"],
  },
});

const load = Module._load;
let electron;
Module._load = function (id, ...rest) {
  const real = load.call(this, id, ...rest);
  if (id !== "electron") return real;
  if (!electron) {
    // Of its windows, only those with a vault may hold a webview.
    const BrowserWindow = new Proxy(real.BrowserWindow, {
      construct: (Window, [options]) =>
        Reflect.construct(Window, [options?.webPreferences?.webviewTag ? seeThrough(options) : options]),
    });
    electron = new Proxy(real, { get: (target, key) => (key === "BrowserWindow" ? BrowserWindow : target[key]) });
  }
  return electron;
};
