// Renders Flippy's window without the game. scene.lua runs the addon's own Engine, View and UI against stand-in frames
// that record what the window asks for; this file lays those frames out the way the game anchors them, draws them in
// a browser and photographs each moment the scene kept.
//
//   node tools/render/render.cjs [out-dir]        (needs: tests/node_modules (fengari) and Playwright)
//
// What differs from the game: the font (Roboto stands in for the game's), spacing that depends on it, item icons
// (plain squares), and the world behind the window. The listings are made up; the prices are the bundled table's.
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..", "..");
const { lua, lauxlib, lualib, to_luastring, to_jsstring } = require(path.join(root, "tests", "node_modules", "fengari"));
let playwright;
try { playwright = require("playwright"); } catch (e) { playwright = require(path.join(process.env.HOME, ".local/opt/unfold-probe/node_modules/playwright")); }

const out = path.resolve(process.argv[2] || path.join(root, "tools", "render", "out"));
fs.mkdirSync(out, { recursive: true });

// ------------------------------------------------------------------ run the scene
const L = lauxlib.luaL_newstate();
lualib.luaL_openlibs(L);
const set = (name, file) => { lua.lua_pushstring(L, to_luastring(fs.readFileSync(path.join(root, file), "utf8"))); lua.lua_setglobal(L, to_luastring(name)); };
set("ENGINE_SRC", "Flippy/Engine.lua"); set("VIEW_SRC", "Flippy/View.lua"); set("UI_SRC", "Flippy/UI.lua");
set("LEAGUE_SRC", "Flippy/League.lua"); set("LEAGUEUI_SRC", "Flippy/LeagueUI.lua");
set("DATA_SRC", "Flippy/Data.lua"); set("VENDOR_SRC", "Flippy/VendorData.lua");
const scene = fs.readFileSync(path.join(__dirname, "scene.lua"), "utf8");
if (lauxlib.luaL_loadbuffer(L, to_luastring(scene), null, to_luastring("@scene.lua")) !== lua.LUA_OK || lua.lua_pcall(L, 0, 0, 0) !== lua.LUA_OK) {
  console.error(to_jsstring(lua.lua_tostring(L, -1))); process.exit(1);
}
lua.lua_getglobal(L, to_luastring("SNAPSHOTS"));
const shots = [];
for (let i = 1; ; i++) {
  lua.lua_rawgeti(L, -1, i);
  if (lua.lua_isnil(L, -1)) { lua.lua_pop(L, 1); break; }
  const get = (k) => { lua.lua_getfield(L, -1, to_luastring(k)); const v = to_jsstring(lua.lua_tostring(L, -1)); lua.lua_pop(L, 1); return v; };
  shots.push({ name: get("name"), caption: get("caption"), json: get("json") });
  lua.lua_pop(L, 1);
}
console.log(`${shots.length} moments: ${shots.map((s) => s.name).join(", ")}`);

// ------------------------------------------------------------------ the page that lays the frames out
const roboto = path.join(process.env.HOME, ".local/opt/unfold-probe/node_modules/@fontsource/roboto/files");
const page = (json) => `<!doctype html><html><head><meta charset="utf-8"><style>
@font-face { font-family: "Stand-in"; src: url("file://${roboto}/roboto-latin-400-normal.woff2"); font-weight: 400; }
@font-face { font-family: "Stand-in"; src: url("file://${roboto}/roboto-latin-700-normal.woff2"); font-weight: 700; }
html, body { margin: 0; background: #2a2219; }
body { background: radial-gradient(ellipse at 30% 20%, #5a4630 0%, #2b2118 55%, #17120d 100%); width: 1000px; height: 700px; position: relative; overflow: hidden; }
.r { position: absolute; box-sizing: border-box; }
.t { position: absolute; white-space: pre; overflow: hidden; text-overflow: ellipsis; font-family: "Stand-in"; letter-spacing: 0.1px;
     text-shadow: 1px 1px 0 #000; display: flex; align-items: center; line-height: 1.1; }
.t.wrap { white-space: normal; align-items: flex-start; }
.icon { background: #3b3a36; border: 1px solid #000; }
</style></head><body><script>
const objs = ${json};
const byId = {}; for (const o of objs) byId[o.id] = o;
const FONT = { GameFontNormal: [12, [1, .82, 0]], GameFontNormalSmall: [10, [1, .82, 0]], GameFontNormalLarge: [16, [1, .82, 0]],
  GameFontNormalHuge: [20, [1, .82, 0]], GameFontHighlight: [12, [1, 1, 1]], GameFontHighlightSmall: [10, [1, 1, 1]],
  GameFontDisable: [12, [.5, .5, .5]], GameFontDisableSmall: [10, [.5, .5, .5]] };
const font = (o) => FONT[o.font] || FONT.GameFontNormal;
const plain = (t) => (t || "").replace(/\\|c[0-9a-fA-F]{8}/g, "").replace(/\\|r/g, "");
const ctx = document.createElement("canvas").getContext("2d");
const textWidth = (o) => { ctx.font = font(o)[0] + 'px "Stand-in"'; return Math.ceil(ctx.measureText(plain(o.text)).width) + 2; };
const memo = {};
function owner(o) { return o.kind === "texture" || o.kind === "font" ? byId[o.parent] : o; }
function rect(o) {
  if (memo[o.id]) return memo[o.id];
  if (o.root) return (memo[o.id] = { l: 0, t: 0, r: 1000, b: 700 });
  const parent = byId[o.parent];
  if (o.all) { const r = rect(o.all === true ? parent : byId[o.all]); return (memo[o.id] = { ...r }); }
  memo[o.id] = { l: 0, t: 0, r: 0, b: 0 };                                  // a loop of anchors draws nothing
  let L = null, R = null, CX = null, T = null, B = null, CY = null;
  for (const p of o.points) {
    const rr = rect(p.rel ? byId[p.rel] : parent);
    const rp = p.relPoint;
    const ax = rp.includes("LEFT") ? rr.l : rp.includes("RIGHT") ? rr.r : (rr.l + rr.r) / 2;
    const ay = rp.startsWith("TOP") ? rr.t : rp.startsWith("BOTTOM") ? rr.b : (rr.t + rr.b) / 2;
    const px = ax + p.x, py = ay - p.y;
    if (p.point.includes("LEFT")) L = px; else if (p.point.includes("RIGHT")) R = px; else CX = px;
    if (p.point.startsWith("TOP")) T = py; else if (p.point.startsWith("BOTTOM")) B = py; else CY = py;
  }
  const natural = o.kind === "font";
  let w = (L !== null && R !== null) ? R - L : (o.w != null ? o.w : natural ? textWidth(o) : 0);
  let h = (T !== null && B !== null) ? B - T : (o.h != null ? o.h : natural ? font(o)[0] + 4 : 0);
  if (!o.points.length) { const pr = rect(parent); L = pr.l; T = pr.t; }
  const l = L !== null ? L : R !== null ? R - w : (CX !== null ? CX - w / 2 : 0);
  const t = T !== null ? T : B !== null ? B - h : (CY !== null ? CY - h / 2 : 0);
  return (memo[o.id] = { l, t, r: l + w, b: t + h });
}
const STRATA = { BACKGROUND: 0, LOW: 1, MEDIUM: 2, HIGH: 3, DIALOG: 4, FULLSCREEN: 5, FULLSCREEN_DIALOG: 6, TOOLTIP: 7 };
const LAYER = { BACKGROUND: 0, BORDER: 1, ARTWORK: 2, OVERLAY: 3, HIGHLIGHT: 4 };
function strata(f) { while (f) { if (f.strata) return STRATA[f.strata] ?? 2; f = byId[f.parent]; } return 2; }
function level(f) { let n = 0; while (f && f.parent) { n++; f = byId[f.parent]; } return n; }
function visible(o) { let f = o; while (f) { if (!f.shown) return false; f = byId[f.parent]; } return true; }
function alpha(o) { let a = 1, f = o; while (f) { a *= f.alpha ?? 1; f = byId[f.parent]; } return a; }
const hex = (c) => "rgba(" + Math.round(c[0] * 255) + "," + Math.round(c[1] * 255) + "," + Math.round(c[2] * 255) + "," + (c[3] ?? 1) + ")";
function colourise(text, base) {
  const esc = (s) => s.replace(/&/g, "&amp;").replace(/</g, "&lt;");
  let html = "", stack = [base], i = 0;
  const re = /\\|c([0-9a-fA-F]{2})([0-9a-fA-F]{6})|\\|r/g; let m;
  while ((m = re.exec(text))) {
    html += '<span style="color:' + stack[stack.length - 1] + '">' + esc(text.slice(i, m.index)) + "</span>";
    if (m[0] === "|r") { if (stack.length > 1) stack.pop(); } else stack.push("#" + m[2]);
    i = re.lastIndex;
  }
  return "<span>" + html + '<span style="color:' + stack[stack.length - 1] + '">' + esc(text.slice(i)) + "</span></span>";   // one flex item: spaces kept
}
const drawn = [];
for (const o of objs) {
  if (o.kind !== "texture" && o.kind !== "font") continue;
  if (!visible(o)) continue;
  const a = alpha(o);
  if (a <= 0.01) continue;
  if (o.kind === "texture" && !o.color && !o.tex) continue;
  if (o.kind === "font" && !plain(o.text)) continue;
  const r = rect(o), f = owner(o);
  if (r.r - r.l <= 0 || r.b - r.t <= 0) continue;
  const z = strata(f) * 1e8 + level(f) * 1e5 + (LAYER[o.layer] ?? 2) * 1e4 + o.id;
  const d = document.createElement("div");
  d.style.cssText = "left:" + r.l + "px;top:" + r.t + "px;width:" + (r.r - r.l) + "px;height:" + (r.b - r.t) + "px;z-index:" + z + ";opacity:" + a;
  if (o.kind === "texture") {
    d.className = "r" + (o.tex ? " icon" : "");
    if (o.color) d.style.background = hex(o.color);
  } else {
    const [size, col] = font(o);
    d.className = "t" + (o.wrap ? " wrap" : "");
    d.style.fontSize = size + "px";
    d.style.justifyContent = o.justify === "RIGHT" ? "flex-end" : o.justify === "LEFT" ? "flex-start" : "center";
    d.style.textAlign = (o.justify || "CENTER").toLowerCase();
    d.innerHTML = colourise(o.text, hex(o.textColor || col));
  }
  document.body.appendChild(d);
  if (r.r - r.l < 990 || r.b - r.t < 690) drawn.push(r);
}
const box = drawn.reduce((b, r) => ({ l: Math.min(b.l, r.l), t: Math.min(b.t, r.t), r: Math.max(b.r, r.r), b: Math.max(b.b, r.b) }),
  { l: 1e9, t: 1e9, r: -1e9, b: -1e9 });
window.__box = box;
</script></body></html>`;

(async () => {
  const browser = await playwright.chromium.launch();
  const ctx = await browser.newContext({ viewport: { width: 1000, height: 700 }, deviceScaleFactor: 2 });
  const p = await ctx.newPage();
  for (const s of shots) {
    const file = path.join(out, s.name + ".html");
    fs.writeFileSync(file, page(s.json));
    await p.goto("file://" + file);
    await p.evaluate(() => document.fonts.ready);
    const b = await p.evaluate(() => window.__box);
    const m = 14;
    const clip = { x: Math.max(0, b.l - m), y: Math.max(0, b.t - m), width: Math.min(1000, b.r + m) - Math.max(0, b.l - m), height: Math.min(700, b.b + m) - Math.max(0, b.t - m) };
    await p.screenshot({ path: path.join(out, s.name + ".png"), clip });
    console.log(`${s.name}.png  ${s.caption}`);
  }
  await browser.close();
})();
