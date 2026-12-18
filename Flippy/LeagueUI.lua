-- Flippy League's tab in the Flippy window: your picks for next week, this week's table, the season, your leagues.
-- League.lua decides everything; this file only draws it and passes on your clicks. It is built once by UI.lua
-- (LeagueUI.build) with the window's own drawing helpers, and drawn while the League tab is open (LeagueUI.refresh).
local ADDON, ns = ...
ns = ns or {}

local LeagueUI = {}
ns.LeagueUI = LeagueUI

local floor, min, max = math.floor, math.min, math.max
local H, P = nil, {}
local VIEWS = { { "picks", "My picks" }, { "week", "This week" }, { "season", "Season" }, { "leagues", "Leagues" } }
local ROWS, PICKS, SUGG = 8, 5, 6

local function lg() return H.league() end
local function shown(w, on) if on then w:Show() else w:Hide() end end
local function ui() return H.db().ui end
local function paint(c, t) return H.paint(c, t) end

-- +12.3%, coloured
local function pct(x, plain)
  if not x then return plain and "-" or paint(H.View.GREY, "-") end
  if math.abs(x) < 0.0005 then return plain and "0.0%" or paint(H.View.GREY, "0.0%") end   -- never "-0.0%"
  local s = string.format("%+.1f%%", x * 100)
  if plain then return s end
  return paint(x >= 0 and H.View.GREEN or H.View.RED, s)
end

-- a name cut to n letters (whole UTF-8 letters: item names in other languages are not plain ASCII)
local function cut(name, n)
  local out, k = {}, 0
  for ch in tostring(name):gmatch("[%z\1-\127\194-\244][\128-\191]*") do
    k = k + 1
    if k > n then return (table.concat(out):gsub("[%s%p]+$", "")) .. "." end
    out[k] = ch
  end
  return name
end

-- the first of these texts that fits the cell's width (the game measures; elsewhere the first is taken)
local function fit(cell, width, texts)
  for i, t in ipairs(texts) do
    cell:SetText(t)
    local w = cell.GetStringWidth and cell:GetStringWidth()
    if not w or w <= width or i == #texts then return end
  end
end

local HELP_PICKS = "How it works: pick up to five items and split 100% between them (10% steps, 50% at most on one). " ..
  "Say whether each will rise or fall. Seal before the lock; nobody sees sealed picks until then. Your week's score is " ..
  "how your picks moved on TSM's market value from this lock to the next. Weeks add up to a monthly season. " ..
  "No gold changes hands."
local HELP_NONE = "Flippy League is a weekly game of calling the market, played with your guild or with friends. Each week " ..
  "you pick up to five items and say whether each will rise or fall. On Monday everyone's picks are shown and scored on " ..
  "TSM's prices. No gold changes hands, and no website is needed: the copies of Flippy in a league tell each other " ..
  "through hidden addon messages, in game.\n\nJoin your guild's league below, or make a private one and give its code to friends."

-- "2 d 5 h", "3 h 10 min", "4 min"
local function span(s)
  s = max(0, floor(s))
  if s >= 86400 then return floor(s / 86400) .. " d " .. floor(s % 86400 / 3600) .. " h" end
  if s >= 3600 then return floor(s / 3600) .. " h " .. floor(s % 3600 / 60) .. " min" end
  return max(1, floor(s / 60)) .. " min"
end

-- a lock time in the player's own clock
local function when(t) return date and date("%a %d %b %H:%M", t) or tostring(t) end

local function short(who)
  local me = lg() and lg().env.me or ""
  local realm = me:match("%-(.+)$")
  if realm and who:match("%-(.+)$") == realm then return (who:gsub("%-.+$", "")) end
  return who
end

local function itemName(id)
  local i = lg() and lg().env.info(id)
  return (i and i.name) or ("item " .. id)
end

local MONTHS = { "January", "February", "March", "April", "May", "June", "July", "August", "September", "October",
                 "November", "December" }
function LeagueUI.monthName(m)                     -- "2026-12" -> "December 2026"
  local y, n = tostring(m):match("^(%d+)%-(%d+)$")
  return y and (MONTHS[tonumber(n)] .. " " .. y) or tostring(m)
end

local function active()
  local L = lg()
  if not L then return nil end
  local a = L.store.active
  if a and L.store.leagues[a] then return a end
  a = next(L.store.leagues)
  L.store.active = a
  return a
end

-- ---------------------------------------------------------------- building

local function row(parent, y, height)
  local r = CreateFrame("Frame", nil, parent)
  r:SetSize(780, height or 22) r:SetPoint("TOPLEFT", 10, y)
  r.bg = H.fill(r, "BACKGROUND", 0.10, 0.085, 0.06, 1) r.bg:SetAllPoints()
  r.cells = {}
  for i = 1, 6 do r.cells[i] = H.label(r, "GameFontHighlightSmall", "LEFT") end
  return r
end

-- a row's cells placed by a list of { x, width, justify }
local function place(r, cols)
  for i = 1, 6 do
    local c, col = r.cells[i], cols[i]
    c:ClearAllPoints()
    if col then
      c:SetPoint("LEFT", r, "LEFT", col[1], 0) c:SetWidth(col[2]) c:SetJustifyH(col[3] or "LEFT") c:Show()
    else
      c:SetText("") c:Hide()
    end
  end
end

-- every button of the panel: your click also (re)joins the hidden channels of your private leagues
local function button(parent, width, text, onClick)
  return H.button(parent, width, text, function(...) if H.channels then pcall(H.channels) end return onClick(...) end)
end

local function editBox(parent, width, onChange, onEnter)
  local box = CreateFrame("EditBox", nil, parent)
  box:SetSize(width, 20) box:SetAutoFocus(false) box:SetFontObject("GameFontHighlightSmall")
  box.bg = H.fill(box, "BACKGROUND", 0.17, 0.15, 0.11, 1) box.bg:SetAllPoints()
  box.hint = H.label(box, "GameFontDisableSmall", "LEFT") box.hint:SetPoint("LEFT", 6, 0)
  box:SetScript("OnTextChanged", function(self) if onChange then onChange(self) end LeagueUI.redraw() end)
  box:SetScript("OnEnterPressed", function(self) if onEnter then onEnter(self) end end)
  box:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
  return box
end

function LeagueUI.build(body, helpers)
  H = helpers
  local panel = CreateFrame("Frame", nil, body)
  panel:SetSize(800, 240) panel:SetPoint("TOPLEFT", 0, -52)
  P.panel = panel

  P.views = {}
  for i, v in ipairs(VIEWS) do
    local b = button(panel, 84, v[2], function()
      ui().leagueView = v[1] P.round, P.monthShift = nil, nil
      if H.setOffset then H.setOffset(0) end
      LeagueUI.redraw()
    end)
    b:SetPoint("TOPLEFT", 10 + (i - 1) * 88, -2)
    b.key = v[1]
    P.views[i] = b
  end
  P.leagueBtn = button(panel, 230, "", function()           -- your leagues in turn
    local L = lg()
    if not L then return end
    local list = L:leagues()
    if #list == 0 then ui().leagueView = "leagues" LeagueUI.redraw() return end
    local cur, nextLid = active(), list[1].lid
    for i, x in ipairs(list) do if x.lid == cur then nextLid = list[i % #list + 1].lid end end
    L.store.active = nextLid
    P.round = nil
    LeagueUI.redraw()
  end)
  P.leagueBtn:SetPoint("TOPRIGHT", -10, -2)
  P.title = H.label(panel, "GameFontNormalSmall", "LEFT") P.title:SetPoint("TOPLEFT", 10, -28) P.title:SetWidth(600)
  P.help = H.label(panel, "GameFontHighlightSmall", "LEFT")      -- how it works, where the panel is empty
  if P.help.SetWordWrap then P.help:SetWordWrap(true) end
  if P.help.SetJustifyV then P.help:SetJustifyV("TOP") end
  P.prev = button(panel, 70, "< Earlier", function()           -- an earlier week, or on Season an earlier month
    if ui().leagueView == "season" then P.monthShift = (P.monthShift or 0) - 1 else P.round = (P.round or LeagueUI.current()) - 1 end
    LeagueUI.redraw()
  end)
  P.prev:SetPoint("TOPRIGHT", -86, -24) P.prev:Caption("< Earlier", true)
  P.next = button(panel, 70, "Later >", function()
    if ui().leagueView == "season" then P.monthShift = min(0, (P.monthShift or 0) + 1) else P.round = (P.round or LeagueUI.current()) + 1 end
    LeagueUI.redraw()
  end)
  P.next:SetPoint("TOPRIGHT", -10, -24) P.next:Caption("Later >", true)

  -- tables (This week, Season, Leagues)
  P.rows = {}
  for i = 1, ROWS do
    local r = row(panel, -46 - (i - 1) * 22)
    r.btn = button(r, 56, "", function(self) if self.act then self.act() LeagueUI.redraw() end end)
    r.btn:SetPoint("RIGHT", -64, 0)
    r.btn2 = button(r, 56, "", function(self) if self.act then self.act() LeagueUI.redraw() end end)
    r.btn2:SetPoint("RIGHT", -4, 0)
    r:EnableMouse(true)                                            -- hovering a player's row: their picks in full
    r:SetScript("OnEnter", function(self)
      if not self.tip or not GameTooltip then return end
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      for k, line in ipairs(self.tip) do GameTooltip:AddLine(line, 1, k == 1 and 0.82 or 1, k == 1 and 0 or 1) end
      GameTooltip:Show()
    end)
    r:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
    P.rows[i] = r
  end

  -- My picks: five rows on the left, the item search on the right
  P.picks = {}
  for i = 1, PICKS do
    local r = row(panel, -46 - (i - 1) * 24)
    r:SetWidth(480)
    r.icon = r:CreateTexture(nil, "ARTWORK") r.icon:SetSize(18, 18) r.icon:SetPoint("LEFT", 4, 0)
    place(r, { { 28, 190 }, { 222, 70, "RIGHT" } })
    r.dir = button(r, 52, "Rise", function(self) if self.itemID then lg():flip(active(), self.itemID) LeagueUI.redraw() end end)
    r.dir:SetPoint("LEFT", 300, 0)
    r.minus = button(r, 20, "-", function(self) if self.itemID then lg():setShare(active(), self.itemID, -1) LeagueUI.redraw() end end)
    r.minus:SetPoint("LEFT", 358, 0) r.minus:Caption("-", true)
    r.share = H.label(r, "GameFontHighlightSmall", "CENTER") r.share:SetPoint("LEFT", 380, 0) r.share:SetWidth(40)
    r.plus = button(r, 20, "+", function(self) if self.itemID then lg():setShare(active(), self.itemID, 1) LeagueUI.redraw() end end)
    r.plus:SetPoint("LEFT", 422, 0) r.plus:Caption("+", true)
    r.drop = button(r, 20, "x", function(self) if self.itemID then lg():removePick(active(), self.itemID) LeagueUI.redraw() end end)
    r.drop:SetPoint("LEFT", 450, 0) r.drop:Caption("x", true)
    P.picks[i] = r
  end
  P.search = editBox(panel, 290, nil, function(self)
    local first = P.sugg[1]
    if first and first:IsShown() and first.itemID then LeagueUI.add(first.itemID) end
  end)
  P.search:SetPoint("TOPLEFT", 500, -46)
  P.search.hint:SetText("Type an item's name, or Shift-click an item")
  P.sugg = {}
  for i = 1, SUGG do
    local b = CreateFrame("Button", nil, panel)
    b:SetSize(290, 20) b:SetPoint("TOPLEFT", 500, -70 - (i - 1) * 21)
    b.bg = H.fill(b, "BACKGROUND", 0.13, 0.11, 0.08, 1) b.bg:SetAllPoints()
    b.text = H.label(b, "GameFontHighlightSmall", "LEFT") b.text:SetPoint("LEFT", 6, 0) b.text:SetWidth(200)
    b.price = H.label(b, "GameFontHighlightSmall", "RIGHT") b.price:SetPoint("RIGHT", -6, 0) b.price:SetWidth(80)
    b:SetScript("OnClick", function(self) if self.itemID then LeagueUI.add(self.itemID) end end)
    P.sugg[i] = b
  end
  P.status = H.label(panel, "GameFontHighlightSmall", "LEFT") P.status:SetPoint("TOPLEFT", 10, -172) P.status:SetWidth(480)
  P.even = button(panel, 90, "Even shares", function() lg():evenSplit(active()) LeagueUI.redraw() end)
  P.even:SetPoint("TOPLEFT", 300, -194) P.even:Caption("Even shares", true)
  P.seal = button(panel, 96, "Seal picks", function()
    local ok, why = lg():seal(active())
    H.say(ok and ("picks sealed for week " .. why .. ": nobody sees them before the lock; you may seal again until then")
          or ("not sealed: " .. tostring(why)))
    LeagueUI.redraw()
  end)
  P.seal:SetPoint("TOPLEFT", 394, -194)

  -- Leagues: a name or code box and the three ways in
  P.box = editBox(panel, 200, nil, nil)
  P.box:SetPoint("TOPLEFT", 10, -224)
  P.box.hint:SetText("League name, or a code to join")
  P.guildBtn = button(panel, 130, "Join guild league", function()
    local ok, why = lg():joinGuild(H.guild())
    if ok then H.joined(ok) end
    H.say(ok and "joined your guild's league" or ("not joined: " .. tostring(why)))
    LeagueUI.redraw()
  end)
  P.guildBtn:SetPoint("TOPLEFT", 216, -224)
  P.createBtn = button(panel, 140, "Create private league", function()
    local lid, code = lg():createPrivate(P.box:GetText() or "")
    if lid then H.joined(lid) H.say("league made; its code is " .. code .. ": give it to friends, or /fp league invite Name") P.box:SetText("")
    else H.say("not made: " .. tostring(code)) end
    LeagueUI.redraw()
  end)
  P.createBtn:SetPoint("TOPLEFT", 352, -224)
  P.codeBtn = button(panel, 100, "Join by code", function()
    local lid, why = lg():joinCode(P.box:GetText() or "")
    if lid then H.joined(lid) H.say("joined; the league's record arrives from its members while they are online") P.box:SetText("")
    else H.say("not joined: " .. tostring(why)) end
    LeagueUI.redraw()
  end)
  P.codeBtn:SetPoint("TOPLEFT", 498, -224)
  panel:Hide()
end

-- Shift-click on an item while the search box is in use adds it (UI.lua hooks the game's link insertion)
function LeagueUI.link(link)
  if not P.search or not P.panel:IsShown() then return false end
  if P.search.HasFocus and not P.search:HasFocus() then return false end
  local id = tonumber(tostring(link):match("item:(%d+)"))
  if id then LeagueUI.add(id) return true end
  return false
end

function LeagueUI.add(id)
  local L, lid = lg(), active()
  if not L or not lid then return end
  local ok, why = L:addPick(lid, id)
  if not ok then H.say(itemName(id) .. ": " .. tostring(why)) end
  if P.search then P.search:SetText("") end
  LeagueUI.redraw()
end

function LeagueUI.current() return ns.League.roundAt(lg().env.now()) end

function LeagueUI.show(on) if P.panel then if on then P.panel:Show() else P.panel:Hide() end end end

function LeagueUI.redraw() if H and H.refresh then H.refresh() end end

-- ---------------------------------------------------------------- drawing

local function hideAll()
  for _, r in ipairs(P.rows) do r:Hide() end
  for _, r in ipairs(P.picks) do r:Hide() end
  for _, b in ipairs(P.sugg) do b:Hide() end
  P.search:Hide() P.status:Hide() P.even:Hide() P.seal:Hide()
  P.box:Hide() P.guildBtn:Hide() P.createBtn:Hide() P.codeBtn:Hide()
  P.prev:Hide() P.next:Hide() P.help:Hide()
end

-- the wheel over the window scrolls a long table (UI.lua keeps the offset): -> the first row's offset, kept in range
local function scrolled(n)
  local off = H.offset and H.offset() or 0
  local most = math.max(0, n - ROWS)
  if off > most then off = most if H.setOffset then H.setOffset(off) end end
  return off
end

local function drawPicks(L, lid, now)
  local r = ns.League.roundAt(now) + 1
  local lock = ns.League.lockOf(r)
  P.title:SetText(string.format("Your picks for week %d. Locks %s (in %s). %d of %d members have sealed.",
    r, when(lock), span(lock - now), L:sealedCount(lid, r), #L:members(lid)))
  local d = L:draft(lid)
  for i = 1, PICKS do
    local row, p = P.picks[i], d[i]
    if p then
      row.icon:SetTexture(H.itemIcon(p.id))
      row.cells[1]:SetText(itemName(p.id)) row.cells[1]:SetTextColor(H.qualityColour(p.id))
      local price = L.env.price(p.id)
      row.cells[2]:SetText(price and H.coins(price) or "-")
      row.dir.itemID, row.minus.itemID, row.plus.itemID, row.drop.itemID = p.id, p.id, p.id, p.id
      row.dir:Caption(p.d == "u" and "Rise" or "Fall")
      row.share:SetText(p.w .. "%")
      row:Show()
    else
      row:Hide()
    end
  end
  P.search:Show()
  shown(P.search.hint, (P.search:GetText() or "") == "")
  if (P.search:GetText() or "") == "" then                   -- nothing searched: how it works, under the box
    P.help:ClearAllPoints() P.help:SetPoint("TOPLEFT", 504, -74) P.help:SetWidth(284) P.help:SetHeight(140)
    P.help:SetText(paint(H.View.GREY, HELP_PICKS)) P.help:Show()
  end
  local q = (P.search:GetText() or ""):lower()
  local key = q .. "|" .. ns.League.pickText(d) .. "|" .. floor(now / 60)     -- searched again only when something changed
  if key ~= P.foundKey then
    local found, seen = {}, {}
    if #q >= 2 then
      for _, p in ipairs(d) do seen[p.id] = true end
      for id, row in pairs(L.env.items()) do
        local name = type(row) == "table" and row[5]
        if (not name or name:match("^item %d+$") or name:lower():find(q, 1, true)) and not seen[id] then   -- the name first: cheap
          local info = L.env.info(id)
          if info and info.name and info.name:lower():find(q, 1, true) and L:eligible(id) then
            found[#found + 1] = { id = id, name = info.name, sold = info.sold or 0 }
          end
        end
      end
      table.sort(found, function(a, b) if a.sold ~= b.sold then return a.sold > b.sold end return a.name < b.name end)
    end
    P.foundKey, P.found = key, found
  end
  local found = P.found
  for i = 1, SUGG do
    local b, f = P.sugg[i], found[i]
    if f then
      b.itemID = f.id
      b.text:SetText(f.name) b.text:SetTextColor(H.qualityColour(f.id))
      local price = L.env.price(f.id)
      b.price:SetText(price and H.coins(price) or "")
      b:Show()
    else
      b.itemID = nil
      b:Hide()
    end
  end
  local total, ok, why = L:draftState(lid)
  local m = L.store.mine[lid] and L.store.mine[lid][r]
  local sealed = m and ("Sealed " .. when(m.sealed) .. (ok and ", changed since: seal again" or "") .. ". ") or "Not sealed yet. "
  P.status:SetText(paint(H.View.GREY, sealed) .. (ok and paint(H.View.GREEN, "Ready to seal: " .. total .. "%.")
    or (why == "sealed" and paint(H.View.GREEN, "These are your sealed picks.")
    or paint(H.View.GOLD, why .. ". Each pick 10-50%, five at most."))))
  P.status:Show()
  shown(P.even, #d > 0)
  P.seal:Caption("Seal picks", not ok)
  P.seal:Show()
end

local function drawWeek(L, lid, now)
  local cur = ns.League.roundAt(now)
  local r = P.round or cur
  if r > cur then r = cur end
  P.round = r
  local rows, ended, final = L:standings(lid, r)
  local state = final and "final" or (ended and "ended, prices being noted" or ("live until " .. when(ns.League.lockOf(r + 1))))
  P.title:SetText(string.format("Week %d (from %s): %s.%s", r, when(ns.League.lockOf(r)), state,
    #rows == 0 and " Nobody in this league yet." or ""))
  P.prev:Show() P.next:Show()
  P.next:Caption("Later >", r >= cur)
  local cols = { { 4, 24, "RIGHT" }, { 34, 120 }, { 158, 64, "RIGHT" }, { 234, 540 } }
  local off = scrolled(#rows)
  local me = L.env.me
  local shown = 0
  for i = 1, ROWS do
    local x, row = rows[i + off], P.rows[i]
    if not x then break end
    place(row, cols)
    row.cells[1]:SetText(x.ret and ((i + off) .. ".") or "")
    row.cells[2]:SetText(short(x.who) .. (x.unseen and paint(H.View.GOLD, " ?") or ""))
    if x.who == me then row.cells[2]:SetTextColor(1, 0.82, 0) else row.cells[2]:SetTextColor(1, 1, 1) end
    row.cells[3]:SetText(x.ret and pct(x.ret) or "")
    local long, mid, small, brief, tip = {}, {}, {}, {}, { short(x.who) .. (x.ret and ("  " .. pct(x.ret, true)) or "") }
    for _, p in ipairs(x.picks) do
      local name, dir = itemName(p.id), (p.d == "u" and "up" or "down")
      local ch = p.change and (" " .. pct(p.change)) or paint(H.View.GREY, " (no price)")
      long[#long + 1] = name .. " " .. dir .. " " .. p.w .. "%" .. ch
      mid[#mid + 1] = cut(name, 12) .. " " .. dir .. " " .. p.w .. "%" .. ch
      small[#small + 1] = cut(name, 8) .. " " .. dir .. " " .. p.w .. "%" .. ch
      brief[#brief + 1] = cut(name, 10) .. ch                        -- the rest is in the row's tooltip
      tip[#tip + 1] = string.format("%s: %d%% on %s, %s to %s%s", name, p.w, p.d == "u" and "rise" or "fall",
        p.start and H.coins(p.start) or "?", p.finish and H.coins(p.finish) or "?",
        p.change and ("  " .. pct(p.change, true) .. (p.live and " so far" or "")) or "")
    end
    if x.unseen then
      tip[#tip + 1] = "?  No other member's copy had this seal before the lock: it may have been made after it."
    elseif x.seenBy and #x.seenBy > 0 then
      local names = {}
      for k = 1, min(4, #x.seenBy) do names[k] = short(x.seenBy[k]) end
      tip[#tip + 1] = "Sealed in time: seen before the lock by " .. table.concat(names, ", ") ..
        (#x.seenBy > 4 and (" and " .. (#x.seenBy - 4) .. " more") or "")
    end
    local sep = paint(H.View.GREY, " · ")
    if #long > 0 then
      fit(row.cells[4], 540, { table.concat(long, sep), table.concat(mid, sep), table.concat(small, sep), table.concat(brief, sep) })
    else
      row.cells[4]:SetText(paint(H.View.GREY, ({ none = "no picks", sealed = "sealed, not shown yet",
        void = "never shown: no score", hidden = "shown at the lock", disputed = "two different seals: no score" })[x.state] or ""))
    end
    row.tip = #long > 0 and tip or nil
    row.btn:Hide() row.btn2:Hide()
    row:Show()
    shown = i
  end
  for i = shown + 1, ROWS do P.rows[i]:Hide() P.rows[i].tip = nil end
end

-- "2026-12", -1 -> "2026-11"
local function shiftMonth(m, k)
  local y, n = tostring(m):match("^(%d+)%-(%d+)$")
  y, n = tonumber(y), tonumber(n) + k
  while n < 1 do n, y = n + 12, y - 1 end
  while n > 12 do n, y = n - 12, y + 1 end
  return string.format("%04d-%02d", y, n)
end

local function drawSeason(L, lid, now)
  local shift = min(0, P.monthShift or 0)
  P.monthShift = shift
  local rows, month = L:season(lid, shiftMonth(L:seasonNow(), shift))
  P.prev:Show() P.next:Show()
  P.next:Caption("Later >", shift >= 0)
  local champs = L:champions(lid)
  local past = {}
  for i = 1, min(3, #champs) do
    past[#past + 1] = LeagueUI.monthName(champs[i].month) .. " " .. short(champs[i].who) .. " (" .. pct(champs[i].total, true) .. ")"
  end
  P.title:SetText(LeagueUI.monthName(month) .. (shift < 0 and " season, final." or " season so far: each finished week's return, added up.") ..
    (shift == 0 and #past > 0 and ("  Champions: " .. table.concat(past, ", ")) or ""))
  local cols = { { 4, 24, "RIGHT" }, { 34, 160 }, { 200, 80, "RIGHT" }, { 300, 70, "RIGHT" }, { 380, 70, "RIGHT" }, { 460, 90, "RIGHT" } }
  local heads = { "", "", "Total", "Weeks", "Won", "Best week" }
  local shown = 0
  local off = scrolled(#rows + 1)
  for i = 1, ROWS do
    local x = rows[i + off]
    local row = P.rows[i]
    row.tip = nil
    place(row, cols)
    row.btn:Hide() row.btn2:Hide()
    if i == 1 then
      for k = 1, 6 do row.cells[k]:SetText(paint(H.View.GREY, heads[k])) end
      row:Show()
      shown = 1
    end
    local slot = P.rows[i + 1]
    if x and slot then
      place(slot, cols)
      slot.btn:Hide() slot.btn2:Hide()
      slot.cells[1]:SetText((i + off) .. ".") slot.cells[2]:SetText(short(x.who))
      if x.who == L.env.me then slot.cells[2]:SetTextColor(1, 0.82, 0) else slot.cells[2]:SetTextColor(1, 1, 1) end
      slot.cells[3]:SetText(pct(x.total)) slot.cells[4]:SetText(tostring(x.weeks)) slot.cells[5]:SetText(tostring(x.wins))
      slot.cells[6]:SetText(pct(x.best))
      slot:Show()
      shown = i + 1
    end
  end
  for i = shown + 1, ROWS do P.rows[i]:Hide() end
  if #rows == 0 then P.rows[1].cells[2]:SetText(paint(H.View.GREY, "No finished week in this season.")) end
end

local function drawLeagues(L, now)
  local list = L:leagues()
  P.title:SetText(#list == 0 and "You are in no league yet. Join your guild's, make a private one, or join one by its code."
    or ("Your leagues (" .. #list .. " of " .. ns.League.MAX_LEAGUES .. "). The one in use is in the button above."))
  local cols = { { 4, 220 }, { 230, 80 }, { 316, 90, "RIGHT" }, { 420, 120 } }
  local i = 0
  for _, r in ipairs(P.rows) do r.tip = nil end
  if #list == 0 then
    P.help:ClearAllPoints() P.help:SetPoint("TOPLEFT", 14, -52) P.help:SetWidth(700) P.help:SetHeight(120)
    P.help:SetText(HELP_NONE) P.help:Show()
  end
  for _, x in ipairs(list) do
    i = i + 1
    if i > ROWS - 1 then break end
    local row = P.rows[i]
    place(row, cols)
    row.cells[1]:SetText(x.name .. (x.lid == active() and paint(H.View.GOLD, "  (in use)") or ""))
    row.cells[2]:SetText(x.kind == "guild" and "guild" or "private")
    row.cells[3]:SetText(x.members .. (x.members == 1 and " member" or " members"))
    row.cells[4]:SetText(x.code and ("code " .. x.code) or "")
    row.btn.act = function() L.store.active = x.lid P.round = nil H.joined(x.lid) end
    row.btn:Caption("Use", x.lid == active()) row.btn:Show()
    row.btn2.act = function() L:leave(x.lid) end
    row.btn2:Caption("Leave", true) row.btn2:Show()
    row:Show()
  end
  for lid, inv in pairs(L.store.invites) do
    i = i + 1
    if i > ROWS - 1 then break end
    local row = P.rows[i]
    place(row, cols)
    row.cells[1]:SetText(paint(H.View.GOLD, short(inv.from or "?") .. " invites you to " .. (inv.name ~= "" and inv.name or "a league")))
    row.cells[2]:SetText("private") row.cells[3]:SetText("") row.cells[4]:SetText(inv.code and ("code " .. inv.code) or "")
    row.btn.act = function() local ok = L:joinCode(inv.code) if ok then H.joined(ok) end end
    row.btn:Caption("Join") row.btn:Show()
    row.btn2.act = function() L.store.invites[lid] = nil end
    row.btn2:Caption("Ignore", true) row.btn2:Show()
    row:Show()
  end
  for k = i + 1, ROWS do P.rows[k]:Hide() end
  P.box:Show() shown(P.box.hint, (P.box:GetText() or "") == "")
  P.guildBtn:Caption("Join guild league", not H.guild()) P.guildBtn:Show()
  P.createBtn:Show() P.codeBtn:Show()
end

-- the tab's banner line, and the tab drawn
function LeagueUI.banner(now)
  local L = lg()
  if not L or not (TSM_API and TSM_API.GetCustomPriceValue) then
    return "Flippy League needs TradeSkillMaster's prices: install TSM and its desktop app (both free), then /reload."
  end
  local lid = active()
  if not lid then return "Flippy League: pick items each week, everyone sees how they did on Monday. No gold changes hands." end
  local r = ns.League.roundAt(now)
  local x
  for _, it in ipairs(L:leagues()) do if it.lid == lid then x = it end end
  return string.format("%s: %d members. Week %d is on; picks for week %d lock %s (in %s).", x and x.name or lid,
    #L:members(lid), r, r + 1, when(ns.League.lockOf(r + 1)), span(ns.League.lockOf(r + 1) - now))
end

function LeagueUI.refresh(now)
  local L = lg()
  hideAll()
  local view = ui().leagueView or "picks"
  local lid = active()
  if not lid then view = "leagues" end                       -- in no league: only the ways in
  for _, b in ipairs(P.views) do b:Caption(b.caption, b.key ~= view) end
  P.leagueBtn:Caption(lid and ((L.store.leagues[lid].name or lid) .. "  >") or "No league", not lid)
  if not L then P.title:SetText("") return end
  if view == "picks" then drawPicks(L, lid, now)
  elseif view == "week" then drawWeek(L, lid, now)
  elseif view == "season" then drawSeason(L, lid, now)
  else drawLeagues(L, now) end
end

return LeagueUI
