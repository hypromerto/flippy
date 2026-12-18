-- Tests of Flippy League (League.lua) outside the game. Run by run.js (global LEAGUE_SRC; `bit` is the stand-in for the
-- game's bit library). The heart of it is a simulated guild: several players' copies of the league on one clock,
-- passing addon messages to each other, going offline and coming back, with prices that differ a little between their
-- copies of TSM; every copy must end with the same table, and no copy may be fooled by a forged message.
local ns = {}
assert(load(LEAGUE_SRC, "=League.lua"))("Flippy", ns)
local League = ns.League

local failures, current, ntests = 0, "?", 0
local function check(cond, msg) if not cond then failures = failures + 1 print("FAIL [" .. current .. "] " .. msg) end end
local function eq(a, b, msg) check(a == b, msg .. " (got " .. tostring(a) .. ", wanted " .. tostring(b) .. ")") end
local function near(a, b, msg) check(a and b and math.abs(a - b) < 1e-9, msg .. " (got " .. tostring(a) .. ", wanted " .. tostring(b) .. ")") end
local function test(name, fn)
  current, ntests = name, ntests + 1
  local ok, err = pcall(fn)
  if not ok then failures = failures + 1 print("FAIL [" .. name .. "] error: " .. tostring(err)) end
end

-- ---------------------------------------------------------------- a simulated realm

local ITEMS = { [101] = true, [102] = true, [103] = true, [104] = true, [105] = true, [106] = true }
local INFO = { [101] = { name = "Black Lotus", sold = 120 }, [102] = { name = "Arcane Crystal", sold = 300 },
               [103] = { name = "Thorium Bar", sold = 900 }, [104] = { name = "Runecloth", sold = 2000 },
               [105] = { name = "Rare Slow Thing", sold = 3 }, [106] = { name = "Slower Seller", sold = 50, off = true } }

local function Net(t0)
  local net = { t = t0, clients = {}, sent = {}, longest = 0 }
  function net:add(name)
    local c = { name = name, online = true, store = {}, prices = {}, inbox = {}, seed = #name * 7919 }
    c.env = {
      now = function() return net.t end, me = name,
      send = function(lid, text)
        net.sent[#net.sent + 1] = { from = name, lid = lid, text = text }
        net.longest = math.max(net.longest, #text)
        for _, o in pairs(net.clients) do
          if o.online and o.store.leagues and o.store.leagues[lid] and not net:lost() then o.inbox[#o.inbox + 1] = { text, name } end
        end
      end,
      whisper = function(to, text)
        local o = net.clients[to]
        if o and o.online then o.inbox[#o.inbox + 1] = { text, name } end
      end,
      price = function(id) return c.prices[id] end,
      items = function() return ITEMS end,
      info = function(id) return INFO[id] end,
      random = function(n) c.seed = (c.seed * 1103515245 + 12345) % 2147483648 return math.floor(c.seed / 65536) % n + 1 end,
    }
    c.lg = League.new(c.store, c.env)
    self.clients[name] = c
    return c
  end
  -- time passes with nobody doing anything (the game closed, or idle)
  function net:jump(seconds) self.t = self.t + seconds end
  -- time passes with the online copies ticking and their messages arriving
  function net:run(seconds, step)
    local stop = self.t + seconds
    while self.t < stop do
      self.t = self.t + (step or 1)
      for _, c in pairs(self.clients) do
        if c.online then
          local inbox = c.inbox
          c.inbox = {}
          for _, m in ipairs(inbox) do c.lg:receive(m[1], m[2], self.t) end
          c.lg:tick(self.t)
        end
      end
    end
  end
  net.drop, net.rng = 0, 4242
  function net:rand(n) self.rng = (self.rng * 1103515245 + 12345) % 2147483648 return math.floor(self.rng / 65536) % n + 1 end
  function net:lost() return self.drop > 0 and self:rand(1000) <= self.drop * 1000 end
  function net:offline(name) self.clients[name].online = false self.clients[name].inbox = {} end
  function net:online(name) self.clients[name].online = true end
  return net
end

local L1 = League.lockOf(1)

-- ---------------------------------------------------------------- the parts

test("SHA-256 matches the standard, with the game's bit library and without one", function()
  eq(League.sha256("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", "abc")
  eq(League.sha256(""), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", "the empty text")
  eq(League.sha256(string.rep("a", 1000)), "41edece42d63e8d9bf515a9ba6932e1c20cbc9f5a5d134645adb5db1b9737ea3", "several blocks")
  local a, x = League._tableOps()
  eq(League.sha256("abc", { a, x }), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", "without a bit library")
end)

test("rounds lock on Mondays at 00:00 UTC; seasons are calendar months", function()
  eq(League.lockOf(0), 1797206400, "round 0: Monday 2026-12-14")
  eq(League.roundAt(L1 - 1), 0, "a second before the lock: round 0 under way")
  eq(League.roundAt(L1), 1, "at the lock: round 1")
  local y, m, d = League.civil(0)
  check(y == 1970 and m == 1 and d == 1, "day 0 is 1970-01-01")
  y, m, d = League.civil(math.floor(L1 / 86400))
  check(y == 2026 and m == 12 and d == 21, "round 1 locks on 2026-12-21")
  eq(League.monthOf(1), "2026-12", "round 1 is in December's season")
  eq(League.monthOf(3), "2027-01", "round 3 (January 4) is in January's")
  y, m, d = League.civil(math.floor(951782400 / 86400))
  check(y == 2000 and m == 2 and d == 29, "a leap day")
end)

test("picks: one canonical text, and the rules a sealed set must keep", function()
  eq(League.pickText({ { id = 9, w = 50, d = "u" }, { id = 3, w = 50, d = "d" } }), "3:50:d;9:50:u", "sorted by item")
  check(League.parsePicks("3:50:d;9:50:u"), "a fair set")
  local _, why = League.parsePicks("3:60:d;9:40:u")
  eq(why, "a share out of bounds", "no share over 50%")
  _, why = League.parsePicks("3:50:d;9:40:u")
  eq(why, "shares add up to 90%, not 100%", "shares must add up to 100%")
  _, why = League.parsePicks("3:25:d;9:25:u;4:50:u")
  eq(why, "a share out of bounds", "shares in steps of ten")
  _, why = League.parsePicks("3:50:d;3:50:u")
  eq(why, "an item picked twice", "no item twice")
  _, why = League.parsePicks("1:10:u;2:10:u;3:20:u;4:20:u;5:20:u;6:20:u")
  eq(why, "more than 5 picks", "five at most")
end)

test("only busy, priced items may be picked; drafts fill and split shares sensibly", function()
  local net = Net(L1 - 3 * 86400)
  local a = net:add("Aslan-Ravencrest")
  a.prices = { [101] = 80000, [102] = 300, [103] = 2000, [104] = 900, [105] = 50000, [106] = 9000 }
  a.lg:joinGuild("Goblin Bank")
  local lid = "g:Goblin Bank"
  local ok, why = a.lg:addPick(lid, 105)
  check(not ok and why:find("sells under"), "a rare seller: no") ok, why = a.lg:addPick(lid, 106)
  check(not ok and why == "a slow seller", "a slower seller: no") ok, why = a.lg:addPick(lid, 102)
  check(not ok and why == "worth under 5s", "a cheap item: no") ok, why = a.lg:addPick(lid, 999)
  check(not ok and why:find("not an item"), "an item Flippy does not price: no")
  check(a.lg:addPick(lid, 101), "Black Lotus: yes")
  eq(a.lg:draft(lid)[1].w, 50, "the first pick takes the most a pick may (50%)")
  a.lg:addPick(lid, 103) a.lg:addPick(lid, 104)
  local total, can, why2 = a.lg:draftState(lid)
  eq(total, 110, "50 + 50 + 10") check(not can and why2:find("not 100"), "and cannot be sealed")
  a.lg:evenSplit(lid)
  local d = a.lg:draft(lid)
  eq(d[1].w + d[2].w + d[3].w, 100, "even split adds to 100") eq(d[1].w, 40, "the odd ten to the first")
  a.lg:setShare(lid, 101, 1)
  eq(d[1].w, 50, "a share up by ten") a.lg:setShare(lid, 101, 1)
  eq(d[1].w, 50, "never over 50")
  eq(a.lg:flip(lid, 103), "d", "Fall")
  a.lg:setShare(lid, 101, -1)
  check(select(2, a.lg:draftState(lid)), "back to 100: can be sealed")
  check(a.lg:seal(lid), "sealed")
  eq(select(3, a.lg:draftState(lid)), "sealed", "the same picks again need no new seal")
end)

-- ---------------------------------------------------------------- a whole round in a simulated guild

test("a guild round: sealed picks, reveals after the lock, notes of prices by everyone, the same table on every copy", function()
  local net = Net(L1 - 3 * 86400)
  local A, B, C = net:add("Aslan-Ravencrest"), net:add("Bora-Ravencrest"), net:add("Cem-Ravencrest")
  local lid = "g:Goblin Bank"
  local start = { [101] = 80000, [102] = 120000, [103] = 2000, [104] = 900 }
  for _, c in pairs({ A, B, C }) do for id, v in pairs(start) do c.prices[id] = v end end
  B.prices[101] = 81000                                              -- B's TSM saw Black Lotus a little dearer
  A.lg:joinGuild("Goblin Bank") B.lg:joinGuild("Goblin Bank") C.lg:joinGuild("Goblin Bank")
  net:run(40)
  for _, c in pairs({ A, B, C }) do eq(#c.lg:members(lid), 3, c.name .. " sees three members") end

  -- picks, sealed before the lock
  A.lg:addPick(lid, 101) A.lg:addPick(lid, 102) A.lg:flip(lid, 102)          -- Lotus up 50%, Crystal down 50%
  check(A.lg:seal(lid), "A sealed")
  B.lg:addPick(lid, 103) B.lg:setShare(lid, 103, 1) B.lg:setShare(lid, 103, 1)
  B.lg:addPick(lid, 104) B.lg:evenSplit(lid)                                -- Thorium 50% up, Runecloth 50% up
  check(B.lg:seal(lid), "B sealed")
  C.lg:addPick(lid, 101) C.lg:flip(lid, 101)                                -- C first bets on Lotus falling...
  C.lg:addPick(lid, 104) C.lg:evenSplit(lid)
  check(C.lg:seal(lid), "C sealed")
  net:run(5)
  C.lg:flip(lid, 101)                                                      -- ...changes their mind, seals again
  check(C.lg:seal(lid), "C sealed again")
  net:run(60)
  eq(A.lg:sealedCount(lid, 1), 3, "A sees three sealed sets")
  local picks, state = A.lg:picksOf(lid, 1, "Bora-Ravencrest")
  check(picks == nil and state == "sealed", "before the lock nobody sees anyone's picks")
  local sentBefore = {}
  for _, m in ipairs(net.sent) do if m.text:find("|R|", 1, true) then sentBefore[#sentBefore + 1] = m end end
  eq(#sentBefore, 0, "no reveal goes out before the lock")

  -- C goes away before the lock; A and B are on when it locks
  net:offline("Cem-Ravencrest")
  net.t = L1 + 600                                                -- the lock has passed
  net:run(120)
  picks, state = A.lg:picksOf(lid, 1, "Bora-Ravencrest")
  check(picks and state == "revealed", "after the lock A sees B's picks")
  picks, state = A.lg:picksOf(lid, 1, "Cem-Ravencrest")
  check(picks == nil and state == "sealed", "C has not revealed yet")
  local s101, n101 = A.lg:agreed(lid, 1, "s", 101)
  eq(s101, 80500, "Lotus's start: the median of A's and B's notes (80000, 81000)") eq(n101, 2, "two notes")

  -- C comes back two days later: reveals, takes its own note of the start, and catches up
  net:jump(2 * 86400)
  C.prices[104] = 950                                     -- prices moved; but C's snapshot is of now
  net:online("Cem-Ravencrest")
  net:run(300)
  picks = A.lg:picksOf(lid, 1, "Cem-Ravencrest")
  check(picks and picks[1].d == "u", "A sees C's last sealed set (Lotus up), revealed late")
  eq(#C.lg:members(lid), 3, "C caught up on the members")
  check(C.lg:picksOf(lid, 1, "Aslan-Ravencrest"), "and on A's picks")
  local s104 = A.lg:agreed(lid, 1, "s", 104)
  eq(s104, 900, "Runecloth's start: the median of 900, 900 and C's late 950")

  -- the week ends: A and B note the end prices; C is away
  net:offline("Cem-Ravencrest")
  for _, c in pairs({ A, B }) do c.prices[101], c.prices[102], c.prices[103], c.prices[104] = 96000, 102000, 2200, 990 end
  net.t = League.lockOf(2) + 900
  net:run(120)
  local rows, ended, final = A.lg:standings(lid, 1)
  check(ended and not final, "ended, not final until the window closes")
  -- the end of the window: final; C comes back and must agree with the others
  net.t = League.lockOf(2) + League.WINDOW + 60
  net:online("Cem-Ravencrest")
  net:run(300)
  eq(A.lg:agreed(lid, 1, "s", 101), 80000, "Lotus's start after C's note: the median of 80000, 81000, 80000")
  local want = {
    ["Aslan-Ravencrest"] = 0.5 * (96000 / 80000 - 1) + 0.5 * -(102000 / 120000 - 1),
    ["Bora-Ravencrest"] = 0.5 * (2200 / 2000 - 1) + 0.5 * (990 / 900 - 1),
    ["Cem-Ravencrest"] = 0.5 * (96000 / 80000 - 1) + 0.5 * (990 / 900 - 1),
  }
  for _, c in pairs({ A, B, C }) do
    local r, _, fin = c.lg:standings(lid, 1)
    check(fin, c.name .. ": final")
    for _, row in ipairs(r) do near(row.ret, want[row.who], c.name .. " scores " .. row.who) end
    eq(r[1].who, "Aslan-Ravencrest", c.name .. ": A won the week")
  end
  -- the season
  for _, c in pairs({ A, B, C }) do c.lg:tick(net.t) end
  local season = B.lg:season(lid, "2026-12")
  eq(#season, 3, "three in December's season") eq(season[1].who, "Aslan-Ravencrest", "A leads") eq(season[1].wins, 1, "with one week won")
  check(net.longest <= 255, "every message fits an addon message (longest " .. net.longest .. ")")
end)

-- ---------------------------------------------------------------- what may not fool a copy

test("forgeries and lateness: a fake reveal, a commit after the lock, a stranger's price notes", function()
  local net = Net(L1 - 86400)
  local A, B = net:add("Aslan-Ravencrest"), net:add("Bora-Ravencrest")
  local lid = "g:Goblin Bank"
  for _, c in pairs({ A, B }) do c.prices = { [101] = 80000, [102] = 120000, [103] = 2000, [104] = 900 } end
  A.lg:joinGuild("Goblin Bank") B.lg:joinGuild("Goblin Bank")
  net:run(30)
  A.lg:addPick(lid, 101) A.lg:addPick(lid, 103) A.lg:evenSplit(lid) A.lg:seal(lid)
  net:run(30)
  net.t = L1 + 60
  net:run(60)
  local real = A.lg:picksOf(lid, 1, "Aslan-Ravencrest")
  check(real and #real == 2, "A's real picks")
  -- someone sends a reveal in A's name with other picks: it does not match A's code
  B.lg:receive(table.concat({ "1", "R", lid, 1, "Aslan-Ravencrest", 1, "FAKESALTFAKESALT", "104:50:u;102:50:d" }, "|"), "Mallory-Ravencrest", net.t)
  local seen = B.lg:picksOf(lid, 1, "Aslan-Ravencrest")
  check(seen and seen[1].id == 101, "B still sees A's real picks")
  -- a commit in B's name dated after the lock does not count for that round
  B.lg:receive(table.concat({ "1", "C", lid, 1, "Bora-Ravencrest", 1, string.rep("ab", 16), L1 + 30 }, "|"), "Bora-Ravencrest", net.t)
  check(B.lg:commitOf(lid, 1, "Bora-Ravencrest") == nil, "no commit after the lock")
  -- a stranger's price notes are not counted
  B.lg:receive(table.concat({ "1", "S", lid, 1, "s", "Mallory-Ravencrest", "101=1" }, "|"), "Mallory-Ravencrest", net.t)
  B.lg:receive(table.concat({ "1", "S", lid, 1, "s", "Mallory-Ravencrest", "101=2" }, "|"), "Mallory-Ravencrest", net.t)
  B.lg:receive(table.concat({ "1", "S", lid, 1, "s", "Mallory-Ravencrest", "101=3" }, "|"), "Mallory-Ravencrest", net.t)
  eq(B.lg:agreed(lid, 1, "s", 101), 80000, "the median of members' notes only")
  -- an over-long or malformed message is ignored
  check(B.lg:receive(string.rep("x", 300), "Mallory-Ravencrest", net.t) == nil, "too long: ignored")
  check(B.lg:receive("1|C|" .. lid .. "|x|y", "Mallory-Ravencrest", net.t) ~= "event", "malformed: ignored")
end)

test("a set revealed before the lock by a faulty copy stays hidden until the lock", function()
  local net = Net(L1 - 86400)
  local A, B = net:add("Aslan-Ravencrest"), net:add("Bora-Ravencrest")
  local lid = "g:Goblin Bank"
  for _, c in pairs({ A, B }) do c.prices = { [101] = 80000, [103] = 2000 } end
  A.lg:joinGuild("Goblin Bank") B.lg:joinGuild("Goblin Bank")
  net:run(20)
  A.lg:addPick(lid, 101) A.lg:addPick(lid, 103) A.lg:evenSplit(lid) A.lg:seal(lid)
  net:run(20)
  local m = A.store.mine[lid][1]
  B.lg:receive(table.concat({ "1", "R", lid, 1, "Aslan-Ravencrest", m.seq, m.salt, m.text }, "|"), "Aslan-Ravencrest", net.t)
  local rows = B.lg:standings(lid, 1)
  local a
  for _, r in ipairs(rows) do if r.who == "Aslan-Ravencrest" then a = r end end
  eq(a.state, "hidden", "shown as hidden before the lock") eq(#a.picks, 0, "no picks shown")
end)

test("catching up: a new member gets everything from others; many members do not all send the same event", function()
  local net = Net(L1 + 3600)
  local names = { "A-R", "B-R", "C-R", "D-R", "E-R" }
  local cs = {}
  for i, n in ipairs(names) do cs[i] = net:add(n) cs[i].prices = { [101] = 80000, [103] = 2000, [104] = 900 } end
  for i = 1, 4 do cs[i].lg:joinGuild("Bank") end
  net:run(60)
  -- four members' picks for the next round
  for i = 1, 4 do cs[i].lg:addPick("g:Bank", 101) cs[i].lg:addPick("g:Bank", 104) cs[i].lg:evenSplit("g:Bank") cs[i].lg:seal("g:Bank") end
  net:run(120)
  local before = #net.sent
  cs[5].lg:joinGuild("Bank")
  net:run(400, 0.25)
  eq(#cs[5].lg:members("g:Bank"), 5, "the new member sees all five")
  eq(cs[5].lg:sealedCount("g:Bank", 2), 4, "and the four sealed sets")
  local copies = {}
  for i = before + 1, #net.sent do
    local t = net.sent[i].text
    if t:find("|C|", 1, true) then copies[t] = (copies[t] or 0) + 1 end
  end
  local most = 0
  for _, n in pairs(copies) do most = math.max(most, n) end
  check(most <= 3, "an event was sent at most three times to the new member, not once per member (" .. most .. ")")
end)

test("messages leave politely: a few at once, then one every 1.2 seconds", function()
  local net = Net(L1 + 3600)
  local A = net:add("Aslan-Ravencrest")
  A.lg:joinGuild("Bank")
  net.sent = {}
  for i = 1, 20 do A.lg:push("g:Bank", "1|D|g:Bank|m|0|" .. i, 3) end
  A.lg:flush(net.t)
  eq(#net.sent, League.BURST, "a burst at once (the join first)")
  check(net.sent[1].text:find("|J|", 1, true), "your own event before the summaries")
  A.lg:flush(net.t + 1.2)
  eq(#net.sent, League.BURST + 1, "then one more after 1.2 s")
  A.lg:flush(net.t + 1.2 * 30)
  eq(#net.sent, 2 * League.BURST + 1, "after a long wait, at most a burst again")
end)

test("private leagues: a code, an invitation by whisper, leaving", function()
  local net = Net(L1 + 3600)
  local A, B = net:add("Aslan-Ravencrest"), net:add("Bora-Ravencrest")
  local lid, code = A.lg:createPrivate("Lotus Lords")
  check(lid and #code == 6 and lid == "p:" .. code, "a six-letter code")
  check(not code:find("[01IO]"), "without letters that look alike")
  check(A.lg:invite(lid, "Bora-Ravencrest"), "invited")
  net:run(2)
  local inv = B.store.invites[lid]
  check(inv and inv.name == "Lotus Lords" and inv.from == "Aslan-Ravencrest", "B has the invitation")
  check(B.lg:joinCode(code:lower()), "B joins by the code (any case)")
  net:run(120)
  eq(#A.lg:members(lid), 2, "A sees B") eq(B.lg:leagues()[1].name, "Lotus Lords", "B knows the league's name")
  check(B.lg:leave(lid), "B leaves")
  net:run(30)
  eq(#A.lg:members(lid), 1, "A no longer counts B")
  check(not A.lg:invite("g:x", "B"), "no invitations to a league one is not in")
  local _, why = A.lg:joinCode("ABC")
  eq(why, "a league code has six letters and digits", "a short code")
  A.lg:joinGuild("Bank") A.lg:createPrivate("Two")
  eq(A.lg:count(), 3, "three leagues")
  local ok, why2 = A.lg:createPrivate("Three")
  check(not ok and why2:find("leagues already"), "three leagues at most (" .. tostring(ok) .. ", " .. tostring(why2) .. ")")
end)

test("results outlive the events: old rounds become history, then their events go", function()
  local net = Net(L1 - 3600)
  local A, B = net:add("Aslan-Ravencrest"), net:add("Bora-Ravencrest")
  for _, c in pairs({ A, B }) do c.prices = { [101] = 80000, [103] = 2000, [104] = 900 } end
  A.lg:joinGuild("Bank") B.lg:joinGuild("Bank")
  net:run(30)
  A.lg:addPick("g:Bank", 101)
  local ok, why = A.lg:seal("g:Bank")
  check(not ok and why:find("not 100"), "one pick at 50% cannot be sealed")
  A.store.drafts["g:Bank"][1].w = 100
  ok, why = A.lg:seal("g:Bank")
  eq(why, "a share out of bounds", "nor one item at 100%: at most half on one item")
  A.lg:addPick("g:Bank", 103) A.lg:evenSplit("g:Bank")
  check(A.lg:seal("g:Bank"), "two picks at 50%: sealed")
  net:run(30)
  net.t = L1 + 60 net:run(60)
  for _, c in pairs({ A, B }) do c.prices[101] = 88000 end
  net.t = League.lockOf(2) + 60 net:run(60)
  net.t = League.lockOf(2) + League.WINDOW + 60 net:run(30)
  near(A.lg:results("g:Bank", 1)["Aslan-Ravencrest"], 0.05, "round 1 final: +5% (Lotus +10% on half)")
  check(not (A.store.history["g:Bank"] and A.store.history["g:Bank"][1]), "not frozen while its events are here")
  net.t = League.lockOf(1 + League.KEEP_ROUNDS + 2) + 60
  A.lg.prunedAt = 0
  net:run(5)
  local left = 0
  for _, t in pairs(A.store.leagues["g:Bank"].events) do if t:find("|1|Aslan", 1, true) then left = left + 1 end end
  eq(left, 0, "round 1's events dropped long after")
  near(A.store.history["g:Bank"][1]["Aslan-Ravencrest"], 0.05, "its result kept as history")
  local season = A.lg:season("g:Bank", "2026-12")
  near(season[1] and season[1].total, 0.05, "and still counted in its season")
end)

test("eight members over three weeks, coming and going, one message in ten lost: every copy ends with the same tables", function()
  local net = Net(L1 - 5 * 86400)
  net.drop = 0.10
  local items = { 101, 103, 104, 102 }
  local cs, names = {}, {}
  for i = 1, 8 do
    names[i] = "P" .. i .. "-Ravencrest"
    cs[i] = net:add(names[i])
    for _, id in ipairs(items) do cs[i].prices[id] = ({ [101] = 80000, [102] = 120000, [103] = 2000, [104] = 900 })[id] + i * 10 end
    cs[i].lg:joinGuild("Bank")
  end
  local lid = "g:Bank"
  net:run(300)
  -- three rounds: everyone online seals two random picks each week; people come and go; prices drift
  for round = 1, 3 do
    for i = 1, 8 do
      if net.clients[names[i]].online then
        local lg = cs[i].lg
        cs[i].store.drafts[lid] = {}
        local a = items[net:rand(4)]
        local b = items[net:rand(4)]
        if a == b then b = items[(a == 101) and 2 or 1] end
        lg:addPick(lid, a) lg:addPick(lid, b) lg:evenSplit(lid)
        if net:rand(2) == 1 then lg:flip(lid, b) end
        lg:seal(lid)
      end
    end
    net:run(600)
    for i = 1, 8 do if net:rand(3) == 1 then net:offline(names[i]) else net:online(names[i]) end end
    net.t = League.lockOf(round) + 1800
    net:run(900)
    for i = 1, 8 do
      for _, id in ipairs(items) do cs[i].prices[id] = math.floor(cs[i].prices[id] * (0.9 + net:rand(20) / 100)) end
      if net:rand(4) == 1 then net:offline(names[i]) else net:online(names[i]) end
    end
    net.t = League.lockOf(round) + 3 * 86400
    net:run(600)
  end
  -- the last week ends; everyone comes back after the window and catches up
  net.t = League.lockOf(4) + 1800 net:run(900)
  net.t = League.lockOf(4) + League.WINDOW + 3600
  net.drop = 0
  for i = 1, 8 do net:online(names[i]) end
  net:run(1800)
  local function table_of(c, r)
    local rows = c.lg:standings(lid, r)
    local t = {}
    for _, row in ipairs(rows) do t[#t + 1] = row.who .. "=" .. (row.ret and string.format("%.9f", row.ret) or row.state) end
    return table.concat(t, ";")
  end
  for r = 1, 3 do
    local ref = table_of(cs[1], r)
    check(ref:find("=", 1, true), "round " .. r .. " has results")
    for i = 2, 8 do eq(table_of(cs[i], r), ref, names[i] .. " agrees on round " .. r) end
  end
  check(net.longest <= 255, "every message fits an addon message (longest " .. net.longest .. ")")
  for i = 1, 8 do eq(cs[i].lg.tooLong, nil, names[i] .. " never made a message too long to send") end
  local s1 = cs[1].lg:season(lid, "2026-12")
  for i = 2, 8 do
    local si = cs[i].lg:season(lid, "2026-12")
    eq(#si, #s1, names[i] .. ": as many in the season")
    for k = 1, #s1 do check(si[k].who == s1[k].who and math.abs(si[k].total - s1[k].total) < 1e-9, names[i] .. " agrees on the season's place " .. k) end
  end
end)

test("two different codes with the same number for one player: every copy picks the same, and marks it", function()
  local net = Net(L1 - 86400)
  local A, B = net:add("Aslan-Ravencrest"), net:add("Bora-Ravencrest")
  A.lg:joinGuild("Bank") B.lg:joinGuild("Bank")
  net:run(30)
  local lid = "g:Bank"
  local h1, h2 = string.rep("1", 32), string.rep("2", 32)
  for _, c in ipairs({ A, B }) do
    c.lg:receive(table.concat({ "1", "C", lid, 1, "Mallory-Ravencrest", 3, h2, L1 - 100 }, "|"), "x", net.t)
    c.lg:receive(table.concat({ "1", "C", lid, 1, "Mallory-Ravencrest", 3, h1, L1 - 200 }, "|"), "x", net.t)
  end
  local ca, da = A.lg:commitOf(lid, 1, "Mallory-Ravencrest")
  local cb, db = B.lg:commitOf(lid, 1, "Mallory-Ravencrest")
  check(ca.hash == h1 and cb.hash == h1, "both take the lower code") check(da and db, "both mark it disputed")
end)

test("a seal made after the lock and dated before it: no other copy had it in time, and everyone sees that", function()
  local net = Net(L1 - 86400)
  local A, B, C = net:add("Aslan-Ravencrest"), net:add("Bora-Ravencrest"), net:add("Cem-Ravencrest")
  local lid = "g:Bank"
  for _, c in pairs({ A, B, C }) do c.prices = { [101] = 80000, [103] = 2000, [104] = 900 } c.lg:joinGuild("Bank") end
  net:run(30)
  A.lg:addPick(lid, 101) A.lg:addPick(lid, 104) A.lg:evenSplit(lid) A.lg:seal(lid)
  B.lg:addPick(lid, 103) B.lg:addPick(lid, 104) B.lg:evenSplit(lid) B.lg:seal(lid)
  net:run(30)
  net.t = L1 + 2 * 86400                                   -- two days after the lock
  net:run(120)
  -- C's copy, changed to lie, seals now with a time before the lock, and reveals at once
  local text, salt = "101:50:u;103:50:u", "LATELATELATELATE"
  local code = League.codeOf(text, salt, "Cem-Ravencrest", lid, 1)
  C.lg:emit(lid, table.concat({ "1", "C", lid, 1, "Cem-Ravencrest", 1, code, L1 - 60 }, "|"))
  C.lg:emit(lid, table.concat({ "1", "R", lid, 1, "Cem-Ravencrest", 1, salt, text }, "|"))
  net:run(300)
  for _, c in pairs({ A, B, C }) do
    local rows = c.lg:standings(lid, 1)
    local by = {}
    for _, r in ipairs(rows) do by[r.who] = r end
    check(by["Cem-Ravencrest"].ret ~= nil, c.name .. ": the late seal still scores (a time cannot be proved)")
    check(by["Cem-Ravencrest"].unseen, c.name .. ": but it is marked: no other member had it before the lock")
    check(not by["Aslan-Ravencrest"].unseen and #by["Aslan-Ravencrest"].seenBy == 2, c.name .. ": A's seal was had by B and C")
    check(not by["Bora-Ravencrest"].unseen, c.name .. ": and B's by A and C")
  end
end)

print("league tests run: " .. ntests)
return failures
