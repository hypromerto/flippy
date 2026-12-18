-- Flippy window and wiring. The engine (Engine.lua) decides, the view (View.lua) words it; this file
-- draws it and passes on your clicks. Nothing here buys, posts or cancels without a click on its button
-- or a press of a bound key. It uses only the oldest, plainest frame functions and no templates.
local ADDON, ns = ...
local Engine, View = ns.Engine, ns.View
local coins, paint = View.coins, View.paint

BINDING_HEADER_FLIPPY = "Flippy"
BINDING_NAME_FLIPPY_BUY = "Buy the best deal"
BINDING_NAME_FLIPPY_POST = "Post the best sale"
BINDING_NAME_FLIPPY_TOGGLE = "Start or stop scanning"
BINDING_NAME_FLIPPY_CANCEL = "Cancel the best undercut"
_G["BINDING_NAME_CLICK FlippyDEButton:LeftButton"] = "Disenchant next bought item"

local DE_MAT_IDS = {
  10940, 10938, 10939, 10978,
  11083, 10998, 11082, 11084,
  11137, 11134, 11135, 11138, 11139,
  11176, 11174, 11175, 11177, 11178,
  16204, 16202, 16203, 14343, 14344,
  20725,
}
local deButton, deTarget, dePending = nil, nil, nil
local deFailCount, deFailCool = {}, {}

local WIDTH, ROWS, ROW_H, HEAD_H, LOG_MAX, MAX_COLS = 800, 10, 22, 32, 5000, 8
local BODY_H = 30 + 20 + 22 + ROWS * ROW_H + 30                       -- tabs, banner, column titles, rows, footer
local engine, frame, ui, db
local statsLines, showCopy, syncBags              -- defined further down
local onBuy, settleBuys
local EVENTS = {
  "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED", "AUCTION_HOUSE_THROTTLED_SYSTEM_READY",
  "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", "AUCTION_HOUSE_BROWSE_RESULTS_ADDED", "AUCTION_HOUSE_BROWSE_FAILURE",
  "COMMODITY_SEARCH_RESULTS_UPDATED", "ITEM_SEARCH_RESULTS_UPDATED",
  "COMMODITY_PRICE_UPDATED", "COMMODITY_PRICE_UNAVAILABLE", "COMMODITY_PURCHASE_SUCCEEDED", "COMMODITY_PURCHASE_FAILED",
  "AUCTION_HOUSE_PURCHASE_COMPLETED", "AUCTION_HOUSE_SHOW_ERROR",
  "OWNED_AUCTIONS_UPDATED", "AUCTION_HOUSE_AUCTION_CREATED", "AUCTION_HOUSE_POST_ERROR", "AUCTION_CANCELED",
  "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED", "ITEM_PURCHASED", "BID_ADDED", "BIDS_UPDATED",
  -- heard only for the record of what the game sends (the Copy box), not acted on
  "AUCTION_HOUSE_THROTTLED_MESSAGE_QUEUED", "AUCTION_HOUSE_THROTTLED_MESSAGE_SENT",
  "AUCTION_HOUSE_THROTTLED_MESSAGE_RESPONSE_RECEIVED", "ITEM_SEARCH_RESULTS_ADDED", "COMMODITY_SEARCH_RESULTS_ADDED",
  "COMMODITY_SEARCH_RESULTS_RECEIVED", "AUCTION_HOUSE_NEW_RESULTS_RECEIVED",
}

-- not auction-house events: how sales and returns are noticed while you are elsewhere
local OTHER_EVENTS = { "MAIL_SHOW", "MAIL_INBOX_UPDATE", "MAIL_CLOSED", "CHAT_MSG_SYSTEM", "MERCHANT_SHOW", "MERCHANT_UPDATE", "MERCHANT_CLOSED",
  "CHAT_MSG_ADDON" }

-- the open vendor's goods: [itemID] = { p = price of one, stack, avail (-1 = unlimited), index }
local function readMerchant()
  local out, byIndex = {}, {}
  local n = GetMerchantNumItems and GetMerchantNumItems() or 0
  for i = 1, n do
    local id = GetMerchantItemID and GetMerchantItemID(i)
    local price, stack, avail
    if C_MerchantFrame and C_MerchantFrame.GetItemInfo then
      local info = C_MerchantFrame.GetItemInfo(i)
      if info then price, stack, avail = info.price, info.stackCount, info.numAvailable end
    elseif GetMerchantItemInfo then
      local _
      _, _, price, stack, avail = GetMerchantItemInfo(i)
    end
    if id and price and price > 0 then
      local x = { p = math.ceil(price / math.max(stack or 1, 1)), stack = math.max(stack or 1, 1), avail = avail, index = i, id = id }
      out[id], byIndex[i] = x, x
    end
  end
  return out, byIndex
end

-- a game format string ("Auction expired: %s") as a pattern that captures the item name
local function pattern(fmt, fallback)
  local f = (type(fmt) == "string" and fmt ~= "") and fmt or fallback
  f = f:gsub("[%(%)%.%+%-%*%?%[%]%^%$]", "%%%0"):gsub("%%%%s", "(.+)")
  return "^" .. f .. "$"
end
local SOLD_CHAT = pattern(ERR_AUCTION_SOLD_S, "A buyer has been found for your auction of %s.")
local EXPIRED_CHAT = pattern(ERR_AUCTION_EXPIRED_S, "Your auction of %s has expired.")
local EXPIRED_MAIL = pattern(AUCTION_EXPIRED_MAIL_SUBJECT, "Auction expired: %s")
local CANCELLED_MAIL = pattern(AUCTION_REMOVED_MAIL_SUBJECT, "Auction cancelled: %s")
local WON_MAIL = pattern(AUCTION_WON_MAIL_SUBJECT, "Auction won: %s")
local OUTBID_MAIL = pattern(AUCTION_OUTBID_MAIL_SUBJECT, "Outbid on %s")

-- the mailbox as Flippy needs it: sales (with the game's own figures), expiries, cancellations, won bids, outbids
local function readMail()
  local list, nth = {}, {}
  local n = GetInboxNumItems and GetInboxNumItems() or 0
  local now = time()
  for i = 1, n do
    local _, _, _, subject, _, _, daysLeft, itemCount, _, _, _, _, _, firstQty = GetInboxHeaderInfo(i)
    local invoiceType, itemName, _, bid, _, _, consignment, _, _, _, count
    if GetInboxInvoiceInfo then invoiceType, itemName, _, bid, _, _, consignment, _, _, _, count = GetInboxInvoiceInfo(i) end
    local m
    if (invoiceType == "seller" or invoiceType == "seller_temp_invoice") and itemName then
      m = { kind = invoiceType == "seller" and "sold" or "pending", name = itemName, gross = bid, cut = consignment, count = count or 1 }
    elseif invoiceType == "buyer" and itemName then
      local attachID = nil
      if (itemCount or 0) > 0 and GetInboxItem then attachID = select(2, GetInboxItem(i, 1)) end
      m = { kind = "won", name = itemName, gross = bid, count = count or firstQty or 1, itemID = attachID }
    elseif type(subject) == "string" then
      local e1, c1, w1, o1 = subject:match(EXPIRED_MAIL), subject:match(CANCELLED_MAIL), subject:match(WON_MAIL), subject:match(OUTBID_MAIL)
      if e1 or c1 then
        local rawName = e1 or c1
        local baseName, subjQty = rawName:match("^(.-)%s*%((%d+)%)$")
        local cleanName = (baseName and baseName ~= "") and baseName or rawName
        local attachID, attachQty = nil, 0
        if (itemCount or 0) > 0 and GetInboxItem then
          for j = 1, ATTACHMENTS_MAX_RECEIVE or 16 do
            local _, aid, _, cnt = GetInboxItem(i, j)
            if aid then
              attachID = attachID or aid
              attachQty = attachQty + (cnt or 1)
            end
          end
        end
        m = { kind = e1 and "expired" or "cancelled", name = cleanName, itemID = attachID,
              count = (attachQty > 0 and attachQty) or tonumber(subjQty) or firstQty or itemCount or 1 }
      elseif w1 then
        local baseName, subjQty = w1:match("^(.-)%s*%((%d+)%)$")
        local cleanName = (baseName and baseName ~= "") and baseName or w1
        local attachID, attachQty = nil, 0
        if (itemCount or 0) > 0 and GetInboxItem then
          for j = 1, ATTACHMENTS_MAX_RECEIVE or 16 do
            local _, aid, _, cnt = GetInboxItem(i, j)
            if aid then
              attachID = attachID or aid
              attachQty = attachQty + (cnt or 1)
            end
          end
        end
        m = { kind = "won", name = cleanName, gross = bid, itemID = attachID,
              count = (attachQty > 0 and attachQty) or tonumber(subjQty) or firstQty or itemCount or 1 }
      elseif o1 then
        local baseName = o1:match("^(.-)%s*%(%d+%)$")
        m = { kind = "outbid", name = (baseName and baseName ~= "") and baseName or o1, count = 1 }
      end
    end
    if m then
      m.sent = math.floor((now - (30 - (daysLeft or 30)) * 86400) / 60)     -- auction mail is kept 30 days
      m.base = table.concat({ m.kind == "pending" and "sold" or m.kind, m.name, tostring(m.gross or ""), tostring(m.count) }, "|")
      local k = m.base .. "|" .. m.sent
      nth[k] = (nth[k] or 0) + 1
      m.nth = nth[k]
      list[#list + 1] = m
    end
  end
  return list
end

-- what is attached to your mail: [itemID] = units; nil when the game lists only part of a full mailbox
local function inboxItems()
  if not GetInboxNumItems or not GetInboxItem or not GetInboxHeaderInfo then return nil end
  local n, total = GetInboxNumItems()
  n = n or 0
  if (total or n) > n then return nil end
  local have = {}
  for i = 1, n do
    local itemCount = select(8, GetInboxHeaderInfo(i))
    if (itemCount or 0) > 0 then
      for j = 1, ATTACHMENTS_MAX_RECEIVE or 16 do
        local _, id, _, count = GetInboxItem(i, j)                -- Forever's MailFrame.lua reads it the same way
        if id then have[id] = (have[id] or 0) + (count or 1) end
      end
    end
  end
  return have
end

-- a record of the last messages between Flippy and the auction house, for the Copy box
local TRACE_MAX, trace, clockBase = 200, {}, nil
local function stamp()                            -- the wall clock, to a tenth of a second, in step with GetTime
  local t = GetTime()
  clockBase = clockBase or ((time and time() or 0) - t)
  local at = clockBase + t
  return string.format("%s.%d", date and date("%H:%M:%S", math.floor(at)) or "", math.floor(at * 10) % 10)
end
local sweepPages, sweepNoise = 0, 0               -- a sweep's paging, counted rather than written out
local function note(text)
  if sweepPages > 0 or sweepNoise > 0 then
    local pages, noise = sweepPages, sweepNoise
    sweepPages, sweepNoise = 0, 0
    note("(the sweep's paging: " .. pages .. " pages asked, " .. noise .. " messages)")
  end
  trace[#trace + 1] = stamp() .. "  " .. text
  if #trace > TRACE_MAX then table.remove(trace, 1) end
end
local PAGING = { AUCTION_HOUSE_THROTTLED_SYSTEM_READY = true, AUCTION_HOUSE_THROTTLED_MESSAGE_SENT = true,
  AUCTION_HOUSE_THROTTLED_MESSAGE_QUEUED = true, AUCTION_HOUSE_THROTTLED_MESSAGE_RESPONSE_RECEIVED = true,
  AUCTION_HOUSE_NEW_RESULTS_RECEIVED = true, AUCTION_HOUSE_BROWSE_RESULTS_ADDED = true, AUCTION_HOUSE_BROWSE_RESULTS_UPDATED = true }
local function describe(a)
  if type(a) == "table" then
    if a.itemID then return " " .. a.itemID end
    return " (" .. #a .. " rows)"
  end
  return a ~= nil and (" " .. tostring(a)) or ""
end
-- the auction house as the engine sees it: the same functions, with the requests written into the record
local TRACED = { SendSearchQuery = true, SendBrowseQuery = true, RequestMoreBrowseResults = true, QueryOwnedAuctions = true }
local ownBrowse = false
local tracedAPI = setmetatable({}, { __index = function(_, name)
  local f = C_AuctionHouse[name]
  if not TRACED[name] or type(f) ~= "function" then return f end
  return function(...)
    ownBrowse = true                              -- (so the hook below can tell Flippy's browsing from yours)
    if name == "RequestMoreBrowseResults" then
      sweepPages = sweepPages + 1
    else
      local ready = C_AuctionHouse.IsThrottledMessageSystemReady()
      note("Flippy asks " .. name .. describe((...)) .. (ready and "" or " (the game said: not ready)"))
    end
    local a, b, c = f(...)
    ownBrowse = false
    return a, b, c
  end
end })

local function say(text) print("|cff33ff99Flippy|r " .. text) end
-- for presses that come many at a time (a spun wheel): the same line at most once in 10 seconds
local said = {}
local function sayOnce(text)
  local t = GetTime()
  if said[text] and t - said[text] < 10 then return end
  said[text] = t
  say(text)
end

-- ---------------------------------------------------------------- which house's prices
-- Prices come one table per auction house (FlippyHouses, in the load-on-demand addons Flippy_EU and Flippy_US).
-- Flippy loads your region's, keeps your faction's houses, and uses the one it last found matching your house
-- (else the largest) until a whole sweep of your auction house says which table fits it best.
local houses = { list = {}, current = nil, key = nil, matched = false }

-- -> "EU" or "US" (nil when the game will not say), and how it was told
local function playerRegion()
  local ok, r = pcall(function() return GetCurrentRegion and GetCurrentRegion() end)
  if ok and r == 1 then return "US", "GetCurrentRegion" elseif ok and r == 3 then return "EU", "GetCurrentRegion" end
  local okP, portal = pcall(function() return GetCVar and GetCVar("portal") end)
  portal = okP and type(portal) == "string" and portal:upper() or nil
  if portal == "US" or portal == "EU" then return portal, "the portal setting" end
  return nil, (ok and r ~= nil) and ("GetCurrentRegion said " .. tostring(r)) or "no answer"
end

local function loadPrices(region)
  local load = (C_AddOns and C_AddOns.LoadAddOn) or LoadAddOn
  if not load then return end
  for _, r in ipairs(region and { region } or { "EU", "US" }) do pcall(load, "Flippy_" .. r) end
end

-- the Vendor tab's values for a table that has none of its own (the one bundled in Data.lua): the vendor goods it
-- prices among its items -> [id] = { worth, sale rate %, sold a day }
local function vendorFromItems(items)
  local out = {}
  for id in pairs(FlippyVendors and FlippyVendors.items or {}) do
    local d = items[id]
    if d and (d[2] or 0) > 0 then out[id] = { d[2], d[3] or 0, d[4] or 0 } end
  end
  return out
end

-- your house's candidates: the tables of your region and faction (a table bundled in Data.lua itself, as before
-- 1.3.0, counts when there is no other)
local function findHouses()
  local region, how = playerRegion()
  houses.regionHow = how
  loadPrices(region)
  local faction = UnitFactionGroup and UnitFactionGroup("player")
  local list = {}
  for slug, h in pairs(FlippyHouses or {}) do
    if h.items and (not region or h.region == region) and (not faction or h.faction == faction) then
      local n = 0
      for _ in pairs(h.items) do n = n + 1 end
      list[#list + 1] = { slug = slug, label = h.label or slug, items = h.items, mats = h.mats, margin = h.margin,
                          vendor = h.vendor, made = h.made, n = n }
    end
  end
  if #list == 0 and FlippyData and FlippyData.items then
    list[1] = { slug = "bundled", label = FlippyData.house or "bundled prices", items = FlippyData.items,
                mats = FlippyData.mats, margin = FlippyData.margin, made = FlippyData.made, n = 0,
                vendor = vendorFromItems(FlippyData.items) }
  end
  table.sort(list, function(a, b) if a.n ~= b.n then return a.n > b.n end return a.slug < b.slug end)
  houses.list, houses.region, houses.faction = list, region, faction
  houses.key = (GetRealmName and GetRealmName() or "?") .. "-" .. tostring(faction)
  local want = db.houseFor[houses.key]
  local pick = list[1]
  for _, h in ipairs(list) do if want and h.slug == want.slug then pick = h end end
  houses.current, houses.matched = pick, false
  houses.manual = want and want.manual or nil
  return pick
end

-- the prices the rest of the window reads (FlippyData.items and friends) follow the chosen house
-- TradeSkillMaster's figures, when the player has it and its prices have loaded (asked once, at the auction house)
local function tsmAsk()
  if not (TSM_API and TSM_API.GetCustomPriceValue) then return nil end
  return function(source, id)
    local ok, v = pcall(TSM_API.GetCustomPriceValue, source, "i:" .. id)
    return ok and type(v) == "number" and v or nil
  end
end

-- the prices the rest of the window reads (FlippyData.items and friends) follow the chosen house; with TSM's figures
-- folded in once they are there (Engine.mergeTSM), and the scan given the same table
local DE_MATS = { 10940, 10938, 10939, 10978, 11083, 10998, 11082, 11084, 11137, 11134, 11135, 11138, 11139,
                  11176, 11174, 11175, 11177, 11178, 16204, 16202, 16203, 14343, 14344, 20725 }
local function useHouse(h)
  houses.current = h
  if houses.tsmReady and not h.merged then
    local ask = tsmAsk()
    if ask then
      h.merged, h.tsm = Engine.mergeTSM(h.items, ask)
      h.tsmVendor, h.tsmMats = Engine.tsmExtras(ask, FlippyVendors and FlippyVendors.items, DE_MATS)
    end
  end
  local items, mats, vendor = h.merged or h.items, h.tsmMats or h.mats, h.tsmVendor or h.vendor
  FlippyData.items, FlippyData.mats, FlippyData.house, FlippyData.made = items, mats, h.label, h.made or FlippyData.made
  houses.tsm = h.tsm
  if engine then engine:setData(items, mats, h.margin, vendor) end
end

-- ---------------------------------------------------------------- Flippy League: its link to the game
-- League.lua talks only through these: hidden addon messages over guild chat (a guild league), over a hidden chat
-- channel named after the code (a private league), and by whisper (invitations). Its clock runs everywhere in the game,
-- not only at the auction house. A channel is joined only inside one of your clicks in the League tab, in case the
-- game wants a click for it, and joined as a lasting channel so the game rejoins it at every login; it is taken out
-- of the chat window, and its join and leave notices are hidden.
local league
local CHANNEL = "FlpLg"
local function serverNow() return (GetServerTime and GetServerTime()) or time() end
local function myRealm()
  local r = GetNormalizedRealmName and GetNormalizedRealmName()
  if r and r ~= "" then return r end
  return ((GetRealmName and GetRealmName()) or ""):gsub("[%s%-]", "")
end
local function fullName(n)
  if not n or n == "" or n:find("-", 1, true) then return n end
  return n .. "-" .. myRealm()
end
local function addonSend(text, kind, target)
  local api = (C_ChatInfo and C_ChatInfo.SendAddonMessage) or SendAddonMessage
  if api then pcall(api, ns.League.PREFIX, text, kind, target) end
end
local function leagueChannel(lid, join)
  local code = lid and lid:match("^p:(%w+)$")
  if not code or not GetChannelName then return nil end
  local name = CHANNEL .. code
  local id = GetChannelName(name)
  if (not id or id == 0) and join then
    local joinIt = JoinPermanentChannel or JoinTemporaryChannel
    if joinIt then pcall(joinIt, name) end
    id = GetChannelName(name)
    if id and id > 0 and ChatFrame_RemoveChannel and DEFAULT_CHAT_FRAME then pcall(ChatFrame_RemoveChannel, DEFAULT_CHAT_FRAME, name) end
  end
  if id and id > 0 then return id end
end
-- every private league's channel joined, and the channels of leagues you have left let go (from a click)
local function leagueChannels()
  if not league then return end
  for lid in pairs(league.store.leagues) do leagueChannel(lid, true) end
  if GetChannelList and LeaveChannelByName then
    local list = { GetChannelList() }
    for i = 2, #list, 3 do
      local code = type(list[i]) == "string" and list[i]:match("^" .. CHANNEL .. "(%w+)$")
      if code and not league.store.leagues["p:" .. code] then pcall(LeaveChannelByName, list[i]) end
    end
  end
end
local function leagueSend(lid, text)
  if lid:sub(1, 2) == "g:" then
    if IsInGuild and IsInGuild() then addonSend(text, "GUILD") end
    return
  end
  local id = leagueChannel(lid, false)
  if id then addonSend(text, "CHANNEL", id) end
  if league and not league.store.leagues[lid] and LeaveChannelByName then   -- the goodbye of a league you left: now
    pcall(LeaveChannelByName, CHANNEL .. lid:sub(3))                       -- its channel can go
  end
end
if ChatFrame_AddMessageEventFilter then                     -- no "Joined Channel: FlpLg..." lines in your chat
  local function quiet(_, _, _, _, _, shown, _, _, _, _, base)           -- "4. FlpLgABC234", or its base name
    for _, n in ipairs({ shown, base }) do if type(n) == "string" and n:find(CHANNEL, 1, true) then return true end end
    return false
  end
  pcall(ChatFrame_AddMessageEventFilter, "CHAT_MSG_CHANNEL_NOTICE", quiet)
end
local function leagueEnv(who)
  local function ask(src, id) local a = tsmAsk() return a and a(src, id) or nil end
  local function list() return (houses.current and houses.current.items) or (FlippyData and FlippyData.items) or {} end
  return {
    now = serverNow, me = who, send = leagueSend,
    whisper = function(name, text) addonSend(text, "WHISPER", name) end,
    price = function(id) return ask("DBMarket", id) end,
    items = list,
    info = function(id)
      local d = list()[id]
      if not d then return nil end
      local name = d[5]
      if not name or name:match("^item %d+$") then name = (C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(id)) or name end
      local sold = ask("100*DBRegionSoldPerDay", id)
      return { name = name, sold = sold and sold / 100 or 0 }
    end,
    random = function(n) return math.random(n) end,
  }
end

-- TradeSkillMaster is required for prices (since 2026-12-18): without it, or while it has none, nothing is scanned
local function pricesProblem()
  if not tsmAsk() then
    return "Flippy needs TradeSkillMaster's prices: install TSM and its desktop app (both free), then /reload."
  end
  if houses.tsmReady and (not houses.tsm or houses.tsm.region == 0) then
    return "TSM has no prices yet: open the TSM desktop app, add your realm, let it sync, then /reload."
  end
  return nil
end

-- after a whole sweep of your house: does another candidate's table fit it clearly better? -> true when switched
local function housesLine()
  local parts = {}
  for _, h in ipairs(houses.list) do
    local sc = houses.scores and houses.scores[h.slug]
    parts[#parts + 1] = h.slug .. (h == houses.current and " [in use]" or "") ..
      (sc and string.format(" (off by %.0f%%)", (math.exp(sc) - 1) * 100) or "")
  end
  local where = houses.region and (houses.region .. " (from " .. tostring(houses.regionHow) .. ")")
    or ("not known (" .. tostring(houses.regionHow) .. "): both regions loaded")
  local tsm = houses.tsm and string.format(" TSM: figures for %d items, your house's for %d.", houses.tsm.region, houses.tsm.realm)
    or (TSM_API and " TSM: found; its prices are folded in when you open the auction house." or " TSM: not installed.")
  return "Region " .. where .. ". " .. (#parts > 0 and ("Tables for your region and faction: " .. table.concat(parts, ", "))
    or "No tables for your region and faction.") .. tsm
end

local function onSweep(seen)
  if houses.matched or houses.manual or #houses.list < 2 or not engine then return false end
  local best, scores, counts = Engine.matchHouse(seen, houses.list, 40)
  if not best then return false end                         -- too little of the house seen: try the next sweep
  houses.matched, houses.scores, houses.counts = true, scores, counts
  local cur = houses.current
  if best ~= cur and scores[cur.slug] and scores[best.slug] > scores[cur.slug] * 0.85 then best = cur end
  db.houseFor[houses.key] = { slug = best.slug, at = time() }
  if best == cur then return false end
  useHouse(best)
  say("prices: your auction house matches " .. best.label .. " best; its prices are used from now on (/fp prices)")
  return true
end

local function sorts(...)
  local out, order = {}, Enum.AuctionHouseSortOrder
  for i = 1, select("#", ...) do
    local v = order[(select(i, ...))]
    if v ~= nil then out[#out + 1] = { sortOrder = v, reverseSort = false } end
  end
  return out
end

local function browseQuery()
  local filters, all = {}, Enum.AuctionHouseFilter or {}
  -- exclude PoorQuality (gray vendor trash) to cut dead pages and speed up every full AH sweep
  for _, name in ipairs({ "CommonQuality", "UncommonQuality", "RareQuality", "EpicQuality",
                          "LegendaryQuality", "ArtifactQuality" }) do
    if all[name] ~= nil then filters[#filters + 1] = all[name] end
  end
  return { searchString = "", sorts = sorts("Price", "Name"), filters = filters, itemClassFilters = {} }
end

-- where an item is in your bags: one stack's location, and how many units in all (locked stacks left out).
-- The backpack is 0, the bags 1-4, the reagent bag 5 (Enum.BagIndex.ReagentBag in Forever's documentation).
local LAST_BAG = math.max(NUM_TOTAL_EQUIPPED_BAG_SLOTS or 0, (Enum and Enum.BagIndex and Enum.BagIndex.ReagentBag) or 5)
local function bag(itemID)
  local C, loc, n = C_Container, nil, 0
  for b = 0, LAST_BAG do
    for slot = 1, C.GetContainerNumSlots(b) or 0 do
      if C.GetContainerItemID(b, slot) == itemID then
        local info = C.GetContainerItemInfo(b, slot)
        if info and not info.isLocked then
          n = n + (info.stackCount or 1)
          loc = loc or ItemLocation:CreateFromBagAndSlot(b, slot)
        end
      end
    end
  end
  return loc, n
end

-- total count in bags 0..LAST_BAG including locked slots (e.g. while looting from mail)
local function bagTotal(itemID)
  local C, n = C_Container, 0
  for b = 0, LAST_BAG do
    for slot = 1, C.GetContainerNumSlots(b) or 0 do
      if C.GetContainerItemID(b, slot) == itemID then
        local info = C.GetContainerItemInfo(b, slot)
        n = n + ((info and info.stackCount) or 1)
      end
    end
  end
  return n
end

local function hasDisenchant()
  if IsSpellKnown and IsSpellKnown(13262) then return true end
  if IsPlayerSpell and IsPlayerSpell(13262) then return true end
  if C_SpellBook and C_SpellBook.IsSpellKnown and C_SpellBook.IsSpellKnown(13262) then return true end
  if GetSpellInfo and GetSpellInfo("Disenchant") then return true end
  return false
end

-- your Enchanting skill (nil when the game will not say): the modern profession list, else the classic skill list
local function enchantingSkill()
  local ok, rank = pcall(function()
    if GetProfessions and GetProfessionInfo then
      local list = { GetProfessions() }
      for i = 1, 2 do
        local idx = list[i]
        if idx then
          local _, _, level, _, _, _, skillLine = GetProfessionInfo(idx)
          if skillLine == 333 then return level end
        end
      end
    end
    if GetNumSkillLines and GetSkillLineInfo then
      local want = (C_Spell and C_Spell.GetSpellName and C_Spell.GetSpellName(7411)) or (GetSpellInfo and GetSpellInfo(7411)) or "Enchanting"
      for i = 1, GetNumSkillLines() do
        local name, header, _, level = GetSkillLineInfo(i)
        if not header and name == want then return level end
      end
    end
    return nil
  end)
  return ok and rank or nil
end

local function disenchantSpellName()
  if C_Spell and C_Spell.GetSpellName then
    local n = C_Spell.GetSpellName(13262)
    if n and n ~= "" then return n end
  end
  if GetSpellInfo then
    local n = GetSpellInfo(13262)
    if n and n ~= "" then return n end
  end
  return "Disenchant"
end

local function deReady()
  if db and db.opts and db.opts.deEnabled == false then return false end
  if engine and engine.opts and engine.opts.deEnabled == false then return false end
  if not (GetBindingKey and GetBindingKey("CLICK FlippyDEButton:LeftButton")) then return false end
  return hasDisenchant()
end

local BAD_DE_EQUIP = {
  INVTYPE_BODY = true, INVTYPE_TABARD = true, INVTYPE_TRINKET = true,
  INVTYPE_RELIC = true, INVTYPE_BAG = true, INVTYPE_NON_EQUIP = true, INVTYPE_THROWN = true,
}

local deWarmSweep, deWarmCount = -1, 0

local function itemMeta(itemKey)
  local id = itemKey and itemKey.itemID
  if not id then return nil end
  local getInst = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
  if not getInst then return nil end
  local _, _, _, equipLoc, _, classID, subclassID = getInst(id)
  -- fast exit: skip 90%+ of AH rows (non-gear, trinkets, bags, shirts, tabards, relics, thrown, fishing poles)
  if classID == 2 then
    if subclassID == 16 or subclassID == 20 then return nil end
  elseif classID == 4 then
    if BAD_DE_EQUIP[equipLoc or ""] then return nil end
  else
    return nil
  end
  local ki = C_AuctionHouse and C_AuctionHouse.GetItemKeyInfo and C_AuctionHouse.GetItemKeyInfo(itemKey)
  local getInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
  local name2, _, qual2, ilvl2, reqlvl, _, _, _, equipLoc2, _, _, _, _, bindType
  if getInfo then name2, _, qual2, ilvl2, reqlvl, _, _, _, equipLoc2, _, _, _, _, bindType = getInfo(id) end
  local quality = qual2 or (ki and ki.quality)
  local ilvl = (itemKey.itemLevel and itemKey.itemLevel > 0) and itemKey.itemLevel or ilvl2
  if (not ilvl or ilvl <= 0) and C_Item and C_Item.GetDetailedItemLevelInfo then
    local okLvl, detLvl = pcall(C_Item.GetDetailedItemLevelInfo, id)
    if okLvl and detLvl and detLvl > 0 then ilvl = detLvl end
  end
  local name = (ki and ki.itemName) or name2
  -- cold client cache on uncached random-suffix gear: warm at most 200 items/sweep so WoW's item cache is never flooded
  if not quality or ((not ilvl or ilvl <= 0) and (not reqlvl or reqlvl <= 0)) then
    local sw = (engine and engine.sweeps) or 0
    if sw ~= deWarmSweep then deWarmSweep, deWarmCount = sw, 0 end
    if deWarmCount < 200 and C_Item and C_Item.RequestLoadItemDataByID then
      deWarmCount = deWarmCount + 1
      pcall(C_Item.RequestLoadItemDataByID, id)
    end
    return nil, nil, 0, classID, subclassID, equipLoc or equipLoc2, bindType, name, true
  end
  return quality, ilvl or 0, reqlvl or 0, classID, subclassID, equipLoc or equipLoc2, bindType, name, false
end

local function snapshotDEMats()
  local snap = {}
  for _, id in ipairs(DE_MAT_IDS) do snap[id] = bagTotal(id) end
  return snap
end

-- targets the secure DE macro button at the first unlocked bag slot belonging to engine.book.de (outside combat)
local function updateDEButton()
  if not deButton or not engine or not engine.book or not engine.book.de then return false end
  if InCombatLockdown and InCombatLockdown() then return false end
  local C, now = C_Container, GetTime()
  for b = 0, LAST_BAG do
    for slot = 1, C.GetContainerNumSlots(b) or 0 do
      local id = C.GetContainerItemID(b, slot)
      local s = id and engine.book.de[id]
      if s and (s.q or 0) > 0 and (not deFailCool[id] or now >= deFailCool[id]) then
        local info = C.GetContainerItemInfo(b, slot)
        if info and not info.isLocked then
          deTarget = { id = id, bag = b, slot = slot }
          deButton:SetAttribute("macrotext", "/cast " .. disenchantSpellName() .. "\n/use " .. b .. " " .. slot)
          return true
        end
      end
    end
  end
  deTarget = nil
  deButton:SetAttribute("macrotext", "")
  return false
end

local function log(entry)
  local c = db.count
  if entry.e == "sweep" then                      -- counted, not stored: there are over a hundred an hour
    c.sweeps, c.sweepSeconds = (c.sweeps or 0) + 1, (c.sweepSeconds or 0) + (entry.d or 0)
    return
  elseif entry.e == "round" then
    c.rounds, c.roundSeconds = (c.rounds or 0) + 1, (c.roundSeconds or 0) + (entry.d or 0)
    return
  elseif entry.e == "looked" then                 -- one close look: how it ended
    local k = "look_" .. tostring(entry.r)
    c[k] = (c[k] or 0) + 1
    if entry.d then c.lookSeconds = (c.lookSeconds or 0) + entry.d end
    return
  elseif entry.e == "enough" then                 -- a deal skipped: you already hold a day's share of the item
    c.enough = (c.enough or 0) + 1
    return
  elseif entry.e == "dropped" then
    c.dropped = (c.dropped or 0) + 1
    return
  end
  if entry.e == "ignored" and entry.hold then c.ignoredHold = (c.ignoredHold or 0) + 1 end
  entry.t = time()
  db.log[#db.log + 1] = entry
  if #db.log > LOG_MAX then table.remove(db.log, 1) end
  c[entry.e] = (c[entry.e] or 0) + 1
  if entry.e == "deal" then                       -- the paper trade: as if every deal were bought the moment it was seen
    c.paperCost = (c.paperCost or 0) + (entry.c or 0)
    c.paperGain = (c.paperGain or 0) + (entry.pg or 0)
  elseif entry.e == "gone" then
    c.goneLived = (c.goneLived or 0) + (entry.lived or 0)
  elseif entry.e == "purse" then                  -- what more gold would have made, on paper
    c.purseGain = (c.purseGain or 0) + (entry.g or 0)
  elseif entry.e == "stalled" then                -- keep what passed just before, for the Copy box
    local keep = { stamp() .. "  (stall)" }
    for i = math.max(1, #trace - 59), #trace do keep[#keep + 1] = trace[i] end
    db.stallTrace = keep
  elseif entry.e == "timeout" then
    if entry.sent == 0 then c.timeoutUnsent = (c.timeoutUnsent or 0) + 1 end
    if (entry.have or 0) > 0 then c.timeoutHave = (c.timeoutHave or 0) + 1 end
  elseif entry.e == "vendor" then
    say(string.format("bought %d x item %d for %s: sell it to any vendor, %s more", entry.q, entry.id, coins(entry.c), coins(entry.g)))
  elseif entry.e == "bought" then
    c.spent = (c.spent or 0) + (entry.c or 0)
    say(string.format("bought %d x item %d for %s each. It is in your mail: take it, come back, and it is priced for posting.",
      entry.q, entry.id, coins(entry.p)))
  elseif entry.e == "missed" then
    say("missed: " .. tostring(entry.why))
  elseif entry.e == "posted" then
    c.deposits = (c.deposits or 0) + (entry.dep or 0)
    say(string.format("posted %d x item %d at %s each (deposit %s)", entry.q, entry.id, coins(entry.p), coins(entry.dep)))
  elseif entry.e == "sold" then                   -- as the game's list of your auctions reports it
    c.soldFor = (c.soldFor or 0) + math.floor((entry.q or 0) * (entry.p or 0) * 0.95)
    c.soldCost = (c.soldCost or 0) + (entry.c or 0) + (entry.dep or 0)
    say(string.format("sold %d x item %d at %s each", entry.q, entry.id, coins(entry.p)))
  elseif entry.e == "unposted" or entry.e == "uncancelled" then
    say("not done: " .. tostring(entry.why))
  elseif entry.e == "cancelled" then
    say(string.format("cancelled %d x item %d; it returns by mail", entry.q, entry.id))
  end
end

-- a big deal, said where you cannot miss it: across the middle of the screen (even with the window folded), with the
-- a big deal, shown across the middle of the screen (even when folded), with the
-- raid-warning sound, and by flashing the game's icon on the taskbar when WoW is in the background.
-- Buying, posting, cancelling, and disenchanting always require your own click or key press.
local alert
local mailLoaded = false
local function bigAlert(text)
  if not alert then
    alert = CreateFrame("Frame", nil, UIParent)
    alert:SetSize(900, 40) alert:SetPoint("CENTER", UIParent, "CENTER", 0, 180)
    alert:SetFrameStrata("HIGH")
    alert.text = alert:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    alert.text:SetAllPoints()
    if alert.text.SetFontObject and _G.GameFontNormalHuge then alert.text:SetFontObject(_G.GameFontNormalHuge) end
    alert:SetScript("OnUpdate", function(self)
      local left = (self.untilT or 0) - GetTime()
      if left <= 0 then self:Hide() else self:SetAlpha(math.min(1, left / 1.5)) end
    end)
  end
  alert.text:SetText(text)
  alert.untilT = GetTime() + 6
  alert:SetAlpha(1) alert:Show()
  if PlaySound then PlaySound((SOUNDKIT and SOUNDKIT.RAID_WARNING) or 8959, "Master") end
  if FlashClientIcon then FlashClientIcon() end
end

local function notify(deal)
  if ui then ui.flashUntil = GetTime() + 1.5 end
  local at = engine and engine.opts.alertAt or 0
  if at > 0 and not deal.poor and (deal.paper or 0) >= at then
    local key = GetBindingKey and GetBindingKey("FLIPPY_BUY")
    bigAlert(paint(View.GOLD, "Flippy deal  " .. View.signed(deal.paper)) .. "  " .. (deal.name or "") ..
      paint(View.GREY, key and ("   press " .. key .. " to buy") or "   press Buy"))
    return
  end
  if db.ui.sound and PlaySound and SOUNDKIT and SOUNDKIT.AUCTION_WINDOW_OPEN then PlaySound(SOUNDKIT.AUCTION_WINDOW_OPEN) end
end

-- ---------------------------------------------------------------- small drawing helpers

local function fill(parent, layer, r, g, b, a)
  local t = parent:CreateTexture(nil, layer)
  t:SetColorTexture(r, g, b, a or 1)
  return t
end

local function label(parent, font, justify)
  local f = parent:CreateFontString(nil, "OVERLAY", font or "GameFontHighlightSmall")
  f:SetJustifyH(justify or "LEFT")
  if f.SetWordWrap then f:SetWordWrap(false) end
  return f
end

-- a flat button: gold-edged red when it acts, grey when it is the careful choice or cannot act
local function button(parent, width, text, onClick)
  local b = CreateFrame("Button", nil, parent)
  b:SetSize(width, 18)
  b.edge = fill(b, "BACKGROUND", 0.79, 0.64, 0.29)
  b.edge:SetAllPoints()
  b.face = fill(b, "BORDER", 0.42, 0.07, 0.05)
  b.face:SetPoint("TOPLEFT", 1, -1) b.face:SetPoint("BOTTOMRIGHT", -1, 1)
  b.text = label(b, "GameFontNormalSmall", "CENTER")
  b.text:SetPoint("CENTER")
  function b:Caption(caption, grey)
    self.caption = caption
    self.text:SetText(caption)
    if grey then
      self.edge:SetColorTexture(0.47, 0.47, 0.47) self.face:SetColorTexture(0.17, 0.17, 0.17) self.text:SetTextColor(0.87, 0.87, 0.87)
    else
      self.edge:SetColorTexture(0.79, 0.64, 0.29) self.face:SetColorTexture(0.42, 0.07, 0.05) self.text:SetTextColor(1, 0.82, 0)
    end
  end
  b:Caption(text)
  b:SetScript("OnClick", onClick)                 -- runs inside your click
  return b
end

local function itemIcon(id)
  local icon = C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(id)
  if not icon and GetItemIcon then icon = GetItemIcon(id) end
  return icon or 134400                           -- the question mark
end

local function qualityColour(id)
  local q = C_Item and C_Item.GetItemQualityByID and C_Item.GetItemQualityByID(id)
  local c = q and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[q]
  if c then return c.r, c.g, c.b end
  return 1, 1, 1
end

-- ---------------------------------------------------------------- drawing the state

local function models(now)
  local tab = db.ui.tab
  if tab == "deals" then return View.deals(engine, now, GetMoney()) end
  if tab == "sell" then return View.sell(engine, now) end
  if tab == "listed" then return View.listed(engine, time()) end
  if tab == "sold" then return View.sold(engine, time()) end
  if tab == "vendor" then return View.vendor(engine, time(), ui.merchant, db.ui.sort.vendor) end
  if tab == "watch" then                          -- some 1,500 rows: made again only when something changed
    local s = db.ui.sort.watch or {}
    local key = table.concat({ engine.sweeps or 0, engine.watchVersion or 0, s.key or "", tostring(s.asc), db.ui.watchShow,
      math.floor(time() / 15) }, ":")
    if ui.watchKey ~= key then ui.watchKey, ui.watchRows = key, View.watch(engine, time(), s, db.ui.watchShow) end
    return ui.watchRows
  end
  if tab == "ledger" then
    local d = date("*t")
    local midnight = time({ year = d.year, month = d.month, day = d.day, hour = 0, min = 0, sec = 0 })
    return View.ledger(engine, { { "Today", midnight }, { "Last 24h", time() - 86400 }, { "This session", ui.sessionFrom }, { "All time", nil } })
  end
  return {}
end

local function layoutColumns()
  local tab = db.ui.tab
  local cols = View.columns[tab]
  local sort = View.sortable[tab] and db.ui.sort[tab]
  local x = 8
  for i = MAX_COLS, 1, -1 do
    local col = cols[i]
    local head, hit = ui.heads[i], ui.headHits[i]
    head:ClearAllPoints() hit:ClearAllPoints()
    if col then
      local on = sort and col[3] and sort.key == col[3]
      head:SetWidth(col[2]) head:SetPoint("RIGHT", ui.titles, "RIGHT", -x, 0)
      head:SetText(on and paint(View.GOLD, col[1] .. (sort.asc and " ^" or " v")) or col[1]) head:Show()
      if sort and col[3] then
        hit:SetSize(col[2], 20) hit:SetPoint("RIGHT", ui.titles, "RIGHT", -x, 0) hit.title, hit.key = col[1], col[3] hit:Show()
      else
        hit:Hide()
      end
    else
      head:Hide() hit:Hide()
    end
    for r = 1, ROWS do
      local cell = ui.rows[r].cells[i]
      cell:ClearAllPoints()
      if col then cell:SetWidth(col[2]) cell:SetPoint("RIGHT", ui.rows[r], "RIGHT", -x, 0) cell:Show() else cell:Hide() end
    end
    if col then x = x + col[2] end
  end
  local log = db.ui.tab == "log"
  for r = 1, ROWS do ui.rows[r].name:SetWidth(log and (WIDTH - 20) or (WIDTH - 100 - x)) end
  if tab == "watch" then ui.show:Show() else ui.show:Hide() end
  if log then ui.itemHead:SetText("") else ui.itemHead:SetText("Item") end
  ui.laidOut = tab
end


local function refresh()
  local now = GetTime()
  pcall(updateDEButton)
  -- the round: how long the last one took, and how far this one is
  ui.pill:SetText(View.status(engine, engine.lastRoundSeconds))
  local coming = engine:ledger(nil)
  local toSell = engine:toSell()
  ui.purse:SetText(paint(View.GREY, "purse  ") .. paint(View.GOLD, coins(GetMoney())) ..
    (coming.comingN > 0 and paint(View.GREY, "  + " .. coins(coming.coming) .. " on its way") or "") ..
    (toSell > 0 and paint(View.GREY, "  + " .. coins(toSell) .. " to sell") or ""))
  ui.toggle:Caption(engine.running and "Stop" or "Start")
  local part = engine:progress(now)
  ui.bar:SetWidth(math.max(1, (WIDTH - 2) * part))
  -- the state may not run under the purse: it gets the room the purse leaves (the buttons take 170 px on the right)
  if ui.purse.GetStringWidth then
    ui.pill:SetWidth(math.max(80, WIDTH - 170 - (ui.purse:GetStringWidth() or 0) - 100))
  end
  ui.flash:SetAlpha(math.max(0, math.min(0.5, ((ui.flashUntil or 0) - now) / 3)))

  local deals = engine:deals()
  if db.ui.folded then
    local best = deals[1]
    ui.mini:SetText(best and string.format("%d deals, best %s", #deals, View.signed(best.paper)) or paint(View.GREY, "no deals"))
    ui.miniBuy:Caption("Buy", not best)
    return
  end

  local counts = { deals = #deals, sell = #engine:sales(), listed = 0, sold = 0 }
  for _, r in pairs(engine.book.auctions) do
    if r.st == "up" or r.st == "ended" then counts.listed = counts.listed + 1
    elseif r.st == "sold" and not r.settled and r.src ~= "log" then counts.sold = counts.sold + 1 end   -- money still to come
  end
  for _, t in ipairs(ui.tabs) do
    local n = counts[t.key]
    t.text:SetText(t.title .. ((n and n > 0) and ("  " .. paint(View.GOLD, tostring(n))) or ""))
    local on = t.key == db.ui.tab
    t.face:SetColorTexture(on and 0.13 or 0.08, on and 0.11 or 0.07, on and 0.07 or 0.05)
    if on then t.text:SetTextColor(1, 0.82, 0) else t.text:SetTextColor(0.6, 0.57, 0.49) end
  end

  if ui.laidOut ~= db.ui.tab then layoutColumns() end
  -- the League tab draws its own panel (LeagueUI.lua); the table and its titles step aside
  local isLeague = db.ui.tab == "league"
  if ns.LeagueUI and ui.leagueBuilt then ns.LeagueUI.show(isLeague) end
  if isLeague then
    ui.titles:Hide()
    for r = 1, ROWS do ui.rows[r]:Hide() end
    if ui.show then ui.show:Hide() end
    local t = serverNow()
    ui.banner:SetText(paint("|cffffcf6b", ns.LeagueUI.banner(t)))
    if ui.leagueBuilt then ns.LeagueUI.refresh(t) end
    local left, right = View.footer(engine, ui.sessionFrom, db.count, ui.base)
    ui.footLeft:SetText(left .. "    " .. paint(View.GREY, right))
    ui.footRight:SetText(paint(View.GREY, "Flippy League: no gold changes hands"))
    return
  end
  ui.titles:Show()
  if db.ui.tab == "watch" then ui.show:Caption(({ on = "Show: on", off = "Show: off", all = "Show: all" })[db.ui.watchShow] or "Show: on", true) end
  local tab = db.ui.tab
  local banner = tab == "sell" and View.sellBanner(engine) or nil
  local poorN, poorG = 0, 0
  for _, d in ipairs(deals) do if d.poor then poorN, poorG = poorN + 1, poorG + d.paper end end
  if tab == "deals" and engine.house == "blackwater" then
    banner = "At Blackwater Flippy buys nothing for resale: its prices are your house's. Only vendor buys show here."
  elseif tab == "deals" and pricesProblem() then
    banner = pricesProblem()
  elseif tab == "deals" and #deals == 0 then
    banner = engine.running and View.roundSummary(engine) or "Press Start to scan."
  elseif tab == "deals" and poorN == 0 then
    banner = View.roundSummary(engine)
  elseif tab == "deals" and poorN > 0 then
    banner = string.format("%d of these need more gold than you may spend on one deal (%s on paper). /fp share sets that part.",
      poorN, coins(poorG))
  elseif tab == "sell" and not banner and counts.sell == 0 and #engine:unpriced() > 0 then
    banner = engine.browseUntil and (engine.now or 0) < engine.browseUntil
      and "Priced after the next full sweep: your search in the Buy tab paused it. Leave the Buy tab for half a minute."
      or "Priced after the next full sweep of the house, about half a minute after Start."
  elseif tab == "sell" and not banner and counts.sell == 0 then
    banner = "Nothing to post. What Flippy buys shows up here once it is in your bags."
  elseif tab == "listed" and counts.listed == 0 then
    banner = "Nothing listed through Flippy. What sells moves to the Sold tab."
  elseif tab == "vendor" then
    if ui.merchant then
      banner = string.format("At %s: %d of these goods resell for more. Buy them in the vendor window; Flippy books them for the Sell tab.",
        ui.merchantName or "this vendor", #models(now))
    else
      local last
      for _, x in pairs(engine.seen) do if x.t and (not last or x.t > last) then last = x.t end end
      banner = (last and ("By your last sweep, " .. View.age(time() - last) .. " ago. ") or "No sweep yet: priced at usual worth. ") ..
        "Click a title to sort.  + = only vendors sell it: its sales are proven resales.  * = none listed.  ? = vendor not seen.  Data: ForeverDB.net"
    end
  elseif tab == "sold" then
    local tot = engine:ledger(nil)
    banner = (#models(now) == 0) and "Nothing sold yet." or string.format("%d units sold, %s brought in after the cut.%s%s",
      tot.sq, coins(tot.gross - tot.cut),
      tot.mailedN > 0 and ("  " .. coins(tot.mailed) .. " is waiting in your mailbox.") or "",
      tot.comingN > 0 and ("  " .. coins(tot.coming) .. " is on its way.") or "")
  elseif tab == "ledger" then
    banner = View.ledgerBanner(engine, ui.sessionFrom)
  elseif tab == "watch" then
    local on, all, mine = 0, 0, 0
    for id in pairs(FlippyData.items) do
      all = all + 1
      if engine:watched(id) then on = on + 1 end
      if engine.pick[id] ~= nil then mine = mine + 1 end
    end
    banner = string.format("%d of %d items in the deal search%s. %s  On/Off switches one; click a title to sort.",
      on, all, mine > 0 and (" (" .. mine .. " switched by you)") or "",
      engine.lastSweepAt and ("Last sweep " .. View.age(time() - engine.lastSweepAt) .. " ago.") or "No sweep yet this session.")
  end
  ui.banner:SetText(banner and paint("|cffffcf6b", banner) or "")

  local list = models(now)
  local offset = math.max(0, math.min(ui.offset[tab] or 0, #list - ROWS))
  ui.offset[tab] = offset
  local lines = tab == "log" and View.log(db.log, FlippyData.items, ROWS) or nil
  local key = tab == "deals" and GetBindingKey and GetBindingKey("FLIPPY_BUY")
  if tab == "sell" then key = GetBindingKey and GetBindingKey("FLIPPY_POST") end
  for r = 1, ROWS do
    local row, m = ui.rows[r], list[r + offset]
    row.model = m
    if lines then
      row.button:Hide() row.icon:Hide() row.mark:Hide() row.glow:Hide()
      for i = 1, MAX_COLS do row.cells[i]:SetText("") end
      row.name:SetPoint("LEFT", 8, 0)
      row.name:SetTextColor(1, 1, 1)
      row.name:SetText(lines[r] or "")
      row:Show()
    elseif m then
      row.name:SetPoint("LEFT", 92, 0)
      local r1, g1, b1 = 1, 1, 1
      if m.id then r1, g1, b1 = qualityColour(m.id) end
      row.name:SetTextColor(r1, g1, b1)
      row.name:SetText(m.name .. (m.top and key and ("  " .. paint(View.GOLD, "[" .. key .. "]")) or "") ..
                       (m.note and ("  " .. paint(View.RED, m.note)) or "") .. (m.sub and ("  " .. paint(View.GREY, m.sub)) or ""))
      if m.id then row.icon:SetTexture(itemIcon(m.id)) row.icon:Show() else row.icon:Hide() end
      if m.button then row.button:Caption(m.button.label, m.button.grey) row.button:Show() else row.button:Hide() end
      if m.top then row.mark:Show() row.glow:Show() else row.mark:Hide() row.glow:Hide() end
      for i = 1, MAX_COLS do row.cells[i]:SetText(m.cells[i] or "") end
      row:Show()
    else
      row:Hide()
    end
  end
  local more = #list - offset - ROWS
  local left, right = View.footer(engine, ui.sessionFrom, db.count, ui.base)
  ui.footLeft:SetText(left .. "    " .. paint(View.GREY, right))
  local wheelActs = false                                    -- on these tabs a wheel bound to Buy or Post acts, Shift+wheel scrolls
  if GetBindingAction then
    local a = GetBindingAction("MOUSEWHEELDOWN")
    wheelActs = (db.ui.tab == "deals" and a == "FLIPPY_BUY") or (db.ui.tab == "sell" and a == "FLIPPY_POST")
  end
  local scrolled = offset > 0
  ui.footRight:SetText(paint(View.GREY, ((more > 0 or scrolled) and string.format("%s%s, %s to scroll.   ",
      more > 0 and (more .. " more below") or "top hidden", (more > 0 and scrolled) and " (and above)" or "",
      wheelActs and "Shift+wheel" or "wheel") or "") ..
    ((houses.tsm and houses.tsm.region > 0) and ("TSM prices, " .. houses.tsm.region .. " items") or "no prices yet") ..
    ""))
end

local function safeRefresh()
  if not frame or not frame:IsShown() or ui.broken then return end
  local ok, err = pcall(refresh)
  if not ok then
    ui.broken = true
    say("the window stopped drawing. Please copy this line to the developer: " .. tostring(err))
  end
end
-- a click on a sortable column's title: sort by it, and a second click turns the order round
local function sortBy(key)
  local tab = db.ui.tab
  local s = db.ui.sort[tab] or {}
  local lowFirst = false                          -- the column's fourth field: lowest first on the first click
  for _, col in ipairs(View.columns[tab] or {}) do if col[3] == key then lowFirst = col[4] == true end end
  if s.key == key then s.asc = not s.asc else s.key, s.asc = key, lowFirst end
  db.ui.sort[tab] = s
  ui.offset[tab], ui.laidOut = 0, nil
  safeRefresh()
end

local function act(model)                         -- called from inside your click
  if model and model.button and model.button.act then
    local ok, why = model.button.act(engine, GetTime())
    if why then say(why) elseif ok == "check" then say("checking that it is still there; press again to buy") end
  end
  safeRefresh()
end

local function applyFold()
  if db.ui.folded then
    ui.body:Hide() ui.mini:Show() ui.miniBuy:Show() ui.purse:Hide() ui.settingsButton:Hide()
    if ui.panel then ui.panel:Hide() end
    frame:SetHeight(HEAD_H)
    ui.fold:Caption("+", true)
  else
    ui.body:Show() ui.mini:Hide() ui.miniBuy:Hide() ui.purse:Show() ui.settingsButton:Show()
    frame:SetHeight(HEAD_H + BODY_H)
    ui.fold:Caption("-", true)
  end
end

-- ---------------------------------------------------------------- building the window, once

local function applyPreset(p)
  if not p or not p.opts or not engine or not db then return end
  for k, v in pairs(p.opts) do
    db.opts[k] = v
    engine.opts[k] = v
  end
  say("applied preset: " .. p.label)
  safeRefresh()
end

local function buildSettings()
  local W = 380
  local n = #View.settings
  local rows = n + 2
  -- header + presets (50) + stepper rows (rows * 22) + divider, sync button & keybind status (66)
  local H = 56 + rows * 22 + 66
  local panel = CreateFrame("Frame", "FlippySettingsFrame", UIParent)
  panel:SetSize(W, H)
  panel:SetPoint("CENTER", UIParent, "CENTER", 0, 40)
  panel:EnableMouse(true)
  panel:SetMovable(true) panel:RegisterForDrag("LeftButton")
  panel:SetScript("OnDragStart", panel.StartMoving)
  panel:SetScript("OnDragStop", panel.StopMovingOrSizing)
  panel:SetClampedToScreen(true)
  panel:SetFrameStrata("DIALOG")
  fill(panel, "BACKGROUND", 0.42, 0.35, 0.2):SetAllPoints()
  local face = fill(panel, "BORDER", 0.06, 0.05, 0.04, 0.98)
  face:SetPoint("TOPLEFT", 1, -1) face:SetPoint("BOTTOMRIGHT", -1, 1)

  local title = label(panel, "GameFontNormal") title:SetPoint("TOPLEFT", 10, -8) title:SetText("Settings & Quick Setup")
  local closeBtn = button(panel, 44, "Close", function() panel:Hide() end)
  closeBtn:SetPoint("TOPRIGHT", -8, -5) closeBtn:Caption("Close", true)

  local redraws = {}
  local function refreshAll()
    for _, fn in ipairs(redraws) do fn() end
  end

  -- One-click presets row
  local presetLbl = label(panel, "GameFontDisableSmall")
  presetLbl:SetPoint("TOPLEFT", 10, -28)
  presetLbl:SetText("Presets:")
  local px = 62
  for _, p in ipairs(View.presets or {}) do
    local bw = (p.id == "recommended") and 94 or 106
    local b = button(panel, bw, p.label, function()
      applyPreset(p)
      refreshAll()
    end)
    b:SetPoint("TOPLEFT", px, -25)
    b:Caption(p.label, true)
    px = px + bw + 4
  end

  local sep1 = fill(panel, "ARTWORK", 0.28, 0.23, 0.14)
  sep1:SetPoint("TOPLEFT", 8, -48) sep1:SetPoint("TOPRIGHT", -8, -48) sep1:SetHeight(1)

  local topY = -52
  local function line(i, text)
    local y = topY - (i - 1) * 22
    local name = label(panel) name:SetPoint("TOPLEFT", 10, y - 3) name:SetText(text)
    local value = label(panel, "GameFontHighlightSmall", "RIGHT") value:SetPoint("TOPRIGHT", -62, y - 3) value:SetWidth(95)
    return value, y
  end
  local function stepper(i, show, change)
    local value, y = line(i, show.label)
    local function redraw() value:SetText(show.text()) end
    redraws[#redraws + 1] = redraw
    local minus = button(panel, 22, "-", function() change(-1) refreshAll() safeRefresh() end)
    minus:SetPoint("TOPRIGHT", -32, y) minus:Caption("-", true)
    local plus = button(panel, 22, "+", function() change(1) refreshAll() safeRefresh() end)
    plus:SetPoint("TOPRIGHT", -8, y) plus:Caption("+", true)
    redraw()
  end
  for i, s in ipairs(View.settings) do
    stepper(i, { label = s.label, text = function() return s.text(engine.opts[s.key]) end }, function(dir)
      local v = s.step(engine.opts[s.key], dir)
      engine.opts[s.key], db.opts[s.key] = v, v
    end)
  end
  stepper(n + 1, { label = "Sound on a new deal", text = function() return db.ui.sound and "on" or "off" end },
    function(dir) db.ui.sound = dir > 0 end)
  stepper(n + 2, { label = "Window size", text = function() return math.floor(db.ui.scale * 100 + 0.5) .. "%" end }, function(dir)
    db.ui.scale = math.max(0.7, math.min(1.4, math.floor(db.ui.scale * 20 + 0.5 + dir) / 20))
    frame:SetScale(db.ui.scale)
  end)

  -- Bag recovery & keybind status section
  local toolY = topY - rows * 22 - 4
  local sep2 = fill(panel, "ARTWORK", 0.28, 0.23, 0.14)
  sep2:SetPoint("TOPLEFT", 8, toolY) sep2:SetPoint("TOPRIGHT", -8, toolY) sep2:SetHeight(1)

  local row1Y = toolY - 8
  local bSync = button(panel, W - 20, "Sync Bags to Sell Tab", function()
    if syncBags then syncBags(false, false) end
    safeRefresh()
    refreshAll()
  end)
  bSync:SetPoint("TOPLEFT", 10, row1Y) bSync:Caption("Sync Bags to Sell Tab", true)

  -- Keybindings quick status line
  local keyLine = label(panel, "GameFontHighlightSmall")
  keyLine:SetPoint("TOPLEFT", 10, row1Y - 26)
  keyLine:SetWidth(W - 20)
  keyLine:SetWordWrap(true)
  redraws[#redraws + 1] = function()
    local function ktag(name, bind)
      local k = GetBindingKey and GetBindingKey(bind)
      return k and paint(View.GREEN, name .. ":" .. k) or paint(View.GOLD, name .. ":--")
    end
    keyLine:SetText("Keys: " .. table.concat({
      ktag("Buy", "FLIPPY_BUY"),
      ktag("Post", "FLIPPY_POST"),
      ktag("Scan", "FLIPPY_TOGGLE"),
      ktag("Cancel", "FLIPPY_CANCEL"),
      ktag("DE", "CLICK FlippyDEButton:LeftButton"),
    }, "  "))
  end

  panel.refresh = refreshAll
  refreshAll()
  panel:Hide()
  return panel
end

local function build()
  ui = { offset = {}, base = {}, rows = {}, heads = {}, tabs = {}, sessionFrom = time() }
  for k, v in pairs(db.count) do ui.base[k] = v end

  frame = CreateFrame("Frame", "FlippyFrame", UIParent)
  frame:SetSize(WIDTH, HEAD_H + BODY_H)
  local at = db.ui.at
  if at and at[1] then frame:SetPoint(at[1], UIParent, at[2] or at[1], at[3] or 0, at[4] or 0)
  else frame:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 40, -120) end
  frame:SetScale(db.ui.scale)
  frame:SetFrameStrata("HIGH")
  frame:SetClampedToScreen(true)
  frame:SetMovable(true) frame:EnableMouse(true) frame:RegisterForDrag("LeftButton")
  frame:SetScript("OnDragStart", frame.StartMoving)
  frame:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    local point, _, relative, x, y = self:GetPoint()
    if point then db.ui.at = { point, relative, x, y } end
  end)
  fill(frame, "BACKGROUND", 0.42, 0.35, 0.2):SetAllPoints()                    -- the edge
  local face = fill(frame, "BORDER", 0.055, 0.05, 0.045, 0.96)
  face:SetPoint("TOPLEFT", 1, -1) face:SetPoint("BOTTOMRIGHT", -1, 1)

  -- header: name, state, gold, start/stop, settings, fold
  local head = fill(frame, "ARTWORK", 0.13, 0.105, 0.065)
  head:SetPoint("TOPLEFT", 1, -1) head:SetPoint("TOPRIGHT", -1, -1) head:SetHeight(HEAD_H - 2)
  ui.flash = fill(frame, "ARTWORK", 1, 0.82, 0, 1)
  ui.flash:SetPoint("TOPLEFT", 1, -1) ui.flash:SetPoint("TOPRIGHT", -1, -1) ui.flash:SetHeight(HEAD_H - 2) ui.flash:SetAlpha(0)
  local title = label(frame, "GameFontNormal") title:SetPoint("TOPLEFT", 10, -9) title:SetText("Flippy")
  ui.pill = label(frame) ui.pill:SetPoint("LEFT", title, "RIGHT", 12, 0) ui.pill:SetWordWrap(false)
  ui.fold = button(frame, 22, "-", function() db.ui.folded = not db.ui.folded applyFold() safeRefresh() end)
  ui.fold:SetPoint("TOPRIGHT", -8, -7)
  ui.settingsButton = button(frame, 70, "Settings", function()
    ui.panel = ui.panel or buildSettings()
    if ui.panel:IsShown() then
      ui.panel:Hide()
    else
      if ui.panel.refresh then ui.panel.refresh() end
      ui.panel:Show()
    end
  end)
  ui.settingsButton:SetPoint("RIGHT", ui.fold, "LEFT", -6, 0) ui.settingsButton:Caption("Settings", true)
  ui.toggle = button(frame, 56, "Start", function() Flippy_Toggle() end)      -- the Copy box is /fp copy, for bug reports
  ui.toggle:SetPoint("RIGHT", ui.settingsButton, "LEFT", -6, 0)
  ui.purse = label(frame, "GameFontHighlightSmall", "RIGHT") ui.purse:SetPoint("RIGHT", ui.toggle, "LEFT", -12, 0)
  ui.miniBuy = button(frame, 50, "Buy", function() Flippy_BuyTop() end)   -- folded: one button for the best deal
  ui.miniBuy:SetPoint("RIGHT", ui.toggle, "LEFT", -6, 0)
  ui.mini = label(frame, "GameFontHighlightSmall", "RIGHT") ui.mini:SetPoint("RIGHT", ui.miniBuy, "LEFT", -10, 0)

  -- everything under the header folds away together
  local body = CreateFrame("Frame", nil, frame)
  body:SetPoint("TOPLEFT", 0, -HEAD_H) body:SetSize(WIDTH, BODY_H)
  ui.body = body
  ui.bar = fill(body, "ARTWORK", 0.79, 0.64, 0.29)                             -- how far the round is
  ui.bar:SetPoint("TOPLEFT", 1, 0) ui.bar:SetSize(1, 2)

  local x = 10
  local step = math.min(98, math.floor((WIDTH - 20) / #View.tabs))
  for i, t in ipairs(View.tabs) do
    local tab = CreateFrame("Button", nil, body)
    tab:SetSize(step - 2, 22) tab:SetPoint("TOPLEFT", x, -7)
    tab.key, tab.title = t[1], t[2]
    tab.face = fill(tab, "BACKGROUND", 0.08, 0.07, 0.05) tab.face:SetAllPoints()
    tab.text = label(tab, "GameFontNormalSmall", "CENTER") tab.text:SetPoint("CENTER")
    tab:SetScript("OnClick", function()
      db.ui.tab = tab.key
      if tab.key == "league" then leagueChannels() end      -- inside your click
      safeRefresh()
    end)
    ui.tabs[i] = tab
    x = x + step
  end
  ui.banner = label(body) ui.banner:SetPoint("TOPLEFT", 10, -34) ui.banner:SetWidth(WIDTH - 20)

  ui.titles = CreateFrame("Frame", nil, body)
  ui.titles:SetPoint("TOPLEFT", 1, -50) ui.titles:SetSize(WIDTH - 2, 20)
  fill(ui.titles, "BACKGROUND", 0.13, 0.11, 0.07):SetAllPoints()
  local itemHead = label(ui.titles, "GameFontDisableSmall") itemHead:SetPoint("LEFT", 92, 0) itemHead:SetText("Item")
  ui.itemHead = itemHead
  -- the Watch tab: which items to list, those in the deal search, those out of it, or all
  ui.show = button(ui.titles, 76, "Show: on", function()
    db.ui.watchShow = ({ on = "off", off = "all", all = "on" })[db.ui.watchShow] or "on"
    ui.offset.watch = 0
    safeRefresh()
  end)
  ui.show:SetPoint("LEFT", 6, 0) ui.show:Hide()
  ui.headHits = {}
  for i = 1, MAX_COLS do
    ui.heads[i] = label(ui.titles, "GameFontDisableSmall", "RIGHT")
    local hit = CreateFrame("Button", nil, ui.titles)
    hit:SetScript("OnClick", function(self) if self.key then sortBy(self.key) end end)
    hit:Hide()
    ui.headHits[i] = hit
  end

  for r = 1, ROWS do
    local row = CreateFrame("Frame", nil, body)
    row:SetSize(WIDTH - 2, ROW_H) row:SetPoint("TOPLEFT", 1, -72 - (r - 1) * ROW_H)
    row:EnableMouse(true)
    row.glow = fill(row, "BACKGROUND", 0.17, 0.14, 0.06) row.glow:SetAllPoints() row.glow:Hide()   -- the row a key acts on
    row.mark = fill(row, "ARTWORK", 1, 0.82, 0) row.mark:SetPoint("TOPLEFT") row.mark:SetSize(3, ROW_H) row.mark:Hide()
    row.hover = fill(row, "BORDER", 1, 1, 1, 0.06) row.hover:SetAllPoints() row.hover:Hide()
    local line = fill(row, "ARTWORK", 0.11, 0.1, 0.07) line:SetPoint("BOTTOMLEFT") line:SetPoint("BOTTOMRIGHT") line:SetHeight(1)
    row.button = button(row, 54, "Buy", function() act(row.model) end)
    row.button:SetPoint("LEFT", 8, 0)
    row.icon = row:CreateTexture(nil, "ARTWORK") row.icon:SetSize(18, 18) row.icon:SetPoint("LEFT", 68, 0)
    row.name = label(row) row.name:SetPoint("LEFT", 92, 0) row.name:SetWidth(WIDTH - 110)
    row.cells = {}
    for i = 1, MAX_COLS do row.cells[i] = label(row, "GameFontHighlightSmall", "RIGHT") end
    row:SetScript("OnEnter", function(self)
      self.hover:Show()
      local m = self.model
      if not m or not m.id or not GameTooltip then return end
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      if GameTooltip.SetItemByID then GameTooltip:SetItemByID(m.id) else GameTooltip:SetHyperlink("item:" .. m.id) end
      for _, text in ipairs(m.tip or {}) do GameTooltip:AddLine(text, 1, 0.82, 0, true) end
      GameTooltip:Show()
    end)
    row:SetScript("OnLeave", function(self) self.hover:Hide() if GameTooltip then GameTooltip:Hide() end end)
    row:Hide()
    ui.rows[r] = row
  end
  body:EnableMouseWheel(true)
  local function scroll(delta)
    local tab = db.ui.tab
    ui.offset[tab] = math.max(0, (ui.offset[tab] or 0) - delta)
    safeRefresh()
  end
  body:SetScript("OnMouseWheel", function(_, delta)
    -- on the Deals tab a wheel bound to Buy buys (so a spun wheel works over this window too), on the Sell tab
    -- a wheel bound to Post posts; everywhere else, and with Shift held, the wheel scrolls
    local shift = IsShiftKeyDown and IsShiftKeyDown()
    local action = GetBindingAction and GetBindingAction(delta > 0 and "MOUSEWHEELUP" or "MOUSEWHEELDOWN")
    local tab = db.ui.tab
    if not shift and tab == "deals" and action == "FLIPPY_BUY" then Flippy_BuyTop() return end
    if not shift and tab == "sell" and action == "FLIPPY_POST" then Flippy_PostTop() return end
    scroll(delta)
  end)

  local foot = fill(body, "ARTWORK", 0.09, 0.075, 0.05)
  foot:SetPoint("BOTTOMLEFT", 1, 1) foot:SetPoint("BOTTOMRIGHT", -1, 1) foot:SetHeight(26)
  ui.footLeft = label(body) ui.footLeft:SetPoint("BOTTOMLEFT", 10, 8)
  ui.footRight = label(body, "GameFontHighlightSmall", "RIGHT") ui.footRight:SetPoint("BOTTOMRIGHT", -10, 8)

  local since = 0
  frame:SetScript("OnUpdate", function(_, elapsed)
    since = since + elapsed
    if since < 0.2 then return end
    since = 0
    engine:tick(GetTime())
    safeRefresh()
  end)
  if ns.LeagueUI then                                         -- the League tab's own panel
    ns.LeagueUI.build(body, {
      fill = fill, label = label, button = button, itemIcon = itemIcon, qualityColour = qualityColour,
      coins = coins, paint = paint, View = View, say = say, refresh = safeRefresh,
      league = function() return league end, db = function() return db end,
      guild = function() return IsInGuild and IsInGuild() and GetGuildInfo and (GetGuildInfo("player")) or nil end,
      joined = function(lid) leagueChannel(lid, true) end,
      channels = leagueChannels,
      offset = function() return ui.offset.league or 0 end,
      setOffset = function(v) ui.offset.league = v end,
    })
    ui.leagueBuilt = true
  end
  applyFold()
  frame:Hide()
end

-- ---------------------------------------------------------------- the numbers, as lines to read or copy

statsLines = function()
  local c = db.count
  local lines = {}
  local function add(...) lines[#lines + 1] = string.format(...) end
  add("deals seen %d, bought %d, missed %d, gone before you bought %d, ignored: %d price falls, %d with no room to resell",
    c.deal or 0, c.bought or 0, c.missed or 0, c.gone or 0, c.fell or 0, c.thin or 0)
  add("on paper, had every deal been bought the moment it was seen: %s spent, %s left after reselling just under the next listing",
    coins(c.paperCost or 0), coins(c.paperGain or 0))
  if (c.gone or 0) > 0 then add("deals others took lived %.0f seconds on average", (c.goneLived or 0) / c.gone) end
  add("skipped because you already hold or have listed a day's share of the item: %d", c.enough or 0)
  add("close looks saved this session: %d listings unchanged since a look found them no deal (10 min)", engine.unchanged or 0)
  local on, all, mine = 0, 0, 0
  for id in pairs(FlippyData.items) do
    all = all + 1
    if engine:watched(id) then on = on + 1 end
    if engine.pick[id] ~= nil then mine = mine + 1 end
  end
  add("deal search: %d of %d items in the price table, %d switched by you on the Watch tab", on, all, mine)
  local lowered, known = 0, 0
  for id, d in pairs(FlippyData.items) do
    local w = engine.watch[id]
    if w and w.lv then known = known + 1 if w.lv < d[2] then lowered = lowered + 1 end end
  end
  add("worth: your sweeps have a level for %d items; it is under the table's worth, and counts, for %d", known, lowered)
  add("beyond your purse: %d deals or parts of deals needed more gold than you may spend on one, %s more on paper",
    c.purse or 0, coins(c.purseGain or 0))
  if (c.sweeps or 0) > 0 then
    add("%d sweeps of the house, %.1f seconds each on average", c.sweeps, (c.sweepSeconds or 0) / c.sweeps)
  end
  if (c.rounds or 0) > 0 then
    add("%d whole rounds (sweep, close looks, rest), %.1f seconds each on average", c.rounds, (c.roundSeconds or 0) / c.rounds)
  end
  local answered = (c.look_commodity or 0) + (c.look_item or 0)
  add("close looks: %d answered (%d pooled, %d single, %.1f s on average), %d answered late, %d found the cheap listing already gone, %d timed out (%d never sent, %d with results waiting in the game), %d requests dropped by the game, %d fresh rounds after a stall; now waiting up to %d s",
    answered, c.look_commodity or 0, c.look_item or 0, answered > 0 and (c.lookSeconds or 0) / answered or 0,
    c.look_late or 0, c.look_empty or 0, c.timeout or 0, c.timeoutUnsent or 0, c.timeoutHave or 0, c.dropped or 0,
    c.stalled or 0, engine:waitLimit())
  add("searches the game ignored (it did not even send them): %d, %d of them right after a held deal; a fresh round each time",
    c.ignored or 0, c.ignoredHold or 0)
  local books = {}
  for k, bk in pairs(db.books) do
    local n = 0
    for _ in pairs(bk.auctions or {}) do n = n + 1 end
    books[#books + 1] = string.format("%s%s (%d records, %d history)", k, k == engine.env.who and " [this one]" or "", n, #(bk.history or {}))
  end
  table.sort(books)
  add("books: %s", table.concat(books, "; "))
  local tot = engine:ledger(nil)
  add("ledger: %s spent on %d units, %d sold bringing %s after the cut, deposits lost %s, profit %s; held %d (%s at cost), listed %d (%s at cost)",
    coins(tot.bc), tot.bq, tot.sq, coins(tot.gross - tot.cut), coins(tot.dep), View.signed(tot.profit):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""),
    tot.hq, coins(tot.hc), tot.lq, coins(tot.lc))
  local g = engine:gph(time(), ui.sessionFrom)
  local function fmtRate(w)
    if not w or not w.perHour then return "--" end
    return (w.perHour < 0 and "-" or "+") .. coins(math.abs(w.perHour)) .. "/h (" ..
      (w.perDay < 0 and "-" or "+") .. coins(math.abs(w.perDay)) .. "/d)"
  end
  add("rate: session %s | 1h %s | 24h %s | all %s", fmtRate(g.session), fmtRate(g.h1), fmtRate(g.h24), fmtRate(g.all))
  local ds = engine.lastDeStats or engine.deStats
  add("disenchant: %s (spell=%s, skill=%s, key=%s), %d done; last sweep: %d gear seen, %d warming cache, %d priced, %d beyond your skill, %d queued",
    deReady() and "ACTIVE" or "INACTIVE", tostring(hasDisenchant()), tostring(enchantingSkill() or "unknown"),
    tostring(GetBindingKey and GetBindingKey("CLICK FlippyDEButton:LeftButton") or "unbound"),
    c.de_done or 0, ds and ds.seen or 0, ds and ds.cold or 0, ds and ds.priced or 0, ds and ds.skill or 0, ds and ds.queued or 0)
  add("prices: %s (%s), %s", houses.current and houses.current.label or "?", houses.matched and "matched to your house this session"
    or (houses.manual and "set by hand" or "not matched yet"), housesLine())
  add("extras: gap-sweep=%s, bids=%s (%d open / %s locked; %d placed, %d won, %d outbid)",
    engine.opts.wallReset and "ON" or "OFF", engine.opts.bidEnabled and "ON" or "OFF",
    engine:openBidsCount(time()), coins(engine:openBidsGold(time())),
    c.bid or 0, c.bid_won or 0, c.bid_outbid or 0)
  return lines
end

-- a box whose text can be selected and copied with Ctrl+C: what you paste back to the developer
local function copyText()
  local out = { "Flippy " .. ((C_AddOns and C_AddOns.GetAddOnMetadata and C_AddOns.GetAddOnMetadata(ADDON, "Version")) or "?") ..
    ", " .. (date and date("%Y-%m-%d %H:%M") or "") .. ", prices of " .. tostring(FlippyData.made) }
  for _, line in ipairs(statsLines()) do out[#out + 1] = line end
  local o = engine.opts
  out[#out + 1] = string.format("settings: smallest profit %s, %d%% of gold per deal, listings %s, rest %d s; state %s, last round %s, %d in the queue",
    coins(o.minProfit), math.floor(o.spendShare * 100 + 0.5), ({ "2 h", "8 h", "24 h" })[o.duration] or "?", o.pause,
    engine.state, engine.lastRoundSeconds and (math.floor(engine.lastRoundSeconds) .. " s") or "none yet", #engine.queue)
  out[#out + 1] = "latest events:"
  for _, line in ipairs(View.log(db.log, FlippyData.items, 40)) do out[#out + 1] = line end
  out[#out + 1] = "auctions Flippy tracks (open ones, and the last day):"
  local tnow = time()
  for _, r in ipairs(engine:auctions()) do
    local doneAt = r.soldAt or r.endedAt
    if r.st == "up" or r.st == "ended" or (doneAt and tnow - doneAt < 86400) then
      out[#out + 1] = string.format("  %s x%d at %s, %s, auction %s%s", r.n or r.id, r.q, coins(r.p), r.st,
        tostring(r.a or "unknown"), r.src and (", from " .. r.src) or "")
    end
  end
  out[#out + 1] = "your auctions as the game last listed them:"
  for _, x in ipairs(engine.lastOwned or {}) do
    local d = FlippyData.items[x.id or 0]
    out[#out + 1] = string.format("  %s x%s, %s, auction %s, %s left, price %s", d and d[5] or ("item " .. tostring(x.id)),
      tostring(x.q), x.st == 1 and "sold" or "up", tostring(x.a), x.left and View.age(x.left) or "?", x.p and coins(x.p) or "?")
  end
  out[#out + 1] = "messages with the auction house, newest last:"
  for i = math.max(1, #trace - 149), #trace do out[#out + 1] = trace[i] end
  if db.stallTrace then
    out[#out + 1] = "messages just before the last stall:"
    for _, line in ipairs(db.stallTrace) do out[#out + 1] = line end
  end
  local text = table.concat(out, "\n")
  return (text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""))
end

local copyFrame
showCopy = function()
  if not copyFrame then
    local f = CreateFrame("Frame", "FlippyCopyFrame", UIParent)
    f:SetSize(640, 360) f:SetPoint("CENTER") f:SetFrameStrata("DIALOG")
    f:EnableMouse(true) f:SetMovable(true) f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving) f:SetScript("OnDragStop", f.StopMovingOrSizing)
    fill(f, "BACKGROUND", 0.42, 0.35, 0.2):SetAllPoints()
    local face = fill(f, "BORDER", 0.055, 0.05, 0.045, 0.98)
    face:SetPoint("TOPLEFT", 1, -1) face:SetPoint("BOTTOMRIGHT", -1, 1)
    local title = label(f, "GameFontNormal") title:SetPoint("TOPLEFT", 10, -9)
    title:SetText("Press Ctrl+C to copy, then paste it to the developer")
    local close = button(f, 56, "Close", function() f:Hide() end)
    close:SetPoint("TOPRIGHT", -8, -6) close:Caption("Close", true)
    local box = CreateFrame("EditBox", nil, f)
    box:SetMultiLine(true) box:SetAutoFocus(false) box:SetFontObject("GameFontHighlightSmall")
    box:SetPoint("TOPLEFT", 10, -34) box:SetPoint("BOTTOMRIGHT", -10, 10)
    box:SetScript("OnEscapePressed", function() f:Hide() end)
    box:SetScript("OnTextChanged", function(self, byUser) if byUser then self:SetText(f.text) self:HighlightText() end end)  -- read only
    f.box = box
    copyFrame = f
  end
  copyFrame.text = copyText()
  copyFrame.box:SetText(copyFrame.text)
  copyFrame:Show()
  copyFrame.box:SetFocus()
  copyFrame.box:HighlightText()
end

-- ---------------------------------------------------------------- keys, events, commands

function Flippy_Toggle()
  if not engine or not frame then return end
  local problem = not engine.running and pricesProblem()
  if problem then say(problem) safeRefresh() return end
  if engine.running then
    engine:stop()
  elseif frame:IsShown() then
    engine:start(GetTime())
  else
    say("open the auction house first")
  end
  safeRefresh()
end

function Flippy_BuyTop()                       -- bound key: one press, at most one purchase (or one check)
  if not engine then return end
  local now, money, best = GetTime(), GetMoney(), nil
  if engine.hold then
    local h = engine.dealByKey[engine.hold.key]
    if h and not h.poor and not h.vendor and h.total <= money then best = h end
  end
  if not best then
    for _, d in ipairs(engine:deals()) do if not d.poor and not d.vendor and d.total <= money then best = d break end end
  end
  if not best then
    for _, d in ipairs(engine:deals()) do if not d.poor and d.total <= money then best = d break end end
  end
  if not best then sayOnce(#engine:deals() > 0 and "no deal you can afford" or "no deal to buy right now") return end
  local ok, why = engine:buy(best, now, true)
  if why then sayOnce(why) elseif ok == "check" then sayOnce("checking that it is still there; press again to buy") end
  safeRefresh()
end

function Flippy_PostTop()                      -- bound key: one press, at most one post (or one confirmation)
  if not engine then return end
  local now = GetTime()
  local ok, why
  if engine.posting then
    ok, why = engine:post(nil, now)
  else
    local best = engine:sales()[1]
    if not best then
      local waiting = engine:waiting()
      if #waiting > 0 then
        why = (waiting[1].name or ("item " .. waiting[1].itemID)) .. " is not in your bags yet: collect your mail"
      elseif not engine.running then
        why = "press Start: prices for what you hold are worked out during the scan"
      elseif next(engine.book.stock) then
        why = "not priced yet: it is done at the start of the next round"
      else
        why = "nothing to post: only what Flippy bought, or /fp add, is offered"
      end
    elseif best.hold then                         -- a held item is never posted by the key
      why = best.name .. " is held: the market is under your cost. Its Loss button posts it anyway."
    else
      ok, why = engine:post(best, now)
    end
  end
  if why then sayOnce(why) end
  safeRefresh()
end

function Flippy_CancelTop()                    -- bound key: one press, cancels the top profitable undercut
  if not engine then return end
  local best = engine:bestCancel(time())
  if not best then sayOnce("no profitable undercut to cancel right now") return end
  local ok, why = engine:cancel(best, GetTime())
  if why then sayOnce(why) end
  safeRefresh()
end

syncBags = function(includeAll, quiet)
  if not engine or not engine.book then return 0, 0 end
  local counts, locs = {}, {}
  local C = C_Container
  for b = 0, LAST_BAG do
    for slot = 1, (C and C.GetContainerNumSlots(b)) or 0 do
      local id = C.GetContainerItemID(b, slot)
      if id then
        local info = C.GetContainerItemInfo(b, slot)
        if info and not info.isLocked and not info.isBound then
          local loc = ItemLocation:CreateFromBagAndSlot(b, slot)
          local bound = C_Item and C_Item.IsBound and C_Item.IsBound(loc)
          if not bound then
            counts[id] = (counts[id] or 0) + (info.stackCount or 1)
            locs[id] = locs[id] or loc
          end
        end
      end
    end
  end
  local itemsRestored, unitsRestored = 0, 0
  for id, have in pairs(counts) do
    local inStock = (engine.book.stock[id] and engine.book.stock[id].q) or 0
    local inDE = (engine.book.de and engine.book.de[id] and engine.book.de[id].q) or 0
    local inVend = (engine.book.vend and engine.book.vend[id] and engine.book.vend[id].q) or 0
    local missing = have - inStock - inDE - inVend
    if missing > 0 then
      local knownCost = engine:knownUnitCost(id)
      local inTable = FlippyData.items[id] ~= nil
      if knownCost or (includeAll and inTable) then
        local key = locs[id] and C_AuctionHouse and C_AuctionHouse.GetItemKeyFromItem and C_AuctionHouse.GetItemKeyFromItem(locs[id]) or nil
        if engine:restoreStock(id, missing, knownCost, key) then
          itemsRestored = itemsRestored + 1
          unitsRestored = unitsRestored + missing
          engine:reprice(id, GetTime())
        end
      end
    end
  end
  if itemsRestored > 0 then
    say(string.format("syncbags: restored %d items (%d units) into Sell tab using original costs.", itemsRestored, unitsRestored))
  elseif not quiet then
    say("syncbags: no orphaned Flippy items found in bags" .. (includeAll and "" or " (try '/fp syncbags all' to also include other AH items in bags)"))
  end
  return itemsRestored, unitsRestored
end

local start
local loader = CreateFrame("Frame")
loader:RegisterEvent("ADDON_LOADED")
-- opens the character's book and builds the window, once the game knows who is playing
start = function(self)
  local who = UnitName("player") .. "-" .. GetRealmName()   -- one book per character
  db.books[who] = db.books[who] or {}
  local house = findHouses()
  if not house then
    say("no prices for your auction house: Flippy_" .. tostring(houses.region or "EU") ..
        " is missing or switched off in the AddOns list, or has no table for your faction yet")
    return
  end
  useHouse(house)
  engine = Engine.new(tracedAPI, FlippyData.items,
    { money = GetMoney, clock = time, vendors = FlippyVendors and FlippyVendors.items, seen = db.seen,
      sell = FlippyData.sell, pick = db.pick, watch = db.watch, novendor = FlippyData.novendor,
      mats = FlippyData.mats, itemMeta = itemMeta, deReady = deReady, deSkill = enchantingSkill,
      vendorLive = house.vendor, onSweep = onSweep, margin = house.margin or FlippyData.margin,
      playerName = function() return UnitName and UnitName("player") or nil end,
      sellPrice = function(id)                    -- the game's own vendor price, when it has the item cached
        local f = (C_Item and C_Item.GetItemInfo) or GetItemInfo
        if not f then return nil end
        return select(11, f(id))
      end,
      itemName = function(id)
        local f = (C_Item and C_Item.GetItemNameByID) or GetItemInfo
        return f and (f(id)) or nil
      end,
      vendorPrices = db.vendorPrices, log = log, notify = notify, browseQuery = browseQuery(), book = db.books[who], bag = bag,
      books = db.books, who = who, backup = function(key, copy) db.bookBackup = db.bookBackup or {} db.bookBackup[key] = copy end,
      commoditySorts = sorts("Price"), itemSorts = sorts("Buyout", "Price"), ownedSorts = {} }, db.opts)
  ns.engine = engine                                         -- for tools/render, which drives a made-up auction house
  if ns.League then                                          -- Flippy League: one record per character
    local me = UnitName("player") .. "-" .. myRealm()
    db.leagues = db.leagues or {}
    db.leagues[me] = db.leagues[me] or {}
    league = ns.League.new(db.leagues[me], leagueEnv(me))
    ns.league = league
    if C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then pcall(C_ChatInfo.RegisterAddonMessagePrefix, ns.League.PREFIX) end
  end
  if not deButton then
    local okBtn, btn = pcall(CreateFrame, "Button", "FlippyDEButton", UIParent, "SecureActionButtonTemplate")
    if okBtn and btn then
      if btn.RegisterForClicks then
        btn:RegisterForClicks((GetCVarBool and GetCVarBool("ActionButtonUseKeyDown")) and "AnyDown" or "AnyUp")
      end
      btn:SetAttribute("type", "macro")
      btn:SetAttribute("macrotext", "")
      btn:SetScript("PreClick", function()
        if dePending or not deTarget then return end
        dePending = { id = deTarget.id, had = bagTotal(deTarget.id), mats = snapshotDEMats(), at = GetTime() }
      end)
      deButton = btn
    end
  end
  for _, x in ipairs(engine:fixNoVendor()) do
    say(string.format("%s: vendors do not buy it. Its vendor sale (%d bought for %s) is out of the ledger;%s",
      x.name, x.q, coins(x.c), x.held > 0 and (" the " .. x.held .. " you hold are back on the Sell tab for the auction house.") or
      " Flippy no longer knew you held any: if you do, /fp add puts them in the book."))
  end
  local ok, err = pcall(build)
  if not ok then
    frame = nil
    say("the window could not be built. Please copy this line to the developer: " .. tostring(err))
    return
  end
  for _, e in ipairs(EVENTS) do self:RegisterEvent(e) end
  for _, e in ipairs(OTHER_EVENTS) do self:RegisterEvent(e) end
  if hooksecurefunc and BuyMerchantItem then hooksecurefunc("BuyMerchantItem", function(...) onBuy(...) end) end
  if hooksecurefunc then                                      -- Shift-click on an item adds it to your league picks
    local function onLink(link) if ns.LeagueUI then pcall(ns.LeagueUI.link, link) end end
    if ChatEdit_InsertLink then hooksecurefunc("ChatEdit_InsertLink", onLink)          -- one of the two, never both:
    elseif ChatFrameUtil and ChatFrameUtil.InsertLink then hooksecurefunc(ChatFrameUtil, "InsertLink", onLink) end  -- one may call the other
  end
  -- a search of yours in the game's Buy tab shares the one browse list with Flippy's sweep: the sweep
  -- steps aside for a while, so neither reads or overwrites the other's results
  if hooksecurefunc and C_AuctionHouse and C_AuctionHouse.SendBrowseQuery then
    hooksecurefunc(C_AuctionHouse, "SendBrowseQuery", function()
      if not ownBrowse and engine then
        note("you searched in the game's Buy tab: the sweep waits")
        engine:yourBrowse(GetTime())
      end
    end)
  end
  -- once: buys, sales and posts from the log of earlier versions, including listings 0.3.x dropped
  local book = db.books[who]
  local chars = 0
  for _ in pairs(db.books) do chars = chars + 1 end
  if not book.vendFromLog then
    book.vendFromLog = true
    for _, e in ipairs(db.log) do
      if e.e == "vendor" and e.id then
        local v = book.vend[e.id] or { q = 0, fromLog = true }
        v.q = v.q + (e.q or 0)
        local d = FlippyData.items[e.id]
        v.n = v.n or (d and d[5]) or ((C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(e.id)) or nil)
        book.vend[e.id] = v
      end
    end
  end
  if not book.recovered2 and chars == 1 then
    -- 0.4.2: sales seen by earlier versions get a row on the Listed tab, and posts the game never numbered
    -- come back too, for the game's list or the mail to settle
    book.recovered2 = true
    local closedQ = {}
    for _, e in ipairs(db.log) do
      if e.e == "sold" then engine:recoverSale(e, FlippyData.items) end
      if (e.e == "sold" or e.e == "cancelled") and e.id then closedQ[e.id .. "x" .. (e.q or 1)] = (closedQ[e.id .. "x" .. (e.q or 1)] or 0) + 1 end
    end
    for _, e in ipairs(db.log) do
      if e.e == "posted" and (not e.a or e.a == 0) then
        local k = e.id .. "x" .. (e.q or 1)
        if (closedQ[k] or 0) > 0 then closedQ[k] = closedQ[k] - 1 else engine:recover(e, FlippyData.items) end
      end
    end
  end
  if not book.recovered and chars == 1 then
    book.recovered = true
    local closed = {}
    for _, e in ipairs(db.log) do if (e.e == "sold" or e.e == "cancelled") and e.a then closed[e.a] = true end end
    local fresh = #book.history == 0
    for _, e in ipairs(db.log) do
      if fresh and (e.e == "bought" or e.e == "owned") then
        engine:record({ e = "buy", id = e.id, q = e.q or 1, c = e.c or 0, t = e.t, hand = e.e == "owned" or nil })
      elseif fresh and e.e == "sold" then
        local gross = (e.p or 0) * (e.q or 1)
        engine:record({ e = "sale", id = e.id, q = e.q or 1, gross = gross, cut = math.floor(gross * 0.05), cogs = e.c or 0, t = e.t })
      elseif e.e == "posted" and e.a and not closed[e.a] then
        engine:recover(e, FlippyData.items)
      end
    end
  end
end

loader:SetScript("OnEvent", function(self, event, a, b, c, d)
  if event == "PLAYER_LOGIN" then
    self:UnregisterEvent("PLAYER_LOGIN")
    if not engine and db then start(self) end
    return
  end
  if event == "ADDON_LOADED" then
    if a ~= ADDON then return end
    FlippyDB = FlippyDB or {}
    db = FlippyDB
    db.log, db.count, db.opts, db.books, db.ui = db.log or {}, db.count or {}, db.opts or {}, db.books or {}, db.ui or {}
    db.seen, db.vendorPrices, db.bwSeen = db.seen or {}, db.vendorPrices or {}, nil   -- 0.6.8: no Blackwater goods
    if db.ui.tab == "blackwater" then db.ui.tab = "deals" end
    db.pick, db.watch = db.pick or {}, db.watch or {}      -- your switches on the Watch tab, and what the sweeps saw
    db.ui.watchShow = db.ui.watchShow or "on"
    if db.ui.sound == nil then db.ui.sound = true end
    db.ui.scale, db.ui.tab = db.ui.scale or 1, db.ui.tab or "deals"
    db.ui.sort = db.ui.sort or {}
    for tab, default in pairs(View.sortable) do db.ui.sort[tab] = db.ui.sort[tab] or { key = default.key, asc = default.asc } end
    if not db.ui.hoursFixed then                  -- 0.4.3: durations are 2 / 8 / 24 h; a stored choice meant 12 / 24 / 48
      db.ui.hoursFixed = true
      if db.opts.duration == 2 or db.opts.duration == 3 then db.opts.duration = 3 elseif db.opts.duration == 1 then db.opts.duration = 2 end
    end
    db.houseFor = db.houseFor or {}                       -- [realm-faction] = { slug, at, manual }: the prices that fit
    if not FlippyData then say("Data.lua is missing: nothing to do") return end
    -- the character's name: on a fresh login the game may not know it yet when addons load, and a book opened
    -- under a stand-in name is a new, empty one (seen 2026-11-21); then everything waits for PLAYER_LOGIN
    local name = UnitName and UnitName("player")
    if not name or name == "" or name == UNKNOWNOBJECT or name == "Unknown" or not GetRealmName or (GetRealmName() or "") == "" then
      self:RegisterEvent("PLAYER_LOGIN")
      return
    end
    start(self)
    return
  elseif event == "MAIL_SHOW" or event == "MAIL_INBOX_UPDATE" then
    if event == "MAIL_SHOW" then
      mailLoaded = false
      if CheckInbox then pcall(CheckInbox) end
    else
      mailLoaded = true
    end
    if engine then
      local ok, err = pcall(function()
        local n = engine:onMail(readMail(), GetTime())
        if n > 0 then say(n .. " auction " .. (n == 1 and "result" or "results") .. " found in your mail; see the Listed and Ledger tabs") end
        if event == "MAIL_INBOX_UPDATE" then
          engine:mailItems(inboxItems(), time())   -- vendor buys taken out and sold
          local num, total = GetInboxNumItems()
          if (num or 0) == 0 and (total or 0) == 0 and engine.book then
            local t, settled = time(), 0
            for _, r in pairs(engine.book.auctions or {}) do
              local due = (r.payAt and r.payAt <= t) or (not r.payAt and r.soldAt and t - r.soldAt >= 3600)
              if r.st == "sold" and not r.settled and due then
                r.settled = true
                settled = settled + 1
              end
            end
            if settled > 0 then say("settled " .. settled .. " remaining sales (inbox empty)") end
            ui = ui or {}
            ui.pruneSeq = (ui.pruneSeq or 0) + 1
            local seq = ui.pruneSeq
            if C_Timer and C_Timer.After then
              C_Timer.After(8, function()
                if not engine or not engine.book or not ui or ui.pruneSeq ~= seq then return end
                -- NEVER prune stock unless MailFrame is STILL open and loaded with a confirmed empty inbox!
                if not (MailFrame and MailFrame:IsShown()) or not mailLoaded then return end
                local n2, tot2 = GetInboxNumItems()
                if (n2 or 0) > 0 or (tot2 or 0) > 0 or (HasNewMail and HasNewMail()) then return end
                local nowT = time()
                local getCount = (C_Item and C_Item.GetItemCount) or GetItemCount
                for itemID, s in pairs(engine.book.stock or {}) do
                  local fresh = s and s.at and (nowT - s.at) < 3600
                  local inBags = bagTotal(itemID) + ((getCount and getCount(itemID, false)) or 0)
                  if not fresh and inBags == 0 then
                    engine.book.stock[itemID] = nil
                  end
                end
                for itemID, s in pairs(engine.book.de or {}) do
                  local fresh = s and s.at and (nowT - s.at) < 3600
                  local inBags = bagTotal(itemID) + ((getCount and getCount(itemID, false)) or 0)
                  if not fresh and inBags == 0 then
                    engine.book.de[itemID] = nil
                  end
                end
              end)
            end
          end
        end
      end)
      if not ok then say("reading the mail failed. Please copy this line to the developer: " .. tostring(err)) end
    end
    return
  elseif event == "MAIL_CLOSED" then
    mailLoaded = false
    if ui then ui.pruneSeq = (ui.pruneSeq or 0) + 1 end   -- cancel any pending empty-inbox prune timer
    pcall(updateDEButton)
    return
  elseif event == "MERCHANT_SHOW" or event == "MERCHANT_UPDATE" then
    if not engine or not frame then return end
    local ok, err = pcall(function()
      local m, byIndex = readMerchant()
      ui.merchantByIndex = byIndex
      local npc = UnitName and UnitName("npc") or nil
      local zone = (GetSubZoneText and GetSubZoneText() ~= "" and GetSubZoneText()) or (GetZoneText and GetZoneText()) or nil
      local mine = {}
      for id, x in pairs(m) do
        if engine.vendors[id] then
          mine[id] = x
          -- what Forever really charges, where, and whether stock is limited (the game: -1 = unlimited, else units left)
          local lim = x.avail ~= nil and x.avail >= 0
          engine.vendorPrices[id] = { p = x.p, npc = npc, zone = zone, t = time(), lim = lim and 1 or 0,
                                      stock = lim and x.avail or nil }
        end
      end
      ui.merchant, ui.merchantName = mine, npc
      if event == "MERCHANT_SHOW" and #View.vendor(engine, time(), mine) > 0 then
        db.ui.tabBeforeVendor = db.ui.tabBeforeVendor or db.ui.tab
        db.ui.tab = "vendor"
        frame:Show()
      end
    end)
    if not ok then say("reading the vendor failed. Please copy this line to the developer: " .. tostring(err)) end
    safeRefresh()
    return
  elseif event == "MERCHANT_CLOSED" then
    if ui then ui.merchant, ui.merchantByIndex, ui.merchantName = nil, nil, nil end
    if db.ui.tabBeforeVendor then db.ui.tab, db.ui.tabBeforeVendor = db.ui.tabBeforeVendor, nil end
    if frame and not ui.atAH then frame:Hide() end
    return
  elseif event == "CHAT_MSG_ADDON" then
    if league and a == ns.League.PREFIX and type(b) == "string" then
      local ok, err = pcall(league.receive, league, b, fullName(d), serverNow())
      if not ok then note("league message failed: " .. tostring(err)) end
    end
    return
  elseif event == "CHAT_MSG_SYSTEM" then
    if engine and type(a) == "string" then
      local sold, expired = a:match(SOLD_CHAT), a:match(EXPIRED_CHAT)
      if sold then engine:onChat("sold", sold, GetTime()) elseif expired then engine:onChat("expired", expired, GetTime()) end
    end
    return
  elseif not engine or not frame then
    return
  end
  if engine.state == "sweep" and PAGING[event] then sweepNoise = sweepNoise + 1 else note(event .. describe(a)) end
  if event == "AUCTION_HOUSE_SHOW" then
    ui.atAH = true
    if not houses.tsmReady and tsmAsk() and houses.current then         -- TSM's prices are loaded by now: fold them in
      houses.tsmReady = true
      useHouse(houses.current)
      local t = houses.tsm
      if t then say(string.format("prices: TSM's for %d items (your house's for %d)", t.region, t.realm)) end
    end
    if not db.ui.houseByHand then
      local z = (GetZoneText and GetZoneText() or "") .. "|" .. (GetSubZoneText and GetSubZoneText() or "") ..
                "|" .. (GetMinimapZoneText and GetMinimapZoneText() or "")
      local bw = z:find("Booty Bay", 1, true) or z:find("Gadgetzan", 1, true) or z:find("Everlook", 1, true)
      engine:setHouse(bw and "blackwater" or "faction")
    end
    frame:Show()
    pcall(syncBags, false, true)
    safeRefresh()
  elseif event == "AUCTION_HOUSE_CLOSED" then
    ui.atAH = false
    engine:stop()
    frame:Hide()
  else
    engine:onEvent(event, a, b, GetTime())
  end
end)

-- what you buy at a vendor, if it is vendor goods Flippy knows: booked once the gold has left your bags
local buys, buyMoney, lastMoney = {}, nil, nil
onBuy = function(index, quantity)
  local x = ui and ui.merchantByIndex and ui.merchantByIndex[index]
  if not engine or not x or not engine.vendors[x.id] then return end
  if #buys == 0 then buyMoney = lastMoney or GetMoney() end     -- the gold just before this purchase
  buys[#buys + 1] = { id = x.id, units = quantity or x.stack, unit = x.p, at = GetTime() }
end
settleBuys = function()
  if #buys == 0 then lastMoney = GetMoney() return end
  if GetTime() - buys[#buys].at < 1 then return end
  local spent = buyMoney - GetMoney()
  for _, b in ipairs(buys) do
    local cost = b.units * b.unit
    if spent >= cost * 0.98 then
      engine:own(b.id, b.units, b.unit, nil, "vendor")
      spent = spent - cost
      local v = engine.vendors[b.id] or engine.data[b.id]
      say(string.format("booked %d x %s at %s each; %s", b.units, v and v[5] or b.id, coins(b.unit),
        "it is priced on the Sell tab at the auction house"))
    end
  end
  buys, buyMoney, lastMoney = {}, nil, GetMoney()
end

-- anywhere in the game: track finished DE casts, settle vendor buys, and ping when sale money arrives
local pingSince = 0
local function checkDEProgress()
  if not dePending or not engine then return end
  local now = GetTime()
  if bagTotal(dePending.id) < dePending.had then
    dePending.goneAt = dePending.goneAt or now
    if now - dePending.goneAt >= 0.6 then
      local after, gained = snapshotDEMats(), {}
      for _, mid in ipairs(DE_MAT_IDS) do
        local diff = (after[mid] or 0) - (dePending.mats[mid] or 0)
        if diff > 0 then gained[mid] = diff end
      end
      local name, summary = engine:bookDEYield(dePending.id, gained, now)
      deFailCount[dePending.id] = nil
      say("disenchanted " .. name .. (#summary > 0 and (" -> " .. table.concat(summary, ", ") .. "; queued for Sell tab")
        or " (no mats detected — check Auto Loot is on!)"))
      dePending = nil
      safeRefresh()
    end
  elseif now - dePending.at >= 6 then
    local id = dePending.id
    deFailCount[id] = (deFailCount[id] or 0) + 1
    if deFailCount[id] >= 2 then
      if engine.book and engine.book.de then engine.book.de[id] = nil end
      say("could not disenchant item " .. id .. " twice: removed from DE queue")
    else
      deFailCool[id] = now + 60
      say("disenchant of item " .. id .. " did not finish; retrying in 60s")
    end
    dePending = nil
    safeRefresh()
  end
end

local leagueSince, leagueErr = 0, false
loader:SetScript("OnUpdate", function(_, elapsed)
  leagueSince = leagueSince + (elapsed or 0)
  if league and leagueSince >= 1 then
    leagueSince = 0
    local ok, err = pcall(league.tick, league, serverNow())
    if not ok and not leagueErr then leagueErr = true say("the league stopped. Please copy this line to the developer: " .. tostring(err)) end
  end
  if engine then
    settleBuys()
    pcall(checkDEProgress)
  end
  pingSince = pingSince + (elapsed or 0)
  if pingSince < 5 or not engine then return end
  pingSince = 0
  engine:vendorHeld()                             -- anywhere in the game: a vendor buy seen in your bags, then gone, was sold
  local g, n = engine:moneyArrived(time())
  if n > 0 then
    say(string.format("%s from %d %s is in your mailbox now", coins(g), n, n == 1 and "sale" or "sales"))
    if db.ui.sound and PlaySound and SOUNDKIT and SOUNDKIT.AUCTION_WINDOW_OPEN then PlaySound(SOUNDKIT.AUCTION_WINDOW_OPEN) end
  end
end)

SLASH_FLIPPY1 = "/flippy"
SLASH_FLIPPY2 = "/fp"
SlashCmdList["FLIPPY"] = function(msg)
  if not engine then say("not loaded: no price data") return end
  local cmd, value = (msg or ""):match("^(%S*)%s*(.-)$")
  if cmd == "preset" then
    for _, p in ipairs(View.presets or {}) do
      if value == p.id then
        applyPreset(p)
        if ui and ui.panel and ui.panel.refresh then ui.panel.refresh() end
        return
      end
    end
    say("presets: /fp preset starter | recommended | highgold (or click Settings in the window)")
  elseif cmd == "daily" and tonumber(value) then
    db.opts.dailyShare = math.max(0.05, math.min(0.50, tonumber(value) / 100))
    engine.opts.dailyShare = db.opts.dailyShare
    say(string.format("holding cap set to %d%% of daily sales per item", db.opts.dailyShare * 100))
  elseif cmd == "settings" or cmd == "setup" then
    ui.panel = ui.panel or buildSettings()
    if ui.panel:IsShown() then
      ui.panel:Hide()
    else
      if ui.panel.refresh then ui.panel.refresh() end
      ui.panel:Show()
    end
  elseif cmd == "bid" or cmd == "bidsnipe" then
    if value == "off" or value == "0" then
      db.opts.bidEnabled = false
      engine.opts.bidEnabled = false
      say("short-time (<30m) bid-sniping: OFF")
    elseif value == "on" or value == "1" then
      db.opts.bidEnabled = true
      engine.opts.bidEnabled = true
      say("short-time (<30m) bid-sniping: ON")
    else
      say("short-time bid-sniping is " .. (engine.opts.bidEnabled and "ON" or "OFF") .. " (/fp bid on|off)")
    end
  elseif cmd == "gapsweep" or cmd == "resetwall" then
    if value == "off" or value == "0" then
      db.opts.wallReset = false
      engine.opts.wallReset = false
      say("commodity gap-sweep: OFF")
    elseif value == "on" or value == "1" then
      db.opts.wallReset = true
      engine.opts.wallReset = true
      say("commodity gap-sweep: ON")
    else
      say("commodity gap-sweep is " .. (engine.opts.wallReset and "ON" or "OFF") .. " (/fp gapsweep on|off)")
    end
  elseif cmd == "bids" then
    engine:pruneBids(time())
    local n = 0
    for aid, b in pairs(engine.book.bids or {}) do
      n = n + 1
      say(string.format("open bid #%s: 1x %s at %s (worth %s, placed %s ago)", tostring(aid), b.n or b.id, coins(b.c or 0), coins(b.w or 0), View.age(time() - (b.at or time()))))
    end
    if n == 0 then say("no active short-time bids") end
  elseif cmd == "de" then
    if value == "off" or value == "0" then
      db.opts.deEnabled = false
      engine.opts.deEnabled = false
      say("disenchanting arbitrage: OFF")
      return
    elseif value == "on" or value == "1" then
      db.opts.deEnabled = true
      engine.opts.deEnabled = true
      say("disenchanting arbitrage: ON (needs Enchanting + a key bound to 'Disenchant next bought item')")
      return
    end
    local n = 0
    for id, s in pairs(engine.book.de or {}) do
      n = n + 1
      say(string.format("DE queue: %d x %s (cost %s, expect %s, in bags %d)", s.q or 0, s.n or id, coins(s.c or 0), coins(s.w or 0), bagTotal(id)))
    end
    if n == 0 then say("DE queue is empty") end
    local ds = engine.lastDeStats or engine.deStats
    say(string.format("disenchanting: %s (spell=%s, Enchanting skill=%s, key=%s) | last sweep: %d gear, %d warming cache, %d priced, %d beyond your skill, %d queued",
      deReady() and "ACTIVE" or "INACTIVE", tostring(hasDisenchant()), tostring(enchantingSkill() or "unknown: no disenchant deals"),
      tostring(GetBindingKey and GetBindingKey("CLICK FlippyDEButton:LeftButton") or "unbound"),
      ds and ds.seen or 0, ds and ds.cold or 0, ds and ds.priced or 0, ds and ds.skill or 0, ds and ds.queued or 0))
  elseif cmd == "min" and tonumber(value) then
    db.opts.minProfit = math.floor(tonumber(value) * 100)
    engine.opts.minProfit = db.opts.minProfit
    say("smallest deal shown: " .. coins(db.opts.minProfit))
  elseif cmd == "share" and tonumber(value) then
    db.opts.spendShare = math.max(0.05, math.min(1, tonumber(value) / 100))
    engine.opts.spendShare = db.opts.spendShare
    say(string.format("at most %d%% of your gold in one deal", db.opts.spendShare * 100))
  elseif cmd == "stats" then
    for _, line in ipairs(statsLines()) do say(line) end
  elseif cmd == "gph" or cmd == "rate" then
    for _, line in ipairs(View.gphLines(engine, time(), ui.sessionFrom, GetMoney and GetMoney() or 0, db.count and db.count.roundSeconds or 0)) do
      say(line)
    end
  elseif cmd == "copy" then
    showCopy()
  elseif cmd == "alert" then
    bigAlert(paint(View.GOLD, "Flippy alert test") .. paint(View.GREY, "   a big deal looks like this"))
  elseif cmd == "hours" and ({ ["2"] = 1, ["8"] = 2, ["24"] = 3 })[value] then
    db.opts.duration = ({ ["2"] = 1, ["8"] = 2, ["24"] = 3 })[value]
    engine.opts.duration = db.opts.duration
    say("listings run " .. value .. " hours")
  elseif cmd == "syncbags" then
    syncBags(value == "all", false)
    safeRefresh()
  elseif cmd == "book" then
    for id, s in pairs(engine.book.stock) do say(string.format("holding %d x %s, cost %s", s.q, s.n or id, coins(s.c))) end
    for _, r in ipairs(engine:auctions()) do
      if r.st == "up" or r.st == "ended" then say(string.format("%s: %d x %s at %s each", r.st == "up" and "listed" or "left the list", r.q, r.n or r.id, coins(r.p))) end
    end
  elseif cmd == "add" then
    -- /fp add <shift-clicked item or item id> [how many] [cost each in silver]
    local id = tonumber(value:match("item:(%d+)") or value:match("^(%d+)"))
    local rest = value:gsub("|c.-|r", ""):gsub("^%d+", "")
    local nums = {}
    for n in rest:gmatch("[%d%.]+") do nums[#nums + 1] = tonumber(n) end
    local qty, each = math.floor(nums[1] or 1), nums[2] and math.floor(nums[2] * 100 + 0.5)
    if not id or not each then
      say("/fp add <shift-click the item, or its id> <how many> <what you paid for each, in silver>, e.g. /fp add 8218 1 14.5")
    elseif engine:own(id, qty, each, (function()
        local loc = bag(id)                       -- the game's key for it, read from your bags when it is there
        return loc and C_AuctionHouse.GetItemKeyFromItem and C_AuctionHouse.GetItemKeyFromItem(loc) or nil
      end)()) then
      say(string.format("in the book: %d x %s at %s each. It is priced on the Sell tab within a round.",
        qty, engine.book.stock[id].n, coins(each)))
    end
  elseif cmd == "house" then
    if value == "bw" or value == "blackwater" then engine:setHouse("blackwater") db.ui.houseByHand = true
    elseif value == "faction" or value == "alliance" then engine:setHouse("faction") db.ui.houseByHand = true
    else db.ui.houseByHand = nil end
    say("this auction house is " .. (engine.house == "blackwater" and "Blackwater" or "your faction's") ..
      (db.ui.houseByHand and " (set by hand; /fp house auto to let Flippy tell by the town)" or " (told by the town)"))
  elseif cmd == "watch" then
    -- /fp watch on|off <shift-clicked item or id>, /fp watch reset (every switch back to the table's choice)
    local how, rest = value:match("^(%S*)%s*(.-)$")
    local id = tonumber(rest:match("item:(%d+)") or rest:match("^(%d+)"))
    if how == "reset" then
      local n = 0
      for k in pairs(engine.pick) do engine.pick[k] = nil n = n + 1 end
      engine.watchVersion = engine.watchVersion + 1
      say(n .. " switches forgotten: the deal search is the table's again")
    elseif (how == "on" or how == "off") and id and FlippyData.items[id] then
      engine:setWatched(id, how == "on")
      say(FlippyData.items[id][5] .. (how == "on" and ": in the deal search" or ": out of the deal search"))
    elseif (how == "on" or how == "off") and id then
      say("item " .. id .. " is not in the price table: Flippy has no worth for it, so it cannot judge a deal")
    else
      local on, all = 0, 0
      for k in pairs(FlippyData.items) do all = all + 1 if engine:watched(k) then on = on + 1 end end
      say(on .. " of " .. all .. " items in the deal search. The Watch tab lists them; /fp watch on|off <item>, /fp watch reset")
    end
  elseif cmd == "prices" then
    local pick
    for _, h in ipairs(houses.list) do if value ~= "" and (h.slug == value or h.slug:find(value, 1, true)) then pick = h end end
    if value == "auto" then
      db.houseFor[houses.key], houses.manual, houses.matched = nil, nil, false
      say("prices: Flippy matches them to your house again at the end of the next whole sweep")
    elseif pick then
      db.houseFor[houses.key] = { slug = pick.slug, at = time(), manual = true }
      houses.manual = true
      useHouse(pick)
      say("prices: " .. pick.label .. ", set by hand (/fp prices auto to let Flippy match them again)")
    else
      say("prices in use: " .. (houses.current and houses.current.label or "none") .. ". " .. housesLine())
      say("/fp prices <name> to choose by hand (e.g. /fp prices pvp), /fp prices auto to let Flippy match")
    end
  elseif cmd == "league" then
    local sub, rest = (value or ""):match("^(%S*)%s*(.-)$")
    if not league then say("the league is not running: /reload, and tell the developer if it stays so") return end
    local lid = league.store.active
    if sub == "guild" then
      local ok, why = league:joinGuild(IsInGuild and IsInGuild() and GetGuildInfo and (GetGuildInfo("player")) or nil)
      say(ok and "joined your guild's league" or ("not joined: " .. tostring(why)))
    elseif sub == "create" then
      local made, code = league:createPrivate(rest)
      if made then leagueChannel(made, true) say("league made; its code is " .. code) else say("not made: " .. tostring(code)) end
    elseif sub == "join" then
      local joined, why = league:joinCode(rest)
      if joined then leagueChannel(joined, true) say("joined league " .. rest:upper()) else say("not joined: " .. tostring(why)) end
    elseif sub == "invite" then                              -- a name, or your target; to the private league in use, or your first
      local who = rest ~= "" and rest or (UnitName and UnitIsPlayer and UnitIsPlayer("target") and UnitName("target")) or ""
      local to = lid and lid:sub(1, 2) == "p:" and lid or nil
      for _, x in ipairs(league:leagues()) do if not to and x.kind == "private" then to = x.lid end end
      if who == "" then say("/fp league invite <name>, or target the player first")
      elseif not to then say("make a private league first: /fp league create <name>; a guild league is the whole guild")
      else
        local ok, why = league:invite(to, fullName(who))
        say(ok and ("invitation to " .. (league.store.leagues[to].name or to) .. " sent to " .. who) or ("no invitation: " .. tostring(why)))
      end
    elseif sub == "leave" and lid then
      local name = league.store.leagues[lid].name or lid
      league:leave(lid)
      say("you left " .. name)
    else
      say("/fp league guild  |  /fp league create <name>  |  /fp league join <code>  |  /fp league invite <name>  |  /fp league leave")
    end
    if frame then db.ui.tab = "league" frame:Show() safeRefresh() end
  elseif cmd == "forget" and tonumber(value) then
    engine.book.stock[tonumber(value)] = nil      -- you used or sold it some other way: stop offering it
    say("item " .. value .. " is out of the book")
  elseif cmd == "reset" and frame then
    db.ui.at, db.ui.scale, db.ui.folded = nil, 1, false
    frame:ClearAllPoints() frame:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 40, -120) frame:SetScale(1)
    applyFold()
    say("window back to its first place and size")
  else
    say("/fp settings  open settings & presets   |   /fp gph  gold per hour & day   |   /fp stats   |   /fp copy")
    say("/fp min <silver>   |   /fp share <percent>   |   /fp daily <percent>   |   /fp hours 2|8|24")
    say("/fp de [on|off]   |   /fp bid [on|off]   |   /fp bids   |   /fp gapsweep [on|off]   |   /fp syncbags [all]")
    say("/fp add <item> <qty> <silver each>   |   /fp book   |   /fp forget <item id>   |   /fp watch on|off <item>   |   /fp reset")
    say("/fp alert  preview the big-deal banner and sound   |   /fp prices  which house's prices are used   |   /fp league")
    say("Bind keys or scroll wheel under Key Bindings > AddOns > Flippy. Every buy, post, cancel, or disenchant requires your own press.")
  end
end
