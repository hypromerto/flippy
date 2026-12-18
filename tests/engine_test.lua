-- Tests of Flippy's engine against a stand-in auction house. Run by run.js (globals: ENGINE_SRC,
-- API_FUNCS, API_RESTRICTED). The stand-in refuses any function Forever does not document, and refuses
-- the functions that need a real key press or click unless the test says a click is happening.
--
-- Two copies of the engine. `Engine` (most tests, inherited from FlipScout) has its pricing held still: the most to
-- pay is the table's first column (scaled down when your sweeps lowered worth), the careful margin is the one
-- setting, and the defaults are FlipScout's, so each test's numbers stay simple and test the rest of the engine.
-- `Real` is the engine as shipped, for the tests of pricing itself and of what came after FlipScout.
local ns, real = {}, {}
assert(load(ENGINE_SRC, "=Engine.lua"))("Flippy", ns)
assert(load(ENGINE_SRC, "=Engine.lua"))("Flippy", real)
local Engine, Real = ns.Engine, real.Engine
local HELD = { pause = 3, perSweep = 40, minProfit = 100, spendShare = 0.5, dailyShare = 0.10, duration = 3, askCeil = 1.25,
  holdSeconds = 8, sameFor = 600, alertAt = 0, wallReset = false, bidEnabled = false, deEnabled = false, undercutEvery = 1 }
for k, v in pairs(HELD) do Engine.DEFAULTS[k] = v end
function Engine:maxBuyOf(id) local d = self.data[id] if not d then return 0 end local w = self:worthOf(id)
  if w < d[2] then return math.floor(d[1] * w / d[2]) end return d[1] end
function Engine:itemMinMargin(id) return self.opts.minMargin end

local failures, current = 0, "?"
local function check(cond, msg)
  if not cond then
    failures = failures + 1
    print("FAIL [" .. current .. "] " .. msg)
  end
end
local function eq(a, b, msg) check(a == b, msg .. " (got " .. tostring(a) .. ", wanted " .. tostring(b) .. ")") end
local ntests = 0
local function test(name, fn) current = name ntests = ntests + 1 local ok, err = pcall(fn) if not ok then failures = failures + 1 print("FAIL [" .. name .. "] error: " .. tostring(err)) end end

-- data rows: { maxBuy, worth, ratePct, soldPerDay, name, isCommodity }
local DATA = {
  [100] = { 400, 600, 60, 200, "Herb", 1 },
  [200] = { 5000, 8000, 50, 20, "Sword", 0 },
  [300] = { 90, 130, 70, 500, "Cloth", 1 },
  [400] = { 3000, 5000, 40, 15, "Ring", 0 },
}

local function world(money)
  local w = { calls = {}, ready = true, click = false, money = money or 100000, log = {}, notes = {},
              browse = {}, full = false, commodity = {}, items = {}, bags = {}, owned = {}, copper = true,
              posts = {}, deposit = 10, confirmNeeded = false, book = {} }
  local impl = {}
  function impl.IsThrottledMessageSystemReady() return w.ready end
  function impl.SendBrowseQuery(q) w.query = q end
  function impl.GetBrowseResults() return w.browse end
  function impl.HasFullBrowseResults() return w.full end
  function impl.RequestMoreBrowseResults() end
  function impl.SendSearchQuery(key, sorts, separate) w.searched = key w.sorts = sorts end
  function impl.GetNumCommoditySearchResults(id) return #(w.commodity[id] or {}) end
  function impl.GetCommoditySearchResultInfo(id, i) return w.commodity[id][i] end
  function impl.GetNumItemSearchResults(key) return #(w.items[key.itemID] or {}) end
  function impl.GetItemSearchResultInfo(key, i) return w.items[key.itemID][i] end
  function impl.PlaceBid(id, amount) w.bid = { id, amount } end
  function impl.StartCommoditiesPurchase(id, qty) w.started = { id, qty } end
  function impl.ConfirmCommoditiesPurchase(id, qty) w.confirmed = { id, qty } end
  function impl.CancelCommoditiesPurchase() w.cancelled = true end
  function impl.SupportsCopperValues() return w.copper end
  function impl.GetItemKeyInfo(key) return w.keyInfo and w.keyInfo[key.itemID] end
  function impl.CalculateCommodityDeposit(id, duration, qty) return w.deposit * qty end
  function impl.CalculateItemDeposit(loc, duration, qty) return w.deposit * qty end
  function impl.QueryOwnedAuctions(sorts) end
  function impl.GetNumOwnedAuctions() return #w.owned end
  function impl.GetOwnedAuctionInfo(i) return w.owned[i] end
  function impl.HasFullOwnedAuctionResults() return w.ownedFull ~= false end
  function impl.PostCommodity(loc, duration, qty, price)
    w.posts[#w.posts + 1] = { id = loc.id, duration = duration, qty = qty, price = price } return w.confirmNeeded end
  function impl.PostItem(loc, duration, qty, bid, buyout)
    w.posts[#w.posts + 1] = { id = loc.id, duration = duration, qty = qty, price = buyout, bid = bid } return w.confirmNeeded end
  function impl.ConfirmPostCommodity(loc, duration, qty, price) w.confirmedPost = { id = loc.id, qty = qty, price = price } end
  function impl.ConfirmPostItem(loc, duration, qty, bid, buyout) w.confirmedPost = { id = loc.id, qty = qty, price = buyout } end
  function impl.CanCancelAuction(id) return true end
  function impl.GetCancelCost(id) return w.cancelCost or 0 end
  function impl.CancelAuction(id) w.cancelledAuction = id end
  w.api = setmetatable({}, { __index = function(_, name)
    if not API_FUNCS[name] then error("the engine called C_AuctionHouse." .. name .. ", which Forever does not document") end
    local f = impl[name] or error("the stand-in has no " .. name)
    return function(...)
      if API_RESTRICTED[name] and not w.click then error(name .. " was called outside a click or key press") end
      w.calls[#w.calls + 1] = name
      return f(...)
    end
  end })
  w.env = { money = function() return w.money end, log = function(e) w.log[#w.log + 1] = e end,
            notify = function(d) w.notes[#w.notes + 1] = d end, browseQuery = { searchString = "" },
            commoditySorts = { "c" }, itemSorts = { "i" }, book = w.book,
            bag = function(id) local n = w.bags[id] or 0 return n > 0 and { id = id } or nil, n end }
  function w.count(name) local n = 0 for _, c in ipairs(w.calls) do if c == name then n = n + 1 end end return n end
  function w.logged(kind) local n = 0 for _, e in ipairs(w.log) do if e.e == kind then n = n + 1 end end return n end
  return w
end

local function row(id, price, extra)
  local r = { itemKey = { itemID = id, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 }, totalQuantity = 10,
              minPrice = price, containsOwnerItem = false }
  for k, v in pairs(extra or {}) do r[k] = v end
  return r
end
local function level(price, qty, extra)
  local r = { itemID = 0, quantity = qty, unitPrice = price, auctionID = 1, owners = {}, totalNumberOfOwners = 1,
              numOwnerItems = 0, containsOwnerItem = false, containsAccountItem = false }
  for k, v in pairs(extra or {}) do r[k] = v end
  return r
end
local function auction(id, buyout, extra)
  local r = { auctionID = id, buyoutAmount = buyout, quantity = 1, containsOwnerItem = false, containsAccountItem = false }
  for k, v in pairs(extra or {}) do r[k] = v end
  return r
end

-- one full sweep delivered as a single page, then each search answered from the world's tables
local function sweep(w, e, rows, now)
  w.browse, w.full = rows, true
  e:onEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", nil, nil, now)
  local guard = 0
  while (e.state == "search" or e.state == "hold") and guard < 100 do
    guard = guard + 1
    if e.state == "hold" then
      e.hold.untilT = -1 e:tick(now)                                          -- nobody pressed: the hold runs out
    else
      local id = e.current.itemID
      if e.current.owned then e:onEvent("OWNED_AUCTIONS_UPDATED", nil, nil, now)
      elseif DATA[id][6] == 1 then e:onEvent("COMMODITY_SEARCH_RESULTS_UPDATED", id, nil, now)
      else e:onEvent("ITEM_SEARCH_RESULTS_UPDATED", e.current.itemKey, nil, now) end
    end
  end
end

test("a sweep pages through the house and asks for each next page once", function()
  local w = world()
  local e = Engine.new(w.api, DATA, w.env)
  e:start(0)
  eq(w.count("SendBrowseQuery"), 1, "one browse query sent")
  w.browse = { row(999, 5), row(100, 900) }                                    -- unknown item; known but too dear
  e:onEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", nil, nil, 1)
  eq(w.count("RequestMoreBrowseResults"), 1, "asked for the second page")
  e:onEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", nil, nil, 1)               -- the same batch announced twice
  e:onEvent("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", {}, nil, 1)
  eq(w.count("RequestMoreBrowseResults"), 1, "did not ask twice for the same page")
  e:onEvent("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", { row(300, 50) }, nil, 2)
  eq(w.count("RequestMoreBrowseResults"), 2, "asked for the third page")
  w.full = true
  e:onEvent("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", { row(200, 3000) }, nil, 3)
  eq(e.sweeps, 1, "sweep finished")
  eq(e.state, "search", "moved on to the close look")
  eq(w.searched.itemID, 200, "the largest gap is looked at first")
  eq(w.sorts[1], "i", "an item that does not stack is searched with item sorts")
  eq(e.rows, 4, "every row counted")
end)

test("a busy game is not pestered", function()
  local w = world()
  w.ready = false
  local e = Engine.new(w.api, DATA, w.env)
  e:start(0)
  eq(w.count("SendBrowseQuery"), 0, "nothing sent while the game says wait")
  w.ready = true
  e:onEvent("AUCTION_HOUSE_THROTTLED_SYSTEM_READY", nil, nil, 1)
  eq(w.count("SendBrowseQuery"), 1, "sent once the game is ready")
end)

test("pooled goods: cheap units are counted, capped and priced", function()
  local w = world(100000)                                                     -- 10 g
  local e = Engine.new(w.api, DATA, w.env)
  e:start(0)
  w.commodity[100] = { level(300, 5), level(350, 10, { numOwnerItems = 4, containsOwnerItem = true }),
                       level(380, 3, { containsAccountItem = true }), level(390, 9), level(450, 500) }
  sweep(w, e, { row(100, 300) }, 5)
  local d = e:deals()[1]
  check(d ~= nil, "a deal was found")
  -- cheap units: 5 + (10 - 4 own) + 0 (another character of the account) + 9 = 20, under half a day's 200 sales
  -- cap: 10% of 200 a day = 20 units -> 5 at 300, 6 at 350, 9 at 390
  eq(d.qty, 20, "quantity capped at a tenth of daily sales")
  eq(d.total, 5 * 300 + 6 * 350 + 9 * 390, "total walks the ladder, own units left out")
  eq(d.maxUnit, 390, "dearest unit accepted")
  local lose = math.floor(10 * 20 * (1 - 0.60))                              -- a deposit of 10 a unit, lost 40% of the time
  eq(d.profit, math.floor(20 * 600 * 0.95) - d.total - lose, "profit after the cut and the deposit you can expect to lose")
  eq(#w.notes, 1, "announced once")
  eq(e.state, "wait", "then rests before the next sweep")
  -- the paper trade: resold just under the next listing (450), which is below the table's worth (600)
  eq(d.next, 450, "the next listing above the deal is remembered")
  eq(d.paper, math.floor(20 * 450 * 0.95) - d.total - lose, "paper gain uses the lower of worth and the next listing")
  local entry
  for _, x in ipairs(w.log) do if x.e == "deal" then entry = x end end
  eq(entry.pg, d.paper, "and is written to the log with the cost")
  eq(entry.c, d.total, "cost logged")
end)

test("a price that fell for everyone is not a deal", function()
  local w = world()
  local e = Engine.new(w.api, DATA, w.env)
  e:start(0)
  w.commodity[100] = { level(300, 150) }                                      -- 150 cheap units against 200 sold a day
  sweep(w, e, { row(100, 300) }, 5)
  eq(#e:deals(), 0, "no deal")
  eq(w.logged("fell"), 1, "logged as a price fall")
end)

test("little gold buys little, and tiny profits are not shown", function()
  local w = world(1000)                                                       -- 10 s, half of it per deal
  local e = Engine.new(w.api, DATA, w.env)
  e:start(0)
  w.commodity[300] = { level(50, 10), level(130, 100) }
  sweep(w, e, { row(300, 50), row(200, 3000) }, 5)                            -- the sword costs more than the purse
  local d = e:deals()[1]
  eq(d.qty, 10, "500 copper buys ten at 50")
  eq(#e:deals(), 1, "the unaffordable sword never became a candidate")
  local poor = world(100)
  local e2 = Engine.new(poor.api, DATA, poor.env)
  e2:start(0)
  poor.commodity[300] = { level(50, 100) }
  sweep(poor, e2, { row(300, 50) }, 5)
  eq(#e2:deals(), 0, "one unit's profit is under the smallest deal shown")
end)

test("single items: the cheapest buyable one, never your own, never odd variants", function()
  local w = world()
  local e = Engine.new(w.api, DATA, w.env)
  e:start(0)
  w.items[200] = { auction(1, 2000, { containsOwnerItem = true }), auction(2, 2500, { containsAccountItem = true }),
                   auction(3, 0), auction(4, 3000), auction(5, 6000) }
  w.items[400] = { auction(9, 1000), auction(98, 6000) }
  local variant = row(400, 1000)
  variant.itemKey.itemSuffix = 7                                              -- "of the Bear": worth unknown
  sweep(w, e, { row(200, 2000), variant, row(100, 300, { containsOwnerItem = true }) }, 5)
  local list = e:deals()
  eq(#list, 1, "one deal")
  eq(list[1].auctionID, 4, "the cheapest auction that is not yours and has a buyout")
  eq(list[1].profit, math.floor(8000 * 0.95) - 3000, "profit after the cut")
  eq(list[1].next, 6000, "the next auction's price is what a relisting must undercut")
  eq(list[1].paper, math.floor(6000 * 0.95) - 3000, "paper gain is counted at that price, not at the table's worth")
end)

test("a cheap listing with the next one right above it is not a deal", function()
  local w = world()
  local e = Engine.new(w.api, DATA, w.env)
  e:start(0)
  w.items[200] = { auction(4, 3000), auction(5, 3100) }                       -- history says 8000; today's ladder says 3100
  w.commodity[100] = { level(300, 5), level(410, 900) }                       -- resale just under 410 leaves too little
  sweep(w, e, { row(200, 3000), row(100, 300) }, 5)
  eq(#e:deals(), 1, "the sword is dropped, the herb stays")
  eq(e:deals()[1].itemID, 100, "herb: 5 x 410 x 0.95 - 1500 is still worth it")
  eq(w.logged("thin"), 1, "the dropped one is logged as too thin")
end)

test("nothing is bought unless you click", function()
  local w = world()
  local e = Engine.new(w.api, DATA, w.env)
  e:start(0)
  w.items[200] = { auction(4, 3000), auction(99, 9000) }
  w.commodity[100] = { level(300, 5), level(900, 50) }
  for n = 1, 5 do                                                             -- five sweeps and their rests
    sweep(w, e, { row(200, 3000), row(100, 300) }, n * 10)
    e:tick(n * 10 + 4)
  end
  eq(w.count("PlaceBid") + w.count("StartCommoditiesPurchase"), 0, "no purchase call without a click")
  eq(#e:deals(), 2, "the deals wait in the list")
  eq(w.logged("deal"), 2, "each deal logged once however often it is seen again")
  local ok, err = pcall(function() e:buy(e:deals()[1], 60) end)               -- a buy that did not come from a click
  check(not ok and tostring(err):find("outside a click"), "the game would refuse a purchase that is not a click")
end)

test("buying a single item", function()
  local w = world()
  local e = Engine.new(w.api, DATA, w.env)
  e:start(0)
  w.items[200] = { auction(4, 3000), auction(99, 9000) }
  sweep(w, e, { row(200, 3000) }, 5)
  local d = e:deals()[1]
  w.click = true
  check(e:buy(d, 6), "buy accepted")
  check(not e:buy(d, 6), "a second press while one purchase is open does nothing")
  w.click = false
  eq(w.bid[1], 4, "bid on the right auction") eq(w.bid[2], 3000, "for its buyout")
  eq(e.state, "buy", "scanning pauses while the purchase is open")
  e:onEvent("AUCTION_HOUSE_PURCHASE_COMPLETED", 4, nil, 7)
  eq(w.logged("bought"), 1, "logged as bought")
  eq(#e:deals(), 0, "the deal leaves the list")
  check(e.state ~= "buy", "scanning goes on")
end)

test("buying pooled goods: confirmed only at the quoted price we agreed to", function()
  local w = world()
  local e = Engine.new(w.api, DATA, w.env)
  e:start(0)
  w.commodity[100] = { level(300, 5), level(900, 50) }
  sweep(w, e, { row(100, 300) }, 5)
  local d = e:deals()[1]
  w.click = true e:buy(d, 6) w.click = false
  eq(w.started[1], 100, "purchase started for the item") eq(w.started[2], 5, "for five units")
  e:onEvent("COMMODITY_PRICE_UPDATED", 300, 1500, 7)
  eq(w.confirmed and w.confirmed[2], 5, "confirmed at the expected total")
  e:onEvent("COMMODITY_PRICE_UPDATED", 300, 1500, 7)
  eq(w.count("ConfirmCommoditiesPurchase"), 1, "confirmed once")
  e:onEvent("COMMODITY_PURCHASE_SUCCEEDED", nil, nil, 8)
  eq(w.logged("bought"), 1, "logged as bought")

  local w2 = world()
  local e2 = Engine.new(w2.api, DATA, w2.env)
  e2:start(0)
  w2.commodity[100] = { level(300, 5), level(900, 50) }
  sweep(w2, e2, { row(100, 300) }, 5)
  w2.click = true e2:buy(e2:deals()[1], 6) w2.click = false
  e2:onEvent("COMMODITY_PRICE_UPDATED", 420, 2100, 7)                         -- somebody was faster: the quote is dearer
  check(w2.cancelled, "cancelled when the quote is above what the deal allowed")
  eq(w2.count("ConfirmCommoditiesPurchase"), 0, "not confirmed")
  eq(w2.logged("missed"), 1, "logged as missed")
end)

test("a deal somebody else took is noted with how long it lived", function()
  local w = world()
  local e = Engine.new(w.api, DATA, w.env)
  e:start(0)
  w.items[200] = { auction(4, 3000), auction(99, 9000) }
  sweep(w, e, { row(200, 3000) }, 5)
  e:tick(20)                                                                   -- rest over: next sweep starts
  eq(e.state, "sweep", "second sweep under way")
  sweep(w, e, { row(200, 7000) }, 30)                                          -- no longer cheap
  eq(#e:deals(), 0, "the deal is dropped")
  eq(w.logged("gone"), 1, "logged as gone")
  eq(w.log[#w.log].lived, 25, "with the longest it can have lived")
  eq(w.log[#w.log].sure, 0, "and how long it was certainly there: seen in one sweep only")

  local w2 = world()
  local e2 = Engine.new(w2.api, DATA, w2.env)
  e2:start(0)
  w2.items[200] = { auction(4, 3000), auction(99, 9000) }
  sweep(w2, e2, { row(200, 3000) }, 5)
  e2:tick(20) sweep(w2, e2, { row(200, 3000) }, 30)                             -- still there at 30
  e2:tick(40) sweep(w2, e2, { row(200, 7000) }, 50)                             -- gone at 50
  local gone = w2.log[#w2.log]
  eq(gone.sure, 25, "certainly alive from 5 to 30")
  eq(gone.lived, 45, "at most from 5 to 50")
  eq(w2.logged("deal"), 1, "still one deal in the log")
  eq(w2.logged("start"), 1, "the session start is logged")
  e2:stop()
  eq(w2.logged("stop"), 1, "and its end")
end)

test("silence from the game does not stall the scan, and stop means stop", function()
  local w = world()
  local e = Engine.new(w.api, DATA, w.env)
  e:start(0)
  w.browse, w.full = { row(200, 3000), row(400, 1000) }, true
  e:onEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", nil, nil, 1)
  eq(e.current.itemID, 200, "first search out")
  e:tick(3) eq(e.current.itemID, 200, "still waiting inside the time limit")
  e:tick(8) eq(e.current.itemID, 400, "moved on after the time limit")
  w.items[400] = { auction(9, 1000), auction(98, 6000) }
  e:onEvent("ITEM_SEARCH_RESULTS_UPDATED", e.current.itemKey, nil, 9)
  w.click = true e:buy(e:deals()[1], 10) w.click = false
  e:tick(25)
  eq(w.logged("missed"), 1, "a purchase with no answer is given up")
  local sent = #w.calls
  e:stop()
  e:tick(100) e:onEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", nil, nil, 101)
  eq(#w.calls, sent, "nothing is sent after stop")
  eq(e.state, "idle", "idle after stop")
end)

-- ---------------------------------------------------------------- the way back out: the book, posting, cancelling

-- buys five Herb at 300 each (worth 600, 200 sold a day) in a click; the goods are then "in the mail"
local function boughtHerb(money)
  local w = world(money)
  local e = Engine.new(w.api, DATA, w.env)
  e:start(0)
  w.commodity[100] = { level(300, 5), level(500, 40) }
  sweep(w, e, { row(100, 300) }, 5)
  w.click = true e:buy(e:deals()[1], 6) w.click = false
  e:onEvent("COMMODITY_PRICE_UPDATED", 300, 1500, 7)
  e:onEvent("COMMODITY_PURCHASE_SUCCEEDED", nil, nil, 8)
  w.commodity[100] = { level(500, 40) }                                       -- the cheap units are gone: you took them
  return w, e
end
local function round(w, e, rows, now) e:tick(now - 1) sweep(w, e, rows, now) end

test("what you bought goes into the book at what the game charged, and is priced once it is in your bags", function()
  local w, e = boughtHerb()
  local s = w.book.stock[100]
  check(s ~= nil, "the purchase is in the book")
  eq(s.q, 5, "five units") eq(s.c, 1500, "at the quoted total") eq(s.key.itemID, 100, "with the key to search it by")
  round(w, e, { row(100, 500) }, 20)
  eq(#e:sales(), 0, "nothing to post while the goods are in the mail")
  eq(e:waiting()[1].qty, 5, "and it says so")
  w.bags[100] = 5
  round(w, e, { row(100, 500) }, 40)
  local o = e:sales()[1]
  check(o ~= nil, "an offer once the goods are in your bags")
  eq(o.price, 499, "just under the cheapest listing")
  eq(o.least, math.ceil((300 + 10) / 0.95), "the least that returns cost and deposit after the cut")
  eq(o.qty, 5, "all five")
  eq(o.gain, math.floor(5 * 499 * 0.95) - 1500 - 50, "what it leaves after cut and deposit")
  eq(w.count("PostCommodity") + w.count("PostItem"), 0, "pricing posts nothing")
end)

test("posting takes your click, and moves the goods from held to listed", function()
  local w, e = boughtHerb()
  w.bags[100] = 5
  round(w, e, { row(100, 500) }, 40)
  local o = e:sales()[1]
  local ok, err = pcall(function() e:post(o, 41) end)
  check(not ok and tostring(err):find("outside a click"), "the game would refuse a post that is not a click")
  e.posting, e.state = nil, "wait"                                            -- (the refused call left nothing behind in game)
  w.click = true check(e:post(o, 41), "post accepted in a click")
  check(not e:post(o, 41), "a second press while the post is open does nothing") w.click = false
  eq(#w.posts, 1, "one post sent")
  eq(w.posts[1].qty, 5, "five units") eq(w.posts[1].price, 499, "at the offered price") eq(w.posts[1].duration, 3, "for 24 hours (the game's number 3)")
  w.bags[100] = 0
  e:onEvent("AUCTION_HOUSE_AUCTION_CREATED", 77, nil, 42)
  eq(w.book.stock[100], nil, "no longer held")
  local l = e:listed()[100]
  eq(l.q, 5, "listed: five") eq(l.p, 499, "at 499") eq(l.c, 1500, "cost carried over") eq(l.d, 50, "deposit remembered")
  local r = e:auctions()[1]
  eq(r.a, 77, "one record, for auction 77") eq(r.st, "up", "up")
  eq(w.logged("posted"), 1, "logged")
  eq(#e:sales(), 0, "nothing left to post")
end)

test("only goods in the book are ever offered, however full your bags are", function()
  local w = world()
  local e = Engine.new(w.api, DATA, w.env)
  e:start(0)
  w.bags[100], w.bags[200], w.bags[300] = 200, 1, 80                          -- your own herbs, sword and cloth
  w.commodity[100] = { level(500, 40) }
  sweep(w, e, { row(100, 500), row(300, 120) }, 5)
  eq(#e:sales(), 0, "nothing offered")
  local w2, e2 = boughtHerb()
  w2.bags[100] = 200                                                          -- five bought, 195 of your own beside them
  round(w2, e2, { row(100, 500) }, 40)
  eq(e2:sales()[1].qty, 5, "only the five that were bought")
end)

test("never under cost by the key: cheap listings are skipped, a market under cost is held", function()
  local w, e = boughtHerb()
  w.bags[100] = 5
  w.commodity[100] = { level(310, 3), level(320, 2), level(480, 40) }         -- five units under the least (327)
  round(w, e, { row(100, 310) }, 40)
  local o = e:sales()[1]
  eq(o.price, 479, "under the cheapest listing that still pays, not under the cheap ones")
  eq(o.ahead, 5, "five units will sell before yours")
  check(not o.hold, "a few cheap units do not stop the post")
  w.commodity[100] = { level(310, 150), level(480, 40) }                      -- 150 units under cost: more than half a day's sales
  round(w, e, { row(100, 310) }, 60)
  o = e:sales()[1]
  check(o.hold, "held")
  w.click = true
  check(not e:post(o, 61), "the key does not post a held item")
  eq(#w.posts, 0, "nothing sent")
  check(e:post(o, 61, true), "your explicit choice does")
  w.click = false
  eq(w.posts[1].price, 309, "under the cheapest listing, at a loss you chose")
  check(o.cutGain < 0, "and the loss was stated beforehand")
end)

test("nothing listed and no rival: ask the table's worth with a ceiling, in whole silver where the house wants it", function()
  local w, e = boughtHerb()
  w.bags[100] = 5
  w.commodity[100] = { level(5000, 3) }                                       -- one silly listing far above worth
  round(w, e, { row(100, 5000) }, 40)
  eq(e:sales()[1].price, 750, "1.25 times the worth of 600, not one copper under a silly price")
  w.copper = false
  w.commodity[100] = { level(600, 40) }
  round(w, e, { row(100, 600) }, 60)
  local o = e:sales()[1]
  eq(o.price, 500, "one silver step under 600, kept in whole silver")
  eq(o.least, 400, "the least rounded up to whole silver")
end)

test("a post the game wants confirmed waits for your second press", function()
  local w, e = boughtHerb()
  w.bags[100] = 5
  round(w, e, { row(100, 500) }, 40)
  local o = e:sales()[1]
  w.confirmNeeded = true
  w.click = true e:post(o, 41) w.click = false
  check(e.posting and e.posting.confirm, "waiting for confirmation")
  e:onEvent("AUCTION_HOUSE_AUCTION_CREATED", 5, nil, 42)                       -- somebody else's signal: not ours yet
  check(w.book.stock[100] ~= nil, "still held")
  w.click = true check(e:post(nil, 43), "the next press confirms") w.click = false
  eq(w.confirmedPost.price, 499, "the same post is confirmed")
  e:onEvent("AUCTION_HOUSE_AUCTION_CREATED", 78, nil, 44)
  eq(e:listed()[100].q, 5, "then it is listed")

  local w2, e2 = boughtHerb()
  w2.bags[100] = 5
  round(w2, e2, { row(100, 500) }, 40)
  w2.confirmNeeded = true
  w2.click = true e2:post(e2:sales()[1], 41) w2.click = false
  e2:tick(80)
  eq(w2.logged("unposted"), 1, "dropped when you do not confirm")
  eq(w2.book.stock[100].q, 5, "and the goods stay held")
end)

test("an old price is not posted, and a silent game is read from your bags", function()
  local w, e = boughtHerb()
  w.bags[100] = 5
  round(w, e, { row(100, 500) }, 40)
  local o = e:sales()[1]
  w.click = true
  check(not e:post(o, 400), "an offer worked out minutes ago is refused")
  check(e:post(o, 41), "a fresh one is taken")
  w.click = false
  e:tick(60)                                                                  -- no answer, goods still in the bags
  eq(w.logged("unposted"), 1, "given up")
  eq(w.book.stock[100].q, 5, "still held")
  round(w, e, { row(100, 500) }, 80)
  w.click = true e:post(e:sales()[1], 81) w.click = false
  w.bags[100] = 0                                                             -- no answer, but the goods left the bags
  e:tick(100)
  eq(w.logged("posted"), 1, "counted as posted")
  eq(e:listed()[100].q, 5, "and listed in the book")
  eq(e:auctions()[1].a, nil, "without an auction number until the game's list names it")
end)

-- posts the five herbs of boughtHerb() as auction 77 at 499 each (deposit 50)
local function listedHerb()
  local w, e = boughtHerb()
  w.bags[100] = 5
  round(w, e, { row(100, 500) }, 40)
  w.click = true e:post(e:sales()[1], 41) w.click = false
  w.bags[100] = 0
  e:onEvent("AUCTION_HOUSE_AUCTION_CREATED", 77, nil, 42)
  return w, e, e:auctions()[1]
end

test("your auctions: cheapest or undercut, and a cancel takes your click and brings the goods back", function()
  local w, e, r = listedHerb()
  w.owned = { { auctionID = 77, itemKey = { itemID = 100 }, status = 0, quantity = 5, buyoutAmount = 499, timeLeftSeconds = 80000 },
              { auctionID = 9, itemKey = { itemID = 300 }, status = 1, quantity = 3 } }   -- the cloth is not ours to track
  w.commodity[100] = { level(499, 5, { numOwnerItems = 5, containsOwnerItem = true }), level(500, 40) }
  round(w, e, { row(100, 499, { containsOwnerItem = true }) }, 100)
  eq(e.undercut[100], nil, "cheapest: not undercut")
  check(e.lead[100], "and known to be the cheapest")
  eq(r.left, 80000, "time left, from the game's list")
  eq(w.count("QueryOwnedAuctions") > 0, true, "your auctions are asked for each round")
  w.commodity[100] = { level(450, 8), level(499, 5, { numOwnerItems = 5, containsOwnerItem = true }), level(500, 40) }
  round(w, e, { row(100, 450) }, 120)
  local u = e.undercut[100]
  check(u ~= nil, "undercut is shown")
  eq(u.theirs, 450, "their price") eq(u.ours, 499, "yours") eq(u.ahead, 8, "units ahead of you")
  eq(w.cancelledAuction, nil, "nothing is cancelled by itself")
  w.click = true check(e:cancel(r, 121), "cancel accepted in a click") w.click = false
  eq(w.cancelledAuction, 77, "the right auction")
  e:onEvent("AUCTION_CANCELED", 77, nil, 122)
  eq(r.st, "cancelled", "the record says cancelled")
  eq(e:listed()[100], nil, "no longer listed")
  eq(w.book.stock[100].q, 5, "held again") eq(w.book.stock[100].c, 1500, "at what the goods cost")
  local tot = e:ledger()
  eq(tot.dep, 50, "the deposit is counted as lost") eq(tot.profit, -50, "which is the only loss so far")
end)

test("a sale seen in the game's list is counted once, with the deposit given back", function()
  local w, e, r = listedHerb()
  w.owned = { { auctionID = 77, itemKey = { itemID = 100 }, status = 1, quantity = 5 } }
  round(w, e, { row(100, 500) }, 100)
  round(w, e, { row(100, 500) }, 120)
  eq(w.logged("sold"), 1, "sold, logged once")
  eq(w.logged("left"), 0, "and not also counted as vanished")
  eq(r.st, "sold", "the record says sold") eq(e:listed()[100], nil, "out of what is listed")
  local tot = e:ledger()
  eq(tot.sq, 5, "five sold") eq(tot.gross, 2495, "for 5 x 499")
  eq(tot.cut, 124, "less the 5% cut (until the mail gives the exact figure)")
  eq(tot.profit, 2495 - 124 - 1500, "profit: no deposit lost on a sale")
end)

test("a sale's money comes an hour later: the game's list says when, and the ledger counts it as on its way", function()
  local w, e, r = listedHerb()
  w.owned = { { auctionID = 77, itemKey = { itemID = 100 }, status = 1, quantity = 5, timeLeftSeconds = 3300 } }
  round(w, e, { row(100, 500) }, 100)
  eq(r.st, "sold", "sold") eq(r.payAt, 100 + 3300, "the money arrives when the game's list says")
  local tot = e:ledger()
  eq(tot.comingN, 1, "one sale's money on its way") eq(tot.coming, 2495 - 124 + 50, "the sale less the cut, with the deposit back")
  e:onMail({ { kind = "sold", name = "Herb", gross = 2495, cut = 125, count = 5, base = "s", sent = 1, nth = 1 } }, 3500)
  eq(e:ledger().comingN, 0, "in the mail and settled: no longer on its way")
end)

test("part of a stack sold: the game's list shows fewer up, and the sold part becomes its own record", function()
  local w, e, r = listedHerb()
  w.owned = { { auctionID = 77, itemKey = { itemID = 100 }, status = 0, quantity = 3 } }
  round(w, e, { row(100, 500) }, 100)
  eq(r.q, 3, "three still up") eq(r.st, "up", "still up")
  eq(e:ledger().sq, 2, "two sold") eq(r.c, 900, "the cost split with them")
end)

test("a missing or partial list drops nothing; a full list without the auction marks it, and nothing more", function()
  local w, e, r = listedHerb()
  w.owned, w.ownedFull = {}, false                                            -- the game is still sending the list
  round(w, e, { row(100, 500) }, 200)
  eq(r.st, "up", "a partial list proves nothing")
  w.ownedFull = true                                                          -- complete, and the auction is not in it
  round(w, e, { row(100, 500) }, 220)
  eq(r.st, "ended", "left the list: sold, expired or cancelled elsewhere")
  eq(e:listed()[100].q, 5, "still counted until it is accounted for")
  eq(w.logged("left"), 1, "logged")
  eq(e:ledger().sq, 0, "not counted as a sale")
  local ok, why = e:returned(r, 230)                                          -- you say it came back (cancelled by hand)
  check(ok, why)
  eq(r.st, "cancelled", "settled as returned") eq(w.book.stock[100].q, 5, "and held again")
  eq(e:ledger().dep, 50, "its deposit lost")
end)

test("the mail settles sales with the game's own figures, once, and returns expired goods to the book", function()
  local w, e, r = listedHerb()
  local sale = { kind = "sold", name = "Herb", gross = 2495, cut = 125, count = 5, base = "sold|Herb|2495|5", sent = 1000, nth = 1 }
  eq(e:onMail({ sale }, 50), 1, "one result found")
  eq(r.st, "sold", "sold") check(r.settled, "settled with the mail's figures") eq(r.cut, 125, "the game's own cut")
  eq(e:onMail({ sale }, 51), 0, "the same mail read again counts nothing")
  local drift = { kind = "sold", name = "Herb", gross = 2495, cut = 125, count = 5, base = sale.base, sent = 1001, nth = 1 }
  eq(e:onMail({ drift }, 52), 0, "nor when its minute comes out one off")
  eq(e:ledger().sales, 1, "one sale in the ledger") eq(e:ledger().profit, 2495 - 125 - 1500, "with the exact cut")

  -- two identical listings up; one sells: its mail, read again and again, must not sell the other
  local w3, e3, r3 = listedHerb()
  local twin = e3:newRecord({ a = 78, id = 100, n = "Herb", q = 5, p = 499, c = 1500, d = 50, at = 43, dur = 24, k = 1, st = "up" })
  local m3 = { kind = "sold", name = "Herb", gross = 2495, cut = 125, count = 5, base = "sold|Herb|2495|5", sent = 9000, nth = 1 }
  e3:onMail({ m3 }, 50) e3:onMail({ m3 }, 60) e3:onMail({ m3 }, 70)
  local up = 0 for _, x in pairs(w3.book.auctions) do if x.st == "up" then up = up + 1 end end
  eq(up, 1, "the other listing is still up")
  eq(e3:ledger().sq, 5, "five sold, not ten")
  check(twin.st == "up" or r3.st == "up", "one of the two")

  local w2, e2, r2 = listedHerb()
  eq(e2:onMail({ { kind = "sold", name = "Herb", gross = 998, cut = 50, count = 2, base = "b", sent = 1, nth = 1 } }, 50), 1, "two of five sold")
  eq(r2.q, 3, "three still up") eq(e2:ledger().sq, 2, "two sold") eq(e2:ledger().gross, 998, "for 998")
  eq(e2:onMail({ { kind = "expired", name = "Herb", count = 3, base = "x", sent = 2, nth = 1 } }, 60), 1, "the rest expired")
  eq(r2.st, "expired", "expired") eq(w2.book.stock[100].q, 3, "three back in the book")
  eq(e2:ledger().dep, 30, "their part of the deposit lost")
  eq(e2:onMail({ { kind = "sold", name = "Other Thing", gross = 1, cut = 0, count = 1, base = "o", sent = 3, nth = 1 } }, 70), 0,
     "a sale of something Flippy did not list is not its business")
end)

test("the chat line says sold; the game's list can take it back when it was another auction", function()
  local w, e, r = listedHerb()
  e:onChat("sold", "Herb", 60)
  eq(r.st, "sold", "sold on the chat line")
  w.owned = { { auctionID = 77, itemKey = { itemID = 100 }, status = 0, quantity = 5 } }
  round(w, e, { row(100, 500) }, 100)
  eq(r.st, "up", "the list shows it up: the chat line was about another auction of the item")
  eq(e:ledger().sq, 0, "and no sale is counted")
  e:onChat("expired", "Herb", 200)
  eq(r.st, "expired", "expired on the chat line") eq(w.book.stock[100].q, 5, "back in the book")
end)

test("a sold auction Flippy has no number for is matched to its record and counted", function()
  local w, e = boughtHerb()
  w.bags[100] = 5
  round(w, e, { row(100, 500) }, 40)
  w.click = true e:post(e:sales()[1], 41) w.click = false
  w.bags[100] = 0
  e:onEvent("AUCTION_HOUSE_AUCTION_CREATED", 0, nil, 42)                       -- the game gave no number
  local r = e:auctions()[1]
  eq(r.a, nil, "0 is no number")
  w.owned = { { auctionID = 501, itemKey = { itemID = 100 }, status = 1, quantity = 5, buyoutAmount = 499, timeLeftSeconds = 3000 } }
  round(w, e, { row(100, 500) }, 200)
  eq(r.a, 501, "the sold auction is given to the record") eq(r.st, "sold", "and counted as sold")
  eq(e:ledger().sq, 5, "in the ledger") eq(r.payAt, 200 + 3000, "with when its money comes")

  -- sold under a new number while the old number left the list
  local w2, e2, r2 = listedHerb()
  w2.owned = { { auctionID = 900, itemKey = { itemID = 100 }, status = 1, quantity = 5, buyoutAmount = 499 } }
  round(w2, e2, { row(100, 500) }, 200)
  eq(r2.st, "sold", "the record whose number left the list takes the sold auction") eq(r2.a, 900, "and its number")

  -- two records of the item, the sold one matched by its price
  local w3, e3, r3 = listedHerb()
  local twin = e3:newRecord({ a = 78, id = 100, n = "Herb", q = 5, p = 520, c = 1500, d = 50, at = 43, dur = 24, k = 1, st = "up" })
  w3.owned = { { auctionID = 78, itemKey = { itemID = 100 }, status = 0, quantity = 5, buyoutAmount = 520 },
               { auctionID = 950, itemKey = { itemID = 100 }, status = 1, quantity = 5, buyoutAmount = 499 } }
  round(w3, e3, { row(100, 500) }, 200)
  eq(r3.st, "sold", "the one at 499 sold") eq(twin.st, "up", "the one at 520 is still up")
end)

test("one auction sold in several purchases: every sold row counts, also those an earlier version missed", function()
  -- 9 crates posted as one auction; the game lists them sold as 1 and 8, under the same number
  local w, e, r = listedHerb()
  w.owned = { { auctionID = 77, itemKey = { itemID = 100 }, status = 1, quantity = 1, buyoutAmount = 499 },
              { auctionID = 77, itemKey = { itemID = 100 }, status = 1, quantity = 4, buyoutAmount = 1996 } }
  round(w, e, { row(100, 500) }, 100)
  eq(r.st, "sold", "the whole auction sold") eq(e:ledger().sq, 5, "five units, not one")
  local n = 0 for _ in pairs(w.book.auctions) do n = n + 1 end
  eq(n, 1, "no extra record")

  -- the earlier version's case: a record of 5 sold (from its log), the game shows 51 + 5 sold under that number
  local w2 = world()
  local e2 = Engine.new(w2.api, DATA, w2.env)
  e2:recoverSale({ e = "sold", id = 300, q = 5, p = 67, c = 300, a = 4242, t = 10 }, DATA)
  w2.owned = { { auctionID = 4242, itemKey = { itemID = 300 }, status = 1, quantity = 51, buyoutAmount = 3417, timeLeftSeconds = 1900 },
               { auctionID = 4242, itemKey = { itemID = 300 }, status = 1, quantity = 5, buyoutAmount = 335 } }
  e2:readOwned(50)
  local found
  for _, x in pairs(w2.book.auctions) do if x.q == 51 then found = x end end
  check(found ~= nil, "the 51 get a record")
  eq(found and found.st, "sold", "sold") eq(found and found.gross, 3417, "for the 34s 17c the game lists")
  eq(found and found.c, 51 * 60, "at the cost per unit of the record it came with")
  eq(found and found.payAt, 50 + 1900, "with when its money comes")
  e2:readOwned(60)
  local n2 = 0 for _ in pairs(w2.book.auctions) do n2 = n2 + 1 end
  eq(n2, 2, "and only once")
end)

test("a cancel is confirmed whatever number the game sends with it", function()
  local w, e, r = listedHerb()
  w.click = true e:cancel(r, 50) w.click = false
  e:onEvent("AUCTION_CANCELED", 111, nil, 51)
  eq(r.st, "cancelled", "cancelled") eq(w.logged("uncancelled"), 0, "not reported as failed")
end)

test("sales and unnumbered posts of earlier versions come back from the log once", function()
  local w = world()
  local e = Engine.new(w.api, DATA, w.env)
  e:recoverSale({ e = "sold", id = 100, q = 6, p = 60, c = 200, a = 33, t = 500 }, DATA)
  e:recoverSale({ e = "sold", id = 100, q = 6, p = 60, c = 200, a = 33, t = 500 }, DATA)
  local sold = 0 for _, r in pairs(w.book.auctions) do if r.st == "sold" then sold = sold + 1 end end
  eq(sold, 1, "one sold record, once")
  eq(#w.book.history, 0, "and no second entry in the history: the earlier import has the money")
  e:recover({ e = "posted", id = 300, q = 9, p = 120, c = 1170, dep = 1, t = 600 }, DATA)
  local r for _, x in pairs(w.book.auctions) do if x.id == 300 then r = x end end
  eq(r.st, "ended", "an unnumbered post is open until settled") eq(r.a, nil, "without a number")
  w.owned = { { auctionID = 7, itemKey = { itemID = 300 }, status = 1, quantity = 9, buyoutAmount = 120 } }
  e:readOwned(700)
  eq(r.st, "sold", "the game's list settles it")
end)

test("the book of earlier versions becomes records, and the ledger adds up", function()
  local w = world()
  w.book.listed = { [100] = { q = 4, c = 1200, d = 40, p = 499, n = "Herb", k = 1, key = { itemID = 100, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 } } }
  w.book.sold = {}
  local e = Engine.new(w.api, DATA, w.env)
  eq(w.book.listed, nil, "the old list is gone")
  local r = e:auctions()[1]
  eq(r.q, 4, "one record of 4") eq(r.st, "up", "up until the game's list says otherwise") eq(r.a, nil, "no auction number yet")
  w.owned = { { auctionID = 5, itemKey = { itemID = 100 }, status = 0, quantity = 4 } }
  e:readOwned(10)
  eq(r.a, 5, "the game's list names its auction")
  e:recover({ e = "posted", id = 100, q = 2, p = 480, c = 600, dep = 20, a = 66, t = 1 }, DATA)
  e:recover({ e = "posted", id = 100, q = 2, p = 480, c = 600, dep = 20, a = 66, t = 1 }, DATA)
  local n = 0 for _, x in pairs(w.book.auctions) do if x.a == 66 then n = n + 1 end end
  eq(n, 1, "a dropped listing is recovered once")
end)
test("a single item is posted one auction at a time with a buyout and no bid", function()
  local w = world()
  local e = Engine.new(w.api, DATA, w.env)
  e:start(0)
  w.items[200] = { auction(4, 3000), auction(5, 7000) }
  sweep(w, e, { row(200, 3000) }, 5)
  w.click = true e:buy(e:deals()[1], 6) w.click = false
  e:onEvent("AUCTION_HOUSE_PURCHASE_COMPLETED", 4, nil, 7)
  eq(w.book.stock[200].c, 3000, "in the book at its buyout")
  w.items[200] = { auction(5, 7000), auction(6, 2000, { containsAccountItem = true }) }   -- your other character's: not a rival
  w.bags[200] = 1
  round(w, e, { row(200, 7000) }, 40)
  local o = e:sales()[1]
  eq(o.price, 6999, "just under the next sword")
  w.click = true e:post(o, 41) w.click = false
  eq(w.count("PostItem"), 1, "posted as an item")
  eq(w.posts[1].qty, 1, "one auction") eq(w.posts[1].bid, nil, "no bid") eq(w.posts[1].price, 6999, "buyout")
end)

-- ---------------------------------------------------------------- what the first evening in game showed (0.3.2)

test("the game decides pooled or single, and an answer of the other kind is still read", function()
  local w = world()
  local e = Engine.new(w.api, DATA, w.env)
  e:start(0)
  w.keyInfo = { [100] = { isCommodity = false } }                             -- the table guessed pooled; the game says single
  w.items[100] = { auction(8, 200), auction(9, 590) }
  w.browse, w.full = { row(100, 200) }, true
  e:onEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", nil, nil, 1)
  eq(w.sorts[1], "i", "searched with item sorts, as the game said")
  e:onEvent("ITEM_SEARCH_RESULTS_UPDATED", { itemID = 100 }, nil, 2)
  eq(#e:deals(), 1, "read as a single item")
  eq(e:deals()[1].auctionID, 8, "the right auction")

  local w2 = world()                                                          -- no word from the game: the table's guess
  local e2 = Engine.new(w2.api, DATA, w2.env)
  e2:start(0)
  w2.items[100] = { auction(8, 200), auction(9, 590) }
  w2.browse, w2.full = { row(100, 200) }, true
  e2:onEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", nil, nil, 1)
  eq(w2.sorts[1], "c", "searched as pooled")
  e2:onEvent("ITEM_SEARCH_RESULTS_UPDATED", { itemID = 100 }, nil, 2)         -- but the game answers as for a single item
  eq(#e2:deals(), 1, "the answer is read all the same, not left to time out")
  eq(w2.logged("timeout"), 0, "no time-out")
end)

test("every close look is counted: answered, empty, timed out, never sent, dropped and sent again", function()
  local w = world()
  local e = Engine.new(w.api, DATA, w.env)
  e:start(0)
  w.browse, w.full = { row(100, 300), row(300, 50), row(200, 3000), row(400, 1000) }, true
  e:onEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", nil, nil, 1)
  local function kinds(r) local n = 0 for _, x in ipairs(w.log) do if x.e == "looked" and x.r == r then n = n + 1 end end return n end
  -- 1st: the sword, answered after half a second with nothing cheap left
  w.items[200] = { auction(4, 7000) }
  e:onEvent("ITEM_SEARCH_RESULTS_UPDATED", { itemID = 200 }, nil, 1.5)
  eq(kinds("item"), 1, "answered as single") eq(kinds("empty"), 1, "the cheap one was already gone")
  local look for _, x in ipairs(w.log) do if x.e == "looked" and x.d then look = x end end
  eq(look.d, 0.5, "with how long the game took")
  -- 2nd: dropped by the game, sent again once when it is ready
  local sent = w.count("SendSearchQuery")
  e:onEvent("AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED", nil, nil, 2)
  e:onEvent("AUCTION_HOUSE_THROTTLED_SYSTEM_READY", nil, nil, 2.2)
  eq(w.count("SendSearchQuery"), sent + 1, "sent again")
  e:onEvent("AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED", nil, nil, 2.5)
  e:onEvent("AUCTION_HOUSE_THROTTLED_SYSTEM_READY", nil, nil, 2.6)
  eq(w.count("SendSearchQuery"), sent + 1, "but only once")
  eq(w.logged("dropped"), 2, "both drops counted")
  w.ready = false                                                             -- from here the game is never ready
  e:tick(10)
  eq(w.logged("timeout"), 1, "then given up")
  -- 3rd: never sent, because the game never said it was ready
  local cur = e.current
  e:tick(20)
  local last = w.log[#w.log]
  eq(last.e, "timeout", "timed out") eq(last.sent, 0, "and marked as never sent")
  check(cur ~= nil, "there was a search waiting")
end)

test("a whole round is timed from one sweep to the next", function()
  local w = world()
  local e = Engine.new(w.api, DATA, w.env)
  e:start(0)
  sweep(w, e, {}, 30)
  e:tick(40)
  eq(w.logged("round"), 1, "one round logged")
  eq(e.lastRoundSeconds, 40, "lasting 40 s")
  e:stop()
  e:start(100)
  eq(w.logged("round"), 1, "a stop and start is not counted as a round")
end)

-- ---------------------------------------------------------------- the second evening (0.3.3)

test("answers that come late are still read, and the wait grows to fit them", function()
  local w = world()
  local e = Engine.new(w.api, DATA, w.env)
  e:start(0)
  w.commodity[100] = { level(300, 5), level(500, 40) }
  w.commodity[300] = { level(50, 10), level(120, 900) }
  w.browse, w.full = { row(100, 300), row(300, 50) }, true
  e:onEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", nil, nil, 1)
  eq(e.current.itemID, 100, "herb asked first")
  e:tick(8)                                                                   -- no answer in time: on to the cloth
  eq(e.current.itemID, 300, "cloth asked next")
  e:onEvent("COMMODITY_SEARCH_RESULTS_UPDATED", 100, nil, 9)                  -- the herb's answer, 8 s late
  eq(e.current and e.current.itemID, 300, "still waiting for the cloth")
  check(e.dealByKey["c100"] ~= nil, "the late herb answer is read: its deal is listed")
  local late = 0 for _, x in ipairs(w.log) do if x.e == "looked" and x.r == "late" then late = late + 1 end end
  eq(late, 1, "counted as late")
  eq(e:waitLimit(), 10, "each close look now waits 2 s longer than the latest late answer")
  e:onEvent("COMMODITY_SEARCH_RESULTS_UPDATED", 300, nil, 9.5)
  check(e.dealByKey["c300"] ~= nil, "the cloth is read as the current look")
  e:onEvent("COMMODITY_SEARCH_RESULTS_UPDATED", 777, nil, 10)                  -- an answer to a search we never sent
  eq(#e:deals(), 2, "is ignored")
end)

test("a new single-item deal holds the scan for one press, which buys at once", function()
  local w = world()
  local e = Engine.new(w.api, DATA, w.env)
  e:start(0)
  w.items[200] = { auction(4, 3000), auction(99, 9000) }
  w.commodity[100] = { level(300, 5), level(900, 50) }
  w.browse, w.full = { row(200, 3000), row(100, 300) }, true
  e:onEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", nil, nil, 1)
  e:onEvent("ITEM_SEARCH_RESULTS_UPDATED", { itemID = 200 }, nil, 2)
  eq(e.state, "hold", "the scan waits")
  eq(e.hold.key, "i4", "on the sword")
  check(e:ready(e.dealByKey.i4, 3), "ready to buy")
  w.click = true check(e:buy(e.dealByKey.i4, 3), "one press") w.click = false
  eq(w.bid and w.bid[1], 4, "buys it straight away")
  e:onEvent("AUCTION_HOUSE_PURCHASE_COMPLETED", 4, nil, 4)
  eq(e.current and e.current.itemID, 100, "then the scan goes on")

  local w2 = world()
  local e2 = Engine.new(w2.api, DATA, w2.env)
  e2:start(0)
  w2.items[200] = { auction(4, 3000), auction(99, 9000) }
  w2.browse, w2.full = { row(200, 3000), row(100, 300) }, true
  e2:onEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", nil, nil, 1)
  e2:onEvent("ITEM_SEARCH_RESULTS_UPDATED", { itemID = 200 }, nil, 2)
  e2:tick(5) eq(e2.state, "hold", "still holding inside its time")
  e2:tick(10.5) eq(e2.current and e2.current.itemID, 100, "nobody pressed: the scan goes on")
  w2.browse = { row(200, 3000) }
  e2:tick(30) w2.items[200] = { auction(4, 3000), auction(99, 9000) }
  sweep(w2, e2, { row(200, 3000) }, 40)
  eq(w2.logged("deal"), 1, "the same deal seen again")
  check(e2.state ~= "hold", "does not hold the scan a second time")
end)

test("a deal from an older search is checked by the first press and bought by the second", function()
  local w = world()
  local e = Engine.new(w.api, DATA, w.env)
  e:start(0)
  w.items[200] = { auction(4, 3000), auction(99, 9000) }
  w.items[400] = { auction(9, 1000), auction(98, 6000) }
  sweep(w, e, { row(200, 3000), row(400, 1000) }, 5)                         -- the ring was searched last
  local sword = e.dealByKey.i4
  check(not e:ready(sword, 6), "the sword is not in the game's latest search")
  w.click = true
  eq(e:buy(sword, 6), "check", "the first press checks")
  w.click = false
  eq(w.count("PlaceBid"), 0, "and buys nothing")
  eq(w.searched.itemID, 200, "it searches the sword again")
  e:onEvent("ITEM_SEARCH_RESULTS_UPDATED", { itemID = 200 }, nil, 7)
  eq(e.state, "hold", "still there: held for the next press")
  w.click = true check(e:buy(e.dealByKey.i4, 8), "the second press") w.click = false
  eq(w.bid and w.bid[1], 4, "buys it")

  local w2 = world()
  local e2 = Engine.new(w2.api, DATA, w2.env)
  e2:start(0)
  w2.items[200] = { auction(4, 3000), auction(99, 9000) }
  w2.items[400] = { auction(9, 1000), auction(98, 6000) }
  sweep(w2, e2, { row(200, 3000), row(400, 1000) }, 5)
  w2.click = true e2:buy(e2.dealByKey.i4, 6) w2.click = false
  w2.items[200] = { auction(5, 7000) }                                         -- somebody bought it meanwhile
  e2:onEvent("ITEM_SEARCH_RESULTS_UPDATED", { itemID = 200 }, nil, 7)
  eq(e2.dealByKey.i4, nil, "gone from the list")
  eq(w2.logged("gone"), 1, "logged as taken by someone else")
  check(e2.state ~= "hold", "nothing to hold")
end)

test("the game's database error keeps the deal and makes the next press check it first", function()
  local w = world()
  local e = Engine.new(w.api, DATA, w.env)
  e:start(0)
  w.items[200] = { auction(4, 3000), auction(99, 9000) }
  w.browse, w.full = { row(200, 3000) }, true
  e:onEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", nil, nil, 1)
  e:onEvent("ITEM_SEARCH_RESULTS_UPDATED", { itemID = 200 }, nil, 2)
  w.click = true e:buy(e.dealByKey.i4, 3) w.click = false
  e:onEvent("AUCTION_HOUSE_SHOW_ERROR", 10, nil, 3.5)
  eq(w.logged("missed"), 0, "not decided at once")
  e:tick(6)                                                                   -- 2 s later, the gold is still there
  local miss = w.log[#w.log]
  eq(miss.e, "missed", "logged as missed")
  check(tostring(miss.why):find("fresh search", 1, true), "with the error in words: " .. tostring(miss.why))
  check(e.dealByKey.i4 ~= nil, "the deal stays")
  check(not e:ready(e.dealByKey.i4, 4), "and must be checked again")
  w.click = true eq(e:buy(e.dealByKey.i4, 4), "check", "so the next press checks") w.click = false
end)

test("a purchase is counted as bought when the gold left, whatever error the game showed", function()
  local w = world(100000)
  local e = Engine.new(w.api, DATA, w.env)
  e:start(0)
  w.items[200] = { auction(4, 3000), auction(99, 9000) }
  w.browse, w.full = { row(200, 3000) }, true
  e:onEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", nil, nil, 1)
  e:onEvent("ITEM_SEARCH_RESULTS_UPDATED", { itemID = 200 }, nil, 2)
  w.click = true e:buy(e.dealByKey.i4, 3) w.click = false
  e:onEvent("AUCTION_HOUSE_SHOW_ERROR", 10, nil, 3.2)
  w.money = 100000 - 3000                                                     -- but it went through
  e:tick(5.5)
  eq(w.logged("bought"), 1, "bought")
  eq(w.book.stock[200] and w.book.stock[200].q, 1, "and in the book, so it can be sold")

  local w2 = world()
  local e2 = Engine.new(w2.api, DATA, w2.env)
  e2:start(0)
  w2.items[200] = { auction(4, 3000), auction(99, 9000) }
  w2.browse, w2.full = { row(200, 3000) }, true
  e2:onEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", nil, nil, 1)
  e2:onEvent("ITEM_SEARCH_RESULTS_UPDATED", { itemID = 200 }, nil, 2)
  w2.click = true e2:buy(e2.dealByKey.i4, 3) w2.click = false
  e2:onEvent("ITEM_PURCHASED", 200, nil, 3.3)
  eq(w2.logged("bought"), 1, "the game's item-purchased signal counts too")
end)

test("several identical units in one row: the resale has to undercut that row, not the one above", function()
  local w = world()
  local e = Engine.new(w.api, DATA, w.env)
  e:start(0)
  w.items[200] = { auction(4, 3000, { quantity = 5 }), auction(5, 7000) }      -- five swords at 3000, then one at 7000
  sweep(w, e, { row(200, 3000) }, 5)
  eq(#e:deals(), 0, "not a deal: resold just under 3000 it loses")
  eq(w.logged("thin"), 1, "logged as no room to resell")
  local w2 = world()
  local e2 = Engine.new(w2.api, DATA, w2.env)
  e2:start(0)
  w2.items[200] = { auction(4, 3000, { quantity = 12 }), auction(5, 7000) }    -- more cheap units than half a day's sales
  sweep(w2, e2, { row(200, 3000) }, 5)
  eq(w2.logged("fell"), 1, "that is the price, not a slip")
end)

test("a deal must leave 15% of its cost at the careful price, not just the smallest profit", function()
  local w = world()
  local e = Engine.new(w.api, DATA, w.env)
  e:start(0)
  w.items[200] = { auction(4, 4500), auction(5, 5300) }                       -- 5300 x 0.95 - 4500 = 535: 12%
  sweep(w, e, { row(200, 4500) }, 5)
  eq(#e:deals(), 0, "too thin")
  local w2 = world()
  local e2 = Engine.new(w2.api, DATA, w2.env)
  e2:start(0)
  w2.items[200] = { auction(4, 4500), auction(5, 5800) }                      -- 5800 x 0.95 - 4500 = 1010: 22%
  sweep(w2, e2, { row(200, 4500) }, 5)
  eq(#e2:deals(), 1, "enough")
end)

test("pooled goods: cheap units you cannot take are counted as listings ahead of your resale", function()
  local w = world(100000)
  local e = Engine.new(w.api, DATA, w.env)
  e:start(0)
  -- 200 sold a day: at most 20 bought. 5 at 300 and 15 of the 30 at 350 are taken; 15 at 350 stay listed
  w.commodity[100] = { level(300, 5), level(350, 30), level(450, 500) }
  sweep(w, e, { row(100, 300) }, 5)
  eq(#e:deals(), 0, "not a deal: your relisting would sit behind 15 units at 350")
  eq(w.logged("thin"), 1, "logged as no room to resell")
  local poor = world(1000)                                                    -- 10 s: half of it buys 10 of 100 cheap units
  local e2 = Engine.new(poor.api, DATA, poor.env)
  e2:start(0)
  poor.commodity[300] = { level(50, 100), level(130, 100) }
  sweep(poor, e2, { row(300, 50) }, 5)
  eq(#e2:deals(), 0, "buying 10 of 100 identical cheap units is no deal")
end)

test("three silent looks in a row start the round again; a timed-out look says if the game held results", function()
  local w = world()
  local e = Engine.new(w.api, DATA, w.env)
  e:start(0)
  w.items[200] = { auction(4, 3000), auction(5, 9000) }                       -- the game holds results for the sword
  w.browse, w.full = { row(100, 300), row(300, 50), row(200, 3000), row(400, 1000) }, true
  e:onEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", nil, nil, 1)
  local browses = w.count("SendBrowseQuery")
  e:tick(8)
  local t = w.log[#w.log]
  eq(t.id, 200, "the sword is looked at first") eq(t.e, "timeout", "and timed out") eq(t.have, 2, "while the game held its 2 results")
  e:tick(15) e:tick(22)
  eq(w.logged("timeout"), 3, "three in a row")
  eq(w.logged("stalled"), 1, "noticed as a stall")
  eq(e.state, "wait", "the round is dropped")
  eq(#e.queue, 0, "with what was left of it")
  e:tick(26)
  eq(w.count("SendBrowseQuery"), browses, "not before the pause")
  e:tick(27.5)
  eq(w.count("SendBrowseQuery"), browses + 1, "then a fresh sweep")

  local w2 = world()                                                          -- an answer in between resets the count
  local e2 = Engine.new(w2.api, DATA, w2.env)
  e2:start(0)
  w2.browse, w2.full = { row(100, 300), row(300, 50), row(200, 3000), row(400, 1000) }, true
  e2:onEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", nil, nil, 1)
  e2:tick(8) e2:tick(15)
  local id = e2.current.itemID
  if DATA[id][6] == 1 then e2:onEvent("COMMODITY_SEARCH_RESULTS_UPDATED", id, nil, 16)
  else e2:onEvent("ITEM_SEARCH_RESULTS_UPDATED", { itemID = id }, nil, 16) end
  if e2.state == "hold" then e2.hold.untilT = -1 e2:tick(16) end
  e2:tick(23)
  eq(w2.logged("stalled"), 0, "two, an answer, one more: no stall")
end)

test("your post goes ahead even while the scan keeps the game busy; the scan waits its turn", function()
  local w, e = boughtHerb()
  w.bags[100] = 5
  round(w, e, { row(100, 500) }, 40)
  local o = e:sales()[1]
  e:tick(44)                                                                  -- rest over: the next sweep is under way
  w.ready = false                                                             -- the game is busy answering the scan
  w.click = true
  local ok, why = e:post(o, 44.5)
  w.click = false
  check(ok, "posted although the game said it was busy: " .. tostring(why))
  eq(#w.posts, 1, "the post was sent")
  w.ready = true
  e:onEvent("AUCTION_HOUSE_AUCTION_CREATED", 80, nil, 45)
  eq(e:listed()[100].q, 5, "listed")
  local browses = w.count("SendBrowseQuery")
  e:tick(46) e:tick(49)
  eq(w.count("SendBrowseQuery"), browses + 1, "then the scan carries on")
  -- the scan's own requests wait for the moment your press needs
  local sent = false
  e:yield(60)
  e.now = 60
  e:send(function() sent = true end)
  e:onEvent("AUCTION_HOUSE_THROTTLED_SYSTEM_READY", nil, nil, 61)
  e:tick(62)
  check(not sent, "held back for the moment after your press")
  e:tick(63.5)
  check(sent, "then sent")
end)

test("a post that cannot go ahead says why", function()
  local w, e = boughtHerb()
  local ok, why = e:post(nil, 30)
  check(not ok and why, "nothing to post: " .. tostring(why))
  w.bags[100] = 5
  round(w, e, { row(100, 500) }, 40)
  local o = e:sales()[1]
  w.bags[100] = 2
  ok, why = e:post(o, 41)
  check(not ok and tostring(why):find("only 2 of 5", 1, true), "too few in the bags: " .. tostring(why))
  w.bags[100] = 0
  ok, why = e:post(o, 41)
  check(not ok and tostring(why):find("not in your bags", 1, true), "none in the bags: " .. tostring(why))
  w.bags[100] = 5
  ok, why = e:post(o, 300)
  check(not ok and tostring(why):find("price is old", 1, true), "an old price: " .. tostring(why))
  check(e.current and e.current.sell and e.current.itemID == 100, "and it is worked out again at once")
  w.commodity[100] = { level(310, 150), level(480, 40) }
  e:onEvent("COMMODITY_SEARCH_RESULTS_UPDATED", 100, nil, 301)
  ok, why = e:post(e:sales()[1], 302)
  check(not ok and tostring(why):find("held", 1, true), "a held item: " .. tostring(why))
end)

test("deals beyond your purse are still looked at, shown greyed, and what more gold would make is measured", function()
  local w = world(1000)                                                       -- 10 s, half of it for one deal
  local e = Engine.new(w.api, DATA, w.env)
  e:start(0)
  w.items[200] = { auction(4, 3000), auction(5, 7000) }                       -- the sword costs 30 s
  w.commodity[300] = { level(50, 10), level(130, 100) }                       -- cloth: 10 at 50, all affordable
  sweep(w, e, { row(200, 3000), row(300, 50) }, 5)
  eq(w.searched and w.searched.itemID, 200, "the sword was looked at, after the cloth")
  local sword = e.dealByKey.i4
  check(sword and sword.poor, "the sword is a deal you cannot afford")
  eq(w.logged("deal"), 1, "only the cloth counts as a deal you can take")
  eq(w.logged("purse"), 1, "the sword is counted as beyond your purse")
  local t for _, x in ipairs(w.log) do if x.e == "purse" then t = x end end
  eq(t.g, sword.paper, "with what it would have left")
  eq(e.state ~= "hold" and 1 or 0, 1, "the scan does not wait on a deal you cannot buy")

  local w2 = world(4000)                                                      -- 40 s: 20 s per deal
  local e2 = Engine.new(w2.api, DATA, w2.env)
  e2:start(0)
  w2.commodity[100] = { level(300, 20), level(500, 40) }                     -- 20 herbs at 300; 20 s buys 6
  sweep(w2, e2, { row(100, 300) }, 5)
  local d = e2.dealByKey.c100
  check(d and d.poor, "6 of 20 leaves 14 cheap ones ahead of you: only the whole lot is a deal, and it needs more gold")
  eq(d and d.qty, 20, "shown for all 20")
end)

test("sale money reaching the mailbox is told once", function()
  local w, e, r = listedHerb()
  w.owned = { { auctionID = 77, itemKey = { itemID = 100 }, status = 1, quantity = 5, timeLeftSeconds = 3600 } }
  round(w, e, { row(100, 500) }, 100)
  local g, n = e:moneyArrived(200)
  eq(n, 0, "not yet")
  g, n = e:moneyArrived(3800)
  eq(n, 1, "now") eq(g, 2495 - 124 + 50, "the sale less the cut, with the deposit back")
  g, n = e:moneyArrived(3900)
  eq(n, 0, "and only once")
  e.now = 3900
  eq(e:ledger().mailedN, 1, "the ledger says it waits in the mailbox")
end)

test("vendor goods: the sweep keeps their live price, and the Vendor list ranks what resells for more", function()
  local w = world()
  -- [id] = { vendor price, worth, sale rate %, sold a day, name, where, limited }
  w.env.vendors = { [700] = { 200, 0, 0, 0, "Wildflowers", "Bernard Gump (Stormwind)", 0, 1, 1 },
                    [701] = { 300, 0, 0, 0, "Wine", "Nixxrax (Booty Bay)", 0, 0, 0 },
                    [702] = { 500, 0, 0, 0, "Thin Thing", "Somebody", 0, 1, 0 },
                    [703] = { 100, 0, 0, 0, "Unpriced", "Somebody", 0, 1, 0 } }
  -- what each resells for on your house, from its price table: { worth, sale rate %, sold a day }; 703 has none
  w.env.vendorLive = { [700] = { 475, 45, 6 }, [701] = { 945, 30, 45 }, [702] = { 520, 40, 3 } }
  local e = Engine.new(w.api, DATA, w.env)
  e:start(0)
  local function vrow(id, price, q)
    local r = row(id, price) r.totalQuantity = q return r
  end
  sweep(w, e, { vrow(700, 520, 12), vrow(700, 480, 3), row(100, 900) }, 5)      -- wine not listed at all
  eq(e.seen[700].p, 480, "the cheapest listing of the sweep") eq(e.seen[700].q, 15, "and all units listed")
  eq(e.seen[701].p, nil, "wine: none listed") eq(e.seen[701].q, 0, "zero units")
  local list = e:vendorDeals(5)
  eq(#list, 2, "two resell for more; the thin one does not")
  eq(list[1].id, 701, "wine first: more gold a day")
  eq(list[1].resale, 945, "none listed: priced at its worth") eq(list[1].how, "none listed", "and says so")
  local wf = list[2]
  eq(wf.resale, 475, "listed at 480, but never above its worth of 475")
  eq(wf.profit, math.floor(475 * 0.95) - 200, "after the cut, less the vendor's price")
  eq(wf.daily, math.floor(wf.profit * 6 * 0.10), "a day: a tenth of the item's daily sales (assumed)")
  -- at a vendor: only its goods, at its own price
  local here = e:vendorDeals(5, { [700] = { p = 250, avail = -1 } })
  eq(#here, 1, "only what this vendor sells") eq(here[1].buy, 250, "at what it really charges")
  -- a price read at a merchant earlier is used afterwards
  e.vendorPrices[701] = { p = 400, npc = "Nixxrax Fillamug", zone = "Booty Bay", t = 1 }
  local again = e:vendorDeals(6)
  local wine for _, d in ipairs(again) do if d.id == 701 then wine = d end end
  eq(wine.buy, 400, "the merchant's own price wins") eq(wine.where, "Nixxrax Fillamug (Booty Bay)", "and where it was")
  check(wine.confirmed, "and your own visit confirms it")
  e.vendorPrices[700] = { p = 200, npc = "Bernard Gump", zone = "Stormwind", t = 2, lim = 1, stock = 1 }   -- seen: 1 left
  e.vendorPrices[701].lim = 0                                                                            -- seen: unlimited
  local seenList = e:vendorDeals(7)
  local wf2, wi2
  for _, d in ipairs(seenList) do if d.id == 700 then wf2 = d elseif d.id == 701 then wi2 = d end end
  check(wf2.limited and wf2.stock == 1, "what you saw at the vendor decides: limited, 1 left")
  eq(wf2.suggest, 1, "and never more than is there")
  check(not wi2.limited, "and unlimited where you saw it so")
  local here2 = e:vendorDeals(8, { [700] = { p = 200, avail = 3 } })
  eq(here2[1].stock, 3, "at the vendor, its stock right now")
  check(list[2].confirmed, "wildflowers: seen in Forever by ForeverDB")
  check(list[2].resold and not list[1].resold, "only vendors sell the wildflowers: their sales are resales; not so the wine")
end)

test("with a small purse, the deal that brings its gold back soonest and grows it most comes first", function()
  local w = world(1000000)
  local e = Engine.new(w.api, DATA, w.env)
  e:start(0)
  -- herb: 200 sold a day, 5 at 300 (worth 600): back in about 5 / (200/24 x 0.5) + 1.25 = 2.45 h
  -- sword: 20 sold a day, one at 3000 (worth 8000): back in 1 / (20/24 x 0.5) + 1.25 = 3.65 h, but a far bigger margin
  -- ring: 15 sold a day, one at 3000 (worth 5000)
  w.commodity[100] = { level(300, 5), level(600, 100) }
  w.items[200] = { auction(4, 3000), auction(5, 9000) }
  w.items[400] = { auction(9, 3000), auction(10, 5000) }
  sweep(w, e, { row(100, 300), row(200, 3000), row(400, 3000) }, 5)
  local list = e:deals()
  eq(#list, 3, "three deals")
  local herb = e.dealByKey.c100
  check(math.abs(herb.hours - (5 / (200 / 24 * 0.5) + 1.25)) < 0.001, "herb: back in " .. tostring(herb.hours) .. " h")
  check(math.abs(herb.perHour - herb.paper / herb.total / herb.hours) < 1e-9, "per hour: margin over hours")
  for i = 2, #list do check(list[i - 1].perHour >= list[i].perHour, "fastest-growing first") end
  eq(list[1].itemID, 200, "the sword: 1.5x its cost in under four hours beats the herb's quick but thin margin")
  eq(list[3].itemID, 400, "the ring last: a third of the sword's margin, and slower")
end)

test("a spun wheel buys only fresh deals: an old one is looked at again first", function()
  local w = world()
  local e = Engine.new(w.api, DATA, w.env)
  e:start(0)
  w.commodity[100] = { level(300, 5), level(600, 100) }
  sweep(w, e, { row(100, 300) }, 5)
  local d = e.dealByKey.c100
  w.click = true
  eq(e:buy(d, 10, true), true, "confirmed 5 s ago: the key buys it")
  w.click = false
  e:onEvent("COMMODITY_PRICE_UNAVAILABLE", nil, nil, 11)                       -- (that purchase fell through)
  round(w, e, { row(100, 300) }, 15)                                           -- seen again at 15
  local again = e.dealByKey.c100
  w.click = true
  eq(e:buy(again, 60, true), "check", "45 s old: the key looks again instead of buying")
  local ok, why = e:buy(again, 60.2, true)
  check(not ok and tostring(why):find("still checking", 1, true), "further presses wait for the answer")
  w.click = false
  eq(w.count("StartCommoditiesPurchase"), 1, "no second purchase from those presses")
  w.commodity[100] = { level(300, 150), level(600, 100) }                     -- meanwhile the price fell for everyone
  e:onEvent("COMMODITY_SEARCH_RESULTS_UPDATED", 100, nil, 61)
  eq(e.dealByKey.c100, nil, "no longer a deal: it leaves the list")
  w.click = true
  local ok2, why2 = e:buy(again, 62, true)
  w.click = false
  check(not ok2 and tostring(why2):find("gone", 1, true), "and the next press buys nothing")
  eq(w.count("StartCommoditiesPurchase"), 1, "still one purchase")
  -- a click on the row's own Buy button is a choice made looking at the row: it is not held to the key's limit
  w.commodity[100] = { level(300, 5), level(600, 100) }
  round(w, e, { row(100, 300) }, 80)
  w.click = true
  eq(e:buy(e.dealByKey.c100, 130), true, "the button buys a 50 s old deal; the price is still held by the game's quote")
  w.click = false
end)

test("what you already hold or have listed of an item counts against buying more of it", function()
  local w = world()
  local e = Engine.new(w.api, DATA, w.env)
  e:start(0)
  w.book.stock[100] = { q = 18, c = 5400, n = "Herb", k = 1 }                -- 200 sold a day: a tenth is 20
  w.commodity[100] = { level(300, 2), level(600, 100) }
  sweep(w, e, { row(100, 300) }, 5)
  eq(e.dealByKey.c100 and e.dealByKey.c100.qty, 2, "only 2 more: 18 held, 20 is a day's share")
  w.book.stock[100].q = 20
  e.dealByKey = {}
  round(w, e, { row(100, 300) }, 70)
  eq(e.dealByKey.c100, nil, "none once you hold a day's share")
  eq(w.logged("enough"), 1, "counted")
  e:newRecord({ a = 5, id = 200, n = "Sword", q = 2, p = 7000, c = 6000, d = 0, at = 1, dur = 24, k = 0, st = "up" })
  w.items[200] = { auction(4, 3000), auction(5, 9000) }
  round(w, e, { row(200, 3000) }, 140)
  eq(e.dealByKey.i4, nil, "a sword: two listed already is a day's share of 20 sold a day")
end)

test("a search of yours in the game's Buy tab: the sweep under way is dropped, not read, and the next waits", function()
  local w = world()
  local e = Engine.new(w.api, DATA, w.env)
  e:start(0)
  w.items[200] = { auction(4, 3000), auction(5, 9000) }
  sweep(w, e, { row(200, 3000) }, 5)                                           -- a deal on the sword
  e.hold = nil e.state = "wait"
  e:tick(10)                                                                   -- next sweep starts
  eq(e.state, "sweep", "sweeping")
  local browses = w.count("SendBrowseQuery")
  e:yourBrowse(11)                                                             -- you search "linen" in the Buy tab
  eq(e.state, "wait", "the sweep is dropped")
  w.browse, w.full = { row(2589, 40) }, true                                   -- your results arrive
  e:onEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", nil, nil, 12)
  check(e.dealByKey.i4 ~= nil, "your results are not read as the whole house: the sword deal stays")
  eq(w.logged("gone"), 0, "nothing is called gone")
  e:tick(30)
  eq(w.count("SendBrowseQuery"), browses, "no sweep while you look at your results")
  e:tick(42)
  eq(w.count("SendBrowseQuery"), browses + 1, "then the sweep goes on")
end)

test("at Blackwater nothing is bought for resale or offered for sale, and your house's auctions are left alone", function()
  local w = world(100000)
  local e = Engine.new(w.api, DATA, w.env)
  -- an auction up on your house, and goods in your bags
  local r = e:newRecord({ id = 100, n = "Herb", q = 5, p = 700, c = 2000, d = 10, at = 0, dur = 24, k = 1, st = "up", a = 77,
    key = { itemID = 100, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 } })
  w.book.stock[200] = { q = 1, c = 3000, n = "Sword", w = 8000, s = 20, k = 0, key = { itemID = 200, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 } }
  w.bags[200] = 1
  e:setHouse("blackwater") e:start(0)
  w.items[200] = { auction(4, 3000), auction(5, 9000) }                       -- a sword deal by your house's prices
  w.browse, w.full = { row(200, 3000) }, true
  e:onEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", nil, nil, 1)
  eq(next(e.dealByKey), nil, "no deals at Blackwater")
  eq(w.count("SendSearchQuery"), 0, "nothing searched: neither deals nor your goods")
  eq(next(e.offers), nil, "nothing offered for sale")
  eq(e.watch[200], nil, "Blackwater's prices are not your house's: the Watch tab is not fed from them")
  w.owned = {}
  e:readOwned(100)
  eq(r.st, "up", "your house's auction is not 'gone' because Blackwater's list lacks it")
end)

test("held goods are searched only by the game's own key from the sweep; unlisted ones are priced without a search", function()
  local w = world(100000)
  local e = Engine.new(w.api, DATA, w.env)
  -- a bag held with a made-up key (item level 0), as /fs add once stored it
  w.book.stock[200] = { q = 1, c = 3000, n = "Sword", w = 8000, s = 20, k = 0,
                        key = { itemID = 200, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 } }
  w.bags[200] = 1
  e:start(0)
  local listedRow = row(200, 7000) listedRow.itemKey.itemLevel = 33     -- the game's key, as the sweep lists it
  w.items[200] = { auction(5, 7000) }
  w.browse, w.full = { listedRow }, true
  e:onEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", nil, nil, 1)
  eq(e.current and e.current.sell and e.current.itemKey.itemLevel, 33, "searched with the sweep's key, not the stored one")
  -- nobody lists the ring: priced with no search at all
  local w2 = world(100000)
  local e2 = Engine.new(w2.api, DATA, w2.env)
  w2.book.stock[400] = { q = 1, c = 1000, n = "Ring", w = 5000, s = 15, k = 0, key = { itemID = 400, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 } }
  w2.bags[400] = 1
  e2:start(0)
  w2.browse, w2.full = {}, true
  e2:onEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", nil, nil, 1)
  eq(w2.count("SendSearchQuery"), 0, "no search for it")
  check(e2.offers[400] ~= nil, "and still priced for the Sell tab")
  eq(e2.offers[400] and e2.offers[400].price, 6250, "at the ceiling of its worth, nothing listed to undercut")
  -- a held item whose search once went unanswered is priced without one afterwards
  local w3 = world(100000)
  local e3 = Engine.new(w3.api, DATA, w3.env)
  w3.book.stock[200] = { q = 1, c = 3000, n = "Sword", w = 8000, s = 20, k = 0, key = { itemID = 200, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 } }
  w3.bags[200] = 1
  e3:start(0)
  w3.browse, w3.full = { row(200, 7000) }, true
  e3:onEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", nil, nil, 1)
  e3:tick(9)                                                                   -- no answer
  check(e3.badSell[200], "remembered")
  local sent = w3.count("SendSearchQuery")
  e3.state, e3.current, e3.queue = "wait", nil, {}
  e3:tick(20)
  w3.browse, w3.full = { row(200, 7000) }, true
  e3:onEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", nil, nil, 21)
  check(not (e3.current and e3.current.sell and e3.current.itemID == 200), "not searched again")
  check(e3.offers[200] ~= nil, "priced without a search")
end)

test("the deposit you can expect to lose is taken off a deal", function()
  local w = world(100000)
  w.env.sell = { [200] = 1000 }                                                -- a vendor pays 10 s for the sword
  local e = Engine.new(w.api, DATA, w.env)
  e:start(0)
  w.items[200] = { auction(4, 3000), auction(5, 9000) }
  sweep(w, e, { row(200, 3000) }, 5)
  local d = e.dealByKey.i4
  local dep = math.floor(1000 * 5 / 100 * 24 / 2)                            -- 60% of the vendor price for 24 h
  eq(d and d.paper, math.floor(8000 * 0.95) - 3000 - math.floor(dep * (1 - 0.50)), "a 50% sale rate: half the deposit expected lost")
end)

test("one progress bar for the whole round: the sweep's part, then the close looks, never running back", function()
  local w = world()
  local e = Engine.new(w.api, DATA, w.env)
  e:start(0)
  w.browse = { row(999, 5) }
  e:onEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", nil, nil, 1)           -- page 1, asks for more
  local p1, phase1, done1, total1 = e:progress(1)
  eq(phase1, "sweep", "first the sweep") eq(done1, 1, "one page") eq(total1, nil, "no earlier sweep: no total yet")
  check(p1 > 0 and p1 < 0.5, "no round yet to say how long a sweep takes: the sweep fills half the bar at most")
  w.full = true
  w.items[200] = { auction(4, 3000), auction(5, 9000) }
  w.items[400] = { auction(9, 3000), auction(10, 5000) }
  e:onEvent("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", { row(200, 3000), row(400, 3000) }, nil, 2)
  local p2, phase2, done2, total2 = e:progress(2)
  eq(phase2, "check", "then the close looks") eq(done2, 1, "the first") eq(total2, 2, "of two")
  check(p2 >= 0.5 and p2 > p1, "and the bar goes on from where the sweep left it: " .. p2)
  eq(e.round.candidates, 2, "two cheap listings found by the sweep")
  e:onEvent("ITEM_SEARCH_RESULTS_UPDATED", { itemID = e.current.itemID }, nil, 3)
  if e.state == "hold" then e.hold.untilT = -1 e:tick(3) end
  local p3 = e:progress(3)
  check(p3 >= p2, "one look further, never back")
  eq(e.lastPages, 1, "the sweep took one page more than the first")
end)

test("what a round found is kept for the Deals tab: how many cheap listings were checked, and why the others were no deals", function()
  local w = world(1000000)
  local e = Engine.new(w.api, DATA, w.env)
  e:start(0)
  w.commodity[100] = { level(300, 150), level(700, 50) }                    -- the herb's whole price fell
  w.commodity[300] = { level(60, 5), level(140, 40) }                       -- the cloth: a deal
  w.items[200] = { auction(4, 3000), auction(5, 3100) }                     -- the sword: next listing too close
  sweep(w, e, { row(100, 300), row(300, 60), row(200, 3000) }, 5)
  local r = e.lastRound
  check(r ~= nil and e.round == nil, "the round is over and kept")
  eq(r.candidates, 3, "three cheap listings") eq(r.checked, 3, "all three checked")
  eq(r.v.fell, 1, "one whose price fell") eq(r.v.thin, 1, "one with no room under the next listing") eq(r.v.deal, 1, "one deal")
  -- the next round: the herb and the sword are unchanged, so they are not looked at again, and the round says so
  e:tick(60) sweep(w, e, { row(100, 300), row(300, 60), row(200, 3000) }, 60)
  eq(e.lastRound.same, 2, "two cheap listings unchanged since their check") eq(e.lastRound.candidates, 1, "one looked at again")
end)

test("vendor buys of earlier versions, filled in from the log, are kept only while in the bags", function()
  local w = world()
  local e = Engine.new(w.api, DATA, w.env)
  w.book.vend[600] = { q = 30, n = "Meat", fromLog = true }
  w.book.vend[601] = { q = 2, n = "Tooth", fromLog = true }
  w.bags[601] = 2
  local l = e:vendorHeld()
  eq(#l, 1, "the meat is no longer in the bags: sold before, dropped") eq(l[1].name, "Tooth", "the tooth is listed")
end)

test("the Watch tab: slower sellers start switched off, your switch decides, and switched-off items get no close look", function()
  DATA[700] = { 400, 600, 28, 6, "Slow Herb", 1, 1 }                         -- a slower seller: off until switched on
  local w = world(100000)
  local e = Engine.new(w.api, DATA, w.env)
  check(e:watched(100) and not e:watched(700), "the table decides first")
  e:start(0)
  w.commodity[100] = { level(300, 5), level(700, 50) }
  w.commodity[700] = { level(300, 1), level(700, 50) }                       -- one cheap unit: more would be "the price fell"
  sweep(w, e, { row(100, 300), row(700, 300) }, 5)
  check(e.dealByKey.c100 ~= nil, "the herb in the search is a deal")
  eq(e.dealByKey.c700, nil, "the slow herb is not looked at")
  eq(e.watch[700] and e.watch[700].p, 300, "but its cheapest listing is recorded")
  eq(e.watch[100] and e.watch[100].v, "deal", "and what the herb's close look found")
  e:setWatched(700, true) e:setWatched(100, false)
  check(w.env.pick[700] == true and w.env.pick[100] == false, "your switches are kept")
  e.dealByKey = {}
  e:tick(100) sweep(w, e, { row(100, 300), row(700, 300) }, 101)
  check(e.dealByKey.c700 ~= nil, "switched on: searched, and one unit may be bought although a tenth of 6 a day is none")
  eq(e.dealByKey.c100, nil, "switched off: not searched")
  e:setWatched(100, true)
  eq(w.env.pick[100], nil, "a switch back to the table's choice is forgotten")
  local on = e:watchList(200, "on")
  local off = e:watchList(200, "off")
  eq(#on + #off, 5, "every item of the table is on one list or the other")
  eq(#e:watchList(200, "all"), 5, "or on the whole list")
  DATA[700] = nil
end)

test("the Watch tab: units gone between sweeps are added up, without your own buys, and only from close sweeps", function()
  local w = world(1000000)
  local e = Engine.new(w.api, DATA, w.env)
  e:start(0)
  local function r(q) return row(300, 500, { totalQuantity = q }) end    -- cloth, never cheap: no close looks
  sweep(w, e, { r(100) }, 0)
  e:tick(70) sweep(w, e, { r(90) }, 70)                                      -- 10 gone in 70 s
  eq(e.watch[300].g, 10, "10 gone") eq(e.watch[300].s, 70, "over 70 s of sweeps")
  e.mineBought[300] = 4                                                      -- you bought 4 of them
  e:tick(140) sweep(w, e, { r(80) }, 140)
  eq(e.watch[300].g, 16, "6 more: your 4 are not counted")
  e:tick(150) sweep(w, e, { r(95) }, 150)                                    -- more listed: nothing gone
  eq(e.watch[300].g, 16, "new listings are not negative sales")
  e:tick(2000) sweep(w, e, { r(50) }, 2000)                                  -- half an hour later: too far apart to compare
  eq(e.watch[300].g, 16, "sweeps far apart are not compared")
  eq(e.watch[300].q, 50, "but the units listed are the latest")
  local l = e:watchList(2000, "all")
  local x for _, i in ipairs(l) do if i.id == 300 then x = i end end
  eq(x and x.gone, nil, "under half an hour of sweeps compared: no rate yet")
  e.watch[300].s = 3600
  l = e:watchList(2000, "all")
  for _, i in ipairs(l) do if i.id == 300 then x = i end end
  eq(x and math.floor(x.gone + 0.5), 16 * 24, "16 in an hour: 384 a day")
end)

test("a listing a close look found no deal in is not looked at again until it changes, or for 10 minutes", function()
  local w = world(100000)
  local e = Engine.new(w.api, DATA, w.env)
  e:start(0)
  w.commodity[100] = { level(300, 150), level(700, 50) }                    -- 150 cheap of 200 a day: the price fell
  sweep(w, e, { row(100, 300) }, 5)
  eq(e.watch[100].v, "fell", "the look found the price fell")
  local looks = w.count("SendSearchQuery")
  e:tick(70) sweep(w, e, { row(100, 300) }, 70)
  eq(w.count("SendSearchQuery"), looks, "the same listing next round: no look")
  eq(e.unchanged, 1, "counted as saved")
  e:tick(140) sweep(w, e, { row(100, 300, { totalQuantity = 12 }) }, 140)
  eq(w.count("SendSearchQuery"), looks, "more units at the same fallen price: still no room, no look")
  e:tick(200) sweep(w, e, { row(100, 300, { totalQuantity = 8 }) }, 200)
  eq(w.count("SendSearchQuery"), looks + 1, "a fifth of the units gone: looked at again")
  e:tick(260) sweep(w, e, { row(100, 300, { totalQuantity = 8 }) }, 260)
  eq(w.count("SendSearchQuery"), looks + 1, "unchanged again: no look")
  e:tick(900) sweep(w, e, { row(100, 300, { totalQuantity = 8 }) }, 900)
  eq(w.count("SendSearchQuery"), looks + 2, "ten minutes on: looked at again")
  w.commodity[100] = { level(300, 5), level(700, 50) }
  e:tick(960) sweep(w, e, { row(100, 299) }, 960)
  check(e.dealByKey.c100 ~= nil, "a cheaper listing is looked at at once, and here it is a deal")
end)

test("goods in your bags that no sweep has priced yet are listed as waiting", function()
  local w = world(100000)
  local e = Engine.new(w.api, DATA, w.env)
  w.book.stock[100] = { q = 1, c = 100, n = "Herb", w = 600, s = 200, k = 1, key = { itemID = 100, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 } }
  eq(#e:unpriced(), 0, "in the mail: not listed as waiting (the mail line says it)")
  w.bags[100] = 1
  eq(#e:unpriced(), 1, "in your bags, before a sweep: waiting") eq(e:unpriced()[1].cost, 100, "at its cost")
  e:start(0)
  w.browse, w.full = {}, true
  e:onEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", nil, nil, 1)            -- nobody lists it: priced with no search
  eq(#e:unpriced(), 0, "priced after the sweep") check(e.offers[100] ~= nil, "on the Sell tab")
end)

test("several single items: after one is posted the next is offered at once, at the same price", function()
  local w = world()
  local e = Engine.new(w.api, DATA, w.env)
  w.book.stock[200] = { q = 3, c = 9000, n = "Sword", w = 8000, s = 20, k = 0, key = { itemID = 200, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 } }
  w.bags[200] = 3
  e:start(0)
  w.items[200] = { auction(5, 7000) }
  sweep(w, e, { row(200, 7000) }, 5)
  local o = e:sales()[1]
  eq(o and o.qty, 1, "one auction at a time") eq(o and o.price, 6999, "just under the rival")
  for n = 1, 3 do
    local x = e:sales()[1]
    check(x ~= nil, "sword " .. n .. " is offered without waiting for a round")
    if not x then break end
    eq(x.price, 6999, "at the same price")
    w.click = true e:post(x, 5 + n) w.click = false
    w.bags[200] = 3 - n
    e:onEvent("AUCTION_HOUSE_AUCTION_CREATED", 500 + n, nil, 5 + n)
  end
  eq(w.count("PostItem"), 3, "three auctions") eq(w.book.stock[200], nil, "nothing left in the book")
  eq(#e:sales(), 0, "and nothing more offered")
end)

test("a vendor buy not in your bags and not in your mail was sold where Flippy did not see it", function()
  local w = world()
  local e = Engine.new(w.api, DATA, w.env)
  w.book.vend[601] = { q = 2, n = "Tooth", at = 0 }                         -- bought long ago
  w.book.vend[602] = { q = 1, n = "Vest", at = 0 }
  w.book.vend[603] = { q = 5, n = "Meat", at = 1000 }                       -- bought a moment ago
  e:mailItems({ [602] = 1 }, 1030)
  eq(w.book.vend[601], nil, "the tooth is in neither: sold, forgotten")
  check(w.book.vend[602] and w.book.vend[602].inMail, "the vest is in the mail")
  check(w.book.vend[603] ~= nil, "the meat, bought a minute ago, is kept: its mail may not be listed yet")
  e:mailItems(nil, 1100)
  check(w.book.vend[602] ~= nil, "a mailbox the game lists only in part decides nothing")
  local l = e:vendorHeld()
  eq(#l, 2, "two listed") check(l[1].inMail, "the vest, as in the mail")
end)

test("worth follows your sweeps down, never up: the median of hourly cheapest listings, not your own", function()
  local w = world(1000000)
  local e = Real.new(w.api, DATA, w.env, HELD)
  e:start(0)
  local t = 0
  local function at(rows) t = t + 60 e:tick(t) sweep(w, e, rows, t) end
  for _ = 1, 59 do at({ row(100, 450), row(300, 900) }) end                 -- the herb's price sits at 4s50c for an hour
  eq(e:worthOf(100), 600, "under an hour of sweeps: the table's worth")
  eq(e:maxBuyOf(100), math.floor(600 * 0.95 / 1.2), "and the most to pay worked out from it")
  for i = 1, 12 do at({ row(100, i == 5 and 100 or 450), row(300, 900) }) end   -- the next hour; a 1 s deal for one sweep
  eq(e:worthOf(100), 450, "two hours at 4s50c: worth follows the house down")
  eq(e:maxBuyOf(100), math.floor(450 * 0.95 / 1.2), "and Buys under is worked out again from it")
  eq(e:worthOf(300), 130, "the cloth listed at 9 s, dearer than its worth: worth is not raised")
  for _ = 1, 30 do at({ row(100, 300, { containsOwnerItem = true }), row(300, 900) }) end   -- only your own listing
  eq(e:worthOf(100), 450, "your own price is not the house's level")
  -- more than 12 hours later the old hours no longer count
  t = t + 13 * 3600
  at({ row(100, 450) })
  eq(e:worthOf(100), 600, "old hours forgotten: the table's worth again")
  local l = e:watchList(t, "all")
  local x for _, i in ipairs(l) do if i.id == 100 then x = i end end
  check(x and not x.lowered and x.tableWorth == 600, "the Watch tab says whose worth counts")
end)

test("what is waiting to sell: auctions up, goods held, and vendor buys, after the cut", function()
  local w = world()
  local e = Engine.new(w.api, DATA, w.env)
  e:newRecord({ id = 100, n = "Herb", q = 5, p = 700, c = 2000, d = 10, at = 0, dur = 24, k = 1, st = "up" })
  e:newRecord({ id = 100, n = "Herb", q = 2, p = 700, c = 800, d = 10, at = 0, dur = 24, k = 1, st = "sold" })   -- sold: not waiting
  w.book.stock[300] = { q = 10, c = 900, n = "Cloth", w = 130, s = 500, k = 1 }
  w.book.vend[601] = { q = 2, n = "Tooth", pays = 445 }
  local total, listed, held, vend = e:toSell()
  eq(listed, math.floor(700 * 5 * 0.95), "5 herbs up at 7 s, after the cut")
  eq(held, math.floor(130 * 10 * 0.95), "10 cloth at its worth, after the cut")
  eq(vend, 890, "2 teeth at what a vendor pays")
  eq(total, listed + held + vend, "all together")
end)

test("an undercut auction: keep it, or cancel and relist, counting the deposit a cancel loses", function()
  local w = world()
  w.env.sell = { [200] = 1000 }                                                -- the sword: a vendor pays 10 s
  local e = Engine.new(w.api, DATA, w.env)
  local function auctionUp(p, c, d, sold)
    return e:newRecord({ id = 200, n = "Sword", q = 1, p = p, c = c, d = d, at = 0, dur = 24, k = 0, st = "up", a = 9, s = sold, left = 20 * 3600, seenAt = 0 })
  end
  -- yours at 70 s cost 50 s with a 6 s deposit; a rival at 69 s, 1 ahead; 20 a day
  local r = auctionUp(7000, 5000, 600, 20)
  e.undercut[200] = { itemID = 200, theirs = 6900, ours = 7000, ahead = 1 }
  local x = e:relistCheck(r, 0)
  eq(x.price, 6899, "relist just under the rival") eq(x.lose, 600, "the deposit is lost")
  eq(x.relist, math.floor(6899 * 0.95) - 5000 - 600, "what relisting leaves after the lost deposit")
  eq(x.verdict, "wait", "16 buyers in the 20 h left, 1 ahead: keep it, it should still sell")
  -- a slow seller: 2 a day, 3 ahead
  r.s = 2
  e.undercut[200].ahead = 3
  eq(e:relistCheck(r, 0).verdict, "relist", "too few buyers before it ends: relist, it still leaves money")
  -- the rival is so cheap that a relist would not cover the goods and the lost deposit
  e.undercut[200].theirs = 5600
  x = e:relistCheck(r, 0)
  check(x.relist < 0, "5,599 after the cut is under 50 s + 6 s") eq(x.verdict, "loss", "keep it: relisting loses money")
  -- the game's cancel fee counts too
  w.cancelCost = 300
  e.undercut[200].theirs = 6900
  x = e:relistCheck(r, 0)
  eq(x.lose, 900, "deposit and fee")
  -- not undercut, or not up: nothing to say
  e.undercut[200].theirs = 7500
  eq(e:relistCheck(r, 0), nil, "not undercut")
end)

test("goods a vendor refuses: never vendor buys, and an earlier vendor buy of them goes back to the auction house", function()
  local w = world(100000)
  w.env.sell = { [600] = 250 }                                                -- the meat: a vendor pays 2s50c
  w.env.sellPrice = function(id) return 125 end                              -- the game's cache gives the powder a price too
  w.env.novendor = { [5530] = 1 }
  local e = Engine.new(w.api, DATA, w.env)
  eq(e:vendorPays(5530), nil, "Blinding Powder: no vendor price, whatever the game's cache says")
  eq(e:vendorPays(600), 125, "the meat: the game's own figure")
  e:start(0)
  w.browse, w.full = { row(5530, 110) }, true
  e:onEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", nil, nil, 1)
  eq(w.count("SendSearchQuery"), 0, "a listing under the powder's sell price is not a vendor buy")
  -- an earlier version bought 9 for a vendor and counted them sold at 1s25c
  local w2 = world(100000)
  w2.env.novendor = { [5530] = 1 }
  w2.book.history = { { e = "buy", id = 5530, q = 9, c = 990, t = 1 },
                      { e = "sale", id = 5530, q = 9, gross = 1125, cut = 0, cogs = 990, vend = 1, t = 1 } }
  w2.book.vend = { [5530] = { q = 9, n = "Blinding Powder", pays = 125 } }
  local e2 = Engine.new(w2.api, DATA, w2.env)
  local fixed = e2:fixNoVendor()
  eq(#fixed, 1, "one item put right") eq(fixed[1].held, 9, "all 9 back")
  eq(e2:ledger(nil).sq, 0, "the vendor sale is out of the ledger") eq(e2:ledger(nil).bc, 990, "the purchase stays")
  eq(w2.book.vend[5530], nil, "no longer on the vendor line")
  eq(w2.book.stock[5530] and w2.book.stock[5530].q, 9, "in the book for the auction house") eq(w2.book.stock[5530].c, 990, "at what they cost")
  eq(#e2:fixNoVendor(), 0, "done once")
end)

test("a search the game does not even send starts a fresh round at once, and says if a held deal came before", function()
  local w = world(100000)
  local e = Engine.new(w.api, DATA, w.env)
  e:start(0)
  e:onEvent("AUCTION_HOUSE_THROTTLED_MESSAGE_SENT", nil, nil, 0)          -- this game confirms what it sends
  -- a single item deal, then another candidate
  w.items[200] = { auction(70, 3000), auction(71, 9000) }
  w.browse, w.full = { row(200, 3000), row(400, 2500) }, true
  e:onEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", nil, nil, 1)
  e:onEvent("AUCTION_HOUSE_THROTTLED_MESSAGE_SENT", nil, nil, 1)
  e:onEvent("ITEM_SEARCH_RESULTS_UPDATED", { itemID = 200 }, nil, 1)
  eq(e.state, "hold", "a single-item deal: the scan holds for your press")
  e:tick(10)                                                                 -- nobody pressed; the next search goes out
  eq(e.state, "search", "the next look") local sweeps = w.count("SendBrowseQuery")
  e:tick(11)
  eq(e.state, "search", "a second later: still waiting")
  e:tick(12.5)                                                               -- no word from the game at all
  eq(e.state, "wait", "the game ignored it: a fresh round")
  eq(w.logged("ignored"), 1, "logged") check(w.log[#w.log].hold, "right after the held deal")
  e:tick(12.6)
  eq(w.count("SendBrowseQuery"), sweeps + 1, "at once, with no pause")
  -- a search the game sends but answers slowly is not 'ignored'
  local w2 = world(100000)
  local e2 = Engine.new(w2.api, DATA, w2.env)
  e2:start(0)
  e2:onEvent("AUCTION_HOUSE_THROTTLED_MESSAGE_SENT", nil, nil, 0)
  w2.browse, w2.full = { row(200, 3000) }, true
  e2:onEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", nil, nil, 1)
  e2:onEvent("AUCTION_HOUSE_THROTTLED_MESSAGE_SENT", nil, nil, 1.1)
  e2:tick(4)
  eq(e2.state, "search", "sent, no answer yet: still waiting, as before") eq(w2.logged("ignored"), 0, "not ignored")
end)

test("a book opened under another name is found by its auction numbers and merged, with a backup", function()
  local w = world()
  local books = {}
  local old = { stock = { [100] = { q = 2, c = 600, n = "Herb" } }, auctions = {}, history = {}, mailSeen = { m1 = 1 }, vend = {}, seq = 2 }
  old.auctions.r1 = { rk = "r1", a = 501, id = 200, n = "Sword", q = 1, p = 7000, c = 3000, d = 60, st = "up", at = 0 }
  old.auctions.r2 = { rk = "r2", a = 400, id = 100, n = "Herb", q = 5, p = 700, c = 2000, d = 10, st = "sold", gross = 3500, cut = 175 }
  old.history = { { e = "buy", id = 100, q = 7, c = 2600, t = 10 }, { e = "sale", id = 100, q = 5, gross = 3500, cut = 175, cogs = 2000, r = "r2", t = 20 } }
  books["Priest-Normal"] = old
  local other = { stock = {}, auctions = { r1 = { rk = "r1", a = 999, id = 300, st = "up" } }, history = {}, vend = {}, mailSeen = {} }
  books["Alt-Normal"] = other                                                 -- another character's: none of its auctions are on your list
  local now = { stock = {}, auctions = {}, history = { { e = "buy", id = 300, q = 1, c = 50, t = 30 } }, vend = {}, mailSeen = {}, seq = 1 }
  now.auctions.r1 = { rk = "r1", a = 777, id = 300, q = 1, p = 90, c = 50, d = 1, st = "up", at = 25 }
  books["Unknown-Normal"] = now
  w.env.book, w.env.books, w.env.who = now, books, "Unknown-Normal"
  local saved
  w.env.backup = function(key, copy) saved = { key = key, copy = copy } end
  local e = Engine.new(w.api, DATA, w.env)
  w.owned = { { auctionID = 501, itemKey = { itemID = 200 }, status = 0, quantity = 1, buyoutAmount = 7000, timeLeftSeconds = 3600 },
              { auctionID = 777, itemKey = { itemID = 300 }, status = 0, quantity = 1, buyoutAmount = 90, timeLeftSeconds = 3600 } }
  e:readOwned(100)
  eq(books["Priest-Normal"], nil, "the old book is merged away") check(books["Alt-Normal"] ~= nil, "the other character's stays")
  check(saved and saved.key == "Priest-Normal" and saved.copy.history[2].r == "r2", "a copy of it was kept first")
  local n = 0 for _ in pairs(now.auctions) do n = n + 1 end
  eq(n, 3, "its two records join this book's one")
  local sword for _, r in pairs(now.auctions) do if r.a == 501 then sword = r end end
  check(sword and sword.st == "up", "the sword is up, tracked again")
  eq(#now.history, 3, "the history joins, in time order") eq(now.history[1].t, 10, "oldest first")
  local sale = now.history[2]
  check(sale.r and now.auctions[sale.r] and now.auctions[sale.r].a == 400, "the sale still points at its record, under its new number")
  eq(now.stock[100].q, 2, "the goods held come too") eq(now.mailSeen.m1, 1, "and the mails already counted")
  eq(e:ledger(nil).sq, 5, "the ledger has the earlier sale again")
end)


-- ---------------------------------------------------------------- the shipped engine: what came after FlipScout

test("the most to pay: the item's margin tier and the deposit expected lost at the listing length you chose", function()
  local w = world()
  local DATA2 = { [100] = { 0, 600, 60, 200, "Herb", 1, 0, 15 }, [200] = { 0, 8000, 50, 20, "Sword", 0, 0, 30 } }
  w.env.sell = { [200] = 1000 }                                              -- a vendor pays 10 s for the sword
  local e = Real.new(w.api, DATA2, w.env, { duration = 2 })                  -- 8 h listings
  eq(e:maxBuyOf(100), math.floor(600 * 0.95 / 1.15), "a busy herb: 15% margin, no deposit")
  -- 8 h deposit: 5% of the vendor price x 8 / 2 = 200, lost half the time (50% sell) = 100
  eq(e:maxBuyOf(200), math.floor((8000 * 0.95 - 100) / 1.30), "a big-ticket sword: 30% margin, the deposit expected lost")
  e.opts.duration = 3                                                        -- 24 h: three times the deposit
  eq(e:maxBuyOf(200), math.floor((8000 * 0.95 - 300) / 1.30), "a longer listing costs more deposit")
  eq(e:itemMinMargin(100), 0.12, "the busy herb may leave 12% at the careful price")
  eq(e:itemMinMargin(200), 0.25, "the sword must leave 25%")
end)

test("your auctions are asked for on the first sweep and every Nth one after it (every one when N is 1)", function()
  local function asked(every, sweeps)
    local w = world()
    local e = Real.new(w.api, DATA, w.env, { undercutEvery = every })
    e.book.auctions.r1 = { rk = "r1", a = 5, id = 100, n = "Herb", q = 1, p = 500, c = 300, st = "up", h = "faction",
                           key = { itemID = 100, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 } }
    e.sweeps, e.queue = sweeps, {}
    e:queueBook(0)
    for _, c in ipairs(e.queue) do if c.owned then return true end end
    return false
  end
  check(asked(1, 1) and asked(1, 2) and asked(1, 7), "every sweep when N is 1")
  check(asked(3, 1) and not asked(3, 2) and not asked(3, 3) and asked(3, 4), "sweeps 1 and 4 when N is 3")
end)

test("the table that fits your auction house: each candidate's worth against your sweep's cheapest commodities", function()
  local A, B, seen = {}, {}, {}
  for id = 1, 50 do
    A[id] = { 0, 100, 60, 100, "c" .. id, 1, 0, 20 }
    B[id] = { 0, 200, 60, 100, "c" .. id, 1, 0, 20 }
    seen[id] = 105
  end
  A[60] = { 0, 10, 60, 100, "gear", 0, 0, 20 } B[60] = { 0, 105, 60, 100, "gear", 0, 0, 20 } seen[60] = 105   -- single items do not count
  A[61] = { 0, 10, 60, 100, "slow", 1, 1, 20 } B[61] = { 0, 105, 60, 100, "slow", 1, 1, 20 } seen[61] = 105   -- nor slower sellers
  local best, scores, counts = Real.matchHouse(seen, { { slug = "b", items = B }, { slug = "a", items = A } }, 40)
  eq(best and best.slug, "a", "listings at 1s05c fit the house whose worth is 1 s")
  eq(counts.a, 50, "only the 50 busy commodities compared")
  check(math.abs(scores.a - math.log(1.05)) < 1e-9 and scores.b > 0.6, "scores: how far off, as a log ratio")
  local few = {}
  for id = 1, 30 do few[id] = 105 end
  check(Real.matchHouse(few, { { slug = "a", items = A } }, 40) == nil, "too little of the house seen: no verdict")
end)

test("after a whole sweep the window may switch tables: a fresh round with the new prices, nothing bought on the old", function()
  local w = world(100000)
  local B = { [100] = { 0, 300, 60, 200, "Herb", 1, 0, 20 } }
  local seenArg, e
  w.env.onSweep = function(seen) seenArg = seen e:setData(B, { [1] = 5 }, 0.2, { [700] = { 1, 2, 3 } }) return true end
  e = Real.new(w.api, DATA, w.env, HELD)
  e:start(0)
  w.commodity[100] = { level(300, 5), level(700, 50) }
  sweep(w, e, { row(100, 300), row(200, 4000, { containsOwnerItem = true }), row(300, 90) }, 5)
  eq(seenArg[100], 300, "the window is given every item's cheapest listing") eq(seenArg[300], 90, "all of them")
  eq(seenArg[200], nil, "but not your own listing")
  eq(e.data, B, "the new table") eq(e.mats[1], 5, "its enchanting materials") eq(e.vendorLive[700][3], 3, "its vendor goods")
  eq(e.state, "wait", "a fresh round") eq(#e.queue, 0, "this round's looks dropped") eq(w.count("SendSearchQuery"), 0, "none sent")
  w.env.onSweep = function() return false end
  e:tick(10)
  sweep(w, e, { row(100, 200) }, 10)
  eq(w.count("SendSearchQuery"), 1, "the next round looks with the new prices")
end)

test("names: the game's own name for an item the table only numbers", function()
  local w = world()
  w.env.itemName = function(id) return id == 647 and "Destiny" or nil end
  local e = Real.new(w.api, { [647] = { 0, 4000000, 30, 3, "item 647", 0, 0, 30 }, [100] = DATA[100] }, w.env)
  eq(e:nameOf(647), "Destiny", "the game knows it") eq(e:nameOf(100), "Herb", "the table's name otherwise")
  w.env.itemName = function() return nil end
  eq(e:nameOf(647), "item 647", "not cached yet: the number")
end)

test("disenchanting: only gear your Enchanting skill can take apart, and none when the game will not say your skill", function()
  eq(Real.deSkillNeeded(20), 1, "up to level 20: 1") eq(Real.deSkillNeeded(21), 25, "21-25: 25") eq(Real.deSkillNeeded(26), 50, "26-30: 50")
  eq(Real.deSkillNeeded(60), 200, "56-60: 200") eq(Real.deSkillNeeded(61), 225, "61-65: 225")
  local skill
  local w = world(1000000)
  w.env.deReady = function() return true end
  w.env.deSkill = function() return skill end
  w.env.mats = { [16204] = 5000, [16203] = 20000, [14344] = 100000 }         -- Illusion Dust, Greater Eternal Essence, Large Brilliant Shard
  w.env.itemMeta = function(key) return 2, key.itemLevel, 0, 4, 1, "INVTYPE_CHEST", 2, "Vest", false end
  local function queued(level)
    local e = Real.new(w.api, DATA, w.env, HELD)
    e.opts.deEnabled = true
    e:start(0)
    e:considerDE({ itemKey = { itemID = 9000, itemLevel = level, itemSuffix = 0, battlePetSpeciesID = 0 }, minPrice = 5000, totalQuantity = 1 })
    return #e.queue, e.deStats.skill
  end
  skill = 150
  local n, beyond = queued(58)
  eq(n, 0, "a level 58 green needs 200: not offered at 150") eq(beyond, 1, "and counted as beyond your skill")
  skill = 225
  eq(queued(58), 1, "at 225 it is")
  skill = nil
  eq(queued(58), 0, "skill unknown: nothing offered")
end)


test("buying every unit listed is no deal until your own scans know the item's price: no listing above to check", function()
  -- the Lesser Mender's Potion case: 38 listed in all, every one cheap against the table's worth
  local w = world(1000000)
  local e = Engine.new(w.api, DATA, w.env, { dailyShare = 0.5 })               -- room to take all 38
  e:start(0)
  w.commodity[100] = { level(50, 38) }
  sweep(w, e, { row(100, 50) }, 5)
  check(e.dealByKey.c100 == nil, "the whole supply at 50 against a worth of 600: no deal")
  eq(e.watch[100].v, "alone", "the Watch tab says why") eq(w.logged("alone"), 1, "and the log")
  -- the only single item listed, the same
  w.items[200] = { auction(4, 3000) }
  e:tick(700) sweep(w, e, { row(200, 3000) }, 700)
  check(e.dealByKey.i4 == nil, "the only sword listed: no deal either")
  -- once your sweeps have a level of their own for the item (the median of its hourly cheapest listings), it vouches
  e.watch[100].lv, e.watch[100].vt = 580, nil
  e:tick(1400) sweep(w, e, { row(100, 49) }, 1400)
  local d = e.dealByKey.c100
  check(d ~= nil and d.qty == 38, "your house's own level backs the price: a deal for all 38")
  eq(d and d.worth, 580, "resold at your house's level, under the table's 600")
  eq(d and d.next, nil, "with nothing above it, as the Deals tab says")
end)


test("a deep pile of cheap units with only a few listed above is the market's own price, whatever the table says sells", function()
  -- Rugged Armor Kit, 2026-12-18: the table said worth 61s32c and 1,382 sold a day; the house had 264 at 36-44 s
  local KIT = { [15564] = { 5039, 6132, 88, 1382, "Rugged Armor Kit", 1, 0, 15 } }
  local function look(levels)
    local w = world(2000000)
    local e = Real.new(w.api, KIT, w.env, { spendShare = 1 })
    e:start(0)
    w.commodity[15564] = levels
    w.browse, w.full = { row(15564, levels[1].unitPrice) }, true
    e:onEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", nil, nil, 1)
    e:onEvent("COMMODITY_SEARCH_RESULTS_UPDATED", 15564, nil, 2)
    return e
  end
  local kit = { level(3600, 26), level(3680, 18), level(3689, 64), level(3699, 105), level(3700, 7), level(3899, 24),
                level(4400, 20), level(5397, 6), level(7845, 1) }
  local e = look(kit)
  check(e.dealByKey.c15564 == nil, "264 cheap kits under 7 dearer ones: no deal")
  eq(e.watch[15564].v, "fell", "the price is the cheap one")
  -- the same cheap pile under a deep wall at 54 s: somebody really did list under the market
  kit[8] = level(5397, 300)
  local e2 = look(kit)
  check(e2.dealByKey.c15564 ~= nil, "under 300 listed at 54 s it is a deal")
end)


test("TSM's figures: the lowest price of every source counts, and its real sales decide what is in the table", function()
  local items = { [15564] = { 5039, 6132, 88, 1382, "Rugged Armor Kit", 1, 0, 15 },
                  [250945] = { 3321, 4196, 43, 352, "Lesser Mender's Potion", 1, 0, 20 },
                  [100] = { 400, 600, 60, 200, "Herb", 1, 0, 20 } }
  -- what TSM said on 2026-12-18 for the house EU Normal Alliance
  local tsm = { [15564] = { DBMarket = 4538, DBHistorical = 4046, DBRecent = 3495, DBRegionSaleAvg = 4711,
                            ["1000*DBRegionSaleRate"] = 561, ["100*DBRegionSoldPerDay"] = 14726 },
                [250945] = { DBMarket = 361, DBHistorical = 242, DBRecent = 399, DBRegionSaleAvg = 187,
                             ["1000*DBRegionSaleRate"] = 65, ["100*DBRegionSoldPerDay"] = 247 } }
  local out, info = Real.mergeTSM(items, function(src, id) return tsm[id] and tsm[id][src] end)
  local kit = out[15564]
  eq(kit and kit[2], 3495, "the kit: worth the lowest of TSM's views, its recent 34s95c, not our 61s32c")
  -- our table lower than TSM's: with house figures from TSM, ours does not count, so no real deal is hidden
  local low = Real.mergeTSM({ [15564] = { 2000, 2500, 88, 1382, "Rugged Armor Kit", 1, 0, 15 } },
    function(src, id) return tsm[id] and tsm[id][src] end)
  eq(low[15564][2], 3495, "our 25 s does not pull TSM's 34s95c down")
  eq(kit and kit[4], 147, "and TSM's 147 real sales a day, not our 1,382")
  eq(kit and kit[3], 56, "sold 56% of the time") eq(kit and kit[8], 15, "a busy commodity: 15% margin")
  eq(out[250945], nil, "the potion: 6.5% sell, 2.5 a day by TSM's real sales: out of the table")
  eq(out[100], nil, "an item TSM knows nothing of is left out: our own figures never reach the scan")
  eq(info.realm, 2, "house values for two items") eq(info.region, 2, "region values for two")
  -- only region figures (no house data downloaded): the region's sale average still lowers worth
  local regionOnly = Real.mergeTSM({ [15564] = items[15564] }, function(src, id)
    return (src == "DBRegionSaleAvg" and 4711) or (src == "100*DBRegionSoldPerDay" and 14726) or (src == "1000*DBRegionSaleRate" and 561) or nil end)
  eq(regionOnly[15564][2], 4711, "region only: worth the region's real sale average, under our 61s32c")
  -- the Vendor tab and the enchanting materials from TSM too
  local vendor, mats = Real.tsmExtras(function(src, id) return tsm[id] and tsm[id][src] end, { [15564] = {} }, { 15564, 999 })
  eq(vendor[15564][1], 3495, "a vendor good's worth: TSM's lowest view") eq(vendor[15564][2], 56, "its sale rate %")
  eq(vendor[15564][3], 147.26, "its sales a day") eq(mats[15564], 3495, "a material's worth") eq(mats[999], nil, "none unknown")
end)

print("engine tests run: " .. ntests) return failures
