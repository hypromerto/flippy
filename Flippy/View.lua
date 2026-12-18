-- Flippy view: turns the engine's state into the rows, cells and sentences the window shows.
-- No frames in this file, so what the window says can be tested outside the game; UI.lua only draws it.
-- A row is { id = itemID, name, note (a short warning after the name), cells = { text per column },
--            button = { label, grey, act = function(engine, now) }, top = true for the row a bound key acts on,
--            tip = { extra tooltip lines } }.
local ADDON, ns = ...
ns = ns or {}

local View = {}
ns.View = View

local floor, min, max = math.floor, math.min, math.max
local GREEN, RED, GREY, GOLD = "|cff5fdc6c", "|cffff6b5e", "|cff9a917c", "|cffffd100"
local function paint(colour, text) return colour .. text .. "|r" end
View.paint, View.GREEN, View.RED, View.GREY, View.GOLD = paint, GREEN, RED, GREY, GOLD

function View.coins(c)
  c = floor((c or 0) + 0.5)
  if c < 0 then return "-" .. View.coins(-c) end
  local g, s, k = floor(c / 10000), floor(c / 100) % 100, c % 100
  if g > 0 then return string.format("%dg %02ds", g, s) end
  if s > 0 then return string.format("%ds %02dc", s, k) end
  return string.format("%dc", k)
end
local coins = View.coins

function View.signed(c)
  if (c or 0) < 0 then return paint(RED, "-" .. coins(-c)) end
  return paint(GREEN, "+" .. coins(c))
end

function View.age(seconds)
  seconds = max(0, floor(seconds or 0))
  if seconds < 90 then return seconds .. " s" end
  if seconds < 90 * 60 then return floor(seconds / 60) .. " min" end
  if seconds < 48 * 3600 then return floor(seconds / 3600 + 0.5) .. " h" end
  return floor(seconds / 86400 + 0.5) .. " d"
end

-- columns right of the item name, left to right: { title, width }
View.columns = {
  deals  = { { "Qty", 40 }, { "Each", 68 }, { "Resells at", 72 }, { "Profit", 76 }, { "Margin", 52 }, { "Back in", 58 }, { "Per hour", 62 }, { "Seen", 46 } },
  sell   = { { "Qty", 44 }, { "Cost each", 78 }, { "Post at", 78 }, { "Deposit", 70 }, { "Leaves", 92 }, { "Ahead of you", 86 }, { "Priced", 54 } },
  listed = { { "Qty", 40 }, { "Each", 72 }, { "Cost", 72 }, { "Posted", 64 }, { "Ends in", 60 }, { "Status", 210 } },
  -- a fourth field true: the first click sorts lowest first
  watch  = { { "Buys under", 68, "buy" }, { "Cheapest", 68, "cheapest", true }, { "Gap", 48, "gap", true }, { "Worth", 64, "worth" },
             { "Listed", 46, "listed" }, { "Gone a day", 64, "gone" }, { "Sells a day", 64, "sold" }, { "Rate", 40, "rate" } },
  vendor = { { "Vendor price", 74, "buy", true }, { "Sells at", 74, "resale" }, { "Profit each", 78, "profit" },
             { "Listed now", 66, "listed" }, { "Sells a day", 66, "sold" }, { "A day", 70, "daily" }, { "Buy", 56 } },
  sold   = { { "Qty", 40 }, { "Each", 70 }, { "Cost", 72 }, { "Brought in", 80 }, { "Profit", 84 }, { "Sold", 70 }, { "Money", 110 } },
  ledger = { { "Bought", 54 }, { "Sold", 46 }, { "Held", 44 }, { "Listed", 50 }, { "Spent", 76 }, { "Brought in", 84 }, { "Profit", 92 } },
  log    = {},
}
View.tabs = { { "deals", "Deals" }, { "watch", "Watch" }, { "sell", "Sell" }, { "listed", "Listed" }, { "sold", "Sold" }, { "vendor", "Vendor" },
              { "ledger", "Ledger" }, { "log", "Log" } }

-- deals: profit and resale price are the careful ones (resold just under the next live listing)
function View.deals(engine, now, money)
  local rows = {}
  for i, d in ipairs(engine:deals()) do
    local resale = d.vendor and d.worth or min(d.worth, d.next or d.worth)
    local poor = d.poor or d.total > money
    local ready = engine:ready(d, now)
    rows[i] = {
      id = d.itemID, name = d.name, top = (engine.hold and engine.hold.key == d.key) or (not engine.hold and i == 1 and not poor),
      note = poor and ("needs " .. coins(d.total)) or nil,
      sub = (d.vendor and "sell it to any vendor") or ((not d.next and not d.de and not d.bid) and "all that is listed") or nil,
      cells = { tostring(d.qty), coins(d.unit), coins(resale), View.signed(d.paper),
                paint(GREEN, floor(d.paper * 100 / max(d.total, 1)) .. "%"), View.age((d.hours or 0) * 3600),
                paint(GOLD, string.format("%.1f%%", (d.perHour or 0) * 100)), paint(GREY, View.age(now - d.seen)) },
      button = { label = ready and "Buy" or "Check", grey = poor or not ready, act = function(e, t) return e:buy(d, t) end },
      tip = { "Costs " .. coins(d.total) .. " in all; dearest unit " .. coins(d.maxUnit) .. ".",
              d.next and ("Next listing above it: " .. coins(d.next) .. ". Usual worth: " .. coins(d.worth) .. ".")
                or ("Nothing is listed above it: you would buy every one listed. It resells at its usual price on your house, " ..
                    coins(d.worth) .. ", which Flippy's own scans of the last hours back; until someone lists more."),
              "About " .. d.sold .. " sell a day on your house (estimated from Blizzard's hourly listings).",
              string.format("Gold back in about %s: selling %d at half of that item's buyers (assumed), then the game's hour, then posting.",
                View.age((d.hours or 0) * 3600), d.qty),
              string.format("Per hour: it grows what it costs by %.1f%% for every hour your gold is away. The list puts the fastest first.",
                (d.perHour or 0) * 100),
              ready and "Ready: one press buys it." or "Check searches it again (the game sells a single item only from a fresh search); then one press buys it." },
    }
  end
  return rows
end

function View.sell(engine, now)
  local rows = {}
  local first = true
  for _, o in ipairs(engine:sales()) do
    local row = { id = o.itemID, name = o.name }
    if o.hold then
      row.note = "held: market under cost"
      row.cells = { tostring(o.qty), coins(o.cost), paint(RED, coins(o.cutPrice)), coins(o.deposit), View.signed(o.cutGain),
                    tostring(o.ahead), paint(GREY, View.age(now - o.at)) }
      row.button = { label = "Loss", grey = true, act = function(e, t) return e:post(o, t, true) end }
      row.tip = { o.ahead .. " units are listed under the " .. coins(o.least) .. " you need to get your gold back.",
                  "The Loss button posts under the cheapest of them anyway. The bound key never does." }
    else
      row.top, first = first, false
      row.cells = { tostring(o.qty), coins(o.cost), coins(o.price), coins(o.deposit), View.signed(o.gain),
                    tostring(o.ahead), paint(GREY, View.age(now - o.at)) }
      row.button = { label = "Post", act = function(e, t) return e:post(o, t) end }
      row.tip = { "Least that returns cost and deposit after the cut: " .. coins(o.least) .. ".",
                  o.ahead .. " rival units are priced at or under yours; " .. o.sold .. " sell a day." }
    end
    rows[#rows + 1] = row
  end
  for _, u in ipairs(engine:unpriced()) do                     -- in your bags, waiting for a full sweep to be priced
    rows[#rows + 1] = { id = u.itemID, name = u.name, sub = "priced after the next full sweep",
      cells = { tostring(u.qty), coins(u.cost), paint(GREY, "-"), "", "", "", paint(GREY, "waiting") },
      tip = { "Flippy prices what you hold once a full sweep of the house has finished (about half a minute).",
              "A search of yours in the game's Buy tab stops the sweep under way and holds the next for 30 seconds.",
              "If nobody else lists it, it is priced from its usual sale price (at most 1.50 times it), with nothing to undercut." } }
  end
  return rows
end

-- the line above the sell table: what waits in the mail, and a post the game wants confirmed
function View.sellBanner(engine)
  local p = engine.posting
  if p and p.confirm then return "The game asks you to confirm this post: press Post again." end
  local vh = engine:vendorHeld()
  if #vh > 0 then
    local parts = {}
    for _, x in ipairs(vh) do
      parts[#parts + 1] = x.qty .. "x " .. x.name .. (x.inBags and "" or (x.inMail and " (in the mail)" or " (not in your bags)"))
    end
    return "Sell to any NPC vendor (right-click it there), not here: " .. table.concat(parts, ", ") ..
      ". Bought under what a vendor pays; the auction house pays no more."
  end
  if engine.house == "blackwater" then
    return "This is Blackwater, not your house: Flippy sells what it bought on your own house only."
  end
  local parts, units = {}, 0
  for _, w in ipairs(engine:waiting()) do
    units = units + w.qty
    parts[#parts + 1] = (w.name or ("item " .. w.itemID)) .. " x" .. w.qty
  end
  if units == 0 then return nil end
  table.sort(parts)
  return units .. " bought units are not in your bags: " .. table.concat(parts, ", ") .. ". Collect your mail to post them."
end

-- your auctions that are up, one row each (and any the game stopped listing that are not yet accounted for)
function View.listed(engine, t)
  local rows = {}
  for _, r in ipairs(engine:auctions()) do
    if r.st == "up" or r.st == "ended" then
      local row = { id = r.id, name = r.n or ("item " .. r.id), cells = { tostring(r.q), coins(r.p), coins(r.c),
                    paint(GREY, View.age(t - (r.at or t)) .. " ago"), "", "" } }
      local u = engine.undercut[r.id]
      local x = engine.cancelling
      if x and x.r == r then
        row.cells[6] = paint(GOLD, "cancelling...")
      elseif r.st == "up" then
        local left = r.left and (r.left - (t - (r.seenAt or t))) or ((r.at or t) + (r.dur or 24) * 3600 - t)
        row.cells[5] = View.age(left)
        if (r.h or "faction") ~= engine.house then
          row.cells[6] = paint(GREEN, r.h == "blackwater" and "up on Blackwater" or "up on your house")
        elseif u and r.p > u.theirs then
          local x = engine:relistCheck(r, t)
          local say = { loss = paint(RED, "keep: relisting loses " .. coins(x and -x.relist or 0)),
                        wait = paint(GREEN, "keep: should still sell"),
                        relist = paint(GOLD, "relist: leaves " .. View.signed(x and x.relist or 0)) }
          row.cells[6] = paint(RED, "undercut " .. coins(u.theirs) .. "  ") .. (x and say[x.verdict] or "")
          row.button = { label = "Cancel", grey = not x or x.verdict ~= "relist", act = function(e, now) return e:cancel(r, now) end }
          row.tip = { string.format("%d rival units are priced under your %s, the cheapest at %s; about %d sell a day.",
                        u.ahead, coins(r.p), coins(u.theirs), r.s or 0) }
          if x then
            local tip = row.tip
            tip[#tip + 1] = string.format("Keep it: if it sells at your price it leaves %s over what the goods cost, and the %s deposit comes back.",
              View.signed(x.keep), coins(x.deposit))
            tip[#tip + 1] = string.format("Cancel and relist at %s: the %s deposit is lost%s; if the new auction sells it leaves %s over what the goods cost. Its own %s deposit comes back on the sale, and is lost too if it is undercut again and cancelled, or expires.",
              coins(x.price), coins(x.deposit), x.fee > 0 and (" and the game charges " .. coins(x.fee) .. " to cancel") or "",
              View.signed(x.relist), coins(x.newDep))
            tip[#tip + 1] = string.format("In the %s yours has left, about %d sell on your house (estimated); %d are ahead of yours.",
              View.age(x.left), floor(x.buyers + 0.5), x.ahead)
            tip[#tip + 1] = ({
              loss = "So keep it up: posted again there it would bring less than the goods and the lost deposit cost. It may still sell, or the cheaper ones may go.",
              wait = "So keep it up: enough buyers should come for the cheaper ones and then yours before it ends (assumed: buyers take the cheapest first).",
              relist = "So cancel and relist: it leaves money even after the lost deposit, and as it is, it may not sell before it ends." })[x.verdict]
          end
          row.tip[#row.tip + 1] = "Cancel takes this auction back: it leaves this list and the goods return by mail to the Sell tab."
        elseif engine.lead[r.id] then
          row.cells[6] = paint(GREEN, "up, cheapest")
        else
          row.cells[6] = paint(GREEN, "up")
        end
      else
        row.cells[6] = paint(GOLD, "left the list: open your mailbox")
        row.button = { label = "Back", grey = true, act = function(e, now) return e:returned(r, now) end }
        row.tip = { "The game no longer lists this auction: it sold, expired or was cancelled outside Flippy.",
                    "Opening your mailbox settles it. If you cancelled it yourself and took the goods, press Back." }
      end
      rows[#rows + 1] = row
    end
  end
  return rows
end

-- vendor goods that resell for more; `merchant`: only what the open vendor sells, at its own prices
-- tabs whose column titles sort the list when clicked (a column's third field names what it sorts by)
View.sortable = { vendor = { key = "daily" }, watch = { key = "gap", asc = true } }

-- sorts by one field, either way; what has no value goes last whichever way
function View.sortList(list, sort)
  if not (sort and sort.key) then return end
  local k, asc = sort.key, sort.asc
  table.sort(list, function(a, b)
    local x, y = a[k], b[k]
    if x == nil and y == nil then return a.id < b.id end
    if x == nil then return false end
    if y == nil then return true end
    if x ~= y then if asc then return x < y end return x > y end
    return a.id < b.id
  end)
end

function View.vendor(engine, t, merchant, sort)
  local rows = {}
  local list = engine:vendorDeals(t, merchant)
  View.sortList(list, sort)
  for _, d in ipairs(list) do
    local live = d.how == "live"
    rows[#rows + 1] = { id = d.id, name = d.name .. (d.resold and paint(GREEN, " +") or ""),
      sub = not merchant and (d.where .. (d.confirmed and "" or " ?")) or nil,
      cells = { coins(d.buy), live and coins(d.resale) or paint(GREY, coins(d.resale) .. "*"), View.signed(d.profit),
                d.listed and tostring(d.listed) or "?", string.format("%.1f", d.sold), View.signed(d.daily),
                merchant and paint(GOLD, tostring(d.suggest) .. (d.stock and (" of " .. d.stock) or ""))
                  or (d.limited and paint(GREY, "limited") or "") },
      tip = { "Sold by " .. (d.where or "?") .. (d.limited and ", limited stock" or "") .. "." ..
                (d.stockSeen and (" Stock seen at the vendor " .. View.age(t - (d.stockAt or t)) .. " ago: " ..
                  (d.limited and ((d.stock or 0) .. " left") or "unlimited") .. ".")
                  or " Stock not yet seen by you: open the vendor once and Flippy records it.") ..
                (d.confirmed and " Seen selling it in WoW Forever." or " From Classic's lists, not yet seen in Forever (marked ?)."),
              live and string.format("Sells at: the lower of just under the cheapest listing (%s, your last sweep %s ago) and its usual price on your house (%s).",
                  coins(d.cheapest or 0), View.age(d.age), coins(d.worth or 0))
                or ("Sells at: its usual sale price, " .. coins(d.worth or 0) .. " (" .. d.how .. ")."),
              string.format("About %.1f sell a day on your house (estimated). A day: profit x %d%% of that (assumed).",
                d.sold, math.floor(engine.opts.vendorShare * 100 + 0.5)),
              d.resold and "+ Only vendors sell it (no drop, quest or craft): every one sold at auction was bought from a vendor and resold. Those sales are other players making this exact profit."
                or "Other sources exist (drops, quests or crafts), so not every auction sale was a resale.",
              merchant and ("Suggested: " .. d.suggest .. ", about two days of your share. Buy them in the vendor window; Flippy books them.")
                or "Open this vendor and Flippy shows its real price and stock." } }
  end
  return rows
end

-- what a close look found, in a few words (the row) and a sentence (its tooltip)
View.looks = {
  deal   = { "deal seen", "a deal: it was on the Deals tab" },
  poor   = { "deal, beyond purse", "a deal, but it needed more gold than you may spend on one deal" },
  thin   = { "next too close", "cheap, but the next listing was too close above it to resell at a profit" },
  fell   = { "price fell", "so many cheap units that the whole price had fallen: not a deal" },
  enough = { "you hold enough", "you already held or had listed your share of a day's sales of it" },
  small  = { "profit too small", "under its buy price, but it would have left less than your smallest profit" },
  empty  = { "gone by the look", "nothing was left under its buy price by the time of the look" },
  alone  = { "nothing above yet", "every unit listed was cheap, so there was no listing above to compare, and Flippy's own scans did not yet know its usual price on your house" },
}

-- every item of the price table: what Flippy pays at most, what the sweeps saw, and whether the deal search
-- looks at it; the button switches it in or out
function View.watch(engine, t, sort, show)
  local list = engine:watchList(t, show or "on")
  View.sortList(list, sort)
  local margin = floor(((FlippyData and FlippyData.margin) or 0.2) * 100 + 0.5)
  local rows = {}
  for _, d in ipairs(list) do
    local gapText
    if not d.gap then gapText = paint(GREY, "-")
    elseif d.gap <= 0 then gapText = paint(GREEN, floor(d.gap * 100 + 0.5) .. "%")
    else gapText = (d.gap > 1 and GREY or "|cffffffff") .. "+" .. floor(d.gap * 100 + 0.5) .. "%|r" end
    local look = d.look and View.looks[d.look]
    local id, on = d.id, d.on
    rows[#rows + 1] = { id = id, name = d.name,
      sub = look and (look[1] .. ", " .. View.age(t - (d.lookAt or t)) .. " ago") or nil,
      cells = { coins(d.buy),
                d.cheapest and coins(d.cheapest) or paint(GREY, d.at and "none" or "?"),
                gapText, d.lowered and paint(GOLD, coins(d.worth)) or coins(d.worth),
                d.listed and tostring(d.listed) or paint(GREY, "?"),
                d.gone and string.format(d.gone < 10 and "%.1f" or "%d", d.gone) or paint(GREY, "..."),
                tostring(d.sold), d.rate .. "%" },
      button = { label = on and "On" or "Off", grey = not on,
                 act = function(e) e:setWatched(id, not on) return nil, (not on) and (d.name .. ": in the deal search now")
                   or (d.name .. ": out of the deal search") end },
      tip = {
        on and ("In the deal search" .. (d.picked and ": switched on by you." or ": the table's choice (35%+ of its auctions sell, 10+ sell a day).") ..
          " Off takes it out.")
           or ("Not in the deal search" .. (d.picked and ": switched off by you." or ": a slower seller (under 10 a day or under 35% of auctions sell).") ..
          " On puts it in."),
        string.format("Buys under %s: the most Flippy pays, leaving %d%% after the 5%% cut and expected deposit, against its worth %s.",
          coins(d.buy), d.margin or margin, coins(d.worth)),
        d.lowered and string.format("Worth (gold): lowered by your sweeps. The table says %s (Blizzard API snapshot baseline); your sweeps' level is %s (the median cheapest listing, hour by hour, over %d hours of the last 12).",
            coins(d.tableWorth), coins(d.level or 0), d.levelHours or 0)
          or string.format("Worth: the table's %s (Blizzard API snapshot baseline).%s",
            coins(d.tableWorth),
            d.level and string.format(" Your sweeps' level, %s, is not lower, so the table's stands: a listing is what a seller asks, not a sale.", coins(d.level))
              or " Your sweeps lower it when its cheapest listing stays under it: after about an hour of sweeps."),
        d.cheapest and string.format("Cheapest at your last sweep (%s ago): %s, %d listed. Gap: how far that is above Buys under; at 0%% or less it gets a close look.",
            View.age(t - (d.at or t)), coins(d.cheapest), d.listed or 0)
          or (d.at and ("None listed at your last sweep, " .. View.age(t - d.at) .. " ago.") or "Not seen in a sweep yet: press Start."),
        d.gone and string.format("Gone a day: %d units left your house between sweeps over %s of watching. That counts sales, cancels and expiries, and new listings hide some, so it is not a sale count; your own buys are left out.",
            d.goneUnits, View.age(d.watchedFor))
          or string.format("Gone a day: shown after half an hour of sweeps (%s so far).", View.age(d.watchedFor)),
        string.format("Sells a day: %d, and %d%% of the auctions posted sell (estimated from hourly Blizzard API auction snapshots).", d.sold, d.rate),
        look and ("Last close look, " .. View.age(t - (d.lookAt or t)) .. " ago: " .. look[2] .. ".") or "No close look yet: it gets one when a sweep sees it under Buys under.",
      } }
  end
  return rows
end

-- what sold, newest first: what it brought in, what it left, and where the money is
function View.sold(engine, t)
  local list = {}
  for _, r in pairs(engine.book.auctions) do if r.st == "sold" then list[#list + 1] = r end end
  table.sort(list, function(a, b) return (a.soldAt or 0) > (b.soldAt or 0) end)
  local rows = {}
  for _, r in ipairs(list) do
    local net = (r.gross or 0) - (r.cut or 0)
    local money
    if r.settled then money = paint(GREY, "done")
    elseif r.payAt and r.payAt > t then money = paint(GOLD, "in " .. View.age(r.payAt - t))
    elseif r.payAt then money = paint(GREEN, "in your mailbox")
    elseif r.src == "log" then money = paint(GREY, "earlier")
    else money = paint(GOLD, "on its way") end
    rows[#rows + 1] = { id = r.id, name = r.n or ("item " .. r.id),
      cells = { tostring(r.q), coins(r.gross and floor(r.gross / max(r.q, 1)) or r.p), coins(r.c), coins(net),
                View.signed(net - (r.c or 0)), paint(GREY, View.age(t - (r.soldAt or t)) .. " ago"), money },
      tip = { "Brought in: the sale less the auction house's 5% cut" .. (r.settled and " (the game's own figures)." or " (until the mail gives the exact figure)."),
              "Forever sends the money about an hour after the sale; the deposit comes back with it." } }
  end
  return rows
end

-- the ledger: today, this session and all time, then every item traded (all time), best first
function View.ledger(engine, periods)
  local rows = {}
  local all, items
  for _, pd in ipairs(periods) do
    local tot, it = engine:ledger(pd[2])
    if not pd[2] then all, items = tot, it end
    rows[#rows + 1] = { name = paint(GOLD, pd[1]), cells = { tostring(tot.bq), tostring(tot.sq),
      pd[2] and "" or tostring(tot.hq), pd[2] and "" or tostring(tot.lq), coins(tot.bc),
      coins(tot.gross - tot.cut), View.signed(tot.profit) } }
  end
  local list = {}
  for id, x in pairs(items or {}) do
    if x.bq > 0 or x.sq > 0 or (x.hq or 0) > 0 or (x.lq or 0) > 0 then list[#list + 1] = x end
  end
  table.sort(list, function(a, b) if a.profit ~= b.profit then return a.profit > b.profit end return a.id < b.id end)
  local names = {}
  for _, r in pairs(engine.book.auctions) do names[r.id] = r.n end
  for id, st in pairs(engine.book.stock) do names[id] = names[id] or st.n end
  for _, x in ipairs(list) do
    local d = engine.data[x.id]
    rows[#rows + 1] = { id = x.id, name = names[x.id] or (d and d[5]) or ("item " .. x.id),
      cells = { tostring(x.bq), tostring(x.sq), tostring(x.hq or 0), tostring(x.lq or 0), coins(x.bc),
                coins(x.gross - x.cut), View.signed(x.profit) },
      tip = { "Profit counts sold units only: what they brought in after the 5% cut, less what they cost,",
              "less deposits lost on auctions that expired or were cancelled. Deposits come back on a sale." } }
  end
  return rows
end

local function signedPlain(c)
  c = floor((c or 0) + 0.5)
  if c < 0 then return "-" .. coins(-c) end
  return "+" .. coins(c)
end

local function spanText(seconds)
  seconds = max(0, floor(seconds or 0))
  if seconds < 60 then return seconds .. "s" end
  local mins = floor(seconds / 60)
  if mins < 60 then return mins .. "m" end
  local hrs = floor(mins / 60)
  local remM = mins % 60
  if hrs < 48 then return remM > 0 and string.format("%dh %02dm", hrs, remM) or (hrs .. "h") end
  local days = floor(hrs / 24)
  local remH = hrs % 24
  return remH > 0 and string.format("%dd %dh", days, remH) or (days .. "d")
end

function View.ledgerBanner(engine, sessionFrom)
  local tot = engine:ledger(nil)
  local g = engine:gph(engine:epoch(), sessionFrom)
  local finished = tot.sales + tot.expired
  local parts = {}
  if g.h24 and g.h24.perHour then
    parts[#parts + 1] = string.format("Rate (24h): %s/h (%s/day)", signedPlain(g.h24.perHour), signedPlain(g.h24.perDay))
  elseif g.session and g.session.perHour then
    parts[#parts + 1] = string.format("Rate (session): %s/h (%s/day)", signedPlain(g.session.perHour), signedPlain(g.session.perDay))
  end
  if finished > 0 then
    parts[#parts + 1] = string.format("%d of %d auctions sold (%d%%)", tot.sales, finished, floor(tot.sales * 100 / finished + 0.5))
  end
  if tot.avgSell then parts[#parts + 1] = "about " .. View.age(tot.avgSell) .. " to sell" end
  parts[#parts + 1] = "tied up at cost " .. coins(tot.hc + tot.lc) .. " (held " .. tot.hq .. ", listed " .. tot.lq .. ")"
  if tot.lq > 0 then parts[#parts + 1] = "listed would bring " .. coins(tot.ask) end
  if tot.mailedN > 0 then parts[#parts + 1] = coins(tot.mailed) .. " waiting in your mailbox" end
  if tot.comingN > 0 then parts[#parts + 1] = coins(tot.coming) .. " on its way from " .. tot.comingN .. " sales" end
  if tot.dep > 0 then parts[#parts + 1] = "deposits lost " .. coins(tot.dep) end
  return table.concat(parts, ",  ")
end

-- detailed Gold/Hour & Gold/Day report for /fp gph
function View.gphLines(engine, now, sessionFrom, money, roundSeconds)
  local g = engine:gph(now, sessionFrom)
  local lines = { "Gold/Hour (realized net after 5% AH cut & lost deposits):" }
  local function addRow(label, w)
    if not w then return end
    if not w.perHour then
      lines[#lines + 1] = string.format("  %s (%s): %s [%d sales] - need >= 1m for rate",
        label, spanText(w.elapsed), signedPlain(w.profit), w.sales)
      return
    end
    lines[#lines + 1] = string.format("  %s (%s): %s  ->  %s/h  (%s/day)  [%d sales]",
      label, spanText(w.elapsed), signedPlain(w.profit), signedPlain(w.perHour), signedPlain(w.perDay), w.sales)
  end
  addRow("Session", g.session)
  addRow("Last 1h", g.h1)
  addRow("Last 6h", g.h6)
  addRow("Last 24h", g.h24)
  addRow("All time", g.all)
  if (roundSeconds or 0) >= 60 and g.all then
    local activeHr = floor(g.all.profit * 3600 / roundSeconds + 0.5)
    lines[#lines + 1] = string.format("  Active scan time (%s): %s/h  (%s/day)",
      spanText(roundSeconds), signedPlain(activeHr), signedPlain(activeHr * 24))
  end
  local tot = g.all.tot
  local toSell = engine:toSell()
  local costTied = (tot.hc or 0) + (tot.lc or 0)
  local mailPending = (tot.coming or 0) + (tot.mailed or 0)
  local unrealized = toSell - costTied
  lines[#lines + 1] = string.format("  Pipeline: %s cash + %s mail + %s listed/held (est. %s unrealized; total %s)",
    coins(money or 0), coins(mailPending), coins(toSell), signedPlain(unrealized),
    coins((money or 0) + mailPending + toSell))
  return lines
end

local function clock(t) return date and date("%H:%M:%S", t) or tostring(t) end

-- the latest things that happened, newest first, as sentences
function View.log(log, data, limit)
  local function name(id) local d = data[id] return d and d[5] or ("item " .. tostring(id)) end
  local say = {
    deal = function(e) return string.format("saw %dx %s at %s each, would leave %s", e.q or 1, name(e.id), coins(e.p), View.signed(e.pg or e.g)) end,
    bought = function(e) return paint(GREEN, string.format("bought %dx %s for %s", e.q or 1, name(e.id), coins(e.c))) end,
    missed = function(e) return paint(RED, "missed " .. name(e.id) .. ": " .. tostring(e.why)) end,
    gone = function(e) return paint(GREY, string.format("%s was taken by someone else within %s", name(e.id), View.age(e.lived))) end,
    posted = function(e) return string.format("posted %dx %s at %s each, deposit %s (auction %s)", e.q or 1, name(e.id), coins(e.p), coins(e.dep),
      (e.a and e.a ~= 0) and tostring(e.a) or "number not given") end,
    sold = function(e) return paint(GREEN, string.format("sold %dx %s at %s each", e.q or 1, name(e.id), coins(e.p))) end,
    left = function(e) return paint(GREY, string.format("%dx %s is no longer listed (sold and collected, expired or cancelled)", e.q or 1, name(e.id))) end,
    cancelled = function(e) return string.format("cancelled %dx %s, deposit %s lost", e.q or 1, name(e.id), coins(e.dep)) end,
    unposted = function(e) return paint(RED, "not posted, " .. name(e.id) .. ": " .. tostring(e.why)) end,
    uncancelled = function(e) return paint(RED, "not cancelled, " .. name(e.id) .. ": " .. tostring(e.why)) end,
    fell = function(e) return paint(GREY, name(e.id) .. ": the whole price fell, not a deal") end,
    alone = function(e) return paint(GREY, name(e.id) .. ": every one listed is cheap and nothing is above to compare; no deal until Flippy's own scans know its price") end,
    thin = function(e) return paint(GREY, name(e.id) .. ": cheap, but the next listing is too close to resell") end,
    timeout = function(e) return paint(RED, name(e.id) .. ": no answer from the game" .. (e.sent == 0 and " (the search was never sent)" or "") ..
      (((e.have or 0) > 0) and (" (the game holds " .. e.have .. " results for it but sent no signal)") or "")) end,
    stalled = function(e) return paint(GOLD, "no answers " .. (e.n or 3) .. " times in a row: a fresh round in a few seconds") end,
    start = function() return "scan started" end,
    expired = function(e) return paint(GREY, string.format("%dx %s expired; it comes back by mail, deposit %s lost", e.q or 1, name(e.id), coins(e.dep))) end,
    vendor = function(e) return paint(GREEN, string.format("bought %dx %s for %s: sell it to any vendor for %s more", e.q or 1, name(e.id), coins(e.c), coins(e.g))) end,
    owned = function(e) return string.format(e.from == "vendor" and "booked from a vendor: %dx %s, %s in all" or "put in the book by hand: %dx %s, %s in all",
      e.q or 1, name(e.id), coins(e.c)) end,
    stop = function() return "scan stopped" end,
    ignored = function(e) return paint(GOLD, name(e.id) .. ": the game did not take the search" ..
      (e.hold and " (right after a held deal)" or "") .. ": a fresh round at once") end,
    merged = function(e) return paint(GREEN, "your earlier book (" .. tostring(e.from) .. ") is merged into this one: its sales, listings and ledger are back") end,
    novendor = function(e) return paint(GOLD, string.format("%s: vendors refuse it; its vendor sale is out of the ledger, %d back in the book for the auction house",
      name(e.id), e.held or 0)) end,
    bid = function(e) return paint(GOLD, string.format("bid %s on 1x %s (worth %s, leaves %s)", coins(e.p), name(e.id), coins(e.w), View.signed(e.g))) end,
    bid_won = function(e) return paint(GREEN, string.format("won bid on 1x %s for %s (worth %s; queued for Sell tab)", name(e.id), coins(e.c), coins(e.w))) end,
    bid_outbid = function(e) return paint(GREY, string.format("outbid on 1x %s (%s refunded in mail)", name(e.id), coins(e.c))) end,
  }
  local lines = {}
  for i = #log, 1, -1 do
    local e = log[i]
    local f = say[e.e]
    if f then
      lines[#lines + 1] = paint(GREY, clock(e.t)) .. "  " .. f(e)
      if #lines >= limit then break end
    end
  end
  return lines
end

-- since you logged in: `base` is a copy of the counters taken at login
function View.footer(engine, sessionFrom, count, base)
  local function d(k) return (count[k] or 0) - (base[k] or 0) end
  local g = engine:gph(engine:epoch(), sessionFrom)
  local realised = (g.session and g.session.profit) or engine:ledger(sessionFrom).profit
  local rate = ""
  if g.session and g.session.perHour then
    if g.h24 and g.h24.perHour and g.h24.elapsed > (g.session.elapsed + 60) then
      rate = "  (" .. View.signed(g.session.perHour) .. "/h, 24h: " .. View.signed(g.h24.perHour) .. "/h)"
    else
      rate = "  (" .. View.signed(g.session.perHour) .. "/h)"
    end
  elseif g.h24 and g.h24.perHour then
    rate = "  (24h: " .. View.signed(g.h24.perHour) .. "/h)"
  end
  return "This session: " .. View.signed(realised) .. " realised" .. rate,
         string.format("bought %d, posted %d, sold %d, missed %d", d("bought"), d("posted"), d("sold"), d("missed"))
end

function View.status(engine, roundSeconds)
  local p = engine.posting
  if p and p.confirm then return paint(GOLD, "confirm the post") end
  if engine.state == "buy" then return paint(GOLD, "buying") end
  if engine.state == "arm" then return paint(GOLD, "checking the deal") end
  if engine.state == "hold" and engine.hold then
    return paint(GOLD, string.format("deal ready, press to buy  (%d s)", math.max(0, math.ceil(engine.hold.untilT - (engine.now or 0)))))
  end
  if engine.state == "post" then return paint(GOLD, "posting") end
  if engine.state == "cancel" then return paint(GOLD, "cancelling") end
  if engine.house == "blackwater" then
    local inner = View.statusHere(engine, roundSeconds)
    return paint(GOLD, "Blackwater  ") .. inner
  end
  return View.statusHere(engine, roundSeconds)
end

-- what the scan is doing, in the words of its three steps: read every listing, check the cheap ones, rest
function View.statusHere(engine, roundSeconds)
  if not engine.running then return paint(GREY, "stopped") end
  if engine.state == "wait" and engine.browseUntil and (engine.now or 0) < engine.browseUntil then
    return paint(GOLD, string.format("paused for your search (%d s)", math.ceil(engine.browseUntil - engine.now)))
  end
  local _, phase, done, total = engine:progress(engine.now or 0)
  if phase == "sweep" then
    return paint(GREEN, "1/2 reading every listing") .. paint(GREY, total and string.format("  page %d of about %d", done, total)
      or string.format("  page %d", done))
  elseif phase == "check" then
    local r = engine.round
    if r and r.candidates > 0 and r.checked < r.candidates then
      local found = (r.v.deal or 0) + (r.v.poor or 0)
      return paint(GREEN, "2/2 checking cheap listings") .. paint(GREY, string.format("  %d of %d", r.checked + 1, r.candidates)) ..
        (found > 0 and paint(GOLD, string.format("  %d %s", found, found == 1 and "deal" or "deals")) or "")
    end
    return paint(GREEN, "2/2 pricing your goods")
  end
  return paint(GREEN, "round done") .. (roundSeconds and paint(GREY, string.format("  %d s a round", math.floor(roundSeconds + 0.5))) or "")
end

-- what the last whole round found, for the Deals tab's line: how many cheap listings were checked and why those
-- that were no deal were not (the three commonest reasons)
View.reasons = {
  fell = "the whole price had fallen", thin = "no room under the next listing", empty = "already gone",
  small = "profit under your smallest", enough = "you hold a day's share", alone = "nothing listed above to compare yet",
  timeout = "no answer from the game", other = "not worth disenchanting", nogap = "no gap to sweep",
}
function View.roundSummary(engine)
  local r = engine.lastRound
  if not r then
    return "First round: Flippy reads every listing on the auction house, then checks the cheap ones closely."
  end
  local secs = string.format(" (%d s%s)", math.floor((r.seconds or 0) + 0.5), r.cut and ", cut short" or "")
  local same = (r.same or 0) > 0 and string.format("%d cheap %s unchanged since an earlier check", r.same,
    r.same == 1 and "listing" or "listings") or nil
  if r.candidates == 0 then
    return "Last round" .. secs .. ": " .. (same and ("nothing new under the price Flippy pays at most; " .. same .. ".")
      or "nothing was listed under the price Flippy pays at most.")
  end
  local deals = (r.v.deal or 0) + (r.v.poor or 0)
  local why = {}
  for k, label in pairs(View.reasons) do if (r.v[k] or 0) > 0 then why[#why + 1] = { r.v[k], label } end end
  table.sort(why, function(a, b) if a[1] ~= b[1] then return a[1] > b[1] end return a[2] < b[2] end)
  local parts = {}
  for i = 1, math.min(3, #why) do parts[#parts + 1] = why[i][1] .. " " .. why[i][2] end
  local head = string.format("Last round%s: %d cheap %s checked, %d %s", secs, r.checked, r.checked == 1 and "listing" or "listings",
    deals, deals == 1 and "deal" or "deals")
  return head .. (same and (" (" .. same .. ")") or "") .. (#parts > 0 and (". Not deals: " .. table.concat(parts, ", ") .. ".") or ".")
end

-- settings shown in the panel: { key, label, text(value), step(value, direction) -> new value }
View.settings = {
  { key = "minProfit", label = "Smallest profit", text = function(v) return coins(v or 1200) end,
    step = function(v, dir) return max(100, (v or 1200) + dir * 100) end },
  { key = "spendShare", label = "Max gold per deal", text = function(v) return floor((v or 0.8) * 100 + 0.5) .. "%" end,
    step = function(v, dir) return max(0.05, min(1, floor((v or 0.8) * 100 + 0.5 + dir * 5) / 100)) end },
  { key = "dailyShare", label = "Holding cap (% daily)", text = function(v) return floor((v or 0.2) * 100 + 0.5) .. "%" end,
    step = function(v, dir) return max(0.05, min(0.50, floor((v or 0.2) * 100 + 0.5 + dir * 5) / 100)) end },
  { key = "duration", label = "Listings duration", text = function(v) return ({ "2 hours", "8 hours", "24 hours" })[v or 2] end,
    step = function(v, dir) return max(1, min(3, (v or 2) + dir)) end },
  { key = "pause", label = "Rest between rounds", text = function(v) return (v or 0) .. " s" end,
    step = function(v, dir) return max(0, min(10, (v or 0) + dir)) end },
  { key = "deEnabled", label = "Disenchant arbitrage", text = function(v) return v == false and "off" or "on" end,
    step = function(_, dir) return dir > 0 end },
  { key = "wallReset", label = "Commodity gap-sweep", text = function(v) return v == false and "off" or "on" end,
    step = function(_, dir) return dir > 0 end },
  { key = "bidEnabled", label = "Short-time bid-snipe", text = function(v) return v == false and "off" or "on" end,
    step = function(_, dir) return dir > 0 end },
  { key = "alertAt", label = "Big deal alert at", text = function(v) return (v or 0) > 0 and coins(v) or "off" end,
    step = function(v, dir) return max(0, (v or 0) + dir * 500) end },
}

View.presets = {
  { id = "starter", label = "Starter (<100g)",
    opts = { minProfit = 500, spendShare = 0.60, dailyShare = 0.15, duration = 2, pause = 0,
             deEnabled = true, wallReset = true, bidEnabled = true, alertAt = 2500 } },
  { id = "recommended", label = "Recommended",
    opts = { minProfit = 1200, spendShare = 0.80, dailyShare = 0.20, duration = 2, pause = 0,
             deEnabled = true, wallReset = true, bidEnabled = true, alertAt = 5000 } },
  { id = "highgold", label = "High Gold (500g+)",
    opts = { minProfit = 2000, spendShare = 0.85, dailyShare = 0.25, duration = 2, pause = 0,
             deEnabled = true, wallReset = true, bidEnabled = true, alertAt = 10000 } },
}

return View
