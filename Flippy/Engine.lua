-- Flippy engine: sweeps the auction house, finds liquid items listed well under what they resell
-- for, and keeps a short list of deals. It reads and proposes. It never buys by itself: Engine:buy()
-- must be called from inside your own click or key press, which is the only time the game allows it.
--
-- The second half is the way back out. What you bought is kept in a book (what, how many, what it cost).
-- Once the goods are in your bags, each round also looks at their live listings and works out a price:
-- just under the cheapest listing that still pays, never under what the goods cost you. Engine:post()
-- lists one of them, Engine:cancel() takes back one auction that was undercut; both, like buy(), only
-- from inside your own click or key press. Only goods in the book are ever offered for sale.
--
-- No frames in this file, so it can be tested outside the game (addon/tests). Everything it needs from
-- the game is passed in:
--   api   C_AuctionHouse
--   data  your house's table (FlippyHouses[slug].items): [itemID] = { maxBuy, worth, saleRatePct, soldPerDay, name,
--         isCommodity, off (1: a slower seller, searched for deals only once you switch it on), margin % }
--   env.pick[itemID] = true / false: your own choice on the Watch tab, over the table's (kept between sessions)
--   env.watch[itemID] = { p = cheapest at the last sweep, q = units listed, t, g = units gone between sweeps,
--         s = seconds of sweeps compared, v = what the last close look found, vt = when }
--   env   { money = function() -> copper, log = function(entry), notify = function(deal),
--           browseQuery = table for SendBrowseQuery, commoditySorts = table, itemSorts = table,
--           book = { stock = {}, listed = {}, sold = {} }   kept between sessions, one per character
--           bag = function(itemID) -> ItemLocation of one stack or nil, units in your bags }
--   book.stock[itemID]  = { q = units, c = copper paid, w = worth, s = sold a day, n = name, k = 1 if pooled, key = itemKey }
--   book.auctions, book.history: one record per auction posted, and every buy, sale and loss (see below)
local ADDON, ns = ...
ns = ns or {}

local Engine = {}
Engine.__index = Engine
ns.Engine = Engine

local floor, min, max = math.floor, math.min, math.max
local OPEN = { up = true, ended = true }                       -- auctions not yet accounted for
local SAME = { fell = true, thin = true, small = true, alone = true }   -- what an unchanged listing would show again
local HOURS = { 2, 8, 24 }                                     -- listing lengths, by the game's duration number
Engine.HOURS = HOURS

Engine.DEFAULTS = {
  pause = 0,            -- seconds to rest between sweeps (0 = maximum sweeps/hr)
  searchTimeout = 6,    -- give up on one item's search after this long
  buyTimeout = 10,      -- give up waiting for a purchase answer after this long
  perSweep = 60,        -- most items looked at closely after one sweep (the game allows 100 searches a minute)
  minProfit = 1200,     -- copper (12s): smaller deals are not shown
  minMargin = 0.15,     -- and a deal must leave this part of its cost, resold just under the next listing
  spendShare = 0.80,    -- most of your gold to put into one deal (80%)
  dailyShare = 0.20,    -- never buy more than this part of what sells of the item in a day
  floodShare = 0.5,     -- this many cheap units, as a part of a day's sales, means the price fell: no deal
  cut = 0.05,           -- the auction house's share of a sale
  keep = 30,            -- deals remembered
  duration = 2,         -- how long a listing runs: 1 = 2 h, 2 = 8 h (best deposit/sale balance), 3 = 24 h
  askCeil = 1.50,       -- never ask more than this times the table's worth, however dear the next listing is
  offerAge = 120,       -- seconds after which a worked-out price is too old to post
  postTimeout = 10,     -- give up waiting for the game's answer to a post or a cancel after this long
  confirmTimeout = 30,  -- a post the game wants confirmed is dropped if you do not press again in this time
  maxTimeout = 20,      -- when the game answers late, wait up to this long for each close look
  holdSeconds = 2.5,    -- a new single-item deal holds the scan briefly so one press buys it at once
  undercutEvery = 3,    -- check undercut status on listed auctions every N sweeps (~2 min; deals always run first!)
  contextAge = 30,      -- ASSUMED: a single item can be bought only from the game's latest search of it, this fresh
  stallAfter = 3,       -- this many close looks in a row without an answer: start the round again
  stallPause = 5,       -- seconds to wait before that fresh round (what Stop and Start did by hand)
  vendorShare = 0.10,   -- ASSUMED: the part of an item's daily sales your listing gets, for vendor goods
  payHours = 1,         -- the game holds sale money this long (seen in game)
  handleHours = 0.25,   -- ASSUMED: taking it from the mail and posting it
  buyerShare = 0.5,     -- ASSUMED: the part of an item's buyers you get while your listing is the cheapest
  keyFresh = 20,        -- the Buy key buys only a deal confirmed this many seconds ago or less; else it looks again first
  browseWait = 30,      -- after a search of yours in the game's Buy tab, the next sweep waits this long
  vendorEdge = 0.02,    -- a listing must be this much under what a vendor pays to be worth buying for the vendor
  vendorMin = 50,       -- copper: smaller vendor buys are not shown
  sameFor = 300,        -- seconds an unchanged listing that was no deal is not looked at again (5 min)
  levelHours = 12,      -- your sweeps' level of an item: the median of its hourly cheapest listings over this long
  levelHourMin = 10,    -- sweeps an hour needs before it counts
  ignoredAfter = 2,     -- seconds: a search the game has not even sent by then was ignored (seen after a held deal)
  alertAt = 5000,       -- copper (50s): deals leaving this much trigger a big on-screen alert & raid warning sound (0 = off)
  cancelMinAge = 600,   -- seconds a pooled commodity auction must sit before cancel-recommendation considers it
  cancelMinAgeItem = 2700, -- seconds a single-item gear/recipe auction must sit (protects high deposits)
  cancelCooldown = 1800,-- seconds per commodity item after cancelling before suggesting a cancel again
  cancelCooldownItem = 3600, -- seconds per single item after cancelling before suggesting a cancel again
  cancelFailCooldown = 300, -- seconds per item to back off if a cancel failed
  deEnabled = true,     -- scan BoE weapons/armor (including random suffixes) for Disenchanting arbitrage
  deMargin = 0.15,      -- minimum margin below live DE value (after 5% AH cut on mats)
  deMinWorth = 3500,    -- copper: ignore low-value gear whose expected DE yield is under 35s
  deCap = 4,            -- max units of one DE itemID held at once
  deMaxTotal = 16,      -- max total DE items queued in book.de at once
  -- gap-sweeps: buying a thin layer of cheap units that sits under a deeper price level of a busy commodity
  wallReset = true,         -- sweep thin cheap commodity walls below a deeper higher wall
  resetDailyShare = 0.15,   -- max fraction of daily sales bought in one gap-sweep (clears in ~2-4h)
  resetMinMargin = 0.18,    -- minimum net ROI after 5% AH cut and expected deposit
  resetCeil = 1.25,         -- cap assumed resale wall at 1.25x worth (never chase fake outlier walls)
  resetMaxAvgRatio = 0.90,  -- avg buy cost must stay <= 90% of worth (profitable even if undercut back to worth)
  resetMaxUnitRatio = 1.00, -- never pay above 100% of worth for any unit in a gap-sweep
  resetLookRatio = 0.92,    -- inspect liquid commodities (>=40/d, >=45% rate) whenever minPrice <= 92% of worth
  gapCheckCooldown = 180,   -- seconds before re-inspecting an unchanged gap-look commodity
  -- bids: auctions with under 30 minutes left whose bid is far under what the item resells for
  bidEnabled = true,        -- bid on Short (<30m) watched items listed far below worth
  bidMaxSeconds = 1800,     -- only bid on Short auctions (<= 30 min left) so gold is never locked long
  bidDiscount = 0.85,       -- bid must be <= 85% of maxBuy (extra 15% safety cushion)
  bidBudgetShare = 0.35,    -- max fraction of your gold tied up in open bids at once
  bidMaxOpen = 8,           -- max simultaneous open bids
}

-- the game's numbers for what went wrong (AuctionHouseEnumsDocumentation, branch forever)
local ERRORS = { [0] = "not enough gold", [1] = "higher bid", [4] = "item not found", [7] = "auction house busy",
  [8] = "auction house unavailable", [9] = "item has a quote", [10] = "database error: the game wants a fresh search first",
  [12] = "not enough items", [23] = "double bid", [25] = "item not available" }

function Engine.new(api, data, env, opts)
  local self = setmetatable({}, Engine)
  self.api, self.data, self.env = api, data, env
  self.opts = {}
  for k, v in pairs(Engine.DEFAULTS) do self.opts[k] = v end
  for k, v in pairs(opts or {}) do self.opts[k] = v end
  self.state = "idle"           -- idle | sweep | search | wait | buy
  self.queue, self.dealByKey, self.seenThisSweep = {}, {}, {}
  self.sweeps, self.rows = 0, 0
  env.book = env.book or {}
  for _, k in ipairs({ "stock", "auctions", "history", "mailSeen", "vend", "de", "bids" }) do env.book[k] = env.book[k] or {} end
  self.book = env.book
  self.book.seq = self.book.seq or 0
  self:migrate()
  self.offers, self.undercut, self.lead, self.cancelCool = {}, {}, {}, {}
  self.mats = env.mats or {}
  self.deStats = { seen = 0, cold = 0, priced = 0, queued = 0, skill = 0 }
  self.lastDeStats = nil
  self.asked = {}               -- itemID -> the close look waiting for the game's answer, current or not
  -- the game's own key for each item, as the sweep lists it. A search with a key the game does not know (a
  -- bag or a piece of gear with item level 0) is answered without results, and the game then ignores every
  -- search until the next sweep (seen 2026-11-20): held goods are searched only by these keys
  self.rowKey, self.listedNow, self.badSell = {}, {}, {}
  -- vendor goods: env.vendors = FlippyVendors.items, [id] = { vendor price, worth, sale rate %, sold a day,
  -- name, where, 1 if limited }; env.seen[id] = { p = cheapest listing at the last full sweep (nil: none),
  -- q = units listed, t }; env.vendorPrices[id] = { p = what a merchant really charged for one, npc, zone, t }
  -- "faction", or "blackwater" at a goblin town's auctioneer: there the price table (your house's) means nothing,
  -- so Flippy buys only for vendors (a vendor pays the same everywhere) and offers nothing for sale
  self.house = "faction"
  self.vendors = env.vendors or {}
  self.vendorLive = env.vendorLive or {}                       -- [id] = { worth, sale rate %, sold a day } on your house
  self.sell = env.sell or {}    -- [id] = what a vendor pays for one (the client's SellPrice)
  env.seen, env.vendorPrices = env.seen or {}, env.vendorPrices or {}
  self.seen, self.vendorPrices = env.seen, env.vendorPrices
  -- the Watch tab: which items the deal search looks at (your switch, else the table's), and what each sweep saw
  env.pick, env.watch = env.pick or {}, env.watch or {}
  self.pick, self.watch, self.wseen, self.mineBought, self.watchVersion = env.pick, env.watch, {}, {}, 0
  self.margin = env.margin or 0.2                              -- what the table's most to pay leaves (FlippyData.margin)
  self.hour = {}                                               -- this hour's cheapest listings, per item (not kept)
  self.sweepMin = {}                                           -- every item's cheapest listing in the sweep under way
  return self
end

-- another house's table: its prices from now on (Flippy found it matches your auction house better)
function Engine:setData(items, mats, margin, vendorLive)
  self.data, self.mats, self.margin = items, mats or {}, margin or 0.2
  self.vendorLive = vendorLive or {}
  self.dealByKey, self.queue = {}, {}
end

-- an item's name: the table's, or the game's own when the table has only "item 123" (an item the publisher had
-- no name for)
function Engine:nameOf(id)
  local d = self.data[id]
  local n = d and d[5]
  if (not n or n:match("^item %d+$")) and self.env.itemName then
    local g = self.env.itemName(id)
    if g and g ~= "" then return g end
  end
  return n or ("item " .. id)
end

-- which house's table fits your auction house: every candidate's worth against your sweep's cheapest listing of
-- the same commodities. -> best candidate (nil when fewer than `minItems` could be compared), scores by slug
-- (median of |ln(cheapest / worth)|: 0 is a perfect match), and how many items each score rests on.
-- Pure, for tests: `seen` = { [itemID] = copper }, candidates = { { slug, items }, ... }
function Engine.matchHouse(seen, candidates, minItems)
  local best, bestScore, scores, counts = nil, nil, {}, {}
  for _, c in ipairs(candidates) do
    local v = {}
    for id, d in pairs(c.items or {}) do
      local p = seen[id]
      if p and p > 0 and d[6] == 1 and (d[2] or 0) > 0 and d[7] ~= 1 then v[#v + 1] = math.abs(math.log(p / d[2])) end
    end
    counts[c.slug] = #v
    if #v >= (minItems or 40) then
      table.sort(v)
      local n = #v
      local score = (n % 2 == 1) and v[(n + 1) / 2] or (v[n / 2] + v[n / 2 + 1]) / 2
      scores[c.slug] = score
      if not bestScore or score < bestScore then best, bestScore = c, score end
    end
  end
  return best, scores, counts
end

-- what TradeSkillMaster says an item is worth: the LOWEST of your house's market, historical and recent values and the
-- region's real sale average, as the November tables took it. -> copper or nil; and whether house values were there
function Engine.tsmWorth(ask, id)
  local worth, house = nil, false
  for _, src in ipairs({ "DBMarket", "DBHistorical", "DBRecent", "DBRegionSaleAvg" }) do
    local v = ask(src, id)
    if v and v > 0 then
      if src ~= "DBRegionSaleAvg" then house = true end
      if not worth or v < worth then worth = v end
    end
  end
  return worth, house
end

-- the price table from TradeSkillMaster's figures (required since 2026-12-18): Flippy's own table gives only the list of
-- items to look at, their names and whether they stack. Worth is TSM's (Engine.tsmWorth), sale rate and sales a day are
-- TSM's real recorded sales; an item TSM has no sales or price for is left out. Then the item is sorted as the November
-- tables sorted it: a busy commodity at a 15% margin, a liquid item at 20%, a dear slow one at 30%, a slower seller
-- switched off, anything else left out. Pure, for tests: `ask(source, itemID)` -> number or nil.
-- -> the new table, and { realm = items with house values, region = items with any TSM figures }
function Engine.mergeTSM(items, ask)
  local out, info = {}, { realm = 0, region = 0 }
  for id, d in pairs(items) do
    local worth, house = Engine.tsmWorth(ask, id)
    local rate1000, sold100 = ask("1000*DBRegionSaleRate", id), ask("100*DBRegionSoldPerDay", id)
    if house then info.realm = info.realm + 1 end
    if worth or sold100 then info.region = info.region + 1 end
    if worth and sold100 then
      local rate, sold = (rate1000 or 0) / 1000, sold100 / 100
      local margin, liquid
      if d[6] == 1 and worth >= 200 and rate >= 0.55 and sold >= 80 then liquid, margin = true, 15
      elseif rate >= 0.35 and sold >= 10 then liquid, margin = true, 20
      elseif worth >= 10000 and rate >= 0.30 and sold >= 4 then liquid, margin = true, 20
      elseif worth >= 50000 and rate >= 0.30 and sold >= 2 then liquid, margin = true, 20
      elseif worth >= 200000 and rate >= 0.15 and sold >= 0.8 and worth * sold >= 500000 then liquid, margin = true, 30 end
      local slower = not liquid and rate >= 0.25 and sold >= 5
      if (liquid or slower) and worth >= 50 then
        margin = margin or 20
        out[id] = { floor(worth * 0.95 / (1 + margin / 100)), floor(worth), floor(rate * 100 + 0.5), max(1, floor(sold + 0.5)),
                    d[5], d[6], liquid and 0 or 1, margin }
      end
    end
  end
  return out, info
end

-- the Vendor tab's values and the enchanting materials' worth, from TSM too: -> { [id] = { worth, sale rate %, sold a day } },
-- { [id] = worth }
function Engine.tsmExtras(ask, vendorIDs, matIDs)
  local vendor, mats = {}, {}
  for id in pairs(vendorIDs or {}) do
    local w = Engine.tsmWorth(ask, id)
    local s = ask("100*DBRegionSoldPerDay", id)
    if w and s then vendor[id] = { w, floor((ask("1000*DBRegionSaleRate", id) or 0) / 10 + 0.5), s / 100 } end
  end
  for _, id in ipairs(matIDs or {}) do
    local w = Engine.tsmWorth(ask, id)
    if w then mats[id] = w end
  end
  return vendor, mats
end

-- the Enchanting skill a disenchant of gear of this item level needs: 1 up to level 20, then 25 more for every
-- 5 levels (ASSUMED from Classic's tables: 21-25 -> 25, 26-30 -> 50, ..., 56-60 -> 200, 61-65 -> 225)
function Engine.deSkillNeeded(itemLevel)
  if not itemLevel or itemLevel <= 20 then return 1 end
  return 25 * math.ceil((itemLevel - 20) / 5)
end

-- whether your Enchanting skill can take gear of this level apart; false when the game would not say your skill
function Engine:canDisenchant(itemLevel)
  local skill = self.env.deSkill and self.env.deSkill()
  return skill ~= nil and Engine.deSkillNeeded(itemLevel) <= skill
end

-- ---------------------------------------------------------------- worth: the table's, lowered by your own sweeps

local function median(v)
  local c = {}
  for i = 1, #v do c[i] = v[i] end
  table.sort(c)
  local n = #c
  if n == 0 then return nil end
  if n % 2 == 1 then return c[(n + 1) / 2] end
  return floor((c[n / 2] + c[n / 2 + 1]) / 2)
end

-- what an item resells for: the table's baseline worth (from Blizzard API snapshots), or your sweeps'
-- level when that is lower. Never higher: a listing is what a seller asks, not a sale.
function Engine:worthOf(id)
  local d = self.data[id]
  if not d then return 0 end
  local w = self.watch[id]
  if w and w.lv and w.lv < d[2] then return w.lv end
  return d[2]
end

-- per-item buy margin from Data.lua's tier (15% ultra-liquid commodities, 20% standard, 30% big-ticket slower items)
function Engine:itemMargin(id)
  local d = self.data[id]
  if d and d[8] and d[8] > 0 then return d[8] / 100 end
  return self.margin
end

-- live resale margin floor paired with the item's tier
function Engine:itemMinMargin(id)
  local m = self:itemMargin(id)
  if m <= 0.15 then return min(self.opts.minMargin, 0.12) end
  if m >= 0.30 then return max(self.opts.minMargin, 0.25) end
  return self.opts.minMargin
end

-- the most to pay: computed dynamically from current worth, your active listing duration's expected deposit loss,
-- and the item's tier margin (adapts automatically to /fp hours 2|8|24 and live sweep level drops)
function Engine:maxBuyOf(id)
  local d = self.data[id]
  if not d then return 0 end
  local worth = self:worthOf(id)
  local margin = self:itemMargin(id)
  local v = self.sell[id] or 0
  local failRate = max(0.15, 1 - min(1, max(0, (d[3] or 50) / 100)))
  local dep = floor(v * 5 / 100 * (HOURS[self.opts.duration] or 8) / 2 * failRate)
  local dyn = max(0, floor((worth * (1 - self.opts.cut) - dep) / (1 + margin)))
  -- when worth dropped below the table's or duration is 24h, never exceed dyn; at 2h/8h dyn reflects true cheaper deposit
  return dyn
end

-- live enchanting mat price: sweep-capped worth if in Data.lua, else fallback from FlippyData.mats
function Engine:matWorth(id)
  local w = self:worthOf(id)
  if w > 0 then return w end
  return self.mats[id] or 0
end

local BAD_EQUIP = {
  INVTYPE_BODY = true, INVTYPE_TABARD = true, INVTYPE_TRINKET = true,
  INVTYPE_RELIC = true, INVTYPE_BAG = true, INVTYPE_NON_EQUIP = true, INVTYPE_THROWN = true,
}

-- live Disenchanting value (copper) of any BoE weapon/armor (including random-suffix gear)
-- returns: deVal, name, isColdCache
function Engine:deWorth(itemKey)
  if not itemKey or not itemKey.itemID or not self.env.itemMeta then return 0, nil, false end
  local quality, ilvl, reqlvl, classID, subclassID, equipLoc, bindType, name, cold = self.env.itemMeta(itemKey)
  if cold then return 0, name, true end
  if quality ~= 2 and quality ~= 3 and quality ~= 4 then return 0, name, false end
  if bindType == 1 then return 0, name, false end                           -- never BoP
  local isWep = (classID == 2 and subclassID ~= 16 and subclassID ~= 20)   -- exclude Thrown (16), Fishing Pole (20)
  local isArm = (classID == 4 and not BAD_EQUIP[equipLoc or ""])
  if not (isWep or isArm) then return 0, name, false end
  -- Classic/Forever DE tables strictly follow ItemLevel; fall back to reqLvl + 5 only when iLvl is missing
  local eff = (ilvl and ilvl > 0) and ilvl or ((reqlvl and reqlvl > 0) and (reqlvl + 5) or 0)
  if eff < 26 or eff > 85 then return 0, name, false end
  local m = function(id) return self:matWorth(id) end
  if quality == 2 then
    local dust, dustN, ess, essN, shard
    if eff >= 61 then     dust, dustN, ess, essN, shard = 16204, 3.0, 16203, 1.8, 14344
    elseif eff >= 56 then dust, dustN, ess, essN, shard = 16204, 1.4, 16203, 1.4, 14344
    elseif eff >= 51 then dust, dustN, ess, essN, shard = 11176, 3.0, 16202, 1.4, 14343
    elseif eff >= 46 then dust, dustN, ess, essN, shard = 11176, 1.4, 11175, 1.4, 11178
    elseif eff >= 41 then dust, dustN, ess, essN, shard = 11137, 3.0, 11174, 1.4, 11177
    elseif eff >= 36 then dust, dustN, ess, essN, shard = 11137, 1.4, 11135, 1.4, 11139
    elseif eff >= 31 then dust, dustN, ess, essN, shard = 11083, 3.0, 11134, 1.4, 11138
    else                  dust, dustN, ess, essN, shard = 11083, 1.4, 11082, 1.4, 11084 end
    if isWep then
      return floor(0.75 * essN * m(ess) + 0.20 * dustN * m(dust) + 0.04 * m(shard)), name, false, eff
    else
      return floor(0.75 * dustN * m(dust) + 0.20 * essN * m(ess) + 0.04 * m(shard)), name, false, eff
    end
  elseif quality == 3 then
    local shard = (eff >= 56 and 14344) or (eff >= 51 and 14343) or (eff >= 46 and 11178) or (eff >= 41 and 11177)
               or (eff >= 36 and 11139) or (eff >= 31 and 11138) or 11084
    return floor(0.98 * m(shard)), name, false, eff
  elseif quality == 4 then
    local mat = eff >= 56 and 20725 or (eff >= 51 and 14344 or 0)
    return mat > 0 and floor(0.98 * m(mat)) or 0, name, false, eff
  end
  return 0, name, false
end

function Engine:deHeldCount()
  local n = 0
  for _, s in pairs(self.book.de or {}) do n = n + (s.q or 0) end
  return n
end

-- open short-time bids tracked until won or outbid in the mail (keep 24h for mail settlement; active lock 40m)
function Engine:pruneBids(t)
  t = t or self:epoch()
  local bids = self.book.bids
  if not bids then return end
  for aid, b in pairs(bids) do
    local settleExp = (b.at or t) + 86400
    if t > settleExp then bids[aid] = nil end
  end
end

function Engine:openBidsCount(t)
  t = t or self:epoch()
  self:pruneBids(t)
  local n = 0
  for _, b in pairs(self.book.bids or {}) do
    if t <= (b.lockUntil or b.exp or ((b.at or t) + 2400)) then n = n + 1 end
  end
  return n
end

function Engine:openBidsGold(t)
  t = t or self:epoch()
  self:pruneBids(t)
  local g = 0
  for _, b in pairs(self.book.bids or {}) do
    if t <= (b.lockUntil or b.exp or ((b.at or t) + 2400)) then g = g + (b.c or 0) end
  end
  return g
end

function Engine:biddingItemCount(itemID, t)
  t = t or self:epoch()
  self:pruneBids(t)
  local n = 0
  for _, b in pairs(self.book.bids or {}) do
    if b.id == itemID and t <= (b.lockUntil or b.exp or ((b.at or t) + 2400)) then n = n + (b.q or 1) end
  end
  return n
end

-- ---------------------------------------------------------------- talking to the game, politely

-- the scan's own requests: sent when the game is ready, and held back for a moment while you post, cancel or buy
function Engine:send(fn)
  if self.yieldUntil and (self.now or 0) < self.yieldUntil then
    self.pending = fn
  elseif self.api.IsThrottledMessageSystemReady() then
    fn()
  else
    self.pending = fn           -- sent when AUCTION_HOUSE_THROTTLED_SYSTEM_READY arrives
  end
end

function Engine:start(now)
  if self.state ~= "idle" then return end
  self.running = true
  self.env.log({ e = "start" })
  self:beginSweep(now)
end

function Engine:stop()
  if self.running then self.env.log({ e = "stop" }) end
  self.running, self.state, self.pending, self.current, self.purchase = false, "idle", nil, nil, nil
  self.roundStartedAt, self.hold, self.asked = nil, nil, {}
  self.posting, self.cancelling = nil, nil
  self.queue, self.offers, self.undercut = {}, {}, {}
end

function Engine:beginSweep(now)
  if self.roundStartedAt then                                  -- a whole round: sweep, close looks, rest
    self.lastRoundSeconds = now - self.roundStartedAt
    self.env.log({ e = "round", d = self.lastRoundSeconds })
  end
  self.roundStartedAt = now
  self.state, self.sweepStarted, self.rows, self.lastCount = "sweep", now, 0, -1
  self.vseen, self.listedNow, self.wseen, self.deSeenSweep, self.sweepMin, self.sweepSame = {}, {}, {}, {}, {}, 0
  self.deStats = { seen = 0, cold = 0, priced = 0, queued = 0, skill = 0 }
  self.pages, self.looksDone, self.looksTotal = 0, 0, 0       -- for the progress bar
  self.queue, self.seenThisSweep = {}, {}
  local api, query = self.api, self.env.browseQuery
  self:send(function() api.SendBrowseQuery(query) end)
end

-- ---------------------------------------------------------------- the sweep: one row per item

-- "blackwater" at a goblin town's auctioneer, else "faction"
function Engine:setHouse(house)
  if house ~= self.house then
    self.house = house
    self.dealByKey, self.offers, self.undercut, self.lead = {}, {}, {}, {}
  end
end

-- the deposit for posting qty of an item: the game's own figure for pooled goods; for single items, which the
-- game prices only once they are in your bags, the client's rate (5 on a faction house) in Classic's formula:
-- vendor price x rate% x hours / 2 (ASSUMED until a posting window says otherwise)
function Engine:depositFor(itemID, qty, pooled)
  local o = self.opts
  if pooled and self.api.CalculateCommodityDeposit then
    local ok, d = pcall(self.api.CalculateCommodityDeposit, itemID, o.duration, qty)
    if ok and d then return d end
  end
  return floor((self.sell[itemID] or 0) * 5 / 100 * (HOURS[o.duration] or 24) / 2 * qty)
end

-- the deposit you can expect to lose on a deal: lost when the auction does not sell (expires or is cancelled),
-- back with the money when it does; the chance it sells is the item's estimated sale rate on your house
function Engine:expectedDepositLoss(itemID, qty, pooled, ratePct)
  local p = min(1, max(0, (ratePct or 50) / 100))
  return floor(self:depositFor(itemID, qty, pooled) * (1 - p))
end

-- what a vendor pays for one: the game's own figure when it has the item cached (it carries hotfixes), else the table's.
-- Only for items the table says a vendor buys: an item with the client's "no vendor value" flag keeps a sell price
-- in the game's data, but vendors refuse it (seen 2026-11-20: Blinding Powder, Instant Poison)
function Engine:vendorPays(itemID)
  if not self.sell[itemID] then return nil end
  local p = self.env.sellPrice and self.env.sellPrice(itemID)
  if p and p > 0 then return p end
  return self.sell[itemID]
end

function Engine:considerDE(row)
  local o = self.opts
  if not o.deEnabled or not (self.env.deReady and self.env.deReady()) then return end
  local key = row.itemKey
  local vid = key and key.itemID
  if not vid or (key.battlePetSpeciesID or 0) ~= 0 or row.containsOwnerItem then return end
  local price = row.minPrice or 0
  if price <= 0 then return end
  local st = self.deStats
  local deVal, name, cold, eff = self:deWorth(key)
  if cold then
    if st then st.seen = st.seen + 1; st.cold = st.cold + 1 end
    return
  end
  if deVal <= 0 then return end
  if st then st.seen = st.seen + 1; st.priced = st.priced + 1 end
  if not self:canDisenchant(eff) then                          -- beyond your Enchanting skill: you could not take it apart
    if st then st.skill = (st.skill or 0) + 1 end
    return
  end
  if self:deHeldCount() >= (o.deMaxTotal or 16) then return end
  local held = self.book.de and self.book.de[vid]
  if held and (held.q or 0) >= (o.deCap or 4) then return end
  if deVal < (o.deMinWorth or 3500) then return end
  -- never disenchant a known BoE that is worth noticeably more sold intact on the AH
  local flipWorth = self:worthOf(vid)
  if flipWorth > deVal * 1.15 then return end
  local deMax = floor(deVal * (1 - o.cut) / (1 + (o.deMargin or 0.15)))
  if price > deMax then return end
  if floor(deVal * (1 - o.cut)) - price < o.minProfit then return end
  local sk = vid .. ":" .. (key.itemSuffix or 0)
  if self.deSeenSweep and self.deSeenSweep[sk] then return end
  if self.deSeenSweep then self.deSeenSweep[sk] = true end
  if st then st.queued = st.queued + 1 end
  self.seenThisSweep[vid] = true
  self.queue[#self.queue + 1] = { itemKey = key, itemID = vid, minPrice = price, q = row.totalQuantity,
                                  gain = deVal - price, poor = price > self:budget(), de = true, deWorth = deVal, deName = name }
end

function Engine:considerRow(row)
  self.rows = self.rows + 1
  local key = row.itemKey
  local vid = key and key.itemID
  if vid and (key.itemSuffix or 0) == 0 and (key.battlePetSpeciesID or 0) == 0 then
    self.rowKey[vid], self.listedNow[vid] = key, true
    local p = row.minPrice or 0
    if p > 0 and not row.containsOwnerItem and (not self.sweepMin[vid] or p < self.sweepMin[vid]) then self.sweepMin[vid] = p end
  end
  if self.house == "blackwater" then return end                -- no deals: the price table is your own house's
  if vid and self.vendors[vid] and (row.minPrice or 0) > 0 then    -- vendor goods: the live level, for the Vendor tab
    local x = self.vseen[vid] or { q = 0 }
    if not x.p or row.minPrice < x.p then x.p = row.minPrice end
    x.q = x.q + (row.totalQuantity or 0)
    self.vseen[vid] = x
  end
  local d = key and self.data[key.itemID]
  if d and (key.itemSuffix or 0) == 0 and (key.battlePetSpeciesID or 0) == 0 then
    if (row.minPrice or 0) > 0 then                              -- every item of the table: its live level, for the Watch tab
      local x = self.wseen[vid] or { q = 0 }
      if not x.p or row.minPrice < x.p then x.p = row.minPrice end
      if not row.containsOwnerItem and (not x.po or row.minPrice < x.po) then x.po = row.minPrice end   -- not your own price
      x.q = x.q + (row.totalQuantity or 0)
      self.wseen[vid] = x
    end
    if not row.containsOwnerItem and self:watched(vid) then
      local price = row.minPrice or 0
      if price > 0 and price <= self:maxBuyOf(vid) then
        -- a close look found no deal in this very listing recently:
        -- skip while price has not dropped lower and listed stock has not shrunk by >=10% (stops noisy commodity spam)
        local w = self.watch[vid]
        if w and SAME[w.v] and w.vp and w.vt and self:epoch(self.now) - w.vt < self.opts.sameFor then
          local same = (w.vp == price and w.vq == row.totalQuantity)
          local stillNoRoom = ((w.v == "fell" or w.v == "thin") and price >= w.vp and (row.totalQuantity or 0) >= floor((w.vq or 0) * 0.90))
          if same or stillNoRoom then
            self.unchanged = (self.unchanged or 0) + 1
            self.sweepSame = (self.sweepSame or 0) + 1
            -- even if intact flipping is thin/fell, still check whether it is profitable to Disenchant
            self:considerDE(row)
            return
          end
        end
        -- beyond what you may spend on one deal: still looked at (after the rest), to show what more gold would make
        local poor = price > self.env.money() * self.opts.spendShare
        self.seenThisSweep[key.itemID] = true
        self.queue[#self.queue + 1] = { itemKey = key, itemID = key.itemID, minPrice = price, q = row.totalQuantity,
                                        gain = self:worthOf(vid) - price, poor = poor }
        return
      elseif price > 0 and self.opts.wallReset and d[6] == 1 and d[4] >= 40 and d[3] >= 45 then
        -- busy commodities whose cheapest listing dips to 92% of worth or less: looked at for a gap-sweep
        local worth = self:worthOf(vid)
        if worth >= 300 and price <= floor(worth * (self.opts.resetLookRatio or 0.92)) then
          local resetCap = max(1, floor((self.opts.resetDailyShare or 0.15) * d[4]))
          if self:holding(vid) < resetCap then
            local w = self.watch[vid]
            local nowE = self:epoch(self.now)
            local cool = w and w.gt and (nowE - w.gt < (self.opts.gapCheckCooldown or 180)) and w.gp and price >= w.gp
            if not cool then
              self.seenThisSweep[key.itemID] = true
              self.queue[#self.queue + 1] = { itemKey = key, itemID = key.itemID, minPrice = price, q = row.totalQuantity,
                                              gain = max(1, worth - price), poor = false, gapLook = true }
              return
            end
          end
        end
      end
    end
  end
  self:considerDE(row)
end

-- `replace`: the rows are the whole list so far (the game announced it afresh), not one more batch
function Engine:onBrowse(rows, now, replace)
  if self.state ~= "sweep" then return end
  if replace then
    self.rows, self.queue, self.seenThisSweep, self.vseen, self.listedNow, self.wseen, self.deSeenSweep = 0, {}, {}, {}, {}, {}, {}
    self.sweepMin, self.sweepSame = {}, 0
    self.deStats = { seen = 0, cold = 0, priced = 0, queued = 0, skill = 0 }
  end
  for i = 1, #rows do self:considerRow(rows[i]) end
  local api = self.api
  if not api.HasFullBrowseResults() then
    if self.rows ~= self.lastCount then          -- ask once per batch received
      self.lastCount = self.rows
      self.pages = (self.pages or 0) + 1
      self:send(function() api.RequestMoreBrowseResults() end)
    end
    return
  end
  self:finishSweep(now)
end

function Engine:finishSweep(now)
  self.sweeps = self.sweeps + 1
  if self.deStats then self.lastDeStats = self.deStats end
  local t = self:epoch(now)
  if self.house ~= "blackwater" then                          -- Blackwater's levels say nothing about your house
    for id in pairs(self.vendors) do                           -- a whole sweep: not in it means none listed
      local x = self.vseen and self.vseen[id]
      self.seen[id] = { p = x and x.p, q = x and x.q or 0, t = t }
    end
    self:recordWatch(t)
    -- a whole sweep of your house: the window may find another house's table fits it better; then a fresh round
    -- with those prices, and this round's looks are dropped
    if self.env.onSweep and self.env.onSweep(self.sweepMin, now) then
      self.lastSweepSeconds = now - (self.sweepStarted or now)
      self.state, self.nextSweepAt, self.queue = "wait", now, {}
      return
    end
  end
  self.lastSweepSeconds = now - (self.sweepStarted or now)
  self.env.log({ e = "sweep", d = self.lastSweepSeconds, n = self.rows })
  -- a deal whose item is no longer cheap is gone: somebody bought it, or it was cancelled.
  -- `sure`: how long it was certainly there (first seen to last seen); `lived`: the longest it can have been.
  for key, deal in pairs(self.dealByKey) do
    if self.seenThisSweep[deal.itemID] then
      deal.last = now
    else
      self.dealByKey[key] = nil
      self.env.log({ e = "gone", id = deal.itemID, p = deal.unit, q = deal.qty, lived = now - deal.seen,
                     sure = (deal.last or deal.seen) - deal.seen })
    end
  end
  table.sort(self.queue, function(a, b)
    if (a.sell or false) ~= (b.sell or false) then return not a.sell end
    if (a.poor or false) ~= (b.poor or false) then return not a.poor end   -- what you can afford first
    return (a.gain or 0) > (b.gain or 0)
  end)
  for i = #self.queue, self.opts.perSweep + 1, -1 do self.queue[i] = nil end
  self.round = { candidates = #self.queue, checked = 0, v = {}, same = self.sweepSame or 0 }   -- before your own goods join the queue
  self:queueBook(now)
  self.lastPages = max(self.pages or 0, 1)
  self.looksDone, self.looksTotal = 0, #self.queue
  self:nextSearch(now)
end

-- how far this round is, 0 to 1, as one bar for the whole round: the sweep fills the part of it the last round's
-- sweep took, the close looks the rest, so the bar never runs back when the sweep ends.
-- -> part, phase ("sweep" | "check" | "rest" | ""), done, total (pages of the sweep, or close looks of the round)
function Engine:progress(now)
  if not self.running then return 0, "" end
  local split = 0.5
  if self.lastSweepSeconds and self.lastRoundSeconds and self.lastRoundSeconds > 0 then
    split = min(0.9, max(0.2, self.lastSweepSeconds / self.lastRoundSeconds))
  end
  if self.state == "sweep" then
    local pages = self.pages or 0
    return split * min(0.98, pages / max(self.lastPages or 40, pages + 1, 1)), "sweep", pages, self.lastPages
  elseif self.state == "wait" then
    return 1, "rest"
  end
  local total = max(self.looksTotal or 0, (self.looksDone or 0) + #self.queue)
  if total == 0 then return 1, "rest" end
  return split + (1 - split) * min(1, (self.looksDone or 0) / total), "check", self.looksDone or 0, total
end

-- the round under way and the last one finished: how many cheap listings the sweep found, how many were looked at
-- closely, and what each look found (View.roundSummary words it)
function Engine:tally(kind)
  local r = self.round
  if r then r.v[kind] = (r.v[kind] or 0) + 1 end
end

function Engine:endRound(now, cut)
  local r = self.round
  if not r then return end
  r.seconds, r.cut = now - (self.roundStartedAt or now), cut
  self.lastRound, self.round = r, nil
end

-- ---------------------------------------------------------------- the close look: one item's listings

function Engine:nextSearch(now)
  self.current = nil
  if not self.running then self.state = "idle" return end
  local c = table.remove(self.queue, 1)
  if c then self.looksDone = (self.looksDone or 0) + 1 end
  if not c then
    self:endRound(now)
    self.state, self.nextSweepAt = "wait", now + self.opts.pause
    return
  end
  self.state, self.current = "search", c
  c.startedAt = now
  local api = self.api
  if c.owned then
    local sorts = self.env.ownedSorts or {}
    self:send(function() api.QueryOwnedAuctions(sorts) end)
    return
  end
  -- pooled or single: the game's own answer when it has one, else the table's guess from stack size.
  -- Either way the answer is read by whichever kind of result the game sends back.
  local d = self.data[c.itemID]
  local pooled = (not c.de) and (c.sell and c.pooled or (not c.sell and d ~= nil and d[6] == 1)) or false
  local info = api.GetItemKeyInfo and api.GetItemKeyInfo(c.itemKey)
  if info and info.isCommodity ~= nil and not c.de then pooled = info.isCommodity end
  local sorts = pooled and self.env.commoditySorts or self.env.itemSorts
  c.afterHold, self.afterHold = self.afterHold, nil
  c.send = function()
    c.sentAt = self.now or now
    self.asked[c.itemID] = c
    api.SendSearchQuery(c.itemKey, sorts, true)
    self.awaitSent = { c = c, at = c.sentAt }                  -- the game says it sent it, or it ignored it
  end
  self:send(c.send)
end

-- what became of one close look, for the counts: answered (and how fast), empty, timed out
function Engine:answered(c, now, kind)
  self.streak = 0
  self.env.log({ e = "looked", r = kind, d = now - (c.sentAt or c.startedAt) })
end

function Engine:budget()
  return floor(self.env.money() * self.opts.spendShare)
end

-- a gap-sweep: a busy commodity's cheap units, up to the next deeper price level, bought to be listed again there.
-- Safety guarantees:
--   1) qty <= min(dailyCap, 15% of daily sales) so buyers absorb it in ~2-4 hours
--   2) avgUnit <= 90% of worth & maxUnit <= 100% of worth (profitable even if undercut back to worth!)
--   3) resale target capped at min(wallPrice, 1.25 * worth) with real rival depth behind it
--   4) net profit >= max(2 * minProfit, 18% of cost) after 5% AH cut and expected deposit
function Engine:findGapSweep(itemID, allLevels, worth, sold, d, cap, now)
  local o = self.opts
  if not o.wallReset or sold < 40 or (d[3] or 0) < 45 or worth < 300 then return nil end
  local resetCap = min(cap, max(1, floor((o.resetDailyShare or 0.15) * sold)))
  if resetCap < 1 or #allLevels < 2 then return nil end
  local budget = self:budget()
  local maxUnitCap = floor(worth * (o.resetMaxUnitRatio or 1.00))
  local maxAvgCap = floor(worth * (o.resetMaxAvgRatio or 0.90))
  local ceilPrice = floor(worth * (o.resetCeil or 1.25))
  local minWallDepth = max(3, floor(sold * 0.02))
  local minMargin = o.resetMinMargin or 0.18
  local minGain = max((o.minProfit or 100) * 2, 3000)

  local qty, total, top, best = 0, 0, 0, nil
  for k = 1, #allLevels - 1 do
    local price, units = allLevels[k][1], allLevels[k][2]
    if price > maxUnitCap then break end
    if qty + units > resetCap then break end
    if total + units * price > budget then break end
    qty = qty + units
    total = total + units * price
    top = price
    local avg = floor(total / qty)
    if avg <= maxAvgCap then
      local wall = allLevels[k + 1][1]
      local resale = min(wall, ceilPrice)
      -- ensure the wall behind us has real depth (not 1 stray overpriced listing) when resetting above worth
      local depthOk = (resale <= worth)
      if not depthOk then
        local depth = 0
        for j = k + 1, #allLevels do
          if allLevels[j][1] <= floor(wall * 1.10) then depth = depth + allLevels[j][2] else break end
        end
        depthOk = depth >= minWallDepth
      end
      if depthOk and resale > top then
        local lose = self:expectedDepositLoss(itemID, qty, true, d[3])
        local profit = floor(qty * worth * (1 - o.cut)) - total - lose
        local paper = floor(qty * resale * (1 - o.cut)) - total - lose
        if paper >= max(minGain, floor(minMargin * total)) then
          if not best or paper > best.paper then
            best = { qty = qty, total = total, top = top, next = wall, resale = resale, profit = profit, paper = paper }
          end
        end
      end
    end
  end
  return best
end

function Engine:readCommodity(itemID, now, c)
  local api, d, o = self.api, self.data[itemID], self.opts
  local maxBuy, worth, sold = self:maxBuyOf(itemID), self:worthOf(itemID), d[4]
  local levels, allLevels, cheapUnits, nextPrice = {}, {}, 0, nil
  for i = 1, api.GetNumCommoditySearchResults(itemID) do
    local r = api.GetCommoditySearchResultInfo(itemID, i)
    if r and (r.unitPrice or 0) > 0 then
      local units = r.quantity - (r.numOwnerItems or 0)       -- your own units cannot be bought
      if r.containsAccountItem and (r.numOwnerItems or 0) == 0 then units = 0 end
      if units > 0 then
        allLevels[#allLevels + 1] = { r.unitPrice, units }
        if r.unitPrice > maxBuy and (not nextPrice or r.unitPrice < nextPrice) then
          nextPrice = r.unitPrice                              -- the price a relisting would have to undercut
        end
        if r.unitPrice <= maxBuy then
          levels[#levels + 1] = { r.unitPrice, units }
          cheapUnits = cheapUnits + units
        end
      end
    end
  end
  table.sort(allLevels, function(a, b) return a[1] < b[1] end)
  local cap = max(1, floor(o.dailyShare * sold)) - self:holding(itemID)

  -- a gap-sweep deal, if one is safe on this commodity
  local function tryGapSweep()
    if cap < 1 then return nil end
    local g = self:findGapSweep(itemID, allLevels, worth, sold, d, cap, now)
    if not g then return nil end
    self:addDeal({ kind = "commodity", key = "c" .. itemID, itemID = itemID, qty = g.qty, total = g.total,
                   unit = floor(g.total / g.qty), maxUnit = g.top, worth = g.resale, profit = g.paper,
                   name = self:nameOf(itemID) .. " [GAP]", rate = d[3], sold = sold, seen = now, next = g.next, paper = g.paper,
                   gap = true, itemKey = c and c.itemKey })
    self:verdict(itemID, "deal", now)
    return self.dealByKey["c" .. itemID]
  end

  -- if this close look was purely a gap-look (> maxBuy), evaluate gap-sweep silently without polluting watch verdicts
  if c and c.gapLook and cheapUnits == 0 then
    local deal = tryGapSweep()
    if deal then return deal end
    local w = self.watch[itemID]
    if not w then w = {} self.watch[itemID] = w end
    w.gp, w.gt = c.minPrice, self:epoch(now)
    self:tally("nogap")
    return nil
  end

  if cheapUnits == 0 then
    local deal = tryGapSweep()
    if deal then return deal end
    self.env.log({ e = "looked", r = "empty" }) self:verdict(itemID, "empty", now) return
  end
  if cheapUnits > o.floodShare * sold then
    self.env.log({ e = "fell", id = itemID, q = cheapUnits, p = levels[1][1] })    -- the whole price moved, not a slip
    self:verdict(itemID, "fell", now)
    return
  end
  table.sort(levels, function(a, b) return a[1] < b[1] end)
  -- at least one unit, as for single items (a slower seller you switched on sells under 10 a day); what you hold
  -- or have listed counts against it
  if cap < 1 then self.env.log({ e = "enough", id = itemID }) self:verdict(itemID, "enough", now) return end
  -- what this much gold buys, the price a relisting must then undercut, and what it would leave
  local function size(budget)
    local left, qty, total, top, nxt = budget, 0, 0, 0, nextPrice
    for i = 1, #levels do
      local price, units = levels[i][1], levels[i][2]
      local take = min(units, cap - qty, floor(left / price))
      if take < units and (not nxt or price < nxt) then nxt = price end   -- cheap units left behind sell first
      if take <= 0 then break end
      qty, total, left, top = qty + take, total + take * price, left - take * price, price
    end
    if qty < 1 then return nil end
    local lose = self:expectedDepositLoss(itemID, qty, true, d[3])  -- the deposit you can expect to lose
    local profit = floor(qty * worth * (1 - o.cut)) - total - lose
    local paper = floor(qty * min(worth, nxt or worth) * (1 - o.cut)) - total - lose
    local minM = self:itemMinMargin(itemID)
    return { qty = qty, total = total, top = top, next = nxt, profit = profit, paper = paper,
             ok = profit >= o.minProfit and paper >= max(o.minProfit, minM * total) }
  end
  local mine, full = size(self:budget()), size(math.huge)
  local pick, poor = mine, false
  if not (mine and mine.ok) then
    if full and full.ok then
      pick, poor = full, true                                  -- a deal, but only with more gold than you may spend
    else
      -- before rejecting as "thin", check whether sweeping a few more units clears the thin gap up to a higher wall!
      local deal = tryGapSweep()
      if deal then return deal end
      local x = mine or full
      if x and x.profit >= o.minProfit then                    -- the next listing is too close: no room to resell
        self.env.log({ e = "thin", id = itemID, p = levels[1][1], n = x.next })
        self:verdict(itemID, "thin", now)
      else
        self:verdict(itemID, "small", now)
      end
      return
    end
  end
  -- you would buy every unit listed: no listing above says what it resells for, and the table may be out of date
  -- (a whole market of 38 potions at 5 s against a table's 42 s is more likely the price than a slip). Only your own
  -- sweeps' level of the item, the median of its hourly cheapest listings, may vouch for the price; until there is one,
  -- no deal
  if not pick.next and not (self.watch[itemID] and self.watch[itemID].lv) then
    self.env.log({ e = "alone", id = itemID, q = pick.qty, p = levels[1][1] })
    self:verdict(itemID, "alone", now)
    return
  end
  -- what you would buy against what is listed at the price you would resell at: a deep pile of cheap units with only a
  -- few listed above it is the market's own price, not a slip, however many sell a day by the table (Rugged Armor
  -- Kit, 2026-12-18: 264 listed at 36-44 s, 7 above, the next at 54 s; the table said 1,382 sell a day)
  if pick.next then
    local depth, top = 0, floor(pick.next * 1.10)
    for _, l in ipairs(allLevels) do if l[1] >= pick.next and l[1] <= top then depth = depth + l[2] end end
    if depth < pick.qty then
      self.env.log({ e = "fell", id = itemID, q = pick.qty, p = levels[1][1], above = depth })
      self:verdict(itemID, "fell", now)
      return
    end
  end
  local gap = (not poor and full and full.ok) and (full.paper - pick.paper) or 0
  self:addDeal({ kind = "commodity", key = "c" .. itemID, itemID = itemID, qty = pick.qty, total = pick.total,
                 unit = floor(pick.total / pick.qty), maxUnit = pick.top, worth = worth, profit = pick.profit, name = self:nameOf(itemID),
                 rate = d[3], sold = sold, seen = now, next = pick.next, paper = pick.paper, poor = poor or nil,
                 purseGap = gap > 0 and gap or nil, itemKey = c and c.itemKey })
  self:verdict(itemID, poor and "poor" or "deal", now)
  return self.dealByKey["c" .. itemID]
end

function Engine:readItem(itemKey, now)
  local api, itemID = self.api, itemKey.itemID
  local d, o = self.data[itemID], self.opts
  local maxBuy, worth, budget = self:maxBuyOf(itemID), self:worthOf(itemID), self:budget()
  local t = self:epoch(now)
  self:pruneBids(t)
  local myName = self.env.playerName and self.env.playerName() or nil
  -- every unit for sale, cheapest first; also auctions with under 30 minutes left and a low bid
  local units, count, bestBid = {}, 0, nil
  for i = 1, api.GetNumItemSearchResults(itemKey) do
    local r = api.GetItemSearchResultInfo(itemKey, i)
    if r and not r.containsOwnerItem and not r.containsAccountItem then
      local price = r.buyoutAmount
      if price and price > 0 then
        units[#units + 1] = { price = price, r = r, q = max(r.quantity or 1, 1) }
        count = count + max(r.quantity or 1, 1)
      end
      if o.bidEnabled and r.auctionID and (r.quantity or 1) == 1 then
        local alreadyMine = (myName and r.bidder == myName) or (self.book.bids and self.book.bids[r.auctionID] ~= nil)
        local isShort = (r.timeLeft == 0) or (r.timeLeftSeconds and r.timeLeftSeconds > 0 and r.timeLeftSeconds <= (o.bidMaxSeconds or 1800))
        if not alreadyMine and isShort then
          local nextBid
          if r.bidder and r.bidder ~= "" then
            local cur = r.bidAmount or r.minBid or 0
            if cur > 0 then nextBid = math.ceil((cur * 1.05 + 100) / 100) * 100 end
          else
            nextBid = (r.minBid and r.minBid > 0) and r.minBid or (r.bidAmount or 0)
          end
          if nextBid and nextBid > 0 and (not price or price == 0 or nextBid < price) then
            if not bestBid or nextBid < bestBid.price then bestBid = { price = nextBid, r = r } end
          end
        end
      end
    end
  end
  table.sort(units, function(a, b) return a.price < b.price end)

  -- a bid, when there is no buyout or it is too dear
  local function tryBidSnipe()
    if not o.bidEnabled or not bestBid or worth < 5000 then return nil end
    local bidPrice, br = bestBid.price, bestBid.r
    local cap = max(1, floor(o.dailyShare * d[4]))
    if self:holding(itemID) + self:biddingItemCount(itemID, t) >= cap then return nil end
    if self:openBidsCount(t) >= (o.bidMaxOpen or 8) then return nil end
    local money = self.env.money()
    if self:openBidsGold(t) + bidPrice > floor(money * (o.bidBudgetShare or 0.35)) then return nil end
    local bidMax = floor(maxBuy * (o.bidDiscount or 0.85))
    if bidPrice > bidMax or bidPrice > budget then return nil end
    local nextPrice = units[1] and units[1].price or worth
    local lose = self:expectedDepositLoss(itemID, 1, false, d[3])
    local profit = floor(worth * (1 - o.cut)) - bidPrice - lose
    local paper = floor(min(worth, nextPrice) * (1 - o.cut)) - bidPrice - lose
    local minM = self:itemMinMargin(itemID) + 0.05
    local minGain = max((o.minProfit or 100) * 2, 1000)
    if profit < minGain or paper < max(minGain, floor(minM * bidPrice)) then return nil end
    local key = "b" .. br.auctionID
    self:addDeal({ kind = "item", key = key, bid = true, itemID = itemID, auctionID = br.auctionID, qty = 1,
                   total = bidPrice, unit = bidPrice, maxUnit = bidPrice, worth = worth, profit = profit,
                   name = self:nameOf(itemID) .. " [BID]", rate = d[3], sold = d[4], seen = now, next = nextPrice,
                   paper = paper, itemKey = itemKey })
    self:verdict(itemID, "deal", now)
    return self.dealByKey[key]
  end

  local first = units[1]
  if not first or first.price > maxBuy then
    local bdeal = tryBidSnipe()
    if bdeal then return bdeal end
    self.env.log({ e = "looked", r = "empty" }) self:verdict(itemID, "empty", now) return
  end
  if self:holding(itemID) >= max(1, floor(o.dailyShare * d[4])) then   -- you already hold a day's share of it
    self.env.log({ e = "enough", id = itemID })
    self:verdict(itemID, "enough", now)
    return
  end
  local best, price = first.r, first.price
  local poor = price > budget                                   -- a deal only with more gold than you may spend
  -- the price a relisting would have to undercut: the next unit after the one you buy, which is the same
  -- price when the cheap row holds more than one
  local nextPrice = (first.q > 1) and price or (units[2] and units[2].price)
  local cheapUnits = 0
  for _, u in ipairs(units) do if u.price <= maxBuy then cheapUnits = cheapUnits + u.q end end
  if cheapUnits > o.floodShare * d[4] then
    self.env.log({ e = "fell", id = itemID, q = cheapUnits, p = price })                 -- the whole price moved, not a slip
    self:verdict(itemID, "fell", now)
    return
  end
  local lose = self:expectedDepositLoss(itemID, 1, false, d[3])    -- the deposit you can expect to lose
  local profit = floor(worth * (1 - o.cut)) - price - lose
  local paper = floor(min(worth, nextPrice or worth) * (1 - o.cut)) - price - lose
  if profit < o.minProfit then
    local bdeal = tryBidSnipe()
    if bdeal then return bdeal end
    self:verdict(itemID, "small", now) return
  end
  if not nextPrice and not (self.watch[itemID] and self.watch[itemID].lv) then    -- the only one listed: see readCommodity
    self.env.log({ e = "alone", id = itemID, q = 1, p = price })
    self:verdict(itemID, "alone", now)
    return
  end
  local minM = self:itemMinMargin(itemID)
  if paper < max(o.minProfit, minM * price) then        -- the next listing is too close: no room to resell
    local bdeal = tryBidSnipe()
    if bdeal then return bdeal end
    self.env.log({ e = "thin", id = itemID, p = price, n = nextPrice })
    self:verdict(itemID, "thin", now)
    return
  end
  self:addDeal({ kind = "item", key = "i" .. best.auctionID, itemID = itemID, auctionID = best.auctionID, qty = 1,
                 total = price, unit = price, maxUnit = price, worth = worth, profit = profit, name = self:nameOf(itemID),
                 rate = d[3], sold = d[4], seen = now, next = nextPrice, paper = paper, itemKey = itemKey, poor = poor or nil })
  self:verdict(itemID, poor and "poor" or "deal", now)
  return self.dealByKey["i" .. best.auctionID]
end

-- how fast a deal grows your purse: what it leaves, as a part of what it costs, per hour until the gold is back
-- (selling the units at your share of the item's buyers, then the game's hour, then your handling)
function Engine:pace(deal)
  local o = self.opts
  if deal.vendor then                                          -- a vendor pays at once: only your walk to one
    deal.hours = o.handleHours
    deal.perHour = deal.paper / max(deal.total, 1) / deal.hours
    return
  end
  local perHour = max((deal.sold or 0) / 24 * o.buyerShare, 0.001)
  deal.hours = deal.qty / perHour + o.payHours + o.handleHours
  deal.perHour = deal.paper / max(deal.total, 1) / deal.hours
end

function Engine:addDeal(deal)
  self:pace(deal)
  local old = self.dealByKey[deal.key]
  if old then deal.seen, deal.last, deal.heldOnce, deal.told = old.seen, old.last, old.heldOnce, old.told end
  deal.checkedAt = self.now
  self.dealByKey[deal.key] = deal
  if deal.poor then
    if not deal.toldPoor and not (old and old.toldPoor) then   -- what more gold would have made, once per deal
      self.env.log({ e = "purse", id = deal.itemID, q = deal.qty, c = deal.total, g = deal.paper })
    end
    deal.toldPoor = true
  elseif not deal.told then
    -- c = what it would cost, pg = what it would leave if bought now and resold just under the next listing
    self.env.log({ e = "deal", id = deal.itemID, p = deal.unit, q = deal.qty, w = deal.worth, g = deal.profit,
                   c = deal.total, n = deal.next, pg = deal.paper })
    if deal.purseGap then self.env.log({ e = "purse", id = deal.itemID, g = deal.purseGap, part = 1 }) end
    self.env.notify(deal)
    deal.told = true
  end
  if old and old.toldPoor then deal.toldPoor = true end
end

function Engine:deals()
  local list = {}
  for _, deal in pairs(self.dealByKey) do list[#list + 1] = deal end
  -- what you can buy first, then the one that grows your purse fastest: with a small purse the gold, not the
  -- deals, runs out, and gold that comes back sooner buys again sooner
  table.sort(list, function(a, b)
    if (a.poor or false) ~= (b.poor or false) then return not a.poor end
    if a.perHour ~= b.perHour then return a.perHour > b.perHour end
    return a.profit > b.profit
  end)
  for i = #list, self.opts.keep + 1, -1 do
    self.dealByKey[list[i].key] = nil
    list[i] = nil
  end
  return list
end

-- ---------------------------------------------------------------- buying: only from your click or key press

function Engine:busy()
  return self.purchase or self.posting or self.cancelling
end

-- after a purchase, a post or a cancel: back to the round immediately (clear yield pause once action finished)
function Engine:resume(now)
  self.yieldUntil = nil
  if self.running then self:nextSearch(now) else self.state = "idle" end
end

-- a single item can be bought only from the game's latest search of that item; pooled goods any time
function Engine:ready(deal, now)
  if deal.kind ~= "item" then return true end
  local c = self.context
  return c ~= nil and c.itemID == deal.itemID and now - c.at <= self.opts.contextAge
end

-- `check`: the press that searches the item afresh so the next press can buy it. Searching is allowed
-- at any time; only the purchase itself needs your press.
function Engine:check(deal, now)
  local c = { itemID = deal.itemID, itemKey = deal.itemKey or { itemID = deal.itemID, itemLevel = 0, itemSuffix = 0,
              battlePetSpeciesID = 0 }, arm = deal, startedAt = now }
  self.state, self.current, self.hold, self.pending = "arm", c, nil, nil
  local api = self.api
  local sorts = deal.kind == "commodity" and self.env.commoditySorts or self.env.itemSorts
  c.send = function()
    c.sentAt = self.now or now
    self.asked[c.itemID] = c
    api.SendSearchQuery(c.itemKey, sorts, true)
    self.awaitSent = { c = c, at = c.sentAt }
  end
  self:send(c.send)
  return "check"
end

-- `byKey`: the press came from the bound key (or the wheel), perhaps one of many: it buys only a deal confirmed
-- in the last `keyFresh` seconds; an older one is looked at again first, and the next press buys it if it still holds
function Engine:buy(deal, now, byKey)
  if self:busy() then return false, self:busyWhy() end
  if not deal or not self.dealByKey[deal.key] then return false, "that deal is gone" end
  if deal.total > self.env.money() then return false, "it costs more than the gold you have" end
  if byKey and now - (deal.checkedAt or deal.seen or 0) > self.opts.keyFresh then
    if self.state == "arm" then return false, "still checking it; press again in a moment" end
    return self:check(deal, now)
  end
  if not self:ready(deal, now) then
    if self.state == "arm" then return false, "still checking it; press again in a moment" end
    return self:check(deal, now)
  end
  self:yield(now)
  self.purchase = { deal = deal, startedAt = now, money = self.env.money() }
  self.state, self.pending, self.hold = "buy", nil, nil
  if deal.kind == "item" then
    self.api.PlaceBid(deal.auctionID, deal.total)
  else
    self.api.StartCommoditiesPurchase(deal.itemID, deal.qty)   -- the game answers with a price quote
  end
  return true
end

function Engine:endPurchase(result, now, detail, keep)
  local p = self.purchase
  if not p then return end
  local deal = p.deal
  self.purchase = nil
  if not keep then self.dealByKey[deal.key] = nil end
  if not (result == "bought" and deal.bid) then
    self.env.log({ e = result, id = deal.itemID, p = deal.unit, q = deal.qty, w = deal.worth, g = deal.profit, why = detail,
                   c = deal.total, pg = deal.paper, after = now - deal.seen })
  end
  if result == "bought" and deal.vendor then
    -- for a vendor: not stock for the auction house; counted as sold at the vendor's price (you sell it to one)
    self.bought = (self.bought or 0) + 1
    self.mineBought[deal.itemID] = (self.mineBought[deal.itemID] or 0) + deal.qty
    local paid = (deal.kind == "commodity" and p.quoted) or deal.total
    local t = self:epoch(now)
    self:record({ e = "buy", id = deal.itemID, q = deal.qty, c = paid, t = t })
    self:record({ e = "sale", id = deal.itemID, q = deal.qty, gross = deal.worth * deal.qty, cut = 0, cogs = paid, vend = 1, t = t })
    self.env.log({ e = "vendor", id = deal.itemID, q = deal.qty, c = paid, g = deal.worth * deal.qty - paid })
    local v = self.book.vend[deal.itemID] or { q = 0, n = deal.name, pays = deal.worth }
    v.q, v.at, v.inBags, v.inMail = v.q + deal.qty, t, nil, true      -- a purchase arrives by mail
    self.book.vend[deal.itemID] = v
  elseif result == "bought" and deal.bid then
    -- a bid placed: kept in book.bids until the mail says won (then it joins book.stock) or outbid
    local paid = deal.total
    local t = self:epoch(now)
    self.book.bids = self.book.bids or {}
    local cleanName = (deal.name or ("item " .. deal.itemID)):gsub(" %[BID%]$", "")
    self.book.bids[deal.auctionID] = {
      id = deal.itemID, a = deal.auctionID, n = cleanName, q = 1, c = paid,
      w = deal.worth, s = deal.sold, k = 0,
      key = deal.itemKey or { itemID = deal.itemID, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 },
      at = t, lockUntil = t + (self.opts.bidMaxSeconds or 1800) + 600, exp = t + 86400,
    }
    self.env.log({ e = "bid", id = deal.itemID, p = paid, w = deal.worth, g = deal.paper, a = deal.auctionID })
  elseif result == "bought" and deal.de then
    -- bought for Disenchanting: kept in book.de so it is never posted intact and never touches your regular stock
    self.bought = (self.bought or 0) + 1
    local paid = deal.total
    local t = self:epoch(now)
    self.book.de = self.book.de or {}
    local s = self.book.de[deal.itemID] or { q = 0, c = 0 }
    s.q, s.c = s.q + deal.qty, s.c + paid
    s.w, s.n, s.at = deal.worth, deal.name, t
    self.book.de[deal.itemID] = s
    self:record({ e = "buy", id = deal.itemID, q = deal.qty, c = paid, de = 1, t = t })
  elseif result == "bought" then
    self.bought = (self.bought or 0) + 1
    self.mineBought[deal.itemID] = (self.mineBought[deal.itemID] or 0) + deal.qty   -- not counted as gone from the house
    local paid = (deal.kind == "commodity" and p.quoted) or deal.total     -- pooled goods: what the game quoted
    local cleanName = (deal.name or ("item " .. deal.itemID)):gsub(" %[GAP%]$", "")
    local s = self.book.stock[deal.itemID] or { q = 0, c = 0 }
    s.q, s.c = s.q + deal.qty, s.c + paid
    s.w, s.s, s.n, s.k = deal.worth, deal.sold, cleanName, deal.kind == "commodity" and 1 or 0
    s.key = deal.itemKey or s.key or { itemID = deal.itemID, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 }
    s.at = self:epoch(now)
    self.book.stock[deal.itemID] = s
    self:record({ e = "buy", id = deal.itemID, q = deal.qty, c = paid, gap = deal.gap and 1 or nil, t = self:epoch(now) })
  end
  self:resume(now)
end

-- ---------------------------------------------------------------- bought to disenchant into liquid enchanting mats

function Engine:readDE(itemKey, c, now)
  local api, itemID, o = self.api, itemKey.itemID, self.opts
  if not o.deEnabled or not (self.env.deReady and self.env.deReady()) then return end
  if self:deHeldCount() >= (o.deMaxTotal or 16) then return end
  local held = self.book.de and self.book.de[itemID]
  if held and (held.q or 0) >= (o.deCap or 4) then return end
  local deVal, name, _, eff = self:deWorth(itemKey)
  if deVal < (o.deMinWorth or 3500) or not self:canDisenchant(eff) then return end
  if self:worthOf(itemID) > deVal * 1.15 then return end
  local best
  for i = 1, api.GetNumItemSearchResults(itemKey) do
    local r = api.GetItemSearchResultInfo(itemKey, i)
    if r and (r.buyoutAmount or 0) > 0 and not r.containsOwnerItem and not r.containsAccountItem then
      if not best or r.buyoutAmount < best.buyoutAmount then best = r end
    end
  end
  if not best then self.env.log({ e = "looked", r = "empty" }) return end
  local price = best.buyoutAmount
  local deMax = floor(deVal * (1 - o.cut) / (1 + (o.deMargin or 0.15)))
  local net = floor(deVal * (1 - o.cut)) - price
  if price > deMax or net < max(o.minProfit, (o.deMargin or 0.15) * price) then return end
  local budget = self:budget()
  local label = (name or (c and c.deName) or ("item " .. itemID)) .. " [DE]"
  self:addDeal({ kind = "item", key = "i" .. best.auctionID, de = true, itemID = itemID, auctionID = best.auctionID, qty = 1,
                 total = price, unit = price, maxUnit = price, worth = deVal, profit = net, paper = net,
                 name = label, rate = 85, sold = 200, seen = now, next = deVal, itemKey = itemKey,
                 poor = (price > budget) or nil })
  return self.dealByKey["i" .. best.auctionID]
end

-- called by UI.lua after Disenchant destroys a book.de item and drops enchanting mats into bags
function Engine:bookDEYield(itemID, gained, now)
  self.book.de = self.book.de or {}
  local s = self.book.de[itemID]
  local unitCost, itemName = 0, "item " .. tostring(itemID)
  if s and (s.q or 0) > 0 then
    unitCost = floor((s.c or 0) / s.q)
    itemName = s.n or itemName
    s.q, s.c = s.q - 1, max(0, (s.c or 0) - unitCost)
    if s.q <= 0 then self.book.de[itemID] = nil end
  end
  local totVal = 0
  for matID, qty in pairs(gained or {}) do
    if qty > 0 then totVal = totVal + qty * self:matWorth(matID) end
  end
  local t, summary = self:epoch(now), {}
  for matID, qty in pairs(gained or {}) do
    if qty > 0 then
      local mw = self:matWorth(matID)
      local d = self.data[matID] or {}
      local share = (totVal > 0) and floor(unitCost * (qty * mw) / totVal) or 0
      local st = self.book.stock[matID] or { q = 0, c = 0 }
      st.q, st.c = st.q + qty, st.c + share
      st.w, st.s, st.n = st.w or d[2] or mw, st.s or d[4] or 100, st.n or d[5] or ("item " .. matID)
      st.k = 1
      st.key = self.rowKey[matID] or st.key or { itemID = matID, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 }
      st.at = t
      self.book.stock[matID] = st
      summary[#summary + 1] = qty .. "x " .. st.n
      if self.running then self:reprice(matID, now) end
    end
  end
  self.env.log({ e = "de_done", id = itemID, c = unitCost })
  return itemName, summary
end

-- ---------------------------------------------------------------- bought to sell to a vendor at once

-- units listed under what a vendor pays (by the game's own figure), as many as the purse takes
function Engine:readVendor(itemID, kind, c, now)
  local o, api = self.opts, self.api
  local pays = self:vendorPays(itemID)
  if not pays then return end
  local limit = floor(pays * (1 - o.vendorEdge))
  local name = (self.data[itemID] and self.data[itemID][5]) or (self.env.itemName and self.env.itemName(itemID)) or ("item " .. itemID)
  local budget = self:budget()
  if kind == "commodity" then
    local levels = {}
    for i = 1, api.GetNumCommoditySearchResults(itemID) do
      local r = api.GetCommoditySearchResultInfo(itemID, i)
      if r and r.unitPrice <= limit then
        local units = r.quantity - (r.numOwnerItems or 0)
        if r.containsAccountItem and (r.numOwnerItems or 0) == 0 then units = 0 end
        if units > 0 then levels[#levels + 1] = { r.unitPrice, units } end
      end
    end
    table.sort(levels, function(a, b) return a[1] < b[1] end)
    local qty, total, top, left = 0, 0, 0, budget
    for _, l in ipairs(levels) do
      local take = min(l[2], floor(left / l[1]))
      if take <= 0 then break end
      qty, total, left, top = qty + take, total + take * l[1], left - take * l[1], l[1]
    end
    if qty < 1 then self.env.log({ e = "looked", r = "empty" }) return end
    local profit = qty * pays - total
    if profit < o.vendorMin then return end
    self:addDeal({ kind = "commodity", key = "c" .. itemID, vendor = true, itemID = itemID, qty = qty, total = total,
                   unit = floor(total / qty), maxUnit = top, worth = pays, profit = profit, paper = profit, name = name,
                   rate = 100, sold = 0, seen = now, itemKey = c.itemKey })
    return self.dealByKey["c" .. itemID]
  end
  local best
  for i = 1, api.GetNumItemSearchResults(c.itemKey) do
    local r = api.GetItemSearchResultInfo(c.itemKey, i)
    local price = r and r.buyoutAmount
    if price and price > 0 and price <= limit and (r.quantity or 1) == 1 and not r.containsOwnerItem and not r.containsAccountItem then
      if not best or price < best.buyoutAmount then best = r end
    end
  end
  if not best then self.env.log({ e = "looked", r = "empty" }) return end
  local price = best.buyoutAmount
  if pays - price < o.vendorMin then return end
  self:addDeal({ kind = "item", key = "i" .. best.auctionID, vendor = true, itemID = itemID, auctionID = best.auctionID, qty = 1,
                 total = price, unit = price, maxUnit = price, worth = pays, profit = pays - price, paper = pays - price,
                 name = name, rate = 100, sold = 0, seen = now, itemKey = c.itemKey, poor = (price > budget) or nil })
  return self.dealByKey["i" .. best.auctionID]
end

-- ---------------------------------------------------------------- the book: what you hold and what you listed

-- each round, AFTER new deals so deals are checked with zero delay:
-- 1) price any stock currently in your bags (so it can be posted right after a trip to the mailbox)
-- 2) every `undercutEvery` sweeps (or when an auction needs numbering/chat confirmation), query owned auctions & check undercuts
function Engine:queueBook(now)
  if self.house == "blackwater" then self.offers, self.undercut = {}, {} return end   -- nothing of yours is sold there
  local book, tail, seen = self.book, {}, {}
  local listed = self:listed(self.house)
  local checkEvery = max(1, self.opts.undercutEvery or 3)
  local checkListed = ((self.sweeps - 1) % checkEvery == 0)   -- sweeps 1, 1 + N, 1 + 2N, ... (every sweep when N = 1)
  local watch = false
  for _, r in pairs(book.auctions) do
    if r.st == "sold" and r.src == "chat" and not r.settled then watch, checkListed = true, true end
    if OPEN[r.st] and not r.a then watch, checkListed = true, true end
  end
  if checkListed and next(listed) ~= nil then watch = true end
  -- always price held stock that is actually sitting in your bags right now
  for id, r in pairs(book.stock) do
    local _, have = self.env.bag(id)
    if (have or 0) > 0 and r.q > 0 and r.key then
      seen[id] = true
      local pooled = r.k == 1
      local key = self.rowKey[id] or (pooled and r.key) or nil
      if key and self.listedNow[id] and not self.badSell[id] then
        tail[#tail + 1] = { sell = true, itemID = id, itemKey = key, pooled = pooled }
      else
        self:readSell({ sell = true, itemID = id, itemKey = key or r.key, pooled = pooled, alone = true }, now or self.now or 0)
      end
    end
  end
  if watch then tail[#tail + 1] = { owned = true } end
  if checkListed then
    for id, r in pairs(listed) do
      if not seen[id] and r.key then
        seen[id] = true
        local pooled = r.k == 1
        local key = self.rowKey[id] or (pooled and r.key) or nil
        if key and self.listedNow[id] and not self.badSell[id] then
          tail[#tail + 1] = { sell = true, itemID = id, itemKey = key, pooled = pooled }
        else
          self:readSell({ sell = true, itemID = id, itemKey = key or r.key, pooled = pooled, alone = true }, now or self.now or 0)
        end
      end
    end
  end
  for id in pairs(self.offers) do
    local s, have = book.stock[id], 0
    if s then _, have = self.env.bag(id) end
    if not s or (s.q or 0) <= 0 or (have or 0) <= 0 then self.offers[id] = nil end
  end
  for id in pairs(self.undercut) do if not listed[id] then self.undercut[id] = nil end end
  -- append AFTER brand-new deals so deals are verified at second 0.0 right when the sweep finishes
  for i = 1, #tail do self.queue[#self.queue + 1] = tail[i] end
end

-- the game's list of your auctions. Only a complete list is believed, and an auction missing from it is
-- never dropped: it becomes "ended" until its mail, or the chat line, says whether it sold or expired.
function Engine:readOwned(now)
  local api, book = self.api, self.book
  if api.HasFullOwnedAuctionResults and not api.HasFullOwnedAuctionResults() then return end
  local t = self:epoch(now)
  local byA = {}                                               -- auctionID -> { up = units, sold = units, left = seconds }
  local unknown = {}                                           -- rows of auctions Flippy has no record of
  local known = {}
  for _, r in pairs(book.auctions) do if r.a then known[r.a] = true end end
  self.lastOwned = {}                                          -- for the Copy box: the list as the game gave it
  for i = 1, api.GetNumOwnedAuctions() do
    local a = api.GetOwnedAuctionInfo(i)
    if a then
      self.lastOwned[#self.lastOwned + 1] = { id = a.itemKey and a.itemKey.itemID, a = a.auctionID, q = a.quantity,
        st = a.status, left = a.timeLeftSeconds, p = a.buyoutAmount }
    end
    if a and a.itemKey and a.auctionID and a.auctionID ~= 0 then
      local x = byA[a.auctionID] or { up = 0, sold = 0, id = a.itemKey.itemID }
      if a.status == 1 then                                    -- Enum.AuctionStatus.Sold: its time is the wait for the money
        -- one auction sold in several purchases is several sold rows under the same number; a sold row's
        -- price is the total of that purchase (seen in game), an active row's the price of one
        x.sold = x.sold + (a.quantity or 1)
        if a.timeLeftSeconds and (not x.payLeft or a.timeLeftSeconds > x.payLeft) then x.payLeft = a.timeLeftSeconds end
        x.rows = x.rows or {}
        x.rows[#x.rows + 1] = { q = a.quantity or 1, total = a.buyoutAmount }
      else x.up, x.left = x.up + (a.quantity or 1), a.timeLeftSeconds end
      byA[a.auctionID] = x
      if not known[a.auctionID] then unknown[#unknown + 1] = a end
    end
  end
  self:adoptBooks(byA)
  -- an auction of the list Flippy has no number for: a post the game never named, a post of an earlier
  -- version, or a sale the game lists under a new number. It goes to a record of the same item whose own
  -- number is not in the list, the same price first, then the same quantity, then the oldest.
  local house = self.house
  local function mine(r) return (r.h or "faction") == house end   -- the list shows only this house's auctions
  for _, a in ipairs(unknown) do
    local q, best, score = a.quantity or 1, nil, nil
    for _, r in pairs(book.auctions) do
      if mine(r) and OPEN[r.st] and r.id == a.itemKey.itemID and (not r.a or not byA[r.a]) and q <= r.q then
        local sc = 0
        if a.buyoutAmount and (a.buyoutAmount == r.p or a.buyoutAmount == r.p * q) then sc = sc + 2 end
        if q == r.q then sc = sc + 1 end
        if not score or sc > score or (sc == score and (r.at or 0) < (best.at or 0)) then best, score = r, sc end
      end
    end
    if best then
      if q < best.q then best = self:split(best, q) end
      best.a = a.auctionID
    end
  end
  for _, r in pairs(book.auctions) do
    local x = mine(r) and r.a and byA[r.a]
    if not mine(r) then
      -- another house's auction: this list says nothing about it
    elseif x then
      if r.st == "sold" and r.src == "chat" and not r.settled and x.sold == 0 then
        self:unsell(r)                                         -- the chat line was about another auction of the item
      end
      if OPEN[r.st] then
        if x.up == 0 then
          self:markSold(r, now, "list")
          if x.payLeft then r.payAt = t + x.payLeft end
        else
          if x.up < r.q then
            local part = self:split(r, r.q - x.up)                -- part of it sold
            self:markSold(part, now, "list")
            if x.payLeft then part.payAt = t + x.payLeft end
          end
          r.st, r.seenAt, r.left = "up", t, x.left
        end
      elseif r.st == "sold" and not r.settled and x.payLeft then
        r.payAt = t + x.payLeft
      end
    elseif OPEN[r.st] and r.st == "up" and t - (r.at or 0) > 60 then
      r.st, r.endedAt = "ended", t                             -- sold and paid out, expired, or cancelled elsewhere
      self.env.log({ e = "left", id = r.id, q = r.q, p = r.p })
    end
  end
  -- units the game lists as sold under one of your auction numbers that no record covers (an earlier version
  -- counted only the first purchase of an auction): they become a sold record of their own
  for aid, x in pairs(byA) do
    if x.sold > 0 then
      local tmpl, units, soldUnits, soldGross = nil, 0, 0, 0
      for _, r in pairs(book.auctions) do
        if r.a == aid and mine(r) then
          tmpl, units = tmpl or r, units + r.q
          if r.st == "sold" then soldUnits, soldGross = soldUnits + r.q, soldGross + (r.gross or r.p * r.q) end
        end
      end
      local missing = tmpl and min(x.sold - soldUnits, x.up + x.sold - units) or 0
      if missing > 0 then
        local total = 0
        for _, row in ipairs(x.rows or {}) do
          local each = tmpl.p
          total = total + ((row.total and not (row.q > 1 and row.total == each)) and row.total or each * row.q)
        end
        local gross = (total > soldGross) and (total - soldGross) or tmpl.p * missing
        local r = self:newRecord({ a = aid, id = tmpl.id, n = tmpl.n, q = missing, p = floor(gross / missing),
          c = floor(tmpl.c / max(tmpl.q, 1) * missing), d = 0, at = tmpl.at, dur = tmpl.dur, k = tmpl.k, key = tmpl.key,
          w = tmpl.w, s = tmpl.s, st = "ended", gross = gross })
        self:markSold(r, now, "list")
        if x.payLeft then r.payAt = t + x.payLeft end
      end
    end
  end
end

local function roundUp(x, step) return math.ceil(x / step) * step end
local function roundDown(x, step) return floor(x / step) * step end

function Engine:readSell(c, now)
  local api, o, id = self.api, self.opts, c.itemID
  local s, l = self.book.stock[id], self:listed(self.house)[id]
  local here = self.house ~= "blackwater"                       -- what you bought is sold on your own house only
  local others, ownPrice = {}, nil                             -- others: { price, units }, not yours
  if c.alone then
    -- no search: nothing listed to read
  elseif c.pooled then
    for i = 1, api.GetNumCommoditySearchResults(id) do
      local r = api.GetCommoditySearchResultInfo(id, i)
      if r then
        local mine = r.numOwnerItems or 0
        if mine > 0 and (not ownPrice or r.unitPrice < ownPrice) then ownPrice = r.unitPrice end
        local units = r.quantity - mine
        if r.containsAccountItem and mine == 0 then units = 0 end   -- another character of yours: not a rival
        if units > 0 then others[#others + 1] = { r.unitPrice, units } end
      end
    end
  else
    for i = 1, api.GetNumItemSearchResults(c.itemKey) do
      local r = api.GetItemSearchResultInfo(c.itemKey, i)
      local price = r and r.buyoutAmount
      if price and price > 0 then
        if r.containsOwnerItem then
          if not ownPrice or price < ownPrice then ownPrice = price end
        elseif not r.containsAccountItem then
          others[#others + 1] = { price, r.quantity or 1 }
        end
      end
    end
  end
  table.sort(others, function(a, b) return a[1] < b[1] end)
  local step = api.SupportsCopperValues() and 1 or 100        -- some houses take whole silver only
  local function ahead(price)                                  -- rival units a buyer would take before yours
    local n = 0
    for i = 1, #others do if others[i][1] <= price then n = n + others[i][2] end end
    return n
  end

  self.offers[id] = nil
  local loc, have = nil, 0
  if s and s.q > 0 and here then loc, have = self.env.bag(id) end
  local cut = o.cut
  local worthHere = s and s.w or 0
  if s and self.data[id] then worthHere = min(worthHere, self:worthOf(id)) end   -- a price your sweeps saw fall
  if loc and (have or 0) > 0 then
    local qty = c.pooled and min(s.q, have) or 1
    local unitCost = s.c / s.q
    local dep
    if c.pooled then dep = api.CalculateCommodityDeposit(id, o.duration, qty)
    else dep = api.CalculateItemDeposit(loc, o.duration, qty) end
    dep = dep or 0
    -- the least that gives back what the goods and the deposit cost, after the house's cut
    local least = roundUp(math.ceil((unitCost + dep / qty) / (1 - cut)), step)
    local price = max(roundDown(worthHere * o.askCeil, step), least)
    for i = 1, #others do                                      -- just under the cheapest listing that still pays
      local under = roundDown(others[i][1] - 1, step)
      if under >= least then price = min(price, under) break end
    end
    local n = ahead(price)
    local offer = { itemID = id, name = s.n or ("item " .. id), qty = qty, price = price, least = least,
                    cost = unitCost, deposit = dep, ahead = n, at = now, pooled = c.pooled, sold = s.s or 0,
                    gain = floor(qty * price * (1 - cut)) - floor(qty * unitCost) - dep, house = self.house }
    if n > o.floodShare * (s.s or 0) then                      -- the market sits under your cost: posting would burn the deposit
      offer.hold = true
      offer.cutPrice = max(roundDown(others[1][1] - 1, step), step)
      offer.cutGain = floor(qty * offer.cutPrice * (1 - cut)) - floor(qty * unitCost) - dep
    end
    self.offers[id] = offer
  end

  self.undercut[id] = nil
  self.lead[id] = l and ownPrice and (not others[1] or ownPrice <= others[1][1]) or nil
  if l and ownPrice and others[1] and others[1][1] < ownPrice then
    self.undercut[id] = { itemID = id, name = l.n or ("item " .. id), ours = ownPrice, theirs = others[1][1],
                          ahead = ahead(ownPrice - 1), sold = l.s or 0, qty = l.q }
  end
end

-- an undercut auction of yours: what cancelling it and posting again just under the cheapest rival would leave,
-- against keeping it up. Cancelling loses its deposit, and any fee the game asks (GetCancelCost, as Forever's own
-- cancel dialog shows it); the new auction pays a new deposit, which comes back on a sale.
-- verdict: "loss" (posted again there it leaves less than the goods and the lost deposit cost: keep it up),
-- "wait" (buyers enough before yours ends for the units ahead and yours, twice over: ASSUMED that buyers take
-- the cheapest first, at the region's sales a day per house), else "relist"
function Engine:relistCheck(r, t)
  local u = self.undercut[r.id]
  if not u or r.st ~= "up" or not (r.p > u.theirs) or (r.h or "faction") ~= self.house then return nil end
  local api, o = self.api, self.opts
  local step = api.SupportsCopperValues() and 1 or 100
  local price = floor((u.theirs - 1) / step) * step
  local q = r.q or 1
  local fee = (r.a and api.GetCancelCost and api.GetCancelCost(r.a)) or 0
  local lose = (r.d or 0) + fee
  local cost = r.c or 0
  local left = r.left and (r.left - (t - (r.seenAt or t))) or ((r.at or t) + (r.dur or 24) * 3600 - t)
  local x = { price = price, fee = fee, lose = lose, deposit = r.d or 0, newDep = self:depositFor(r.id, q, r.k == 1),
              keep = floor(q * r.p * (1 - o.cut)) - cost,              -- sold at your price: the deposit comes back
              relist = floor(q * price * (1 - o.cut)) - cost - lose,   -- the new one sold: the old deposit is gone
              ahead = u.ahead or 0, theirs = u.theirs, left = max(0, left), q = q }
  x.buyers = (r.s or 0) * x.left / 86400
  if price < 1 or x.relist < 0 then x.verdict = "loss"
  elseif x.buyers >= 2 * (x.ahead + q) then x.verdict = "wait"
  else x.verdict = "relist" end
  return x
end

-- recover orphaned Flippy items sitting in bags back into book.stock without double-counting buys in the ledger
function Engine:restoreStock(itemID, qty, unitCost, key, name)
  if not itemID or not qty or qty < 1 then return false end
  local d = self.data[itemID] or {}
  local costEach = (unitCost and unitCost > 0) and unitCost or floor((d[2] or 100) * 0.75)
  local s = self.book.stock[itemID] or { q = 0, c = 0 }
  s.q, s.c = s.q + qty, s.c + floor(qty * costEach)
  s.w = s.w or d[2] or costEach
  s.s = s.s or d[4] or 0
  s.n = s.n or name or d[5] or (self.env.itemName and self.env.itemName(itemID)) or ("item " .. itemID)
  s.k = s.k or ((d[6] == 1) and 1 or 0)
  s.key = key or s.key or { itemID = itemID, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 }
  s.at = self:epoch()
  self.book.stock[itemID] = s
  return true
end

function Engine:knownUnitCost(itemID)
  -- check recent auctions first (exact original cost of expired/cancelled items)
  local bestAt, bestUnit = -1, nil
  for _, r in pairs(self.book.auctions or {}) do
    if r.id == itemID and (r.q or 0) > 0 and (r.c or 0) > 0 and (r.at or 0) >= bestAt then
      bestAt, bestUnit = r.at or 0, floor(r.c / r.q)
    end
  end
  -- check buy history (exact cost paid on recent purchases)
  local h = self.book.history or {}
  for i = #h, 1, -1 do
    local e = h[i]
    if e.e == "buy" and e.id == itemID and (e.q or 0) > 0 and (e.c or 0) > 0 then
      if (e.t or 0) >= bestAt then bestAt, bestUnit = e.t or 0, floor(e.c / e.q) end
      break
    end
  end
  return bestUnit
end

-- something you bought another way, put in the book by hand so it is priced and offered like the rest
-- `key`: the game's own key for the item in your bags (gear and bags carry an item level a search needs)
function Engine:own(itemID, qty, unitCost, key, from)
  if not itemID or not qty or qty < 1 or not unitCost or unitCost < 0 then return false end
  local d = self.data[itemID] or {}
  local s = self.book.stock[itemID] or { q = 0, c = 0 }
  s.q, s.c = s.q + qty, s.c + floor(qty * unitCost)
  s.w, s.s, s.n = s.w or d[2] or unitCost, s.s or d[4] or 0, s.n or d[5] or ("item " .. itemID)
  s.k = s.k or ((d[6] == 1) and 1 or 0)
  s.key = key or s.key or { itemID = itemID, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 }
  s.at = self:epoch()
  self.book.stock[itemID] = s
  self:record({ e = "buy", id = itemID, q = qty, c = floor(qty * unitCost), hand = true })
  self.env.log({ e = "owned", id = itemID, q = qty, c = floor(qty * unitCost), from = from })
  return true
end

-- ---------------------------------------------------------------- your auctions, one record each, and the history
-- book.auctions[key] = { a = auction id (nil until the game names it), id, n, q, p = price each, c = what the goods
--   cost, d = deposit, at = posted (seconds since 1970), dur = hours, k, key, w, s,
--   st = "up" | "ended" (missing from the game's list: sold, expired or cancelled, the mail will say) |
--        "sold" | "expired" | "cancelled", soldAt, endedAt, gross, cut, settled = the mail's exact figures, src }
-- book.history = { { t, e = "buy" | "sale" | "loss", id, q, c, gross, cut, cogs, dep, r = record key } }
-- A sale gives the deposit back (Forever's mail: amount = sale + deposit - cut); expiring or cancelling loses it.

function Engine:epoch(now)
  return (self.env.clock and self.env.clock()) or now or self.now or 0
end

function Engine:newRecord(r)
  self.book.seq = self.book.seq + 1
  r.rk = "r" .. self.book.seq
  self.book.auctions[r.rk] = r
  return r
end

-- q units of a record become a record of their own (part of a stack sold, or the game split a post)
function Engine:split(r, q)
  local part = {}
  for k, v in pairs(r) do part[k] = v end
  part.q, part.c, part.d = q, floor(r.c * q / r.q), floor((r.d or 0) * q / r.q)
  r.q, r.c, r.d = r.q - q, r.c - part.c, (r.d or 0) - part.d
  return self:newRecord(part)
end

function Engine:record(h)
  h.t = h.t or self:epoch()
  local list = self.book.history
  list[#list + 1] = h
  if #list > 5000 then table.remove(list, 1) end
  return h
end

-- units of an item you hold or have listed through Flippy
function Engine:holding(itemID)
  local n = self.book.stock[itemID] and self.book.stock[itemID].q or 0
  for _, r in pairs(self.book.auctions) do if OPEN[r.st] and r.id == itemID then n = n + r.q end end
  return n
end

-- itemID -> what is up, or gone from the list but not yet accounted for, summed (for pricing and the Sell tab);
-- `house`: only auctions on that house ("faction" or "blackwater")
function Engine:listed(house)
  local out = {}
  for _, r in pairs(self.book.auctions) do
    if OPEN[r.st] and (not house or (r.h or "faction") == house) then
      local l = out[r.id] or { q = 0, c = 0, d = 0, n = r.n, s = r.s, w = r.w, k = r.k, key = r.key }
      l.q, l.c, l.d = l.q + r.q, l.c + r.c, l.d + (r.d or 0)
      if r.st == "up" and (not l.p or r.p < l.p) then l.p = r.p end
      out[r.id] = l
    end
  end
  return out
end

function Engine:markSold(r, now, src)
  if r.st == "sold" then return end
  local t = self:epoch(now)
  r.st, r.soldAt, r.src = "sold", t, src
  r.gross = r.gross or r.p * r.q
  r.cut = r.cut or floor(r.gross * self.opts.cut)
  self:record({ e = "sale", id = r.id, q = r.q, gross = r.gross, cut = r.cut, cogs = r.c, r = r.rk, t = t })
  self.env.log({ e = "sold", id = r.id, q = r.q, p = r.p, c = r.c, dep = 0, a = r.a, src = src })
end

function Engine:settle(r, gross, cut)                          -- the sale's mail: the exact figures
  r.gross, r.cut, r.settled = gross or r.gross, cut or r.cut, true
  local h = self.book.history
  for i = #h, 1, -1 do
    if h[i].e == "sale" and h[i].r == r.rk then h[i].gross, h[i].cut = r.gross, r.cut break end
  end
end

function Engine:unsell(r)
  r.st, r.soldAt, r.src, r.gross, r.cut = "up", nil, nil, nil, nil
  local h = self.book.history
  for i = #h, 1, -1 do
    if h[i].e == "sale" and h[i].r == r.rk then table.remove(h, i) break end
  end
end

-- expired or cancelled: the goods come back by mail into the book; the deposit (and any fee) is lost
function Engine:endLost(r, now, why, fee)
  if not OPEN[r.st] then return end
  local t = self:epoch(now)
  r.st, r.endedAt = why, t
  local s = self.book.stock[r.id] or { q = 0, c = 0 }
  s.q, s.c = s.q + r.q, s.c + r.c
  s.w, s.s, s.n, s.k, s.key = r.w, r.s, r.n, r.k, r.key
  s.at = t
  self.book.stock[r.id] = s
  self:record({ e = "loss", id = r.id, q = r.q, dep = (r.d or 0) + (fee or 0), why = why, r = r.rk, t = t })
end

-- the record a mail or a chat line is about: same item (by itemID or name), open (or sold without its figures), closest fit first
function Engine:findFor(name, count, gross, kind, itemID)
  local best, score
  for _, r in pairs(self.book.auctions) do
    local open = OPEN[r.st] or (kind ~= "expired" and kind ~= "cancelled" and r.st == "sold" and not r.settled)
    local match = (itemID and r.id == itemID) or (name and r.n == name)
    if open and match then
      local sc = (itemID and r.id == itemID) and 2 or 0
      if count and r.q == count then sc = sc + 2 end
      if gross and r.p * (count or r.q) == gross then sc = sc + 2 end
      if r.st ~= "sold" then sc = sc + 1 end
      if not score or sc > score or (sc == score and (r.at or 0) < (best.at or 0)) then best, score = r, sc end
    end
  end
  return best
end

-- the mailbox, read by UI.lua: { kind = "sold" | "pending" | "expired" | "cancelled" | "won" | "outbid", name, gross, cut, count,
-- itemID, base, sent (minute), nth }. Each mail counts once (remembered for 32 days, its minute give or take two).
function Engine:onMail(mails, now)
  local seen, t = self.book.mailSeen, self:epoch(now)
  for k, at in pairs(seen) do if t - at > 32 * 86400 then seen[k] = nil end end
  self:pruneBids(t)
  local done = 0
  for _, m in ipairs(mails) do
    local key = m.base .. "|" .. m.sent .. "#" .. m.nth
    local old = false
    for d = -2, 2 do if seen[m.base .. "|" .. (m.sent + d) .. "#" .. m.nth] then old = true end end
    if not old then
      if m.kind == "won" or m.kind == "outbid" then
        -- settle ONLY against tracked open bids in book.bids (never double-books regular buyouts!)
        local bestAid, bestB, bestSc
        for aid, b in pairs(self.book.bids or {}) do
          local matchID = m.itemID and b.id == m.itemID
          local matchName = m.name and b.n == m.name
          if matchID or matchName then
            local sc = (matchID and 2 or 0) + ((m.gross and m.gross == b.c) and 2 or 0)
            if not bestSc or sc > bestSc or (sc == bestSc and (b.at or 0) < (bestB.at or 0)) then
              bestAid, bestB, bestSc = aid, b, sc
            end
          end
        end
        if bestAid and bestB then
          seen[key] = t
          self.book.bids[bestAid] = nil
          done = done + 1
          if m.kind == "won" then
            local paid = (m.gross and m.gross > 0) and m.gross or bestB.c
            local s = self.book.stock[bestB.id] or { q = 0, c = 0 }
            s.q, s.c = s.q + (bestB.q or 1), s.c + paid
            s.w, s.s, s.n, s.k = bestB.w, bestB.s, bestB.n, 0
            s.key = bestB.key or s.key or { itemID = bestB.id, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 }
            s.at = t
            self.book.stock[bestB.id] = s
            self.bought = (self.bought or 0) + 1
            self:record({ e = "buy", id = bestB.id, q = bestB.q or 1, c = paid, bid = 1, t = t })
            self.env.log({ e = "bid_won", id = bestB.id, c = paid, w = bestB.w, a = bestAid })
          else
            self.env.log({ e = "bid_outbid", id = bestB.id, c = bestB.c, a = bestAid })
          end
        end
      else
        local r = self:findFor(m.name, m.count, m.gross, m.kind, m.itemID)
        if r then
          seen[key] = t                                          -- counted once; a mail no record matches stays open for one that may
          done = done + 1
          if m.kind == "sold" or m.kind == "pending" then
            if m.count and m.count < r.q and r.st ~= "sold" then r = self:split(r, m.count) end
            self:markSold(r, now, "mail")
            if m.gross then self:settle(r, m.gross, m.cut) end
          elseif m.kind == "expired" or m.kind == "cancelled" then
            if m.count and m.count < r.q then r = self:split(r, m.count) end
            self:endLost(r, now, m.kind)
            self.env.log({ e = m.kind == "expired" and "expired" or "cancelled", id = r.id, q = r.q, p = r.p, dep = r.d or 0 })
          end
        end
      end
    end
  end
  return done
end

-- you say an auction that left the game's list came back to you (cancelled or expired where Flippy could not see)
function Engine:returned(r, now)
  if not r or not OPEN[r.st] then return false, "that auction is already accounted for" end
  self:endLost(r, now, "cancelled")
  self.env.log({ e = "cancelled", id = r.id, q = r.q, p = r.p, dep = r.d or 0, hand = 1 })
  return true, string.format("%d x %s is back in the book; it is priced on the Sell tab in the next round", r.q, r.n or ("item " .. r.id))
end

-- "A buyer has been found for your auction of X." / "Your auction of X has expired."
function Engine:onChat(kind, name, now)
  local r = self:findFor(name, nil, nil, kind)
  if not r or not OPEN[r.st] then return end
  if kind == "sold" then self:markSold(r, now, "chat")
  else
    self:endLost(r, now, "expired")
    self.env.log({ e = "expired", id = r.id, q = r.q, p = r.p, dep = r.d or 0 })
  end
end

-- totals from the history since `from` (seconds since 1970; nil = all time), and per item
function Engine:ledger(from)
  local tot = { bq = 0, bc = 0, sq = 0, gross = 0, cut = 0, cogs = 0, dep = 0, sales = 0, expired = 0 }
  local items = {}
  local function item(id)
    local x = items[id]
    if not x then x = { id = id, bq = 0, bc = 0, sq = 0, gross = 0, cut = 0, cogs = 0, dep = 0 } items[id] = x end
    return x
  end
  for _, h in ipairs(self.book.history) do
    if not from or (h.t or 0) >= from then
      local x = item(h.id)
      for _, y in ipairs({ tot, x }) do
        if h.e == "buy" then y.bq, y.bc = y.bq + (h.q or 0), y.bc + (h.c or 0)
        elseif h.e == "sale" then
          y.sq, y.gross, y.cut, y.cogs = y.sq + (h.q or 0), y.gross + (h.gross or 0), y.cut + (h.cut or 0), y.cogs + (h.cogs or 0)
        elseif h.e == "loss" then y.dep = y.dep + (h.dep or 0) end
      end
      if h.e == "sale" then tot.sales = tot.sales + 1 elseif h.e == "loss" and h.why == "expired" then tot.expired = tot.expired + 1 end
    end
  end
  for _, y in pairs(items) do y.profit = y.gross - y.cut - y.cogs - y.dep end
  tot.profit = tot.gross - tot.cut - tot.cogs - tot.dep
  -- now: what is held and what is listed, at cost
  tot.hq, tot.hc, tot.lq, tot.lc, tot.ask = 0, 0, 0, 0, 0
  for id, s in pairs(self.book.stock) do
    tot.hq, tot.hc = tot.hq + s.q, tot.hc + s.c
    local x = item(id) x.hq = (x.hq or 0) + s.q
  end
  local timeToSell, n = 0, 0
  for _, r in pairs(self.book.auctions) do
    if OPEN[r.st] then
      tot.lq, tot.lc, tot.ask = tot.lq + r.q, tot.lc + r.c, tot.ask + floor(r.p * r.q * (1 - self.opts.cut))
      local x = item(r.id) x.lq = (x.lq or 0) + r.q
    elseif r.st == "sold" and r.soldAt and r.at and (not from or r.soldAt >= from) then
      timeToSell, n = timeToSell + (r.soldAt - r.at), n + 1
    end
  end
  tot.avgSell = n > 0 and timeToSell / n or nil
  -- sold, the money not yet in the mail: the sale less the cut, plus the deposit that comes back with it
  tot.coming, tot.comingN, tot.mailed, tot.mailedN = 0, 0, 0, 0
  local t = self:epoch()
  for _, r in pairs(self.book.auctions) do
    if r.st == "sold" and not r.settled then
      local g = (r.gross or 0) - (r.cut or 0) + (r.d or 0)
      if r.payAt and r.payAt <= t then tot.mailed, tot.mailedN = tot.mailed + g, tot.mailedN + 1
      else tot.coming, tot.comingN = tot.coming + g, tot.comingN + 1 end
    end
  end
  return tot, items
end

-- realized gold/hour & gold/day across the current session, rolling windows (1h/6h/24h) and all time.
-- Rolling windows clamp elapsed time to the character's actual tracked history span so fresh characters
-- do not artificially under-report 6h/24h rates before 6h/24h have elapsed.
function Engine:gph(now, sessionFrom)
  now = now or self:epoch()
  local allTot = self:ledger(nil)
  local t1, t6, t24 = now - 3600, now - 21600, now - 86400
  local firstAt
  local acc = {
    session = sessionFrom and { profit = 0, sales = 0, units = 0, from = sessionFrom } or nil,
    h1  = { profit = 0, sales = 0, units = 0, from = t1,  maxSpan = 3600 },
    h6  = { profit = 0, sales = 0, units = 0, from = t6,  maxSpan = 21600 },
    h24 = { profit = 0, sales = 0, units = 0, from = t24, maxSpan = 86400 },
  }
  for _, h in ipairs(self.book.history) do
    local t = h.t or 0
    if h.t and (not firstAt or h.t < firstAt) then firstAt = h.t end
    local delta, isSale, qty = 0, false, 0
    if h.e == "sale" then
      delta, isSale, qty = (h.gross or 0) - (h.cut or 0) - (h.cogs or 0), true, (h.q or 0)
    elseif h.e == "loss" then
      delta = -(h.dep or 0)
    end
    if delta ~= 0 or isSale then
      for _, b in pairs(acc) do
        if t >= b.from then
          b.profit = b.profit + delta
          if isSale then b.sales, b.units = b.sales + 1, b.units + qty end
        end
      end
    end
  end
  local trackedFrom = firstAt
  if sessionFrom and (not trackedFrom or sessionFrom < trackedFrom) then trackedFrom = sessionFrom end

  local function finish(profit, sales, units, from, maxSpan, tot)
    local start = from or trackedFrom or now
    if maxSpan and trackedFrom and trackedFrom > start then start = trackedFrom end
    local elapsed = max(0, now - start)
    if maxSpan and elapsed > maxSpan then elapsed = maxSpan end
    local perHour = elapsed >= 60 and floor(profit * 3600 / elapsed + 0.5) or nil
    local perDay = perHour and (perHour * 24) or nil
    return {
      profit = profit,
      sales = sales,
      units = units,
      elapsed = elapsed,
      perHour = perHour,
      perDay = perDay,
      tot = tot,
    }
  end

  return {
    now = now,
    firstAt = firstAt,
    session = acc.session and finish(acc.session.profit, acc.session.sales, acc.session.units, sessionFrom, nil, nil) or nil,
    h1  = finish(acc.h1.profit,  acc.h1.sales,  acc.h1.units,  t1,  3600,  nil),
    h6  = finish(acc.h6.profit,  acc.h6.sales,  acc.h6.units,  t6,  21600, nil),
    h24 = finish(acc.h24.profit, acc.h24.sales, acc.h24.units, t24, 86400, nil),
    all = finish(allTot.profit,  allTot.sales,  allTot.sq,     nil, nil,   allTot),
  }
end

-- what is waiting to be sold, as gold after the cut: your auctions up (at their price), what you hold for the
-- auction house (at the Sell tab's price, else its worth) and what you bought for a vendor (at what it pays)
-- -> total, listed, held, for vendors
function Engine:toSell()
  local cut, listed, held, vend = self.opts.cut, 0, 0, 0
  for _, r in pairs(self.book.auctions) do
    if r.st == "up" and (r.h or "faction") == "faction" then listed = listed + floor(r.p * r.q * (1 - cut)) end
  end
  for id, s in pairs(self.book.stock) do
    local offer = self.offers[id]
    local each = (offer and offer.price) or (self.data[id] and min(s.w or 0, self:worthOf(id))) or (s.w or 0)
    held = held + floor(each * (s.q or 0) * (1 - cut))
  end
  for _, v in pairs(self.book.vend) do vend = vend + (v.q or 0) * (v.pays or 0) end
  for _, s in pairs(self.book.de or {}) do held = held + floor((s.w or 0) * (s.q or 0) * (1 - cut)) end
  return listed + held + vend, listed, held, vend
end

-- sales whose money has just reached the mailbox (by the game's own time), each told once: -> copper, sales
function Engine:moneyArrived(t)
  local g, n = 0, 0
  for _, r in pairs(self.book.auctions) do
    if r.st == "sold" and not r.settled and r.payAt and r.payAt <= t and not r.payNoted then
      r.payNoted = true
      g, n = g + (r.gross or 0) - (r.cut or 0) + (r.d or 0), n + 1
    end
  end
  return g, n
end

function Engine:auctions()                                    -- open ones first, newest first
  local list = {}
  for _, r in pairs(self.book.auctions) do list[#list + 1] = r end
  table.sort(list, function(a, b)
    local oa, ob = OPEN[a.st] and 1 or 0, OPEN[b.st] and 1 or 0
    if oa ~= ob then return oa > ob end
    return (a.at or 0) > (b.at or 0)
  end)
  return list
end

-- the book as earlier versions kept it (one total per item, listings dropped by the 0.3.x bug) becomes records
function Engine:migrate()
  local book = self.book
  if book.listed then
    for id, l in pairs(book.listed) do
      if (l.q or 0) > 0 then
        self:newRecord({ id = id, n = l.n, q = l.q, p = l.p or 0, c = l.c or 0, d = l.d or 0, at = self:epoch() - 3600,
                         dur = 24, k = l.k, key = l.key, w = l.w, s = l.s, st = "up" })
      end
    end
    book.listed = nil
  end
  book.sold = nil
  for _, r in pairs(book.auctions) do if r.a == 0 then r.a = nil end end   -- 0 is no number
end

-- a sale an earlier version saw (from the log), as a record for the Listed tab; the history already has it
function Engine:recoverSale(e, data)
  for _, r in pairs(self.book.auctions) do
    if r.st == "sold" and r.id == e.id and math.abs((r.soldAt or 0) - (e.t or 0)) < 5 then return end
    if e.a and e.a ~= 0 and r.a == e.a and r.st == "sold" then return end
  end
  local d = data[e.id] or {}
  local gross = (e.p or 0) * (e.q or 1)
  self:newRecord({ a = (e.a ~= 0) and e.a or nil, id = e.id, n = d[5] or ("item " .. e.id), q = e.q or 1, p = e.p or 0,
                   c = e.c or 0, d = 0, at = e.t, dur = 24, k = d[6] or 0, st = "sold", soldAt = e.t, src = "log",
                   gross = gross, cut = math.floor(gross * self.opts.cut) })
end

-- a post the old version forgot (from the log): an open record, settled later by the game's list or the mail
function Engine:recover(e, data)
  if e.a == 0 then e.a = nil end
  for _, r in pairs(self.book.auctions) do
    if e.a and r.a == e.a then return end
    if r.id == e.id and r.p == e.p and math.abs((r.at or 0) - (e.t or 0)) < 5 then return end   -- the same post
  end
  local d = data[e.id] or {}
  self:newRecord({ a = e.a, id = e.id, n = d[5] or ("item " .. e.id), q = e.q or 1, p = e.p or 0, c = e.c or 0,
                   d = e.dep or 0, at = e.t or self:epoch(), dur = 24, k = d[6] or 0, w = d[2], s = d[4],
                   key = { itemID = e.id, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 }, st = "ended" })
end

-- ---------------------------------------------------------------- vendor goods

-- what vendors sell that resells here for more, by the live prices of the last sweep, best gold a day first.
-- `merchant`: [id] = { p = price of one, avail } when a vendor window is open: only its goods, at its prices.
-- another saved book that posted one of the auctions on your list is this character's too: its name changed
-- (2026-11-21: a new, empty book was opened and the old one kept everything until then). Auction numbers belong
-- to the character who posted them, so this cannot take another character's book. It is copied aside first
-- (FlippyDB.bookBackup), then merged into this one: history, goods, records (numbered anew), vendor buys, mail seen.
function Engine:adoptBooks(byA)
  local books, who = self.env.books, self.env.who
  if not books or not who then return end
  for key, other in pairs(books) do
    if key ~= who and other ~= self.book and type(other.auctions) == "table" then
      local mine = false
      for _, r in pairs(other.auctions) do if r.a and byA[r.a] then mine = true break end end
      if mine then
        if self.env.backup then self.env.backup(key, Engine.copy(other)) end
        self:merge(other)
        books[key] = nil
        self.env.log({ e = "merged", from = key })
        self.merged = (self.merged or 0) + 1
      end
    end
  end
end

function Engine.copy(t)
  if type(t) ~= "table" then return t end
  local o = {}
  for k, v in pairs(t) do o[k] = Engine.copy(v) end
  return o
end

function Engine:merge(other)
  local b = self.book
  local have, rename = {}, {}
  for _, r in pairs(b.auctions) do if r.a then have[r.a] = true end end
  for _, r in pairs(other.auctions or {}) do
    if not (r.a and have[r.a]) then                            -- an auction both books know stays once, as this one has it
      b.seq = (b.seq or 0) + 1
      local rk = "r" .. b.seq
      if r.rk then rename[r.rk] = rk end
      r.rk = rk
      b.auctions[rk] = r
    end
  end
  for _, h in ipairs(other.history or {}) do
    if h.r then h.r = rename[h.r] or h.r end
    b.history[#b.history + 1] = h
  end
  table.sort(b.history, function(x, y) return (x.t or 0) < (y.t or 0) end)
  for id, st in pairs(other.stock or {}) do
    local m = b.stock[id]
    if m then m.q, m.c = (m.q or 0) + (st.q or 0), (m.c or 0) + (st.c or 0) else b.stock[id] = st end
  end
  for id, v in pairs(other.vend or {}) do if not b.vend[id] then b.vend[id] = v end end
  for k, v in pairs(other.mailSeen or {}) do if b.mailSeen[k] == nil then b.mailSeen[k] = v end end
  for _, k in ipairs({ "recovered", "recovered2", "vendFromLog", "noVendorFixed" }) do b[k] = b[k] or other[k] end
end

-- once per character (0.7.3): goods vendors refuse (`env.novendor`) bought as vendor buys. The vendor sale counted
-- when they were bought never happened: it comes out of the ledger, and the units Flippy still believed you
-- held go into the book at what they cost, for the Sell tab (the auction house is their only buyer).
-- -> { { itemID, name, q = units bought, c = what they cost, held = units put back in the book } }
function Engine:fixNoVendor()
  local nv, book = self.env.novendor, self.book
  if not nv or book.noVendorFixed then return {} end
  book.noVendorFixed = true
  local h, moved = book.history, {}
  for i = #h, 1, -1 do
    local e = h[i]
    if e.e == "sale" and e.vend == 1 and nv[e.id] then
      local m = moved[e.id] or { q = 0, c = 0 }
      m.q, m.c = m.q + (e.q or 0), m.c + (e.cogs or 0)
      moved[e.id] = m
      table.remove(h, i)
    end
  end
  local out = {}
  for id, m in pairs(moved) do
    local v, d = book.vend[id], self.data[id] or {}
    book.vend[id] = nil
    local q = v and min(v.q or 0, m.q) or 0
    local name = (v and v.n) or d[5] or (self.env.itemName and self.env.itemName(id)) or ("item " .. id)
    if q > 0 then
      local s = book.stock[id] or { q = 0, c = 0 }
      s.q, s.c = s.q + q, s.c + floor(m.c * q / max(m.q, 1))
      s.n, s.w, s.s = s.n or name, s.w or d[2] or floor(m.c / max(m.q, 1)), s.s or d[4] or 0
      s.k = s.k or ((d[6] == 1) and 1 or 0)
      s.key = s.key or { itemID = id, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 }
      book.stock[id] = s
    end
    self.env.log({ e = "novendor", id = id, q = m.q, c = m.c, held = q })
    out[#out + 1] = { itemID = id, name = name, q = m.q, c = m.c, held = q }
  end
  return out
end

-- ---------------------------------------------------------------- the Watch tab: what the deal search looks at

-- in the deal search: your own switch when you set one, else the table's (slower sellers start switched off)
function Engine:watched(id)
  local d = self.data[id]
  if not d then return false end
  local p = self.pick[id]
  if p ~= nil then return p end
  return d[7] ~= 1
end

-- your switch; a choice equal to the table's is forgotten, so a new table's choice applies again
function Engine:setWatched(id, on)
  local d = self.data[id]
  if not d then return end
  if on == (d[7] ~= 1) then self.pick[id] = nil else self.pick[id] = on and true or false end
  self.watchVersion = self.watchVersion + 1
end

-- what a close look found: deal, poor (a deal beyond your purse), thin, fell, enough, small, empty
function Engine:verdict(id, r, now)
  self:tally(r)
  local w = self.watch[id]
  if not w then w = {} self.watch[id] = w end
  w.v, w.vt = r, self:epoch(now)
  local c = self.reading                                       -- the listing the sweep saw, for "unchanged"
  if c and c.itemID == id then w.vp, w.vq = c.minPrice, c.q else w.vp, w.vq = nil, nil end
end

-- after a whole sweep of your house: every item's cheapest listing and units listed. Units that left the house
-- since the sweep before (at most 10 min earlier) are added up as "gone": sold, cancelled or expired, with new
-- listings hiding some; units you bought are left out. NOT sales: the Watch tab shows it beside the region's.
function Engine:recordWatch(t)
  local prev = self.lastSweepAt
  local dt = prev and (t - prev)
  local pair = dt and dt > 0 and dt <= 600
  local mine = self.mineBought
  for id in pairs(self.data) do
    local x = self.wseen[id]
    local q = x and x.q or 0
    local w = self.watch[id]
    if not w then w = {} self.watch[id] = w end
    if pair and w.t == prev then
      local drop = (w.q or 0) - q - (mine[id] or 0)
      if drop > 0 then w.g = (w.g or 0) + drop end
      w.s = (w.s or 0) + dt
    end
    w.p, w.q, w.t = x and x.p, q, t
  end
  self.mineBought, self.lastSweepAt = {}, t
  self:recordLevels(t)
  self.watchVersion = self.watchVersion + 1
end

-- your sweeps' level of each item: every sweep's cheapest listing (not yours) goes into the hour's list; an hour
-- with enough sweeps is kept as its median (w.h = { hour, price, hour, price, ... }, the last `levelHours`), and
-- the level is the median of those hours and the hour under way. A deal that lives a few minutes moves a median
-- of an hour's sweeps hardly at all; a price that stays down for an hour or more does.
function Engine:recordLevels(t)
  local o = self.opts
  local hour = floor(t / 3600)
  local turned = self.hourAt ~= hour
  if turned then                                               -- the hour turned: keep each item's median, drop old hours
    for id, v in pairs(self.hour) do
      local w = self.watch[id]
      if w and self.hourAt and #v >= o.levelHourMin then
        w.h = w.h or {}
        w.h[#w.h + 1], w.h[#w.h + 2] = self.hourAt, median(v)
      end
    end
    for _, w in pairs(self.watch) do
      if w.h then
        local keep = {}
        for i = 1, #w.h - 1, 2 do
          if w.h[i] > hour - o.levelHours then keep[#keep + 1], keep[#keep + 2] = w.h[i], w.h[i + 1] end
        end
        w.h = (#keep > 0) and keep or nil
      end
    end
    self.hour, self.hourMed, self.hourAt = {}, {}, hour
  end
  self.hourMed = self.hourMed or {}
  for id in pairs(self.data) do
    local x = self.wseen[id]
    local changed = turned
    if x and x.po then
      local v = self.hour[id] or {}
      v[#v + 1] = x.po
      self.hour[id] = v
      if #v >= o.levelHourMin and (#v - o.levelHourMin) % 5 == 0 then   -- the hour under way, every fifth sweep
        self.hourMed[id], changed = median(v), true
      end
    end
    local w = changed and self.watch[id]
    if w then
      local vals = {}
      if w.h then for i = 2, #w.h, 2 do vals[#vals + 1] = w.h[i] end end
      if self.hourMed[id] then vals[#vals + 1] = self.hourMed[id] end
      w.lv = (#vals >= 2) and median(vals) or nil
      w.ln = #vals
    end
  end
end

-- the table's items with what the sweeps saw; show = "on" (in the deal search), "off" or "all"
function Engine:watchList(t, show)
  local list = {}
  for id, d in pairs(self.data) do
    local on = self:watched(id)
    if show == "all" or (show == "off") == not on then
      local w = self.watch[id] or {}
      local buy, worth = self:maxBuyOf(id), self:worthOf(id)
      local gap = w.p and (w.p / max(buy, 1) - 1) or nil
      list[#list + 1] = { id = id, name = d[5], buy = buy, worth = worth, tableWorth = d[2], level = w.lv, levelHours = w.ln,
        lowered = worth < d[2], rate = d[3], sold = d[4], on = on, margin = floor(self:itemMargin(id) * 100 + 0.5),
        default = d[7] ~= 1, picked = self.pick[id] ~= nil,
        cheapest = w.p, listed = w.t and w.q or nil, at = w.t, gap = gap,
        gone = (w.s or 0) >= 1800 and (w.g or 0) * 86400 / w.s or nil, goneUnits = w.g or 0, watchedFor = w.s or 0,
        look = w.v, lookAt = w.vt }
    end
  end
  return list
end

function Engine:vendorDeals(t, merchant)
  local o, list = self.opts, {}
  for id, v in pairs(self.vendors) do
    local m = merchant and merchant[id]
    if (not merchant or m) and self.vendorLive[id] then
      local vp = self.vendorPrices[id]
      local buy = (m and m.p) or (vp and vp.p) or v[1]
      local seen = self.seen[id]
      local live = self.vendorLive[id]
      local worth, sold, rate = live and live[1] or 0, live and live[3] or 0, live and live[2] or 0
      local resale, how
      if seen and seen.p then resale, how = min(worth, seen.p - 1), "live"     -- just under the cheapest, never over worth
      elseif seen then resale, how = worth, "none listed"
      else resale, how = worth, "not scanned yet" end
      local profit = floor(resale * (1 - o.cut)) - buy
      if profit >= max(o.minProfit, o.minMargin * buy) then
        local share = sold * o.vendorShare
        local where = v[6]
        if vp and vp.npc then where = vp.npc .. ((vp.zone and vp.zone ~= "") and (" (" .. vp.zone .. ")") or "") end
        list[#list + 1] = { id = id, name = v[5], where = where, buy = buy, resale = resale, profit = profit, how = how,
          listed = seen and seen.q, sold = sold, rate = rate, daily = floor(profit * share),
          limited = (vp and vp.lim ~= nil) and (vp.lim == 1) or (v[7] == 1),   -- what you saw at the vendor wins
          stock = (m and m.avail and m.avail >= 0 and m.avail) or (vp and vp.stock), stockAt = vp and vp.t, stockSeen = vp and vp.lim ~= nil,
          confirmed = v[8] == 1 or (vp ~= nil),                -- seen selling it in Forever (ForeverDB's scans, or your own visit)
          resold = v[9] == 1,                                  -- only vendors sell it: every one sold at auction was resold
          avail = m and m.avail, age = seen and (t - seen.t), suggest = max(1, floor(share * 2 + 0.5)),
          cheapest = seen and seen.p, worth = worth }
        local d = list[#list]
        if d.stock and d.stock < d.suggest then d.suggest = d.stock end               -- never more than is there
      end
    end
  end
  table.sort(list, function(a, b) if a.daily ~= b.daily then return a.daily > b.daily end return a.id < b.id end)
  return list
end

-- goods bought to sell to a vendor and not sold yet: in the mail, or in your bags. Once they have been in your
-- bags and are gone from them, they were sold (or used): forgotten.
function Engine:vendorHeld()
  local list = {}
  for id, v in pairs(self.book.vend) do
    local _, n = self.env.bag(id)
    n = n or 0
    if n > 0 then v.inBags = true end
    if (v.inBags or v.fromLog) and n == 0 then
      self.book.vend[id] = nil
    else
      list[#list + 1] = { itemID = id, name = v.n or ("item " .. id), qty = n > 0 and min(v.q, n) or v.q, pays = v.pays,
                          inBags = n > 0, inMail = v.inMail }
    end
  end
  table.sort(list, function(a, b) return a.itemID < b.itemID end)
  return list
end

-- the mailbox is open and fully listed: `have` = [itemID] = units attached to your mail. A vendor buy neither in
-- your bags nor in the mail was taken out and sold (or used) where Flippy did not see it: forgotten. One
-- bought in the last minute is kept (its mail may not be listed yet).
function Engine:mailItems(have, t)
  if not have then return end
  for id, v in pairs(self.book.vend) do
    local _, n = self.env.bag(id)
    if (n or 0) == 0 then
      if have[id] then v.inMail = true
      elseif not v.at or t - v.at > 60 then self.book.vend[id] = nil end
    end
  end
end

function Engine:waiting()                                      -- bought, not in your bags yet: it is in the mail
  local list = {}
  for id, s in pairs(self.book.stock) do
    local _, have = self.env.bag(id)
    if (have or 0) < s.q then list[#list + 1] = { itemID = id, name = s.n, qty = s.q - (have or 0) } end
  end
  for id, s in pairs(self.book.de or {}) do
    local _, have = self.env.bag(id)
    if (have or 0) < (s.q or 0) then list[#list + 1] = { itemID = id, name = s.n, qty = (s.q or 0) - (have or 0), de = true } end
  end
  return list
end

-- in your bags, in the book, and not priced yet: pricing comes after each full sweep of the house (a search of
-- yours in the game's Buy tab drops the sweep under way and holds the next for half a minute)
function Engine:unpriced()
  local list = {}
  if self.house == "blackwater" then return list end
  for id, s in pairs(self.book.stock) do
    local _, have = self.env.bag(id)
    if s.q > 0 and (have or 0) > 0 and not self.offers[id] then
      list[#list + 1] = { itemID = id, name = s.n or ("item " .. id), qty = min(s.q, have), cost = s.c / s.q }
    end
  end
  table.sort(list, function(a, b) return a.itemID < b.itemID end)
  return list
end

function Engine:sales()                                        -- what can be posted now, best first; held ones last
  local list = {}
  for _, offer in pairs(self.offers) do list[#list + 1] = offer end
  table.sort(list, function(a, b)
    if (a.hold or false) ~= (b.hold or false) then return not a.hold end
    if a.gain ~= b.gain then return a.gain > b.gain end
    return a.itemID < b.itemID
  end)
  return list
end


-- ---------------------------------------------------------------- posting and cancelling: only from your click or key press

-- `atLoss`: you chose to post a held item under the cheapest listing, knowing it gives back less than it cost.
-- When the game wants a post confirmed, the next call (your next press) confirms it.
function Engine:busyWhy()
  if self.purchase then return "a purchase is still open; wait for it" end
  if self.posting then return self.posting.confirm and "a post waits for your confirmation: press Post again" or "a post is still open; wait for it" end
  if self.cancelling then return "a cancel is still open; wait for it" end
end

-- your press goes ahead of the scan: the scan sends nothing for a moment, so the game is free for it
function Engine:yield(now)
  self.yieldUntil = now + 3
end

-- the price is worked out again at once, ahead of the rest of the round
function Engine:reprice(itemID, now)
  if self.state == "sweep" then return end   -- finishSweep -> queueBook prices all held stock once the sweep completes
  local r = self.book.stock[itemID] or self:listed()[itemID]
  if not r or not r.key then return end
  for _, c in ipairs(self.queue) do if c.sell and c.itemID == itemID then return end end
  table.insert(self.queue, 1, { sell = true, itemID = itemID, itemKey = r.key, pooled = r.k == 1 })
  if self.state == "wait" or self.state == "idle" then
    if self.running then self:nextSearch(now) end
  end
end

-- -> true, or false and why not (said in chat, so a press is never silent)
function Engine:post(offer, now, atLoss)
  local api, o, p = self.api, self.opts, self.posting
  if p then
    if not p.confirm then return false, "a post is still open; wait for it" end
    if offer and offer ~= p.offer then return false, "a post of something else waits for your confirmation: press Post on it" end
    p.confirm, p.startedAt = false, now
    self:yield(now)
    if p.offer.pooled then api.ConfirmPostCommodity(p.loc, o.duration, p.qty, p.price)
    else api.ConfirmPostItem(p.loc, o.duration, p.qty, nil, p.price) end
    return true
  end
  if self:busy() then return false, self:busyWhy() end
  if not offer then return false, "nothing to post" end
  if self.offers[offer.itemID] ~= offer then return false, "its price was just worked out again; press again" end
  if offer.hold and not atLoss then
    return false, offer.name .. " is held: the market is under your cost. Its Loss button posts it anyway."
  end
  if now - offer.at > o.offerAge then
    self:reprice(offer.itemID, now)
    return false, offer.name .. ": the price is old; it is worked out again now. Press again in a moment."
  end
  local loc, have = self.env.bag(offer.itemID)
  if not loc then return false, offer.name .. " is not in your bags" end
  if (have or 0) < offer.qty then
    return false, string.format("%s: only %d of %d in your bags", offer.name, have or 0, offer.qty)
  end
  self:yield(now)
  local price = offer.hold and offer.cutPrice or offer.price
  p = { offer = offer, loc = loc, qty = offer.qty, price = price, startedAt = now, had = have }
  self.posting, self.state, self.pending = p, "post", nil
  local needsConfirmation
  if offer.pooled then needsConfirmation = api.PostCommodity(loc, o.duration, p.qty, price)
  else needsConfirmation = api.PostItem(loc, o.duration, p.qty, nil, price) end
  if needsConfirmation then p.confirm = true end
  return true, needsConfirmation and "the game asks you to confirm this post: press Post again" or nil
end

function Engine:endPost(result, now, detail)
  local p = self.posting
  if not p then return end
  self.posting = nil
  local offer, id, book = p.offer, p.offer.itemID, self.book
  self.offers[id] = nil
  local cost = floor(offer.cost * p.qty)
  local posted = result == "posted"
  if posted then
    local s = book.stock[id] or {}
    local r = self:newRecord({ a = (detail ~= 0) and detail or nil, id = id, n = s.n or offer.name, q = p.qty, p = p.price, c = cost,
                               d = offer.deposit, at = self:epoch(now), dur = HOURS[self.opts.duration] or 24,
                               k = s.k, key = s.key, w = s.w, s = s.s, st = "up", h = self.house })
    r.seenAt = r.at
    if book.stock[id] then
      s.q, s.c = s.q - p.qty, max(0, s.c - cost)
      if s.q <= 0 then book.stock[id] = nil end
    end
  end
  self.env.log({ e = result, id = id, q = p.qty, p = p.price, c = cost, dep = offer.deposit,
                 a = posted and detail or nil, why = not posted and detail or nil })
  -- single items go up one auction at a time: while more of them are in your bags, the next is offered at once,
  -- at the price just posted (the same look; your own auction is no rival), instead of a round later
  if posted and not offer.pooled and book.stock[id] and book.stock[id].q > 0 then
    local _, have = self.env.bag(id)
    if (have or 0) > 0 then
      local nx = {}
      for k, v in pairs(offer) do nx[k] = v end
      nx.qty, nx.price = 1, p.price
      self.offers[id] = nx
    end
  end
  self:resume(now)
end

-- the most valuable undercut auction that is safe and profitable to cancel & relist right now
function Engine:bestCancel(t)
  local api, o = self.api, self.opts
  t = t or self:epoch()
  local minGain = max(o.minProfit or 100, 100)
  local best, bestVal
  for _, r in pairs(self.book.auctions) do
    if r.st == "up" and r.a and (r.h or "faction") == self.house then
      local isComm = (r.k == 1)
      local minAge = isComm and (o.cancelMinAge or 600) or (o.cancelMinAgeItem or 2700)
      local age = t - (r.at or t)
      local cool = (self.cancelCool and self.cancelCool[r.id]) or 0
      if age >= minAge and t >= cool then
        local x = self:relistCheck(r, t)
        -- for single-item gear with big deposits, require relisting to leave at least 2x the lost deposit
        local needGain = isComm and minGain or max(minGain, 2 * (x and x.lose or 0))
        if x and x.verdict == "relist" and x.relist >= needGain then
          if not api.CanCancelAuction or api.CanCancelAuction(r.a) then
            local val = (r.p or 0) * (r.q or 1)
            if not bestVal or val > bestVal then best, bestVal = r, val end
          end
        end
      end
    end
  end
  return best
end

-- takes back one of your auctions; the goods return by mail and go back into the book, the deposit is lost
function Engine:cancel(r, now)
  if self:busy() then return false, self:busyWhy() end
  if not r or r.st ~= "up" then return false, "that auction is not up any more" end
  if not r.a then return false, "the game has not listed that auction yet; press again after the next round" end
  local api = self.api
  if not api.CanCancelAuction(r.a) then return false, "the game does not allow cancelling that auction" end
  self:yield(now)
  self.cancelling = { r = r, fee = api.GetCancelCost(r.a) or 0, startedAt = now }
  self.state, self.pending = "cancel", nil
  api.CancelAuction(r.a)
  return true
end

function Engine:endCancel(result, now, detail)
  local x = self.cancelling
  if not x then return end
  self.cancelling = nil
  local r = x.r
  local t = self:epoch(now)
  self.cancelCool = self.cancelCool or {}
  if result == "cancelled" then
    local coolSecs = (r.k == 1) and (self.opts.cancelCooldown or 1800) or (self.opts.cancelCooldownItem or 3600)
    self.cancelCool[r.id] = t + coolSecs
    self:endLost(r, now, "cancelled", x.fee)
    self.undercut[r.id] = nil
    self.env.log({ e = "cancelled", id = r.id, q = r.q, p = r.p, dep = r.d or 0, fee = x.fee, a = r.a })
  else
    self.cancelCool[r.id] = t + (self.opts.cancelFailCooldown or 300)
    self.env.log({ e = "uncancelled", id = r.id, a = r.a, why = detail })
  end
  self:resume(now)
end

-- ---------------------------------------------------------------- events and time

local TAKEN = { AUCTION_HOUSE_THROTTLED_MESSAGE_SENT = true, AUCTION_HOUSE_THROTTLED_MESSAGE_QUEUED = true,
  AUCTION_HOUSE_NEW_RESULTS_RECEIVED = true, COMMODITY_SEARCH_RESULTS_UPDATED = true, ITEM_SEARCH_RESULTS_UPDATED = true }

function Engine:onEvent(event, a, b, now)
  self.now = now
  if TAKEN[event] then self.awaitSent = nil end                -- the game took the request
  if event == "AUCTION_HOUSE_THROTTLED_MESSAGE_SENT" then self.seesSent = true end   -- this game says when it sends
  if event == "AUCTION_HOUSE_THROTTLED_SYSTEM_READY" then
    local f = self.pending
    if f and not (self.yieldUntil and now < self.yieldUntil) then self.pending = nil f() end
  elseif event == "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED" then
    if self.state == "sweep" then self:onBrowse(self.api.GetBrowseResults(), now, true) end
  elseif event == "AUCTION_HOUSE_BROWSE_RESULTS_ADDED" then
    self:onBrowse(a or {}, now, false)
  elseif event == "AUCTION_HOUSE_BROWSE_FAILURE" then
    if self.state == "sweep" then self.state, self.nextSweepAt = "wait", now + self.opts.pause end
  elseif event == "COMMODITY_SEARCH_RESULTS_UPDATED" then
    self:onResults(a, "commodity", now)
  elseif event == "ITEM_SEARCH_RESULTS_UPDATED" then
    if a then self:onResults(a.itemID, "item", now) end
  elseif event == "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED" then
    -- the game dropped a request: send the current search again once the game is ready
    local c = self.current
    self.env.log({ e = "dropped" })
    if (self.state == "search" or self.state == "arm") and c and c.send and not c.resent then
      c.resent, self.pending = true, c.send
    end
  elseif event == "OWNED_AUCTIONS_UPDATED" then
    self:readOwned(now)
    if self.state == "search" and self.current and self.current.owned then self:nextSearch(now) end
  elseif event == "AUCTION_HOUSE_AUCTION_CREATED" then
    if self.posting and not self.posting.confirm then self:endPost("posted", now, a) end
  elseif event == "AUCTION_HOUSE_POST_ERROR" then
    if self.posting then self:endPost("unposted", now, "the game refused the post") end
  elseif event == "AUCTION_CANCELED" then
    if self.cancelling then self:endCancel("cancelled", now) end   -- its payload is not the auction's number (111 seen)
  elseif event == "COMMODITY_PRICE_UPDATED" then
    local p = self.purchase
    if p and p.deal.kind == "commodity" and not p.confirmed then
      local deal, total = p.deal, b
      local capTotal = deal.gap and min(deal.qty * deal.maxUnit, floor(deal.total * 1.03)) or (deal.qty * deal.maxUnit)
      if total <= capTotal and total <= self.env.money() then
        p.confirmed, p.quoted = true, total
        self.api.ConfirmCommoditiesPurchase(deal.itemID, deal.qty)
      else
        self.api.CancelCommoditiesPurchase()
        self:endPurchase("missed", now, "the price moved before the purchase")
      end
    end
  elseif event == "COMMODITY_PURCHASE_SUCCEEDED" then
    if self.purchase and self.purchase.deal.kind == "commodity" then self:endPurchase("bought", now) end
  elseif event == "COMMODITY_PURCHASE_FAILED" or event == "COMMODITY_PRICE_UNAVAILABLE" then
    if self.purchase and self.purchase.deal.kind == "commodity" then self:endPurchase("missed", now, event) end
  elseif event == "AUCTION_HOUSE_PURCHASE_COMPLETED" then
    if self.purchase and self.purchase.deal.kind == "item" and self.purchase.deal.auctionID == a then
      self:endPurchase("bought", now)
    end
  elseif event == "ITEM_PURCHASED" then
    if self.purchase and self.purchase.deal.kind == "item" and self.purchase.deal.itemID == a then
      self:endPurchase("bought", now)
    end
  elseif event == "BID_ADDED" then
    if self.purchase and self.purchase.deal.kind == "item" and self.purchase.deal.bid then
      self:endPurchase("bought", now)
    end
  elseif event == "AUCTION_HOUSE_SHOW_ERROR" then
    local why = "auction house error " .. tostring(a) .. (ERRORS[a] and (" (" .. ERRORS[a] .. ")") or "")
    if self.purchase then
      -- an error can come even when the purchase went through: decide a moment later, by your gold
      self.purchase.error, self.purchase.errorAt = why, now
    elseif self.posting then self:endPost("unposted", now, why)
    elseif self.cancelling then self:endCancel("uncancelled", now, why) end
  end
end

-- the game's answer to a close look: read it even when it comes late, after the scan moved on
function Engine:onResults(itemID, kind, now)
  local c = self.asked[itemID]
  if not c or c.owned then return end
  self.asked[itemID] = nil
  local isCurrent = c == self.current and (self.state == "search" or self.state == "arm")
  if isCurrent then
    self:answered(c, now, kind)
  else
    local late = now - (c.sentAt or c.startedAt)
    self.streak = 0
    self.env.log({ e = "looked", r = "late", d = late })
    self.lag = max(self.lag or 0, late)
  end
  c.pooled = kind == "commodity"
  if kind == "item" then self.context = { itemID = itemID, at = now } end
  local found
  if c.arm then
    if c.arm.de then self:readDE(c.itemKey, c, now)
    elseif c.arm.vendor then self:readVendor(itemID, kind, c, now)
    elseif kind == "item" then self:readItem(c.itemKey, now) else self:readCommodity(itemID, now, c) end
    local d = self.dealByKey[c.arm.key]
    if d and d.checkedAt == now then
      found = d
    elseif d then                                              -- not there any more: somebody was faster
      self.dealByKey[c.arm.key] = nil
      self.env.log({ e = "gone", id = d.itemID, p = d.unit, q = d.qty, lived = now - d.seen, sure = (d.last or d.seen) - d.seen })
    end
  elseif c.sell then
    self:readSell(c, now)
  elseif c.de then
    found = self:readDE(c.itemKey, c, now)
    self:tally(found and "deal" or "other")
  elseif c.vend then
    found = self:readVendor(itemID, kind, c, now)
  else
    self.reading = c
    if kind == "commodity" then found = self:readCommodity(itemID, now, c) else found = self:readItem(c.itemKey, now) end
    self.reading = nil
  end
  if isCurrent and self.round and not c.arm and not c.sell then self.round.checked = self.round.checked + 1 end
  if not isCurrent then return end
  local at = self.opts.alertAt or 0
  local actionable = found and found.kind == "item" and not found.poor and not found.vendor and (at == 0 or (found.paper or 0) >= at)
  if actionable and (c.arm or not found.heldOnce) then
    found.heldOnce = true                                      -- hold briefly so F1 buys at once without re-searching
    self.state, self.current, self.hold = "hold", nil, { key = found.key, untilT = now + self.opts.holdSeconds }
    return
  end
  self:nextSearch(now)
end

-- you searched in the game's Buy tab: a sweep under way is dropped (the list now holds your results, not the
-- whole house, and must not be read as such), and the next waits, so your results stay on your screen
function Engine:yourBrowse(now)
  self.browseUntil = now + self.opts.browseWait
  if self.state == "sweep" then
    self.env.log({ e = "interrupted" })
    self.state, self.nextSweepAt, self.queue, self.vseen, self.seenThisSweep = "wait", now, {}, {}, {}
  end
end

function Engine:waitLimit()
  return max(self.opts.searchTimeout, min(self.opts.maxTimeout, (self.lag or 0) + 2))
end

function Engine:tick(now)
  self.now = now
  local yielding = self.yieldUntil and now < self.yieldUntil
  if yielding and self.current then self.current.startedAt = now end   -- a held-back look is not a silent game
  if not yielding and self.pending and self.api.IsThrottledMessageSystemReady() then
    local f = self.pending
    self.pending = nil
    f()
  end
  for id, c in pairs(self.asked) do if now - (c.sentAt or 0) > 60 then self.asked[id] = nil end end
  if self.state == "wait" and now >= (self.nextSweepAt or 0) and now >= (self.browseUntil or 0) then
    if self.running then self:beginSweep(now) else self.state = "idle" end
  elseif self.state == "hold" and now >= self.hold.untilT then
    self.hold, self.afterHold = nil, true
    self:nextSearch(now)
  elseif self.seesSent and self.awaitSent and (self.state == "search" or self.state == "arm") and self.current == self.awaitSent.c
         and now - self.awaitSent.at > self.opts.ignoredAfter then
    -- the game did not even send the search: it ignores searches now, and only a new sweep brought it back
    -- (2026-11-20, 2026-11-21; each time right after a held single-item deal nobody bought). A fresh round at once,
    -- not three time-outs and a pause
    local c = self.current
    self.awaitSent = nil
    self.env.log({ e = "ignored", id = c.itemID, hold = c.afterHold or nil })
    self:endRound(now, true)
    self.streak, self.current, self.queue, self.asked = 0, nil, {}, {}
    self.state, self.nextSweepAt = "wait", now
  elseif (self.state == "search" or self.state == "arm") and self.current and now - self.current.startedAt > self:waitLimit() then
    local c, api = self.current, self.api
    if c.sell then self.badSell[c.itemID] = true end            -- its key wedged the game once: priced without a search
    if not c.owned then
      -- does the game hold results for it all the same? (then the signal is what is missing)
      local have = 0
      local ok1, n1 = pcall(api.GetNumCommoditySearchResults, c.itemID)
      local ok2, n2 = pcall(api.GetNumItemSearchResults, c.itemKey)
      have = (ok1 and n1 or 0) + (ok2 and n2 or 0)
      self.env.log({ e = "timeout", id = c.itemID, sent = c.sentAt and 1 or 0, have = have })
      if not c.sell and not c.arm then self:tally("timeout") end
    end
    self.pending = nil
    self.streak = (self.streak or 0) + 1
    if self.state == "search" and self.running and self.streak >= self.opts.stallAfter then
      self.env.log({ e = "stalled", n = self.streak })
      self:endRound(now, true)
      self.streak, self.current, self.queue = 0, nil, {}
      self.state, self.nextSweepAt = "wait", now + self.opts.stallPause
      return
    end
    self:nextSearch(now)
  elseif self.state == "buy" and self.purchase and (now - self.purchase.startedAt > self.opts.buyTimeout or
         (self.purchase.errorAt and now - self.purchase.errorAt > 2)) then
    local p = self.purchase
    if self.env.money() <= p.money - p.deal.total then           -- the gold left: it was bought, whatever the game said
      self:endPurchase("bought", now, p.error and ("bought, though the game also said: " .. p.error) or nil)
    else
      local stale = p.error and p.error:find("auction house error 10", 1, true) and p.deal.kind == "item"
      if stale then self.context = nil end                       -- the next press searches again, then buys
      self:endPurchase("missed", now, p.error or "no answer", stale)
    end
  elseif self.posting and now - self.posting.startedAt >
         (self.posting.confirm and self.opts.confirmTimeout or self.opts.postTimeout) then
    local p = self.posting
    local _, have = self.env.bag(p.offer.itemID)
    if not p.confirm and (have or 0) <= p.had - p.qty then     -- no word from the game, but the goods left your bags
      self:endPost("posted", now)
    else
      self:endPost("unposted", now, p.confirm and "not confirmed" or "no answer")
    end
  elseif self.cancelling and now - self.cancelling.startedAt > self.opts.postTimeout then
    self:endCancel("uncancelled", now, "no answer")
  end
end

return Engine
