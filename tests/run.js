// Runs engine_test.lua against Engine.lua in a Lua VM (fengari), and checks that every auction-house
// function and event the addon names exists in Forever's own documentation (ah_api.json).
const fs = require("fs"), path = require("path");
const { lua, lauxlib, lualib, to_luastring, to_jsstring } = require("fengari");
const here = __dirname, addon = path.join(here, "..", "Flippy");
const api = JSON.parse(fs.readFileSync(path.join(here, "ah_api.json"), "utf8"));
const engine = fs.readFileSync(path.join(addon, "Engine.lua"), "utf8");
const ui = fs.readFileSync(path.join(addon, "UI.lua"), "utf8");
let failed = 0;
const fail = (m) => { failed++; console.log("FAIL " + m); };

// 1. static: names that must exist in the game
const used = new Set();
for (const m of engine.matchAll(/\bapi\.([A-Z]\w+)/g)) used.add(m[1]);
for (const m of ui.matchAll(/C_AuctionHouse\.([A-Z]\w+)/g)) used.add(m[1]);
for (const f of used) if (!api.functions.includes(f)) fail(`C_AuctionHouse.${f} is not in Forever's documentation`);
const evBlock = ui.match(/local EVENTS = \{([\s\S]*?)\n\}/)[1];
const events = [...evBlock.matchAll(/"([A-Z_]+)"/g)].map((m) => m[1]);
for (const e of events) if (!api.events.includes(e)) fail(`event ${e} is not in Forever's documentation`);
for (const m of engine.matchAll(/event == "([A-Z_]+)"/g)) {
  if (!api.events.includes(m[1])) fail(`engine handles ${m[1]}, which is not in Forever's documentation`);
  if (!events.includes(m[1])) fail(`engine handles ${m[1]}, but UI.lua never registers it`);
}
if (/[^.\w]goto\s|\/\/|<<|>>|[^~=<>]&[^&]/.test(engine.replace(/--.*$/gm, ""))) fail("Engine.lua uses syntax Lua 5.1 does not have");
console.log(`static: ${used.size} functions and ${events.length} events checked against ${api.functions.length} / ${api.events.length} documented`);

// 2. behaviour, in a Lua VM
const L = lauxlib.luaL_newstate();
lualib.luaL_openlibs(L);
const set = (name, value) => { lua.lua_pushstring(L, to_luastring(value)); lua.lua_setglobal(L, to_luastring(name)); };
set("ENGINE_SRC", engine);
const luaSet = (xs) => "{" + xs.map((x) => `["${x}"]=true`).join(",") + "}";
const prelude = `API_FUNCS=${luaSet(api.functions)} API_RESTRICTED=${luaSet(api.needs_hardware_event)}\n`;
const test = fs.readFileSync(path.join(here, "engine_test.lua"), "utf8");
if (lauxlib.luaL_loadbuffer(L, to_luastring(prelude + test), null, to_luastring("@engine_test.lua")) !== lua.LUA_OK ||
    lua.lua_pcall(L, 0, 1, 0) !== lua.LUA_OK) {
  fail(to_jsstring(lua.lua_tostring(L, -1)));
} else {
  failed += lua.lua_tointeger(L, -1);
}
// 2b. the window's wiring, against hollow frames
set("UI_SRC", ui);
set("VIEW_SRC", fs.readFileSync(path.join(addon, "View.lua"), "utf8"));
set("LEAGUE_SRC", fs.readFileSync(path.join(addon, "League.lua"), "utf8"));
set("LEAGUEUI_SRC", fs.readFileSync(path.join(addon, "LeagueUI.lua"), "utf8"));
const smoke = fs.readFileSync(path.join(here, "ui_smoke.lua"), "utf8");
if (lauxlib.luaL_loadbuffer(L, to_luastring(smoke), null, to_luastring("@ui_smoke.lua")) !== lua.LUA_OK ||
    lua.lua_pcall(L, 0, 1, 0) !== lua.LUA_OK) {
  fail(to_jsstring(lua.lua_tostring(L, -1)));
} else {
  failed += lua.lua_tointeger(L, -1);
  console.log("window wiring: run against hollow frames");
}
lua.lua_settop(L, 0);
// 3. the other files at least compile, and the generated price table has the shape the engine reads
// the Vendor tab's table: compiles, and has the shape the engine reads
{
  const vsrc = fs.readFileSync(path.join(addon, "VendorData.lua"), "utf8");
  const shape = `local n = 0 for id, r in pairs(FlippyVendors.items) do n = n + 1
    assert(type(id) == "number" and #r == 9 and r[1] >= 1 and r[2] == 0 and r[3] == 0 and r[4] == 0 and type(r[5]) == "string" and type(r[6]) == "string", "bad vendor row " .. id .. " (worth and sales come from the house tables)") end
    assert(n > 0, "no vendor goods") return n`;
  if (lauxlib.luaL_loadbuffer(L, to_luastring(vsrc), null, to_luastring("@VendorData.lua")) !== lua.LUA_OK ||
      lua.lua_pcall(L, 0, 0, 0) !== lua.LUA_OK || lauxlib.luaL_loadstring(L, to_luastring(shape)) !== lua.LUA_OK ||
      lua.lua_pcall(L, 0, 1, 0) !== lua.LUA_OK) fail("VendorData.lua: " + to_jsstring(lua.lua_tostring(L, -1)));
  else console.log(`VendorData.lua: ${lua.lua_tointeger(L, -1)} vendor goods`);
  lua.lua_settop(L, 0);
}
for (const [name, src] of [["UI.lua", ui], ["View.lua", fs.readFileSync(path.join(addon, "View.lua"), "utf8")],
                           ["LeagueUI.lua", fs.readFileSync(path.join(addon, "LeagueUI.lua"), "utf8")]]) {
  if (name === "LeagueUI.lua" && /[^.\w]goto\s|\/\/|<<|>>|[^~=<>]&[^&]/.test(src.replace(/--.*$/gm, ""))) fail(name + " uses syntax Lua 5.1 does not have");
  if (lauxlib.luaL_loadbuffer(L, to_luastring(src), null, to_luastring("@" + name)) !== lua.LUA_OK) fail(to_jsstring(lua.lua_tostring(L, -1)));
  lua.lua_settop(L, 0);
}
// Flippy League: its own Lua state, with a stand-in for the game's bit library (bitlib: band, bxor, ...)
{
  const L = lauxlib.luaL_newstate();
  lualib.luaL_openlibs(L);
  const league = fs.readFileSync(path.join(addon, "League.lua"), "utf8");
  if (/[^.\w]goto\s|\/\/|<<|>>|[^~=<>]&[^&]/.test(league.replace(/--.*$/gm, ""))) fail("League.lua uses syntax Lua 5.1 does not have");
  lua.lua_pushstring(L, to_luastring(league)); lua.lua_setglobal(L, to_luastring("LEAGUE_SRC"));
  const shim = `bit = {}
    local function i(x)                     -- as signed 32-bit, as the game's library may answer
      x = math.floor(x) % 4294967296
      if x >= 2147483648 then x = x - 4294967296 end
      return math.tointeger(x)
    end
    function bit.band(a, b) return i(a) & i(b) end
    function bit.bxor(a, b) return i(a) ~ i(b) end
    function bit.bor(a, b) return i(a) | i(b) end`;
  const test = fs.readFileSync(path.join(here, "league_test.lua"), "utf8");
  if (lauxlib.luaL_loadbuffer(L, to_luastring(shim + "\n" + test), null, to_luastring("@league_test.lua")) !== lua.LUA_OK ||
      lua.lua_pcall(L, 0, 1, 0) !== lua.LUA_OK) {
    fail(to_jsstring(lua.lua_tostring(L, -1)));
  } else {
    failed += lua.lua_tointeger(L, -1);
  }
  lua.lua_settop(L, 0);
}
// the price files: Flippy's own Data.lua (item facts, and before 1.3.0 one bundled table), then each region's
// load-on-demand addon with one table per house. Every table has the rows the engine reads. A fresh Lua state:
// nothing the window test left behind counts.
{
  const L = lauxlib.luaL_newstate();
  lualib.luaL_openlibs(L);
  const files = [["Data.lua", path.join(addon, "Data.lua")]];
  for (const r of ["EU", "US"]) {
    const toc = path.join(addon, "..", `Flippy_${r}`, `Flippy_${r}.toc`);
    if (!fs.existsSync(toc)) { fail(`Flippy_${r} is missing`); continue; }
    const t = fs.readFileSync(toc, "utf8");
    if (!/## LoadOnDemand: 1/.test(t) || !/## Dependencies: Flippy/.test(t)) fail(`Flippy_${r}.toc must be load-on-demand and need Flippy`);
    const main = fs.readFileSync(path.join(addon, "Flippy.toc"), "utf8").match(/## Interface: (.*)/)[1];
    if (!t.includes(`## Interface: ${main}`)) fail(`Flippy_${r}.toc must name the same game versions as Flippy.toc (${main})`);
    files.push([`Flippy_${r}/Data.lua`, path.join(addon, "..", `Flippy_${r}`, "Data.lua")]);
  }
  for (const [name, file] of files) {
    if (lauxlib.luaL_loadbuffer(L, to_luastring(fs.readFileSync(file, "utf8")), null, to_luastring("@" + name)) !== lua.LUA_OK ||
        lua.lua_pcall(L, 0, 0, 0) !== lua.LUA_OK) fail(name + ": " + to_jsstring(lua.lua_tostring(L, -1)));
    lua.lua_settop(L, 0);
  }
  const shape = `
    local function rows(items, where)
      local n = 0
      for id, r in pairs(items) do n = n + 1
        assert(type(id) == "number" and #r >= 6 and #r <= 8 and r[1] >= 0 and r[2] > 0 and type(r[5]) == "string"
          and (r[6] == 0 or r[6] == 1) and (r[7] == nil or r[7] == 0 or r[7] == 1) and (r[8] == nil or r[8] > 0), "bad row " .. id .. " in " .. where)
      end
      return n
    end
    assert(FlippyData and FlippyData.exports == nil, "Flippy's Data.lua")
    for id in pairs(FlippyData.novendor or {}) do assert(not (FlippyData.sell or {})[id], "a vendor refuses " .. id .. ": no vendor price") end
    local houses, items = 0, FlippyData.items and rows(FlippyData.items, "Data.lua") or 0
    for slug, h in pairs(FlippyHouses or {}) do
      houses = houses + 1
      assert((h.region == "EU" or h.region == "US") and (h.faction == "Alliance" or h.faction == "Horde") and type(h.label) == "string", "house " .. slug)
      items = items + rows(h.items, slug)
      for id, v in pairs(h.vendor or {}) do assert(#v == 3 and v[1] > 0, "vendor good " .. id .. " in " .. slug) end
    end
    assert(items > 0, "no prices anywhere")
    return houses * 100000 + items`;
  if (lauxlib.luaL_loadstring(L, to_luastring(shape)) !== lua.LUA_OK || lua.lua_pcall(L, 0, 1, 0) !== lua.LUA_OK) {
    fail("price files: " + to_jsstring(lua.lua_tostring(L, -1)));
  } else {
    const v = lua.lua_tointeger(L, -1);
    console.log(`price files: ${Math.floor(v / 100000)} house tables, ${v % 100000} rows${Math.floor(v / 100000) === 0 ? " (only the table bundled in Data.lua)" : ""}`);
  }
  lua.lua_settop(L, 0);
}
console.log(failed ? `addon tests: ${failed} FAILED` : "addon tests: ok");
process.exit(failed ? 1 : 0);
