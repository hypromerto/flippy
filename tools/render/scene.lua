-- Runs Flippy's own Engine.lua, View.lua and UI.lua against stand-in frames that record what the window asks for
-- (sizes, anchors, colours, texts), drives a made-up auction house through a few rounds, and keeps the window's state
-- at chosen moments as JSON (SNAPSHOTS). render.cjs lays those out in a browser and photographs them.
-- Globals from render.cjs: ENGINE_SRC, LEAGUE_SRC, VIEW_SRC, LEAGUEUI_SRC, UI_SRC, DATA_SRC, VENDOR_SRC. Prices are the bundled table's;
-- the listings are made up.

-- ---------------------------------------------------------------- stand-in frames that remember everything
local objs = {}
local FONTS = {}
for _, n in ipairs({ "GameFontNormal", "GameFontNormalSmall", "GameFontNormalLarge", "GameFontNormalHuge",
                     "GameFontHighlight", "GameFontHighlightSmall", "GameFontDisable", "GameFontDisableSmall" }) do
  FONTS[n] = { name = n } _G[n] = FONTS[n]
end
local function plainText(t) return (tostring(t or ""):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")) end

local M = {}
M.__index = function(o, k)
  local f = M[k]
  if f then return f end
  if type(k) == "string" and k:match("^%u") then return function() end end   -- any other frame function: does nothing
  return nil
end
local function new(kind, parent, extra)
  local o = setmetatable({ id = #objs + 1, kind = kind, parent = parent, points = {}, shown = true, alpha = 1, scripts = {} }, M)
  for k, v in pairs(extra or {}) do o[k] = v end
  objs[#objs + 1] = o
  return o
end
function M.SetSize(o, w, h) o.w, o.h = w, h end
function M.SetWidth(o, w) o.w = w end
function M.SetHeight(o, h) o.h = h end
function M.GetWidth(o) return o.w or 0 end
function M.GetHeight(o) return o.h or 0 end
function M.SetPoint(o, point, a, b, c, d)
  local rel, relPoint, x, y
  if type(a) == "number" then x, y = a, b
  elseif a == nil and type(b) == "string" then rel, relPoint, x, y = nil, b, c, d
  else
    rel = a
    if type(b) == "string" then relPoint, x, y = b, c, d else x, y = b, c end
  end
  if type(rel) == "string" then rel = _G[rel] end
  o.points[#o.points + 1] = { point = point, rel = rel, relPoint = relPoint or point, x = x or 0, y = y or 0 }
end
function M.ClearAllPoints(o) o.points, o.all = {}, nil end
function M.SetAllPoints(o, rel) o.all = rel or o.parent or true end
function M.GetPoint(o) local p = o.points[1] if p then return p.point, p.rel, p.relPoint, p.x, p.y end end
function M.SetColorTexture(o, r, g, b, a) o.color = { r, g, b, a or 1 } o.tex = nil end
function M.SetTexture(o, t) o.tex = t end
function M.SetText(o, t) o.text = t end
function M.GetText(o) return o.text end
function M.SetTextColor(o, r, g, b, a) o.textColor = { r, g, b, a or 1 } end
function M.SetFontObject(o, f) o.font = type(f) == "table" and f.name or f end
function M.SetJustifyH(o, j) o.justify = j end
function M.SetWordWrap(o, w) o.wrap = w end
function M.SetAlpha(o, a) o.alpha = a end
function M.GetAlpha(o) return o.alpha end
function M.SetScale(o, s) o.scale = s end
function M.Show(o) o.shown = true end
function M.Hide(o) o.shown = false end
function M.IsShown(o) return o.shown end
function M.IsVisible(o) local f = o while f do if not f.shown then return false end f = f.parent end return true end
function M.SetFrameStrata(o, s) o.strata = s end
function M.SetScript(o, n, f) o.scripts[n] = f end
function M.GetScript(o, n) return o.scripts[n] end
function M.HookScript(o, n, f) local old = o.scripts[n] o.scripts[n] = function(...) if old then old(...) end f(...) end end
function M.GetStringWidth(o) return #plainText(o.text) * 5.6 end
function M.CreateTexture(o, name, layer) return new("texture", o, { layer = layer or "ARTWORK" }) end
function M.CreateFontString(o, name, layer, font) return new("font", o, { layer = layer or "OVERLAY", font = font or "GameFontNormal" }) end

CreateFrame = function(kind, name, parent, template)
  local k = (kind == "Button" and "button") or (kind == "EditBox" and "editbox") or "frame"
  local o = new(k, parent or UIParent, { template = template })
  if name then _G[name] = o end
  return o
end
UIParent = new("frame", nil, { w = 1000, h = 700, isRoot = true })
GameTooltip = CreateFrame("Frame", "GameTooltip")

-- the window's state as JSON
local function enc(v)
  local t = type(v)
  if t == "nil" then return "null" elseif t == "boolean" then return tostring(v)
  elseif t == "number" then return (v ~= v or v == math.huge or v == -math.huge) and "0" or string.format("%.4f", v):gsub("%.?0+$", "")
  elseif t == "string" then return '"' .. v:gsub('[%c"\\]', function(c) return string.format("\\u%04x", c:byte()) end) .. '"'
  end
  return "null"
end
local function dump()
  local out = {}
  for _, o in ipairs(objs) do
    local pts = {}
    for _, p in ipairs(o.points) do
      pts[#pts + 1] = string.format('{"point":%s,"rel":%s,"relPoint":%s,"x":%s,"y":%s}', enc(p.point),
        enc(type(p.rel) == "table" and p.rel.id or nil), enc(p.relPoint), enc(p.x), enc(p.y))
    end
    local function col(c) return c and string.format("[%s,%s,%s,%s]", enc(c[1]), enc(c[2]), enc(c[3]), enc(c[4])) or "null" end
    out[#out + 1] = string.format('{"id":%d,"kind":%s,"parent":%s,"layer":%s,"strata":%s,"points":[%s],"all":%s,"w":%s,"h":%s,' ..
      '"shown":%s,"alpha":%s,"color":%s,"tex":%s,"text":%s,"font":%s,"textColor":%s,"justify":%s,"wrap":%s,"scale":%s,"root":%s}',
      o.id, enc(o.kind), enc(o.parent and o.parent.id or nil), enc(o.layer), enc(o.strata), table.concat(pts, ","),
      enc(type(o.all) == "table" and o.all.id or (o.all and true or nil)), enc(o.w), enc(o.h), enc(o.shown), enc(o.alpha),
      col(o.color), enc(o.tex and tostring(o.tex) or nil), enc(o.text), enc(o.font), col(o.textColor), enc(o.justify),
      enc(o.wrap), enc(o.scale), enc(o.isRoot or nil))
  end
  return "[" .. table.concat(out, ",") .. "]"
end
SNAPSHOTS = {}
local function snapshot(name, caption) SNAPSHOTS[#SNAPSHOTS + 1] = { name = name, caption = caption, json = dump() } end

-- ---------------------------------------------------------------- the game around the window
local clock = 1000
local money = 482 * 10000 + 6500
GetTime = function() return clock end
time = function() return 1766040000 + math.floor(clock) end
date = function(fmt, t) return os.date(((fmt or "%c"):gsub("^!", "")), math.floor(t or time())) end
GetMoney = function() return money end
UnitName = function() return "Aslan" end
GetRealmName = function() return "Normal" end
UnitFactionGroup = function() return "Alliance" end
GetCurrentRegion = function() return 3 end
GetBindingKey = function(name) return ({ FLIPPY_BUY = "F1", FLIPPY_POST = "F2", FLIPPY_TOGGLE = "F3", FLIPPY_CANCEL = "F4" })[name] end
GetBindingAction = function() return nil end
SlashCmdList = {}
print = function() end
PlaySound = function() end
SOUNDKIT = {}
FlashClientIcon = function() end
C_AddOns = { LoadAddOn = function() return false, "MISSING" end, GetAddOnMetadata = function() return "1.4.0" end }
Enum = { AuctionHouseSortOrder = { Price = 0, Name = 1, Buyout = 2 }, AuctionHouseFilter = { CommonQuality = 1 },
         BagIndex = { Backpack = 0, ReagentBag = 5 } }
local bagsAt = { [0] = {}, [5] = {} }
C_Container = {
  GetContainerNumSlots = function(b) return bagsAt[b] and 16 or 0 end,
  GetContainerItemID = function(b, s) return bagsAt[b] and bagsAt[b][s] and bagsAt[b][s][1] end,
  GetContainerItemInfo = function(b, s) local x = bagsAt[b] and bagsAt[b][s] return x and { stackCount = x[2], isLocked = false } end,
}
ItemLocation = { CreateFromBagAndSlot = function(self, b, s) return { bag = b, slot = s } end }
C_Item = {
  GetItemIconByID = function(id) return "icon:" .. id end,
  GetItemInfo = function(id) local d = FlippyData.items[id] return d and d[5], nil, 1 end,
  GetItemNameByID = function(id) local d = FlippyData.items[id] return d and d[5] end,
}
GetInboxNumItems = function() return 0, 0 end
-- Flippy League: the server's clock (set by the league scenes below), a guild, addon messages kept for the scene to
-- hand to the other players' copies, private channels
local serverAt = 1797206400                                  -- week 0's lock; moved by the league scenes
GetServerTime = function() return serverAt + math.floor(clock) end
GetNormalizedRealmName = function() return "Normal" end
IsInGuild = function() return true end
GetGuildInfo = function() return "Silver Ledger", "Member", 3 end
local outbox = {}
C_ChatInfo = { RegisterAddonMessagePrefix = function() return true end,
               SendAddonMessage = function(_, text, kind, target) outbox[#outbox + 1] = { from = "Aslan-Normal", text = text, to = kind == "WHISPER" and target or nil } end }
local channels = {}
JoinPermanentChannel = function(name) channels[name] = 7 end
GetChannelName = function(name) return channels[name] or 0 end

-- the auction house: browse pages, and each item's listings
local ah = { pages = {}, page = 0, levels = {}, asked = nil, more = false, purchase = nil }
C_AuctionHouse = {
  IsThrottledMessageSystemReady = function() return true end,
  SendBrowseQuery = function() ah.page, ah.browse, ah.more = 1, {}, false ah.wantPage = true end,
  GetBrowseResults = function() return ah.browse end,
  HasFullBrowseResults = function() return ah.page >= #ah.pages end,
  RequestMoreBrowseResults = function() ah.wantPage = true ah.page = ah.page + 1 end,
  SendSearchQuery = function(key) ah.asked = key end,
  GetNumCommoditySearchResults = function(id) return #(ah.levels[id] or {}) end,
  GetCommoditySearchResultInfo = function(id, i)
    local l = ah.levels[id][i]
    return { itemID = id, quantity = l[2], unitPrice = l[1], numOwnerItems = l[3] or 0, containsOwnerItem = (l[3] or 0) > 0,
             containsAccountItem = false, auctionID = id * 100 + i }
  end,
  GetNumItemSearchResults = function() return 0 end,
  StartCommoditiesPurchase = function(id, q) ah.purchase = { id = id, q = q } end,
  ConfirmCommoditiesPurchase = function() end, CancelCommoditiesPurchase = function() end,
  SupportsCopperValues = function() return true end,
  CalculateCommodityDeposit = function(id, d, q) return math.floor(((FlippyData.sell or {})[id] or 40) * 0.05 * 4 * q) end,
  QueryOwnedAuctions = function() ah.askedOwned = true end,
  GetNumOwnedAuctions = function() return 0 end, GetOwnedAuctionInfo = function() return nil end,
  HasFullOwnedAuctionResults = function() return true end,
  PostCommodity = function() return false end, CanCancelAuction = function() return true end, GetCancelCost = function() return 0 end,
  GetItemKeyFromItem = function(loc) return nil end,
}

-- TradeSkillMaster, which Flippy needs for prices: here it answers with the bundled table's own figures
TSM_API = { GetCustomPriceValue = function(source, item)
  local d = FlippyData and FlippyData.items and FlippyData.items[tonumber(item:match("^i:(%d+)$"))]
  if not d then return nil end
  return ({ DBMarket = d[2], ["1000*DBRegionSaleRate"] = d[3] * 10, ["100*DBRegionSoldPerDay"] = d[4] * 100 })[source]
end }

-- ---------------------------------------------------------------- the addon
assert(load(DATA_SRC, "=Data.lua"))()
assert(load(VENDOR_SRC, "=VendorData.lua"))()
local ns = {}
assert(load(ENGINE_SRC, "=Engine.lua"))("Flippy", ns)
assert(load(LEAGUE_SRC, "=League.lua"))("Flippy", ns)
assert(load(VIEW_SRC, "=View.lua"))("Flippy", ns)
assert(load(LEAGUEUI_SRC, "=LeagueUI.lua"))("Flippy", ns)
assert(load(UI_SRC, "=UI.lua"))("Flippy", ns)
local loader
for _, o in ipairs(objs) do if o.scripts.OnEvent then loader = o end end
local function fire(event, a, b) loader.scripts.OnEvent(loader, event, a, b) end
local function frames() local n = 0 for _, o in ipairs(objs) do if o.scripts.OnUpdate then n = n + 1 o.scripts.OnUpdate(o, 0.25) end end end
local function step(dt) clock = clock + dt frames() end
local function click(caption)
  for _, o in ipairs(objs) do
    if rawget(o, "caption") == caption and o.scripts.OnClick and o:IsVisible() then o.scripts.OnClick(o) return true end
  end
end
local function tab(title)
  for _, o in ipairs(objs) do if rawget(o, "title") == title and o.scripts.OnClick then o.scripts.OnClick(o) return end end
end

-- the market: busy commodities of the bundled table, as Flippy's own sweeps would find them
local items = {}
for id, d in pairs(FlippyData.items) do
  if d[6] == 1 and d[7] ~= 1 and d[2] >= 3000 and d[2] <= 60000 and d[4] >= 150 and not d[5]:match("^item %d") then items[#items + 1] = id end
end
table.sort(items)
local roles = {}                                             -- a deal, the whole price fell, no room to resell, gone by the look
local plan = { "deal", "fell", "deal", "thin", "deal", "fell", "empty", "deal", "thin", "fell", "deal", "thin", "empty", "fell",
               "deal", "thin", "fell", "empty" }
for i, role in ipairs(plan) do roles[items[i * 3]] = role end
local function market(round)
  local rows = {}
  for id, role in pairs(roles) do
    local w = FlippyData.items[id][2]
    if round == 3 and role == "deal" then role = "normal" end
    local lv
    if role == "deal" then lv = { { math.floor(w * 0.62), 4 + id % 9 }, { math.floor(w * 0.97), 60 } }
    elseif role == "fell" then lv = { { math.floor(w * 0.7), FlippyData.items[id][4] }, { math.floor(w * 0.9), 40 } }
    elseif role == "thin" then lv = { { math.floor(w * 0.7), 3 }, { math.floor(w * 0.72), 80 } }
    elseif role == "empty" then lv = { { math.floor(w * 1.02), 50 } }
    else lv = { { math.floor(w * 0.98), 120 } } end
    ah.levels[id] = lv
    local shown = role == "empty" and math.floor(w * 0.66) or lv[1][1]
    rows[#rows + 1] = { itemKey = { itemID = id, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 }, minPrice = shown,
                        totalQuantity = lv[1][2], containsOwnerItem = false }
  end
  table.sort(rows, function(a, b) return a.itemKey.itemID < b.itemKey.itemID end)
  -- forty pages: the market's rows among items the table does not hold
  ah.pages = {}
  for p = 1, 40 do
    local page = {}
    for k = 1, 50 do page[#page + 1] = { itemKey = { itemID = 800000 + p * 100 + k, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 },
                                        minPrice = 500, totalQuantity = 5, containsOwnerItem = false } end
    ah.pages[p] = page
  end
  for i, r in ipairs(rows) do table.insert(ah.pages[1 + (i * 7) % 40], r) end
end

-- one round, stopped at `stop` = { pages = n } or { looks = n } to take a picture there
local current = 0
local function round(n, stop)
  if n ~= current then market(n) current = n end
  local guard = 0
  while guard < 400 do
    guard = guard + 1
    local e = ns.engine
    if e and e.state == "wait" and not ah.wantPage and not ah.asked and not ah.askedOwned and stop and stop.done and guard > 1 then return end
    if ah.wantPage then
      ah.wantPage = false
      for _, r in ipairs(ah.pages[ah.page] or {}) do ah.browse[#ah.browse + 1] = r end
      step(0.8)
      fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
      if stop and stop.pages and ah.page == stop.pages then return end
    elseif ah.asked then
      local id = ah.asked.itemID
      ah.asked = nil
      step(1.1)
      fire("COMMODITY_SEARCH_RESULTS_UPDATED", id)
      local r = e and e.round
      if stop and stop.looks and r and r.checked == stop.looks then return end
    elseif ah.askedOwned then
      ah.askedOwned = nil
      fire("OWNED_AUCTIONS_UPDATED")
    else
      step(0.5)                                               -- resting, or a new round starting (its query asks for page 1)
    end
  end
end

FlippyDB = { ui = { at = { "TOPLEFT", "TOPLEFT", 20, -20 } } }
fire("ADDON_LOADED", "Flippy")
fire("AUCTION_HOUSE_SHOW")
frames()
snapshot("start", "At the auction house, before Start")
click("Start")
round(1, { done = true })
round(2, { pages = 12 })
frames()
snapshot("sweep", "Reading every listing (step 1 of 2), with the last round's deals")
round(2, { looks = 6 })
frames()
snapshot("checking", "Checking the cheap listings (step 2 of 2)")
round(2, { done = true })
round(3, { done = true })
frames()
snapshot("nodeals", "A round with no deals says why")
click("Settings")
frames()
snapshot("settings", "Settings")


-- ---------------------------------------------------------------- Flippy League: a guild of five over six weeks
-- Aslan (this window) and four guildmates, each with their own copy of League.lua; every message any of them sends
-- reaches the others. Prices are the bundled table's, moved a few percent each week. Shown on a Wednesday: week 6
-- live, January's season with its two final weeks, December's champion, and the picks for week 7 half made.
local League = ns.League
local move = {}
local tsmAsk = TSM_API.GetCustomPriceValue
TSM_API.GetCustomPriceValue = function(source, item)
  local v = tsmAsk(source, item)
  local id = tonumber(item:match("^i:(%d+)$"))
  if v and source == "DBMarket" then return math.floor(v * (move[id] or 1) + 0.5) end
  return v
end
local goods = {}
for id, d in pairs(FlippyData.items) do
  if d[6] == 1 and d[7] ~= 1 and d[2] >= 2000 and d[2] <= 150000 and d[4] >= 60 and not d[5]:match("^item %d") then goods[#goods + 1] = id end
end
table.sort(goods, function(a, b) return FlippyData.items[a][4] > FlippyData.items[b][4] end)
local copies, names = {}, { "Mira", "Dorn", "Kestrel", "Bram" }
for i, n in ipairs(names) do
  local me = n .. "-Normal"
  copies[i] = League.new({}, {
    now = GetServerTime, me = me,
    send = function(_, text) outbox[#outbox + 1] = { from = me, text = text } end,
    whisper = function(to, text) outbox[#outbox + 1] = { from = me, text = text, to = to } end,
    price = function(id) return TSM_API.GetCustomPriceValue("DBMarket", "i:" .. id) end,
    items = function() return FlippyData.items end,
    info = function(id) local d = FlippyData.items[id] return d and { name = d[5], sold = d[4] } end,
    random = function(n2) return math.random(n2) end })
end
local function turns(n)                                     -- everyone ticks; every message reaches everyone else
  for _ = 1, n do
    for _ = 1, 5 do step(0.4) end
    for _, c in ipairs(copies) do c:tick(GetServerTime()) end
    local batch = outbox
    outbox = {}
    for _, m in ipairs(batch) do
      if m.from ~= "Aslan-Normal" and (not m.to or m.to == "Aslan-Normal") then
        loader.scripts.OnEvent(loader, "CHAT_MSG_ADDON", League.PREFIX, m.text, "GUILD", (m.from:gsub("%-Normal$", "")))
      end
      for _, c in ipairs(copies) do
        if c.env.me ~= m.from and (not m.to or m.to == c.env.me) then c:receive(m.text, m.from, GetServerTime()) end
      end
    end
  end
end
local SHARES = { { 50, 50 }, { 40, 30, 30 }, { 40, 20, 20, 20 } }
local function choose(lg, seed, seal)                       -- a member's picks for next week, from a seed
  local lid = lg.store.active
  local d = lg:draft(lid)
  for i = #d, 1, -1 do d[i] = nil end
  local shares = SHARES[1 + seed % 3]
  for k, w in ipairs(shares) do
    local id = goods[1 + (seed * 7 + k * 5) % 14]
    if lg:addPick(lid, id) then
      local p = lg:draft(lid)[#lg:draft(lid)]
      p.w, p.d = w, ((seed + k) % 4 == 0) and "d" or "u"
    end
  end
  lg:evenSplit(lid)
  local dd = lg:draft(lid)
  for k, p in ipairs(dd) do p.w = shares[k] or p.w end
  if seal then lg:seal(lid) end
end
math.randomseed(7)
serverAt = League.lockOf(1) - 3 * 86400 - math.floor(clock)   -- the Friday before week 1
click("Close")                                               -- the settings from the last moment
click("Stop")
FlippyDB.ui.tab = "league"
tab("League")
frames()
snapshot("league-none", "Flippy League: no league yet")
click("Join guild league")
for _, c in ipairs(copies) do c:joinGuild("Silver Ledger") end
turns(20)
local me = ns.league
for r = 1, 7 do
  for i, c in ipairs(copies) do choose(c, r * 11 + i * 3, r < 7 or i <= 2) end
  if r < 7 then choose(me, r * 11 + 2, true) end
  turns(10)
  if r == 7 then break end
  serverAt = League.lockOf(r) + 3600 - math.floor(clock)    -- the lock passes: picks shown, prices noted
  turns(40)
  for k, id in ipairs(goods) do                              -- the market moves before the next lock
    local f = 1 + (((id * 7919 + r * 104729) % 41) - 18) / 220
    move[id] = (move[id] or 1) * f
  end
end
serverAt = League.lockOf(6) + 2 * 86400 + 3 * 3600 - math.floor(clock)   -- Wednesday of week 6
turns(30)
local d = me:draft(me.store.active)                         -- Aslan's picks for week 7: two so far
for i = #d, 1, -1 do d[i] = nil end
me:addPick(me.store.active, goods[2]) me:addPick(me.store.active, goods[9])
me:flip(me.store.active, goods[9])
turns(2)
click("My picks")
frames()
snapshot("league-picks", "My picks for next week: shares, Rise or Fall, sealed until the lock")
click("This week")
frames()
snapshot("league-week", "This week: everyone's picks, live on TSM's prices")
click("Season")
frames()
snapshot("league-season", "The season: every finished week added up")
click("Leagues")
frames()
snapshot("league-leagues", "Your leagues: the guild's, private ones by code")
