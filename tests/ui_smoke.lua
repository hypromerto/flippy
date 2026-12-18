-- Runs View.lua and UI.lua themselves against a hollow stand-in for the game's frames: a buy, the walk to
-- the mailbox, a post, an undercut and a cancel, driven through the same events, keys and buttons as in
-- game, on every tab, folded and unfolded. The stand-in refuses any frame function outside a short list of
-- the oldest ones, so a misspelt or exotic call fails here. It proves the wiring and the words; it cannot
-- say how the window looks. Globals from run.js: ENGINE_SRC, VIEW_SRC, UI_SRC.
local failures = 0
local out = print
local function check(cond, msg) if not cond then failures = failures + 1 out("FAIL [ui] " .. msg) end end

local KNOWN = {}
for name in ([[SetSize SetWidth SetHeight SetPoint ClearAllPoints SetAllPoints EnableMouse SetMovable RegisterForDrag
  StartMoving StopMovingOrSizing SetFrameStrata SetClampedToScreen SetColorTexture SetTexture SetTextColor SetJustifyH
  SetWordWrap SetAlpha SetScale EnableMouseWheel RegisterEvent SetOwner SetItemByID AddLine
  SetMultiLine SetAutoFocus SetFontObject SetFocus HighlightText GetStringWidth RegisterForClicks SetAttribute SetJustifyV]]):gmatch("%S+") do KNOWN[name] = true end
local frames, printed, clock = {}, {}, 100
local function obj(parent)
  local o = { scripts = {}, shown = true, parent = parent }
  frames[#frames + 1] = o
  return setmetatable(o, { __index = function(_, k)
    if k == "SetScript" then return function(self, n, f) self.scripts[n] = f end end
    if k == "SetText" then return function(self, t) assert(type(t) == "string", "SetText wants a string") self.label = t end end
    if k == "IsShown" then return function(self) return self.shown end end
    if k == "Show" then return function(self) self.shown = true end end
    if k == "Hide" then return function(self) self.shown = false end end
    if k == "GetText" then return function(self) return rawget(self, "label") or "" end end
    if k == "SetFocus" then return function(self) self.focus = true end end
    if k == "ClearFocus" then return function(self) self.focus = false end end
    if k == "HasFocus" then return function(self) return self.focus == true end end
    if k == "GetPoint" then return function() return "TOPLEFT", nil, "TOPLEFT", 40, -120 end end
    if k == "CreateTexture" or k == "CreateFontString" then return function(self) return obj(self) end end
    if KNOWN[k] then return function() end end
    if k:match("^%l") then return nil end                    -- our own fields are lower case; frame functions are not
    error("frame function " .. tostring(k) .. " is not on the list of plain old ones", 2)
  end })
end
local function visible(f) while f do if not f.shown then return false end f = f.parent end return true end
CreateFrame = function(kind, name, parent) return obj(parent) end
UIParent = obj()
GameTooltip = obj()
print = function(s) printed[#printed + 1] = tostring(s) end
GetTime = function() return clock end
time = function() return 1700000000 + clock end
date = function(fmt, t) return os.date("!%H:%M:%S", math.floor(t or (1700000000 + clock))) end
-- the server's clock (Flippy League's weeks lock on Mondays 00:00 UTC; week 0 locked on 2026-12-14), the addon
-- messages the window sends, a guild and the hidden channels of private leagues
local WEEK = 7 * 86400
local serverBase = 1797206400 + 2 * 86400 + 3600              -- Wednesday of week 0
GetServerTime = function() return serverBase + clock end
local addonSent, addonPrefix, channels, leftChannels = {}, nil, {}, {}
C_ChatInfo = {
  RegisterAddonMessagePrefix = function(p) addonPrefix = p return true end,
  SendAddonMessage = function(prefix, text, kind, target)
    assert(prefix == addonPrefix and #text <= 255, "an addon message the game would refuse")
    addonSent[#addonSent + 1] = { text = text, kind = kind, target = target }
    return true
  end,
}
IsInGuild = function() return true end
GetGuildInfo = function() return "Gold Lords", "Member", 5 end
GetNormalizedRealmName = function() return "Normal" end
JoinPermanentChannel = function(name) channels[name] = channels[name] or 5 + #leftChannels end
GetChannelList = function()
  local out = {}
  for name, id in pairs(channels) do out[#out + 1] = id out[#out + 1] = name out[#out + 1] = false end
  return table.unpack(out)
end
GetChannelName = function(name) return channels[name] or 0 end
LeaveChannelByName = function(name) channels[name] = nil leftChannels[#leftChannels + 1] = name end
ChatFrame_RemoveChannel = function() end
DEFAULT_CHAT_FRAME = {}
ChatEdit_InsertLink = function() return false end          -- no chat box open: the game inserts the link nowhere
local money = 100000
GetMoney = function() return money end
UnitName = function() return "Tester" end
GetRealmName = function() return "Normal" end
GetBindingKey = function(name) return name == "FLIPPY_BUY" and "MOUSEWHEELUP" or "F6" end
SlashCmdList = {}
Enum = { AuctionHouseSortOrder = { Price = 0, Name = 1, Buyout = 2 }, AuctionHouseFilter = { CommonQuality = 1 } }
local bagsAt = { [0] = {}, [5] = {} }                       -- [bag][slot] = { id, count }; 5 is the reagent bag
local bags = bagsAt[0]
C_Container = {
  GetContainerNumSlots = function(b) return bagsAt[b] and 4 or 0 end,
  GetContainerItemID = function(b, s) return bagsAt[b] and bagsAt[b][s] and bagsAt[b][s][1] end,
  GetContainerItemInfo = function(b, s) local x = bagsAt[b] and bagsAt[b][s] return x and { stackCount = x[2], isLocked = false } end,
}
ItemLocation = { CreateFromBagAndSlot = function(self, b, s) return { bag = b, slot = s } end }
local ah = { levels = {}, browse = {}, owned = {}, posts = {}, bought = nil, cancelled = nil }
C_AuctionHouse = {
  IsThrottledMessageSystemReady = function() return true end,
  SendBrowseQuery = function() end, GetBrowseResults = function() return ah.browse end,
  HasFullBrowseResults = function() return true end, RequestMoreBrowseResults = function() end,
  SendSearchQuery = function(key) ah.searched = key end,
  GetNumCommoditySearchResults = function() return #ah.levels end,
  GetCommoditySearchResultInfo = function(id, i) return ah.levels[i] end,
  StartCommoditiesPurchase = function(id, q) ah.bought = q end,
  ConfirmCommoditiesPurchase = function() end, CancelCommoditiesPurchase = function() end,
  SupportsCopperValues = function() return true end,
  CalculateCommodityDeposit = function(id, d, q) return 7 * q end,
  QueryOwnedAuctions = function() ah.askedOwned = true end,
  GetNumOwnedAuctions = function() return #ah.owned end, GetOwnedAuctionInfo = function(i) return ah.owned[i] end,
  PostCommodity = function(loc, d, q, p) ah.posts[#ah.posts + 1] = { loc = loc, q = q, p = p, d = d } return false end,
  CanCancelAuction = function() return true end, GetCancelCost = function() return 0 end,
  CancelAuction = function(id) ah.cancelled = id end,
  GetItemKeyFromItem = function(loc) return { itemID = 100, itemLevel = 33, itemSuffix = 0, battlePetSpeciesID = 0, fromBag = loc.slot } end,
}
-- TradeSkillMaster, which Flippy needs for prices: the figures the walk-through's numbers were made for
local tsmFigures = {
  [100] = { DBMarket = 600, ["1000*DBRegionSaleRate"] = 600, ["100*DBRegionSoldPerDay"] = 20000 },      -- the herb
  [101] = { DBMarket = 600, ["1000*DBRegionSaleRate"] = 280, ["100*DBRegionSoldPerDay"] = 600 },        -- the slow herb
  [3421] = { DBMarket = 475, ["1000*DBRegionSaleRate"] = 450, ["100*DBRegionSoldPerDay"] = 600 },       -- wildflowers
}
for i = 4, 30 do tsmFigures[90000 + i] = { DBMarket = 600, ["1000*DBRegionSaleRate"] = 500, ["100*DBRegionSoldPerDay"] = 100 } end
TSM_API = { GetCustomPriceValue = function(source, item)
  local f = tsmFigures[tonumber(item:match("^i:(%d+)$"))]
  return f and f[source]
end }
-- item facts in Flippy itself; prices in the region's load-on-demand addon, one table per house
FlippyData = { made = "2026-11-19T00:22:59Z", margin = 0.2, sell = {}, novendor = {} }
GetCurrentRegion = function() return 3 end                                    -- Europe
UnitFactionGroup = function() return "Alliance" end
local loadedPrices = {}
C_AddOns = C_AddOns or {}
C_AddOns.LoadAddOn = function(name)
  loadedPrices[#loadedPrices + 1] = name
  if name ~= "Flippy_EU" then return false, "MISSING" end
  FlippyHouses = FlippyHouses or {}
  FlippyHouses["eu-normal-alliance"] = { label = "EU Normal Alliance", region = "EU", ruleset = "Normal", faction = "Alliance",
    made = "2026-12-19T10:00:00Z", margin = 0.2, mats = {}, vendor = { [3421] = { 475, 45, 6 } },
    items = { [100] = { 400, 600, 60, 200, "Herb", 1 },
              [101] = { 400, 600, 28, 6, "Slow Herb", 1, 1 } } }                -- a slower seller, off until switched on
  FlippyHouses["eu-normal-horde"] = { label = "EU Normal Horde", region = "EU", ruleset = "Normal", faction = "Horde",
    made = "2026-12-19T10:00:00Z", margin = 0.2, mats = {}, vendor = {}, items = { [100] = { 1, 2, 60, 200, "Herb", 1 } } }
  return true
end

local ns = {}
assert(load(ENGINE_SRC, "=Engine.lua"))("Flippy", ns)
assert(load(LEAGUE_SRC, "=League.lua"))("Flippy", ns)
assert(load(VIEW_SRC, "=View.lua"))("Flippy", ns)
assert(load(LEAGUEUI_SRC, "=LeagueUI.lua"))("Flippy", ns)
assert(load(UI_SRC, "=UI.lua"))("Flippy", ns)
local View = ns.View
local loader
for _, f in ipairs(frames) do if f.scripts.OnEvent then loader = f end end
local function fire(event, a, b) loader.scripts.OnEvent(loader, event, a, b) end
local function draw() clock = clock + 1 for _, f in ipairs(frames) do if f.scripts.OnUpdate then f.scripts.OnUpdate(f, 1) end end end
local function plain(t) return (t:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")) end
local function shown(text)                                  -- is this text on screen, colours aside?
  for _, f in ipairs(frames) do
    local t = rawget(f, "label")
    if t and visible(f) and plain(t):find(text, 1, true) then return true end
  end
  return false
end
local function click(caption)                               -- the first visible button with this caption
  for _, f in ipairs(frames) do
    if rawget(f, "caption") == caption and f.scripts.OnClick and visible(f) then f.scripts.OnClick(f) return true end
  end
  return false
end
local function tab(title)
  for _, f in ipairs(frames) do if rawget(f, "title") == title and f.scripts.OnClick then f.scripts.OnClick(f) draw() return true end end
end
local function level(price, qty, mine)
  return { itemID = 100, quantity = qty, unitPrice = price, numOwnerItems = mine or 0, containsOwnerItem = (mine or 0) > 0,
           containsAccountItem = false }
end
local key = { itemID = 100, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 }
local function cycle(minPrice)                              -- one round: the sweep, then every search answered
  ah.browse = { { itemKey = key, minPrice = minPrice, containsOwnerItem = false } }
  clock = clock + 10 draw()
  fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
  for _ = 1, 5 do
    if ah.askedOwned then ah.askedOwned = nil fire("OWNED_AUCTIONS_UPDATED") end
    if ah.searched then ah.searched = nil fire("COMMODITY_SEARCH_RESULTS_UPDATED", 100) end
  end
  draw()
end

-- the words, without frames
check(View.coins(12345) == "1g 23s" and View.coins(250) == "2s 50c" and View.coins(7) == "7c", "coins")
check(plain(View.signed(-420)) == "-4s 20c" and plain(View.signed(99)) == "+99c", "signed amounts")
check(View.age(4) == "4 s" and View.age(200) == "3 min", "ages")
for _, s in ipairs(View.settings) do
  local v = ns.Engine.DEFAULTS[s.key]
  check(v ~= nil and type(s.text(v)) == "string" and s.step(v, 1) ~= nil and s.step(v, -1) ~= nil, "setting " .. s.key)
end
local setting = {}
for _, s in ipairs(View.settings) do setting[s.key] = s end
check(setting.duration.step(3, 1) == 3 and setting.duration.step(1, -1) == 1, "listing length stays within 2 to 24 hours")
check(setting.alertAt.text(0) == "off" and setting.alertAt.step(0, -1) == 0, "the alert can be switched off")

Enum.BagIndex = { Backpack = 0, ReagentBag = 5 }
FlippyVendors = { made = "x", items = { [3421] = { 200, 0, 0, 0, "Simple Wildflowers", "Bernard Gump (Stormwind)", 0, 1, 1 } } }
hooksecurefunc = function(a, b, c)                          -- (name, fn) or (table, name, fn), as in the game
  local t, name, fn = _G, a, b
  if type(a) == "table" then t, name, fn = a, b, c end
  local orig = t[name]
  t[name] = function(...) local r = orig and orig(...) fn(...) return r end
end
local merchant = {}
local bought = {}
BuyMerchantItem = function(i, q)                            -- the game: takes the gold for one stack, or q units
  bought[#bought + 1] = { i, q }
  local m = merchant[i]
  money = money - m.price * (q or m.stack) / m.stack
end
GetZoneText = function() return "Stormwind City" end
-- FlipScout's settings, so this walk-through's small copper deals still count (Flippy's own start at 12 s)
FlippyDB = { opts = { minProfit = 100, spendShare = 0.5, dailyShare = 0.10, duration = 3, askCeil = 1.25, alertAt = 500,
  holdSeconds = 8, sameFor = 600, pause = 3, perSweep = 40, wallReset = false, bidEnabled = false, deEnabled = false,
  undercutEvery = 1 } }
fire("ADDON_LOADED", "Flippy")
check(not table.concat(printed, "\n"):find("could not be built"), "the window builds: " .. table.concat(printed, " / "))
fire("AUCTION_HOUSE_SHOW")
draw()
check(shown("Press Start to scan."), "an empty window says what to do")
check(click("Start"), "there is a Start button")
Flippy_PostTop()
check(table.concat(printed, "\n"):find("nothing to post", 1, true), "a press of the post key with nothing to post says so")
ah.levels = { level(300, 5), level(500, 40) }
cycle(300)
check(shown("Herb  [MOUSEWHEELUP]"), "the deal is drawn, tagged with the key that buys it")
check(shown("Flippy deal  +8s 61c") and shown("press MOUSEWHEELUP to buy"), "a deal over the alert's 5s is announced across the screen")
check(shown("3s 00c") and shown("5s 00c") and shown("+8s 61c") and shown("57%"), "with price, careful resale price, profit and margin")
check(shown("round done") and shown("Stop"), "the header says the round is done and the scan runs")
check(shown("Last round") and shown("1 checked, 1 deal"), "the Deals tab says what the last round found")
C_AuctionHouse.SendBrowseQuery({ searchString = "linen" })   -- you search in the game's Buy tab
draw()
check(shown("paused for your search"), "the sweep steps aside while you search")
clock = clock + 31 draw()                                   -- half a minute later the sweeps go on
cycle(300)                                                  -- and the deal is confirmed afresh
check(click("-") and shown("1 deals, best +8s 61c") and not shown("Herb  [MOUSEWHEELUP]"), "folded: one line, the table is gone")
check(click("Buy") and ah.bought == 5, "folded: its Buy button buys the best deal")
ah.bought = nil
fire("COMMODITY_PRICE_UNAVAILABLE")                          -- that one fell through; the deal is seen again next round
check(click("+"), "unfolds again")
cycle(300)
Flippy_BuyTop()
check(ah.bought == 5, "the bound key buys the deal")
fire("COMMODITY_PRICE_UPDATED", 300, 1500)
fire("COMMODITY_PURCHASE_SUCCEEDED")
ah.levels = { level(500, 40) }
cycle(500)
check(shown("nothing new under the most Flippy pays"), "the deals tab is empty again, and says why")
tab("Sell")
check(shown("5 bought units are not in your bags: Herb x5."), "the sell tab says the goods are in the mail")
Flippy_PostTop()
check(#ah.posts == 0, "nothing to post while the goods are in the mail")
Flippy_PostTop()
check(table.concat(printed, "\n"):find("not in your bags yet: collect your mail", 1, true), "the post key says the goods are in the mail")
bagsAt[5][2] = { 100, 5 }                                   -- taken from the mail into the reagent bag
cycle(500)
check(shown("Herb  [F6]") and shown("4s 99c") and shown("35c") and shown("+8s 35c"), "the sale is drawn: price, deposit, what it leaves")
Flippy_PostTop()
check(#ah.posts == 1 and ah.posts[1].p == 499 and ah.posts[1].q == 5, "the bound key posts it")
check(ah.posts[1] and ah.posts[1].loc.slot == 2 and ah.posts[1].loc.bag == 5, "from the reagent bag, where the goods are")
bagsAt[5][2] = nil
fire("AUCTION_HOUSE_AUCTION_CREATED", 77)
ah.owned = { { auctionID = 77, itemKey = key, status = 0, quantity = 5, buyoutAmount = 499 } }
clock = clock + 40
ah.levels = { level(499, 5, 5), level(500, 40) }            -- yours at 499 is the cheapest
cycle(499)
tab("Listed")
check(shown("Herb") and shown("up, cheapest") and not shown("undercut"), "listed, and the cheapest is yours")
ah.levels = { level(450, 8), level(499, 5, 5), level(500, 40) }
cycle(450)
check(shown("undercut 4s 50c"), "the undercut is drawn with the rival's price")
check(shown("keep: should still sell"), "8 ahead and about 200 sold a day: keep it, the cheaper ones go first")
for _, f in ipairs(frames) do                               -- hovering a row shows the item and why
  if f.scripts.OnEnter and visible(f) and rawget(f, "model") then f.scripts.OnEnter(f) f.scripts.OnLeave(f) end
end
check(click("Cancel") and ah.cancelled == 77, "the Cancel button cancels that auction")
draw()
check(shown("cancelling..."), "the row says so while the game answers")
fire("AUCTION_CANCELED", 111)                               -- the game's payload is not the number
draw()
check(not shown("Herb"), "once cancelled it leaves the Listed tab")
tab("Log")
check(shown("  cancelled 5x Herb, deposit 35c lost") and shown("posted 5x Herb at 4s 99c each"), "the log tells it in sentences")
check(shown("This session:") and shown("bought 1, posted 1, sold 0, missed 1"), "the footer counts the session")
check(shown("TSM prices, 2 items"), "the footer says the prices are TSM's, and for how many items")

-- sell again, and the sale is found in the mailbox while the auction house is closed
bags[2] = { 100, 5 }
cycle(500)
Flippy_PostTop()
bags[2] = nil
fire("AUCTION_HOUSE_AUCTION_CREATED", 79)
tab("Listed")
check(shown("Herb") and shown(" ago"), "the new listing is on the Listed tab")
check(shown(" to sell"), "the header adds what is waiting to sell to the purse")
fire("AUCTION_HOUSE_CLOSED")
local mails = { { subject = "Auction successful: Herb", daysLeft = 29.99, invoice = { "seller", "Herb", "Buyer", 2495, 2495, 35, 125, 0, 0, 0, 5 } } }
GetInboxNumItems = function() return #mails end
GetInboxHeaderInfo = function(i) local m = mails[i] return nil, nil, "Auction House", m.subject, 0, 0, m.daysLeft, 0 end
GetInboxInvoiceInfo = function(i) return table.unpack(mails[i].invoice) end
fire("MAIL_INBOX_UPDATE")
check(table.concat(printed, "\n"):find("1 auction result found in your mail", 1, true), "the sale is found in the mail")
fire("MAIL_INBOX_UPDATE")
check(not table.concat(printed, "\n"):find("1 auction result found in your mail.-1 auction result found", 1), "and only once")
fire("AUCTION_HOUSE_SHOW")
Flippy_Toggle()                                          -- scanning again
tab("Listed")
check(not shown("Herb"), "sold, it is no longer on the Listed tab")
tab("Sold")
check(shown("Herb") and shown("+8s 70c") and shown("23s 70c") and shown("done"),
  "the Sold tab: brought in 2495 - 125, profit after the 15s cost, its money settled from the mail")
check(shown("5 units sold, 23s 70c brought in after the cut."), "with the total above it")
check(not shown("cancelled"), "and nothing cancelled on it")
tab("Ledger")
check(shown("All time") and shown("Today") and shown("This session"), "the Ledger tab has its three totals")
check(shown("+8s 35c"), "all time: the sale less the 35c deposit lost on the cancel")
check(shown("1 of 1 auctions sold") or shown("1 of 2 auctions sold"), "and the sell-through above it")
tab("Watch")
check(shown("1 of 2 items in the deal search"), "the Watch tab says how many items the deal search looks at")
check(shown("Herb") and shown("Show: on") and shown("Buys under"), "it lists them under their own titles, with a filter")
check(shown("4s 95c") and shown("5s 00c") and shown("+1%"), "the herb: buys under 4s 95c (worth 6 s by TSM, a busy commodity's 15% margin), cheapest 5 s at the last sweep, 1% above")
check(not shown("Slow Herb"), "a slower seller is not among them")
check(click("Show: on") and shown("Show: off") and shown("Slow Herb"), "the filter shows the ones switched off")
check(click("Off") and FlippyDB.pick[101] == true, "the switch on its row puts it in the deal search, and it is kept")
check(table.concat(printed, "\n"):find("Slow Herb: in the deal search now", 1, true), "chat says so")
check(click("Show: off") and shown("Show: all") and shown("Slow Herb"), "the filter shows all")
check(shown("2 of 2 items in the deal search (1 switched by you)"), "the banner counts your switch")
tab("Gap")
check(shown("Gap v") or shown("Gap ^"), "a title sorts the list")
SlashCmdList["FLIPPY"]("watch reset")
check(FlippyDB.pick[101] == nil, "/fp watch reset forgets your switches")
SlashCmdList["FLIPPY"]("watch off 100")
check(FlippyDB.pick[100] == false, "/fp watch off <id> takes one out")
SlashCmdList["FLIPPY"]("watch on 100")
check(FlippyDB.pick[100] == nil, "and on puts it back")
click("Show: all")
check(shown("Show: on"), "the filter goes round")
SlashCmdList["FLIPPY"]("copy")
for _, f in ipairs(frames) do if f.scripts.OnEscapePressed and not rawget(f, "hint") then check(rawget(f, "label"):find("ledger: ", 1, true), "the Copy box has the ledger line") end end
check(click("Settings") and shown("Listings duration") and shown("24 hours"), "the settings panel opens")
for _ = 1, 12 do click("+") end                             -- the first stepper: smallest profit shown
check(FlippyDB.opts.minProfit == 1300, "a setting changed in the panel is kept: " .. tostring(FlippyDB.opts.minProfit))
for _, f in ipairs(frames) do if f.scripts.OnMouseWheel then f.scripts.OnMouseWheel(f, -1) f.scripts.OnMouseWheel(f, 1) end end
for _, f in ipairs(frames) do if f.scripts.OnDragStop then f.scripts.OnDragStop(f) end end
check(FlippyDB.ui.at and FlippyDB.ui.at[1] == "TOPLEFT", "where you drag the window is kept")
SlashCmdList["FLIPPY"]("copy")
check(not click("Copy"), "no Copy button in the header: /fp copy opens the box, for bug reports")
local box
for _, f in ipairs(frames) do if f.scripts.OnEscapePressed and not rawget(f, "hint") then box = f end end
local text = box and rawget(box, "label") or ""
check(text:find("sweeps of the house", 1, true) or text:find("deals seen", 1, true), "the box holds the stats")
check(text:find("cancelled 5x Herb", 1, true), "and the latest events")
check(text:find("Flippy asks SendSearchQuery 100", 1, true), "and the record of requests to the auction house")
check(text:find("COMMODITY_SEARCH_RESULTS_UPDATED 100", 1, true), "and of what the game sent back")
check(not text:find("|c", 1, true) and not text:find("|r", 1, true), "with no colour codes in what you copy")
box.scripts.OnTextChanged(box, true)
check(rawget(box, "label") == text, "typing in the box changes nothing")
check(click("Close"), "and it closes")
-- the game goes silent: three looks without an answer start a fresh round, and the record of that moment is kept
ah.levels = { level(300, 5), level(500, 40) }
for _ = 1, 80 do
  ah.searched, ah.askedOwned = nil, nil                     -- asked, never answered
  ah.browse = { { itemKey = key, minPrice = 300, containsOwnerItem = false } }
  fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
  draw()
end
check(FlippyDB.stallTrace ~= nil, "a stall keeps the record of what passed just before it")
check(FlippyDB.stallTrace and table.concat(FlippyDB.stallTrace, "\n"):find("Flippy asks SendSearchQuery 100", 1, true),
  "including the request that got no answer")
SlashCmdList["FLIPPY"]("copy")
local box2
for _, f in ipairs(frames) do if f.scripts.OnEscapePressed and not rawget(f, "hint") then box2 = f end end
local text2 = rawget(box2, "label") or ""
check(text2:find("messages just before the last stall:", 1, true), "the Copy box shows it")
check(text2:find("(the sweep's paging:", 1, true), "a sweep's paging is one line, not hundreds")
check(text2:find("fresh rounds after a stall", 1, true) and not text2:find(", 0 fresh rounds after a stall", 1, true),
  "and the stats count the fresh round")
local lastT
for line in text2:gmatch("[^\n]+") do
  local h, m, sec = line:match("^(%d%d):(%d%d):(%d%d%.%d)  ")
  if h then
    local t = tonumber(h) * 3600 + tonumber(m) * 60 + tonumber(sec)
    if line:find("(stall)", 1, true) then lastT = nil end
    check(not lastT or t >= lastT, "the record's times run forward: " .. line)
    lastT = t
  elseif line:find("just before the last stall", 1, true) then lastT = nil end
end
local held = FlippyDB.books["Tester-Normal"].stock[100]
local q0, c0 = held and held.q or 0, held and held.c or 0
bags[3] = { 100, 3 }                                        -- the goods you add are in your bags
SlashCmdList["FLIPPY"]("add |cff1eff00|Hitem:100::::::::1:::::|h[Herb]|h|r 3 2.5")
bags[3] = nil
held = FlippyDB.books["Tester-Normal"].stock[100]
check(held and held.key and held.key.itemLevel == 33, "the book takes the game's own key for it, read from your bags")
check(held and held.q == q0 + 3 and held.c == c0 + 750,
  "/fp add with a shift-clicked link: 3 at 2s 50c each")
SlashCmdList["FLIPPY"]("add 100")
check(table.concat(printed, "\n"):find("what you paid for each", 1, true), "/fp add without a price explains itself")
for _, cmd in ipairs({ "copy", "stats", "book", "hours 8", "forget 100", "min 2", "share 40", "reset", "" }) do SlashCmdList["FLIPPY"](cmd) end
local all = table.concat(printed, "\n")
check(all:find("posted 5 x item 100 at 4s 99c each", 1, true), "the post is announced in chat")
check(all:find("holding 3 x Herb", 1, true), "/fp book lists what is held: the 3 added by hand (the 5 sold)")
check(all:find("listings run 8 hours", 1, true), "/fp hours works")
check(not all:find("stopped drawing", 1, true), "the window never stopped drawing: " .. all)
check(FlippyDB.books["Tester-Normal"].stock[100] == nil, "/fp forget takes it out of this character's book")
-- a vendor: the window opens on the Vendor tab with what this vendor sells that resells, and a purchase is booked
fire("AUCTION_HOUSE_CLOSED")
merchant[1] = { id = 3421, name = "Simple Wildflowers", price = 200, stack = 1, avail = -1 }
merchant[2] = { id = 159, name = "Water", price = 25, stack = 5, avail = -1 }
GetMerchantNumItems = function() return #merchant end
GetMerchantItemID = function(i) return merchant[i].id end
GetMerchantItemInfo = function(i) local m = merchant[i] return m.name, 1, m.price, m.stack, m.avail end
fire("MERCHANT_SHOW")
draw()
check(shown("Vendor") and shown("Simple Wildflowers"), "at a vendor the window opens on the Vendor tab with its goods")
check(not shown("Water"), "only goods that resell for more")
-- the wheel: bound to Buy, it buys only on the Deals tab; on this tab it scrolls, and so do the buttons
GetBindingAction = function(k) return k == "MOUSEWHEELDOWN" and "FLIPPY_BUY" or nil end
for i = 4, 30 do
  FlippyVendors.items[90000 + i] = { 100, 0, 0, 0, "Filler " .. i, "Someone", 0, 1, 0 }
  ns.engine.vendorLive[90000 + i] = { 600, 50, 1 }                            -- what it fetches on your house, by TSM
end
merchant[3] = nil
fire("MERCHANT_CLOSED") fire("AUCTION_HOUSE_SHOW")
tab("Vendor")
check(shown("Simple Wildflowers"), "the best line is at the top")
local wheel
for _, f in ipairs(frames) do if f.scripts.OnMouseWheel then wheel = f end end
local bought0 = #bought
wheel.scripts.OnMouseWheel(wheel, -1) wheel.scripts.OnMouseWheel(wheel, -1)
draw()
check(not shown("Simple Wildflowers +"), "wheel down on the Vendor tab scrolls the list")
check(#bought == bought0, "and buys nothing")
check(shown("top hidden") or shown("(and above)"), "the footer says the list is scrolled")
wheel.scripts.OnMouseWheel(wheel, 1) wheel.scripts.OnMouseWheel(wheel, 1) draw()
check(not click("Up") and not click("Down"), "no Up or Down buttons: the wheel scrolls")
check(shown("Simple Wildflowers"), "to the top")
tab("Profit each")                                          -- the column title sorts by profit, highest first
check(not shown("Simple Wildflowers +"), "sorted by profit: the fillers' 4s 70c come before the wildflowers' 2s 51c")
check(shown("Profit each v"), "the title shows the sort")
tab("Profit each")                                          -- again: lowest first
check(shown("Simple Wildflowers +"), "turned round, the wildflowers lead")
check(shown("Profit each ^"), "and the title says so")
tab("A day")
for i = 4, 30 do FlippyVendors.items[90000 + i] = nil ns.engine.vendorLive[90000 + i] = nil end
fire("AUCTION_HOUSE_CLOSED")
fire("MERCHANT_SHOW")
check(shown("At Tester: 1 of these goods resell for more"), "and says where")
local before = FlippyDB.books["Tester-Normal"].stock[3421]
BuyMerchantItem(1, 3)                                       -- you buy three in the vendor window
BuyMerchantItem(2)                                          -- and some water, which is not vendor goods
draw() draw()
local st = FlippyDB.books["Tester-Normal"].stock[3421]
check(st and st.q == 3 and st.c == 600 and not before, "the three are booked at the vendor's price")
check(not FlippyDB.books["Tester-Normal"].stock[159], "the water is not")
check(table.concat(printed, "\n"):find("booked 3 x Simple Wildflowers at 2s 00c each", 1, true), "and chat says so")
fire("MERCHANT_CLOSED")
draw()
check(not shown("Simple Wildflowers +"), "closing the vendor closes the window")
-- at Booty Bay's auctioneer Flippy knows it is Blackwater, buys nothing there, and says so
fire("MERCHANT_CLOSED")
GetSubZoneText = function() return "Booty Bay" end
fire("AUCTION_HOUSE_SHOW")
tab("Deals")
draw()
check(shown("Blackwater"), "the header says Blackwater")
check(shown("At Blackwater Flippy buys nothing"), "and the Deals tab says why it is empty")
tab("Sell")
check(shown("This is Blackwater, not your house"), "and the Sell tab offers nothing")
fire("AUCTION_HOUSE_CLOSED")
GetSubZoneText = function() return "Trade District" end
fire("AUCTION_HOUSE_SHOW")
draw()
check(not shown("At Blackwater Flippy buys nothing"), "back in Stormwind it is your house again")
fire("AUCTION_HOUSE_CLOSED")
-- held goods no sweep has priced yet: on the Sell tab, waiting, with no Post button
local waitRows = View.sell({ sales = function() return {} end,
  unpriced = function() return { { itemID = 5, name = "Waylaid Crate", qty = 1, cost = 100 } } end }, 0)
check(waitRows[1] and waitRows[1].sub == "priced after the next full sweep" and not waitRows[1].button, "a held crate waits for the sweep")
-- a vendor buy sold where Flippy did not see it leaves the Sell tab's vendor line once the mailbox shows it is not there
FlippyDB.books["Tester-Normal"].vend[777] = { q = 1, n = "Keen Raptor Tooth", at = 0 }
for i = #mails, 1, -1 do mails[i] = nil end
GetInboxItem = function() return nil end
fire("MAIL_INBOX_UPDATE")
check(FlippyDB.books["Tester-Normal"].vend[777] == nil, "the tooth, in neither your bags nor your mail, is forgotten")
-- the big alert: /fp alert shows it once; Flippy draws no mark of any kind for programs outside the game
clock = clock + 60 draw()                                   -- any earlier alert has long faded
SlashCmdList["FLIPPY"]("alert")
check(shown("Flippy alert test"), "/fp alert shows the alert")
clock = clock + 7 draw()
check(not shown("Flippy alert test"), "and it is gone once its 6 s are over")
-- prices: only the region's addon was loaded, only your faction's tables are candidates, and the window says which
check(#loadedPrices == 1 and loadedPrices[1] == "Flippy_EU", "only Flippy_EU is loaded in Europe")
for i = #printed, 1, -1 do printed[i] = nil end
SlashCmdList["FLIPPY"]("prices")
local said = table.concat(printed, "\n")
check(said:find("EU Normal Alliance", 1, true) and not said:find("eu-normal-horde", 1, true), "/fp prices: your faction's tables only")
check(said:find("Region EU (from GetCurrentRegion)", 1, true), "/fp prices: the region, and how the game told it")
SlashCmdList["FLIPPY"]("prices nonsense")
check(FlippyDB.houseFor["Normal-Alliance"] == nil, "an unknown name changes nothing")
SlashCmdList["FLIPPY"]("prices normal-alliance")
check(FlippyDB.houseFor["Normal-Alliance"] and FlippyDB.houseFor["Normal-Alliance"].manual, "chosen by hand, and remembered")
SlashCmdList["FLIPPY"]("prices auto")
check(FlippyDB.houseFor["Normal-Alliance"] == nil, "auto: matched again")
-- prices from TSM: the chat said so when the auction house opened, the footer and /fp prices say so
for i = #printed, 1, -1 do printed[i] = nil end
SlashCmdList["FLIPPY"]("prices")
check(table.concat(printed, "\n"):find("TSM: figures for", 1, true), "/fp prices says what TSM gave")
-- without TSM, nothing is scanned, and the Deals tab says what to do
if ns.engine and ns.engine.running then Flippy_Toggle() end
local saved = TSM_API
TSM_API = nil
for i = #printed, 1, -1 do printed[i] = nil end
fire("AUCTION_HOUSE_SHOW") draw()                       -- back at the auction house
click("Start")
check(not ns.engine.running, "without TSM, Start does not start")
check(table.concat(printed, "\n"):find("needs TradeSkillMaster's prices", 1, true), "and says why")
tab("Deals") draw()
check(shown("install TSM and its desktop app"), "the Deals tab says what to do")
TSM_API = saved

-- Flippy League, in the same window: the League tab, a guild league, picks found by name and by Shift-click,
-- sealed; a guildmate (Mira) whose own copy of League.lua runs beside this one, everything she sends arriving as
-- the game's addon-message event and everything this window sends reaching her; the week's table live, then final,
-- then the season; a private league made, an invitation each way, and leaving
do
  local League = ns.League
  local L = ns.league
  check(L ~= nil and addonPrefix == League.PREFIX, "the league runs from login, its message prefix registered")
  local house = FlippyHouses["eu-normal-alliance"].items
  local goods = { [2771] = "Tin Ore", [2589] = "Linen Cloth", [2592] = "Wool Cloth", [2318] = "Light Leather" }
  for id, name in pairs(goods) do
    house[id] = { 400, 1000, 60, 50, name, 1 }
    tsmFigures[id] = { DBMarket = 1000, ["1000*DBRegionSaleRate"] = 500, ["100*DBRegionSoldPerDay"] = 5000 }
  end
  local function price(id, v) tsmFigures[id].DBMarket = v end
  local miraOut = {}
  local mira = League.new({}, { now = GetServerTime, me = "Mira-Normal",
    send = function(lid, text) miraOut[#miraOut + 1] = { text = text } end,
    whisper = function(name, text) miraOut[#miraOut + 1] = { text = text, to = name } end,
    price = function(id) local f = tsmFigures[id] return f and f.DBMarket end,
    items = function() return house end,
    info = function(id)
      local d, f = house[id], tsmFigures[id]
      return d and { name = d[5], sold = f and f["100*DBRegionSoldPerDay"] / 100 or 0 } or nil
    end,
    random = function(n) return math.random(n) end })
  local heard = 0
  local function exchange(n)                                -- n turns of both copies ticking and hearing each other
    for _ = 1, n or 1 do
      clock = clock + 2
      draw()
      mira:tick(GetServerTime())
      for i = heard + 1, #addonSent do
        local m = addonSent[i]
        if m.kind ~= "WHISPER" or m.target == "Mira-Normal" then mira:receive(m.text, "Tester-Normal", GetServerTime()) end
        if m.kind == "GUILD" then                           -- the game hands your own guild messages back to you
          loader.scripts.OnEvent(loader, "CHAT_MSG_ADDON", League.PREFIX, m.text, "GUILD", "Tester-Normal")
        end
      end
      heard = #addonSent
      local batch = miraOut
      miraOut = {}
      for _, m in ipairs(batch) do
        if not m.to or m.to == "Tester-Normal" then
          loader.scripts.OnEvent(loader, "CHAT_MSG_ADDON", League.PREFIX, m.text, m.to and "WHISPER" or "GUILD", "Mira")
        end
      end
    end
    draw()
  end
  local function hinted(text)
    for _, f in ipairs(frames) do local h = rawget(f, "hint") if h and rawget(h, "label") == text then return f end end
  end
  local function clickOn(id, caption)                       -- the button with this caption on the row of this item
    for _, f in ipairs(frames) do
      if rawget(f, "itemID") == id and rawget(f, "caption") == caption and f.scripts.OnClick and visible(f) then
        f.scripts.OnClick(f) draw() return true
      end
    end
    return false
  end
  local function clickNth(caption, n)
    for _, f in ipairs(frames) do
      if rawget(f, "caption") == caption and f.scripts.OnClick and visible(f) then
        n = n - 1
        if n == 0 then f.scripts.OnClick(f) draw() return true end
      end
    end
    return false
  end
  local function typeIn(box, text) box:SetText(text) box.scripts.OnTextChanged(box, true) draw() end
  local function said(text) return table.concat(printed, "\n"):find(text, 1, true) ~= nil end

  fire("AUCTION_HOUSE_SHOW")
  tab("League")
  check(shown("You are in no league yet") and shown("Join guild league"), "the League tab: no league yet, and the ways in")
  check(not shown("Item") or not visible(rawget(ns, "x") or {}), "the deal table steps aside")
  check(click("Join guild league") and shown("Gold Lords") and said("joined your guild's league"), "one click joins the guild's league")
  mira:joinGuild("Gold Lords")
  exchange(3)
  click("My picks")
  check(shown("Your picks for week 1.") and shown("0 of 2 members have sealed"), "My picks: next week's, and who has sealed")
  local search = hinted("Type an item's name, or Shift-click an item")
  check(search and shown("Type an item's name, or Shift-click an item"), "an item search with a hint")
  typeIn(search, "tin")
  check(shown("Tin Ore") and shown("10s 00c"), "typing finds an item, with TSM's price")
  search.scripts.OnEnterPressed(search) draw()
  check(shown("Tin Ore") and search:GetText() == "", "Enter adds the first, and the box empties")
  search:SetFocus()
  ChatEdit_InsertLink("|cffffffff|Hitem:2589::::::::1:::::|h[Linen Cloth]|h|r") draw()
  check(shown("Linen Cloth"), "a Shift-click while the search is in use adds the item")
  search:ClearFocus()
  ChatEdit_InsertLink("|cffffffff|Hitem:2592::::::::1:::::|h[Wool Cloth]|h|r") draw()
  check(not shown("Wool Cloth"), "and not when it is not in use")
  typeIn(search, "her")
  check(shown("Herb") and not shown("Slow Herb"), "an item that sells too little a day is not offered")    -- 6 a day by TSM
  typeIn(search, "wool")
  search.scripts.OnEnterPressed(search) draw()
  check(shown("Wool Cloth") and shown("shares add up to 110%"), "three picks: 50 + 50 + 10 is not 100, and it says so")
  check(click("Even shares") and shown("Ready to seal: 100%"), "Even shares: 40, 30, 30")
  check(clickOn(2589, "Rise") and shown("Fall"), "Linen Cloth to fall")
  check(clickOn(2771, "+") and shown("shares add up to 110%"), "a share goes up in steps of 10")
  check(clickOn(2771, "+") and shown("shares add up to 110%"), "and stays at 50% at most")
  check(clickOn(2771, "-") and clickOn(2771, "-") and shown("shares add up to 90%"), "and down")
  check(clickOn(2771, "+") and shown("Ready to seal: 100%"), "back to 40%")
  check(click("Seal picks") and said("picks sealed for week 1"), "sealed")
  check(shown("These are your sealed picks."), "the panel says so")
  mira:addPick(mira.store.active, 2771) mira:addPick(mira.store.active, 2318)
  mira:flip(mira.store.active, 2318)
  check(mira:seal(mira.store.active), "Mira seals hers")
  exchange(4)
  local sealedMsg = false
  for _, m in ipairs(addonSent) do if m.kind == "GUILD" and m.text:find("|C|", 1, true) then sealedMsg = true end end
  check(sealedMsg, "the seal goes out over guild chat as a hidden addon message")
  check(shown("2 of 2 members have sealed"), "Mira's seal arrives: 2 of 2")
  check(mira:sealedCount(mira.store.active, 1) == 2, "and Mira's copy has Tester's")
  local early = mira:standings(mira.store.active, 1)
  for _, r in ipairs(early) do check(#r.picks == 0, "before the lock nobody's picks can be read") end

  -- the lock passes: both copies note the prices, show their picks, and the week runs on TSM's prices
  serverBase = serverBase + WEEK
  exchange(40)
  price(2771, 1200) price(2589, 900) price(2592, 1100) price(2318, 900)
  click("This week")
  check(shown("Week 1") and shown("live until"), "This week: week 1, live")
  check(shown("Mira") and shown("+15.0%") and shown("Tester") and shown("+14.0%"),
    "Mira +15.0% (tin up 20% at half, leather down 10% at half), Tester +14.0% (8 + 3 + 3)")
  check(shown("Tin Ore up 40% +20.0%") and shown("Linen Cloth down 30% +10.0%"), "each pick with its share and how it did")
  local first
  for _, f in ipairs(frames) do local t = rawget(f, "label") if t and visible(f) and t == "1." then first = f end end
  check(first ~= nil, "places are numbered")

  -- the next lock: the end prices are noted; three days on the week is final and the season counts it
  serverBase = serverBase + WEEK
  exchange(40)
  serverBase = serverBase + 2 * 86400
  exchange(5)
  click("This week")
  check(shown("Week 2"), "This week follows the clock: week 2")
  click("< Earlier")
  check(shown("Week 1") and shown("final"), "week 1 is final")
  check(shown("+15.0%") and shown("+14.0%") and not shown("live"), "with the same numbers, no longer live")
  click("Season")
  check(shown("December 2026 season") and shown("Mira") and shown("+15.0%"), "the December season: Mira leads")
  check(click("< Earlier") and shown("November 2026 season, final.") and shown("No finished week in this season."), "an earlier month")
  check(click("Later >") and shown("December 2026 season so far"), "and back")
  local mRows = mira:season(mira.store.active)
  local tRows = L:season(L.store.active)
  check(#mRows == 2 and #tRows == 2 and mRows[1].who == tRows[1].who and mRows[1].total == tRows[1].total,
    "both copies have the same season")

  -- leagues: a private one with its own hidden channel, invitations both ways, leaving
  click("Leagues")
  check(shown("Gold Lords") and shown("(in use)") and shown("2 members") and shown("guild"), "Leagues: the guild's, in use")
  local box = hinted("League name, or a code to join")
  typeIn(box, "Pals")
  check(click("Create private league") and said("its code is "), "a private league is made from its name")
  local code
  for lid in pairs(L.store.leagues) do code = code or lid:match("^p:(%w+)$") end
  check(code and channels["FlpLg" .. code], "its hidden channel is joined from the click")
  check(shown("Pals") and shown("code " .. tostring(code)), "it is listed with its code")
  SlashCmdList["FLIPPY"]("league invite Mira")
  exchange(2)
  check(said("invitation to Pals sent to Mira"), "/fp league invite: to the private league")
  check(mira.store.invites["p:" .. code] and mira.store.invites["p:" .. code].name == "Pals", "the invitation reaches Mira by whisper")
  check(mira:joinCode(code), "and she joins with it")
  local mates = mira:createPrivate("Mira's Mates")
  mira:invite(mates, "Tester-Normal")
  exchange(30)
  check(shown("Mira invites you to Mira's Mates"), "an invitation to this window is listed")
  check(clickNth("Join", 1) and shown("Mira's Mates"), "and joined with one click")
  check(L:count() == 3, "three leagues at most, and now three")
  check(#L:members("p:" .. code) == 2, "Pals has both")
  local usePals = false
  for _, f in ipairs(frames) do                             -- the Use button on Pals' row
    local c = rawget(f, "cells")
    if c and rawget(f, "btn") and visible(f) and plain(rawget(c[1], "label") or ""):find("^Pals") then
      f.btn.scripts.OnClick(f.btn) draw() usePals = true
    end
  end
  check(usePals and shown("Pals  >"), "Use puts a league in use")
  SlashCmdList["FLIPPY"]("league leave")
  check(said("you left Pals") and L:count() == 2 and channels["FlpLg" .. code], "/fp league leave: gone; the channel stays for the goodbye")
  exchange(30)
  check(#mira:members("p:" .. code) == 1, "Mira's copy hears the goodbye")
  check(leftChannels[#leftChannels] == "FlpLg" .. code and not channels["FlpLg" .. code], "and then the channel is left")
  check(L.tooLong == nil and mira.tooLong == nil, "no message was ever too long for the game")
  tab("Deals")
  check(not shown("Seal picks") and not shown("Join guild league"), "back on Deals the League panel is gone")
end
return failures
