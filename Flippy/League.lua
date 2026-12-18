-- Flippy League: a fantasy stock market on the real auction house. Every week the players of a league each pick up
-- to five items, each with a share of a play budget and a direction (Rise or Fall); when the week ends, whoever's
-- picks moved most their way wins. No gold changes hands.
--
-- Addons cannot reach the internet, but they can talk to each other inside the game. Every Flippy in a league sends
-- hidden addon messages to the others (over guild chat for a guild league, over a hidden channel for a private one).
-- Each copy keeps the league's whole record as a set of small signed-by-content events, and copies compare summaries
-- now and then and fill in what the other lacks, so a player who was away catches up when they log in.
--
-- Nothing needs trusting:
--   * picks are SEALED before the lock: a player sends a SHA-256 code of their picks and a secret salt, and reveals
--     picks and salt only after the lock, so nobody can copy them or change them once prices move;
--   * prices come from everyone: each copy notes TradeSkillMaster's market value of every item at its first login
--     after a lock, and a round's start and end price of an item is the MEDIAN of the members' notes;
--   * scores are worked out by every copy from the same events, so nobody reports their own score;
--   * a seal carries the time its sender gives it, so a copy changed to lie could seal after the lock: every copy
--     therefore tells the league, after the lock, which seals it had before the lock ("witnesses"), and a seal no
--     other member had in time is marked for everyone to see.
--
-- No frames in this file, so it runs and is tested outside the game. What it needs from the game comes in `env`:
--   now()              server time, seconds since 1970 (GetServerTime)
--   me                 "Name-Realm" of the player
--   send(lid, text)    put one addon message on the league's channel (the window maps a league to its channel)
--   whisper(name, text) one addon message to one player (invitations)
--   price(itemID)      TSM's market value of an item on the player's house, copper, or nil
--   items()            { [itemID] = true } every item of the price table (what a snapshot notes)
--   info(itemID)       { name, sold a day, slower seller } from the price table, or nil
--   random(n)          a random whole number 1..n
local ADDON, ns = ...
ns = ns or {}

local League = {}
League.__index = League
ns.League = League

local floor, min, max = math.floor, math.min, math.max
local format, sub, byte = string.format, string.sub, string.byte

League.V = "1"
League.PREFIX = "FlippyLg"
League.EPOCH = 1797206400            -- Monday 2026-12-14 00:00 UTC; round r locks at EPOCH + r weeks
League.WEEK = 7 * 86400
League.WINDOW = 3 * 86400            -- a price note counts when taken within 3 days after a lock
League.MAX_PICKS = 5
League.STEP, League.MIN_W, League.MAX_W = 10, 10, 50
League.MIN_SOLD, League.MIN_PRICE = 20, 500   -- an item may be picked when it sells 20+ a day and is worth 5s+
League.MAX_LEAGUES = 3
League.KEEP_ROUNDS = 10              -- events of older rounds are dropped; their results are kept
League.DIGEST_EVERY = 180            -- seconds between summaries sent to a league
League.SEND_EVERY, League.BURST = 1.2, 4   -- messages: one every 1.2 s per league, four at once at most
League.CODE = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"   -- private league codes: no 0/O or 1/I to misread

-- ---------------------------------------------------------------- SHA-256 in plain Lua 5.1
-- With the game's bit library when it is there, else four bits at a time through small tables; every value is kept
-- as a whole number from 0 to 2^32 - 1, so it works whether the library answers signed or unsigned.

local TWO32 = 4294967296
local band, bxor
do
  local b = rawget(_G, "bit")
  if b and b.band and b.bxor then
    band = function(x, y) return b.band(x, y) % TWO32 end
    bxor = function(x, y) return b.bxor(x, y) % TWO32 end
  end
end
local function tableOps()
  local AND, XOR = {}, {}
  for i = 0, 15 do
    AND[i], XOR[i] = {}, {}
    for j = 0, 15 do
      local a, x, p, ii, jj = 0, 0, 1, i, j
      for _ = 1, 4 do
        local bi, bj = ii % 2, jj % 2
        if bi == 1 and bj == 1 then a = a + p end
        if bi ~= bj then x = x + p end
        ii, jj, p = (ii - bi) / 2, (jj - bj) / 2, p * 2
      end
      AND[i][j], XOR[i][j] = a, x
    end
  end
  local function op(t, x, y)
    x, y = x % TWO32, y % TWO32
    local r, p = 0.0, 1.0                   -- doubles throughout, as in the game (a test Lua may wrap integers)
    for _ = 1, 8 do
      local a, c = x % 16, y % 16
      r = r + t[a][c] * p
      x, y, p = (x - a) / 16, (y - c) / 16, p * 16
    end
    return r
  end
  return function(x, y) return op(AND, x, y) end, function(x, y) return op(XOR, x, y) end
end
if not band then band, bxor = tableOps() end
League._tableOps = tableOps                      -- for the tests: the same hash without a bit library

local function rotr(x, n) local lo = x % 2 ^ n return lo * 2 ^ (32 - n) + (x - lo) / 2 ^ n end
local function shr(x, n) return floor(x / 2 ^ n) end
local K = {
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
}
for i = 1, 64 do K[i] = K[i] % TWO32 end    -- a no-op in the game; where hex literals wrap, it puts them right

function League.sha256(msg, ops)
  local AND, XOR = band, bxor
  if ops then AND, XOR = ops[1], ops[2] end
  local len = #msg
  local bits = len * 8
  local tail = {}
  for i = 7, 0, -1 do tail[#tail + 1] = string.char(floor(bits / 256 ^ i) % 256) end
  msg = msg .. "\128" .. string.rep("\0", (55 - len) % 64) .. table.concat(tail)
  local H = { 0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19 }
  for i = 1, 8 do H[i] = H[i] % TWO32 end
  local w = {}
  for p = 1, #msg, 64 do
    for i = 1, 16 do
      local o = p + (i - 1) * 4
      w[i] = ((byte(msg, o) * 256.0 + byte(msg, o + 1)) * 256.0 + byte(msg, o + 2)) * 256.0 + byte(msg, o + 3)
    end
    for i = 17, 64 do
      local a, b = w[i - 15], w[i - 2]
      local s0 = XOR(XOR(rotr(a, 7), rotr(a, 18)), shr(a, 3))
      local s1 = XOR(XOR(rotr(b, 17), rotr(b, 19)), shr(b, 10))
      w[i] = (w[i - 16] + s0 + w[i - 7] + s1) % TWO32
    end
    local a, b, c, d, e, f, g, h = H[1], H[2], H[3], H[4], H[5], H[6], H[7], H[8]
    for i = 1, 64 do
      local S1 = XOR(XOR(rotr(e, 6), rotr(e, 11)), rotr(e, 25))
      local ch = XOR(AND(e, f), AND(TWO32 - 1 - e, g))
      local t1 = (h + S1 + ch + K[i] + w[i]) % TWO32
      local S0 = XOR(XOR(rotr(a, 2), rotr(a, 13)), rotr(a, 22))
      local maj = XOR(XOR(AND(a, b), AND(a, c)), AND(b, c))
      h, g, f, e, d, c, b, a = g, f, e, (d + t1) % TWO32, c, b, a, (t1 + S0 + maj) % TWO32
    end
    H[1], H[2], H[3], H[4] = (H[1] + a) % TWO32, (H[2] + b) % TWO32, (H[3] + c) % TWO32, (H[4] + d) % TWO32
    H[5], H[6], H[7], H[8] = (H[5] + e) % TWO32, (H[6] + f) % TWO32, (H[7] + g) % TWO32, (H[8] + h) % TWO32
  end
  local out = {}
  for i = 1, 8 do out[i] = format("%04x%04x", floor(H[i] / 65536), H[i] % 65536) end
  return table.concat(out)
end

local function eventID(text) return sub(League.sha256(text), 1, 8) end
League.eventID = eventID

-- ---------------------------------------------------------------- rounds and time

-- round r locks at EPOCH + r weeks and runs to the next lock; `current` is the round under way (locked),
-- `current + 1` the one open for picks
function League.lockOf(r) return League.EPOCH + r * League.WEEK end
function League.roundAt(t) return floor((t - League.EPOCH) / League.WEEK) end
-- a day count since 1970 -> year, month, day (the civil calendar, by arithmetic: no date library needed)
local function civil(days)
  local z = days + 719468
  local era = floor(z / 146097)
  local doe = z - era * 146097
  local yoe = floor((doe - floor(doe / 1460) + floor(doe / 36524) - floor(doe / 146096)) / 365)
  local doy = doe - (365 * yoe + floor(yoe / 4) - floor(yoe / 100))
  local mp = floor((5 * doy + 2) / 153)
  local d = doy - floor((153 * mp + 2) / 5) + 1
  local m = mp < 10 and mp + 3 or mp - 9
  local y = yoe + era * 400 + (m <= 2 and 1 or 0)
  return y, m, d
end
League.civil = civil
-- a season is the calendar month (UTC) of a round's lock: "2026-12"
function League.monthOf(r) local y, m = civil(floor(League.lockOf(r) / 86400)) return format("%04d-%02d", y, m) end

-- ---------------------------------------------------------------- picks: a canonical text, and checks

-- picks = { { id = itemID, w = percent, d = "u" | "d" }, ... } -> "id:w:d;..." sorted by item
function League.pickText(picks)
  local t = {}
  for _, p in ipairs(picks) do t[#t + 1] = p end
  table.sort(t, function(a, b) return a.id < b.id end)
  local out = {}
  for _, p in ipairs(t) do out[#out + 1] = p.id .. ":" .. p.w .. ":" .. p.d end
  return table.concat(out, ";")
end

-- -> picks, or nil and why not
function League.parsePicks(text)
  if type(text) ~= "string" or text == "" then return nil, "no picks" end
  local picks, seen, total = {}, {}, 0
  for part in string.gmatch(text, "[^;]+") do
    local id, w, d = part:match("^(%d+):(%d+):([ud])$")
    id, w = tonumber(id), tonumber(w)
    if not id or not w then return nil, "unreadable pick" end
    if seen[id] then return nil, "an item picked twice" end
    if w < League.MIN_W or w > League.MAX_W or w % League.STEP ~= 0 then return nil, "a share out of bounds" end
    seen[id], total = true, total + w
    picks[#picks + 1] = { id = id, w = w, d = d }
  end
  if #picks > League.MAX_PICKS then return nil, "more than " .. League.MAX_PICKS .. " picks" end
  if total ~= 100 then return nil, "shares add up to " .. total .. "%, not 100%" end
  return picks
end

local function clean(s, n) return (tostring(s or ""):gsub("[|;:,=]", ""):sub(1, n or 24)) end

-- ---------------------------------------------------------------- the league object

function League.new(store, env)
  local self = setmetatable({}, League)
  store.leagues = store.leagues or {}       -- [lid] = { name, kind, code, events = { [id] = text } }
  store.mine = store.mine or {}             -- [lid] = { [round] = { picks, text, salt, seq, sealed, revealed } }
  store.drafts = store.drafts or {}         -- [lid] = picks not sealed yet
  store.snaps = store.snaps or {}           -- [lock time] = { at, v = { [itemID] = copper } }
  store.reported = store.reported or {}     -- [lid .. "|" .. round .. "|" .. phase] = { [itemID] = true }
  store.history = store.history or {}       -- [lid] = { [round] = { [player] = percent } } once final
  store.invites = store.invites or {}       -- [lid] = { from, name, code, at }
  store.seen = store.seen or {}             -- [lid] = { [round] = { [seal code] = true } }: others' seals had before the lock
  self.store, self.env = store, env
  self.idx = {}                             -- [lid] = parsed events, rebuilt from the store
  self.queue, self.tokens, self.lastSend = {}, {}, {}
  self.planned = {}                         -- [lid .. id] = { at, text }: events to send unless heard first
  self.parts = {}                           -- want-lists arriving in pieces: [sender .. lid .. bucket] = { n, ids }
  self.lastDigest, self.lastWant, self.lastBuckets = {}, {}, {}
  self.nextDigestAt = 0
  for lid in pairs(store.leagues) do self:reindex(lid) end
  return self
end

function League:now() return self.env.now() end

-- every event of a league, parsed into what the scores need
function League:reindex(lid)
  local L = self.store.leagues[lid]
  local x = { joins = {}, commits = {}, reveals = {}, notes = {}, witness = {}, buckets = {} }
  self.idx[lid] = x
  self.ver = self.ver or {}
  self.ver[lid] = (self.ver[lid] or 0) + 1
  if not L then return x end
  for id, text in pairs(L.events) do self:index(lid, id, text) end
  return x
end

local function split(text)
  local t = {}
  for part in (text .. "|"):gmatch("([^|]*)|") do t[#t + 1] = part end
  return t
end

local function bucketOf(f) if f[2] == "J" or f[2] == "L" then return "m" end return "r" .. f[4] end

-- one event into the index; -> true when it is well formed
function League:index(lid, id, text)
  local x = self.idx[lid] or self:reindex(lid)
  local f = split(text)
  if f[1] ~= League.V or f[3] ~= lid then return false end
  local kind = f[2]
  if kind == "J" or kind == "L" then
    local t = tonumber(f[5])
    if not f[4] or f[4] == "" or not t then return false end
    local j = x.joins[f[4]]
    if not j or t > j.t or (t == j.t and kind == "L") then x.joins[f[4]] = { t = t, kind = kind, name = f[6] } end
    if kind == "J" and f[6] and f[6] ~= "" and not x.name then x.name = f[6] end
  elseif kind == "C" then
    local r, seq, t = tonumber(f[4]), tonumber(f[6]), tonumber(f[8])
    if not r or not seq or not t or not f[7] or not f[7]:match("^%x+$") or #f[7] ~= 32 then return false end
    x.commits[r] = x.commits[r] or {}
    local list = x.commits[r][f[5]] or {}
    list[#list + 1] = { seq = seq, hash = f[7], t = t }
    x.commits[r][f[5]] = list
  elseif kind == "R" then
    local r, seq = tonumber(f[4]), tonumber(f[6])
    if not r or not seq or not f[7] or not f[8] then return false end
    x.reveals[r] = x.reveals[r] or {}
    local list = x.reveals[r][f[5]] or {}
    list[#list + 1] = { seq = seq, salt = f[7], text = f[8] }
    x.reveals[r][f[5]] = list
  elseif kind == "K" then                                   -- seals this member had before the lock
    local r, who = tonumber(f[4]), f[5]
    if not r or not who or who == "" or not f[6] then return false end
    x.witness[r] = x.witness[r] or {}
    for h in f[6]:gmatch("%x+") do
      local w = x.witness[r][h] or {}
      w[who] = true
      x.witness[r][h] = w
    end
  elseif kind == "S" then
    local r, ph, who = tonumber(f[4]), f[5], f[6]
    if not r or (ph ~= "s" and ph ~= "e") or not who or not f[7] then return false end
    x.notes[r] = x.notes[r] or { s = {}, e = {} }
    for item, v in f[7]:gmatch("(%d+)=(%d+)") do
      local n = x.notes[r][ph][tonumber(item)] or {}
      local cur = n[who]
      v = tonumber(v)
      if v > 0 and (not cur or v < cur) then n[who] = v end   -- one note per member; the lower when two disagree
      x.notes[r][ph][tonumber(item)] = n
    end
  else
    return false
  end
  local key = bucketOf(f)
  local b = x.buckets[key] or { ids = {}, count = 0, sum = 0 }
  if not b.ids[id] then
    b.ids[id], b.count, b.sum = true, b.count + 1, (b.sum + tonumber(sub(id, 1, 6), 16)) % 1073741824
  end
  x.buckets[key] = b
  return true
end

-- an event from this copy or from the network: kept once (its id is its content's hash), indexed
-- -> id when it was new
function League:add(lid, text)
  local L = self.store.leagues[lid]
  if not L or #text > 250 then return nil end
  local r = tonumber(text:match("^%d|[CRSK]|[^|]*|(%-?%d+)|"))
  if r and not self:kept("r" .. r, self:now()) then return nil end       -- history now: not taken in again
  local id = eventID(text)
  if L.events[id] then return nil end
  if not self:index(lid, id, text) then return nil end
  local who, code = text:match("^%d|C|[^|]*|%-?%d+|([^|]*)|%d+|(%x+)|")
  if who and who ~= self.env.me and self:now() < League.lockOf(r) then  -- another's seal, here before the lock
    local seen = self.store.seen[lid] or {}
    seen[r] = seen[r] or {}
    seen[r][code:sub(1, 8)] = true
    self.store.seen[lid] = seen
  end
  L.events[id] = text
  self.ver[lid] = (self.ver[lid] or 0) + 1
  return id
end

-- one of this copy's own events: kept, and sent to the league
function League:emit(lid, text)
  local id = self:add(lid, text)
  if id then self:push(lid, text, 1) end
  self.dirtyAt = self:now()
  return id
end

-- ---------------------------------------------------------------- leagues: guild, private, joining, leaving

function League:leagues()
  local out = {}
  for lid, L in pairs(self.store.leagues) do
    out[#out + 1] = { lid = lid, name = L.name or self.idx[lid].name or lid, kind = L.kind, code = L.code,
                      members = #self:members(lid) }
  end
  table.sort(out, function(a, b) return a.lid < b.lid end)
  return out
end

function League:count() local n = 0 for _ in pairs(self.store.leagues) do n = n + 1 end return n end

local function newLeague(self, lid, fields)
  if self.store.leagues[lid] then return false, "you are in that league already" end
  if self:count() >= League.MAX_LEAGUES then return false, "you are in " .. League.MAX_LEAGUES .. " leagues already" end
  local L = { events = {}, joined = self:now() }
  for k, v in pairs(fields) do L[k] = v end
  self.store.leagues[lid] = L
  self:reindex(lid)
  self.store.active = self.store.active or lid
  self:emit(lid, table.concat({ League.V, "J", lid, self.env.me, self:now(), clean(L.name) }, "|"))
  self.nextDigestAt = self:now() + 2
  return lid
end

function League:joinGuild(guild)
  if not guild or guild == "" then return false, "you are not in a guild" end
  return newLeague(self, "g:" .. clean(guild, 40), { kind = "guild", name = clean(guild, 40) })
end

function League:createPrivate(name)
  local code
  for _ = 1, 10 do                                  -- a code already taken here is drawn again
    local c = {}
    for i = 1, 6 do local k = self.env.random(#League.CODE) c[i] = League.CODE:sub(k, k) end
    code = table.concat(c)
    if not self.store.leagues["p:" .. code] then break end
  end
  local lid, why = newLeague(self, "p:" .. code, { kind = "private", code = code, name = clean(name ~= "" and name or ("League " .. code)) })
  return lid, why or code
end

function League:joinCode(code)
  code = tostring(code or ""):upper():gsub("[^%w]", "")
  if #code ~= 6 then return false, "a league code has six letters and digits" end
  local inv = self.store.invites["p:" .. code]
  self.store.invites["p:" .. code] = nil
  return newLeague(self, "p:" .. code, { kind = "private", code = code, name = inv and inv.name })
end

function League:leave(lid)
  if not self.store.leagues[lid] then return false end
  self:push(lid, table.concat({ League.V, "L", lid, self.env.me, self:now() }, "|"), 1)
  self.store.leagues[lid], self.store.mine[lid], self.store.drafts[lid], self.idx[lid] = nil, nil, nil, nil
  if self.store.active == lid then self.store.active = next(self.store.leagues) end
  return true
end

-- an invitation to a private league, whispered to one player
function League:invite(lid, name)
  local L = self.store.leagues[lid]
  if not L or L.kind ~= "private" then return false, "only private leagues take invitations; a guild league is the guild" end
  if not name or name == "" then return false, "who?" end
  self.env.whisper(name, table.concat({ League.V, "I", lid, clean(L.name or ""), L.code }, "|"))
  return true
end

-- members: everyone whose latest word in the league is joining
function League:members(lid)
  local x = self.idx[lid]
  local out = {}
  if not x then return out end
  for who, j in pairs(x.joins) do if j.kind == "J" then out[#out + 1] = who end end
  table.sort(out)
  return out
end

-- ---------------------------------------------------------------- your picks: a draft, then sealed

function League:eligible(id)
  local i = self.env.info(id)
  if not i then return false, "not an item Flippy prices" end
  if i.off then return false, "a slow seller" end
  if (i.sold or 0) < League.MIN_SOLD then return false, "sells under " .. League.MIN_SOLD .. " a day" end
  local p = self.env.price(id)
  if not p then return false, "TSM has no price for it" end
  if p < League.MIN_PRICE then return false, "worth under 5s" end
  return true
end

function League:draft(lid)
  local d = self.store.drafts[lid]
  if d then return d end
  local r = League.roundAt(self:now()) + 1
  local m = self.store.mine[lid] and (self.store.mine[lid][r] or self.store.mine[lid][r - 1])
  d = {}
  if m then for _, p in ipairs(m.picks) do d[#d + 1] = { id = p.id, w = p.w, d = p.d } end end
  self.store.drafts[lid] = d
  return d
end

function League:addPick(lid, id)
  local d = self:draft(lid)
  for _, p in ipairs(d) do if p.id == id then return false, "already picked" end end
  if #d >= League.MAX_PICKS then return false, "five picks at most" end
  local ok, why = self:eligible(id)
  if not ok then return false, why end
  local used = 0
  for _, p in ipairs(d) do used = used + p.w end
  d[#d + 1] = { id = id, w = max(League.MIN_W, min(League.MAX_W, 100 - used > 0 and 100 - used or League.MIN_W)), d = "u" }
  return true
end

function League:removePick(lid, id)
  local d = self:draft(lid)
  for i, p in ipairs(d) do if p.id == id then table.remove(d, i) return true end end
  return false
end

function League:setShare(lid, id, dir)
  for _, p in ipairs(self:draft(lid)) do
    if p.id == id then p.w = max(League.MIN_W, min(League.MAX_W, p.w + dir * League.STEP)) return p.w end
  end
end

function League:flip(lid, id)
  for _, p in ipairs(self:draft(lid)) do if p.id == id then p.d = (p.d == "u") and "d" or "u" return p.d end end
end

-- equal shares in steps of ten, the odd tens going to the first picks
function League:evenSplit(lid)
  local d = self:draft(lid)
  if #d == 0 then return end
  local base = floor(100 / #d / League.STEP) * League.STEP
  local left = 100 - base * #d
  for _, p in ipairs(d) do
    p.w = base
    if left > 0 then p.w, left = p.w + League.STEP, left - League.STEP end
  end
end

-- the draft as it stands: -> total %, and whether it can be sealed (and why not)
function League:draftState(lid)
  local d, total = self:draft(lid), 0
  for _, p in ipairs(d) do total = total + p.w end
  if #d == 0 then return total, false, "pick at least one item" end
  if total ~= 100 then return total, false, "shares add up to " .. total .. "%, not 100%" end
  local okRules, why = League.parsePicks(League.pickText(d))
  if not okRules then return total, false, why end
  local r = League.roundAt(self:now()) + 1
  local m = self.store.mine[lid] and self.store.mine[lid][r]
  if m and m.text == League.pickText(d) then return total, false, "sealed" end
  return total, true
end

-- seal the draft for the next round: a code goes out now, the picks only after the lock
function League:seal(lid)
  local total, ok, why = self:draftState(lid)
  if not ok then return false, why end
  local r = League.roundAt(self:now()) + 1
  local text = League.pickText(self:draft(lid))
  local salt = {}
  for i = 1, 16 do local k = self.env.random(#League.CODE) salt[i] = League.CODE:sub(k, k) end
  salt = table.concat(salt)
  self.store.mine[lid] = self.store.mine[lid] or {}
  local prev = self.store.mine[lid][r]
  local seq = (prev and prev.seq or 0) + 1
  local picks = League.parsePicks(text)
  self.store.mine[lid][r] = { picks = picks, text = text, salt = salt, seq = seq, sealed = self:now() }
  self:emit(lid, table.concat({ League.V, "C", lid, r, self.env.me, seq, League.codeOf(text, salt, self.env.me, lid, r), self:now() }, "|"))
  return true, r
end

function League.codeOf(text, salt, who, lid, r)
  return sub(League.sha256(text .. "|" .. salt .. "|" .. who .. "|" .. lid .. "|" .. r), 1, 32)
end

-- ---------------------------------------------------------------- what everyone picked, and what it scored

-- a player's binding commit for a round: the highest sequence sealed before the lock; when two different codes share
-- it (a fault or a forgery), the lower code, the same on every copy, and the player is marked disputed
function League:commitOf(lid, r, who)
  local list = self.idx[lid] and self.idx[lid].commits[r] and self.idx[lid].commits[r][who]
  if not list then return nil end
  local lock, best, disputed = League.lockOf(r), nil, false
  for _, c in ipairs(list) do
    if c.t < lock then
      if not best or c.seq > best.seq or (c.seq == best.seq and c.hash < best.hash) then
        if best and c.seq == best.seq and c.hash ~= best.hash then disputed = true end
        best = c
      elseif c.seq == best.seq and c.hash ~= best.hash then
        disputed = true
      end
    end
  end
  return best, disputed
end

-- the members other than its author whose copies had a player's counted seal before the lock -> list, and whether
-- any other member has said what they had (until someone has, nobody can say the seal was missed)
function League:witnesses(lid, r, who)
  local c = self:commitOf(lid, r, who)
  local x = self.idx[lid]
  if not c or not x or not x.witness[r] then return {}, false end
  local members, out, anyone = {}, {}, false
  for _, m in ipairs(self:members(lid)) do members[m] = true end
  for _, ws in pairs(x.witness[r]) do for m in pairs(ws) do if m ~= who and members[m] then anyone = true end end end
  for m in pairs(x.witness[r][c.hash:sub(1, 8)] or {}) do if m ~= who and members[m] then out[#out + 1] = m end end
  table.sort(out)
  return out, anyone
end

-- a player's picks for a round, once revealed and matching the commit -> picks, or nil and the state
function League:picksOf(lid, r, who)
  self.pcache = self.pcache or {}
  local key = lid .. "|" .. r .. "|" .. who
  local hit = self.pcache[key]
  if hit and hit.ver == self.ver[lid] then return hit.picks, hit.state end
  local picks, state = self:findPicks(lid, r, who)
  self.pcache[key] = { ver = self.ver[lid], picks = picks, state = state }
  return picks, state
end

function League:findPicks(lid, r, who)
  local c, disputed = self:commitOf(lid, r, who)
  if not c then return nil, "none" end
  local list = self.idx[lid].reveals[r] and self.idx[lid].reveals[r][who]
  for _, rv in ipairs(list or {}) do
    if rv.seq == c.seq and League.codeOf(rv.text, rv.salt, who, lid, r) == c.hash then
      local picks = League.parsePicks(rv.text)
      if picks then return picks, disputed and "disputed" or "revealed" end
    end
  end
  return nil, "sealed"
end

local function median(v)
  table.sort(v)
  local n = #v
  if n == 0 then return nil end
  if n % 2 == 1 then return v[(n + 1) / 2] end
  return floor((v[n / 2] + v[n / 2 + 1]) / 2)
end

-- the agreed price of an item at a round's start ("s") or end ("e"): the median of the members' notes
function League:agreed(lid, r, ph, id)
  local x = self.idx[lid]
  local n = x and x.notes[r] and x.notes[r][ph][id]
  if not n then return nil, 0 end
  local members, v = {}, {}
  for _, who in ipairs(self:members(lid)) do members[who] = true end
  for who, val in pairs(n) do if members[who] then v[#v + 1] = val end end
  return median(v), #v
end

-- a round's table: every member with picks, each pick's start and end price and change, the return, the state.
-- `live`: for the round under way, end prices are this copy's own TSM values until the round ends
function League:standings(lid, r)
  local now = self:now()
  local ended = now >= League.lockOf(r + 1)
  local final = now >= League.lockOf(r + 1) + League.WINDOW
  local rows = {}
  for _, who in ipairs(self:members(lid)) do
    local picks, state = self:picksOf(lid, r, who)
    local row = { who = who, state = state, picks = {}, ret = nil }
    if picks and now >= League.lockOf(r) then
      local ret, priced = 0, 0
      for _, p in ipairs(picks) do
        local s = self:agreed(lid, r, "s", p.id)
        local e, en = self:agreed(lid, r, "e", p.id)
        local live = false
        if not e and not final then e, live = self.env.price(p.id), true end
        local ch
        if s and e and s > 0 then
          ch = (e / s - 1) * (p.d == "u" and 1 or -1)
          ret, priced = ret + p.w / 100 * ch, priced + 1
        end
        row.picks[#row.picks + 1] = { id = p.id, w = p.w, d = p.d, start = s, finish = e, change = ch, live = live }
      end
      row.ret = ret
      row.live = not final
      local seenBy, anyone = self:witnesses(lid, r, who)
      row.seenBy, row.unseen = seenBy, anyone and #seenBy == 0
    elseif picks then
      row.state = "hidden"                    -- revealed early by a faulty copy: shown only after the lock
    elseif state == "sealed" and final then
      row.state = "void"                      -- never revealed: no score
    end
    rows[#rows + 1] = row
  end
  table.sort(rows, function(a, b)
    if (a.ret ~= nil) ~= (b.ret ~= nil) then return a.ret ~= nil end
    if a.ret and b.ret and a.ret ~= b.ret then return a.ret > b.ret end
    return a.who < b.who
  end)
  return rows, ended, final
end

-- a finished round's results: { [player] = return }. Worked out from the events whenever asked, so a copy that comes
-- back late and catches up gets them right; kept as history only when the round's events are about to be dropped
-- (KEEP_ROUNDS weeks on). -> nil while the round is not final
function League:results(lid, r)
  local hist = self.store.history[lid] and self.store.history[lid][r]
  if hist then return hist end
  if self:now() < League.lockOf(r + 1) + League.WINDOW then return nil end
  local out = {}
  for _, row in ipairs((self:standings(lid, r))) do if row.ret then out[row.who] = row.ret end end
  return out
end

function League:keep(lid, r)
  self.store.history[lid] = self.store.history[lid] or {}
  if not self.store.history[lid][r] then self.store.history[lid][r] = self:results(lid, r) or {} end
end

-- the rounds a league has results for: kept history, and finished rounds whose events are still here
function League:finishedRounds(lid)
  local cur, out, seen = League.roundAt(self:now()), {}, {}
  for r in pairs(self.store.history[lid] or {}) do seen[r] = true end
  for key in pairs(self.idx[lid] and self.idx[lid].buckets or {}) do
    local r = tonumber(key:match("^r(%d+)$"))
    if r then seen[r] = true end
  end
  for r in pairs(seen) do if r < cur and self:results(lid, r) then out[#out + 1] = r end end
  table.sort(out)
  return out
end

-- a season is a calendar month (by the lock's date): the sum of every finished round's return, rounds played,
-- weeks won, best week
-- the season on show: a month stays on show until its last week is final (WINDOW after that week ended)
function League:seasonNow() return League.monthOf(League.roundAt(self:now() - League.WINDOW)) end

function League:season(lid, month)
  month = month or self:seasonNow()
  local by = {}
  for _, r in ipairs(self:finishedRounds(lid)) do
    local results = self:results(lid, r)
    if League.monthOf(r) == month then
      local best, bestWho = nil, nil
      for who, ret in pairs(results) do
        local x = by[who] or { who = who, total = 0, weeks = 0, wins = 0 }
        x.total, x.weeks = x.total + ret, x.weeks + 1
        if not x.best or ret > x.best then x.best = ret end
        by[who] = x
        if not best or ret > best or (ret == best and who < bestWho) then best, bestWho = ret, who end
      end
      if bestWho then by[bestWho].wins = by[bestWho].wins + 1 end
    end
  end
  local rows = {}
  for _, x in pairs(by) do rows[#rows + 1] = x end
  table.sort(rows, function(a, b) if a.total ~= b.total then return a.total > b.total end return a.who < b.who end)
  return rows, month
end

-- earlier seasons' winners: -> { { month, who, total } }, newest first
function League:champions(lid)
  local months, seen = {}, {}
  for _, r in ipairs(self:finishedRounds(lid)) do
    local m = League.monthOf(r)
    if not seen[m] and m < self:seasonNow() then seen[m] = true months[#months + 1] = m end
  end
  table.sort(months, function(a, b) return a > b end)
  local out = {}
  for _, m in ipairs(months) do
    local rows = self:season(lid, m)
    if rows[1] then out[#out + 1] = { month = m, who = rows[1].who, total = rows[1].total } end
  end
  return out
end

-- how many members have sealed picks for a round (what the open round shows before the lock)
function League:sealedCount(lid, r)
  local n = 0
  for _, who in ipairs(self:members(lid)) do if self:commitOf(lid, r, who) then n = n + 1 end end
  return n
end

-- ---------------------------------------------------------------- the network: sending politely

function League:push(lid, text, prio)
  if #text > 255 then self.tooLong = (self.tooLong or 0) + 1 return end   -- the game would refuse it: never sent
  self.queue[#self.queue + 1] = { lid = lid, text = text, prio = prio or 2, n = #self.queue + 1 }
end

-- messages leave one every SEND_EVERY seconds per league, a few at once at most; your own events first
function League:flush(now)
  table.sort(self.queue, function(a, b) if a.prio ~= b.prio then return a.prio < b.prio end return a.n < b.n end)
  local keep = {}
  for _, m in ipairs(self.queue) do
    local tk = self.tokens[m.lid] or League.BURST
    local last = self.lastSend[m.lid] or now
    tk = min(League.BURST, tk + (now - last) / League.SEND_EVERY)
    self.lastSend[m.lid] = now
    if tk >= 1 and self.store.leagues[m.lid] or (tk >= 1 and m.text:find("|L|", 1, true)) then
      self.env.send(m.lid, m.text)
      tk = tk - 1
    else
      keep[#keep + 1] = m
    end
    self.tokens[m.lid] = tk
  end
  for i, m in ipairs(keep) do m.n = i end
  self.queue = keep
end

-- ---------------------------------------------------------------- the network: catching up

-- a bucket still kept: the members ("m"), or a round not older than KEEP_ROUNDS (older rounds are history: every copy
-- drops them at the same time, so they are left out of the comparing)
function League:kept(key, now)
  if key == "m" then return true end
  local r = tonumber(key:match("^r(%-?%d+)$"))
  return r ~= nil and r >= League.roundAt(now) - League.KEEP_ROUNDS
end

function League:digest(lid, key)
  local b = self.idx[lid] and self.idx[lid].buckets[key]
  return b and b.count or 0, b and b.sum or 0
end

-- the whole league in two numbers: how many events, and a sum of their ids
function League:total(lid, now)
  local c, s = 0, 0
  for key, b in pairs(self.idx[lid] and self.idx[lid].buckets or {}) do
    if self:kept(key, now) then c, s = c + b.count, (s + b.sum) % 1073741824 end
  end
  return c, s
end

-- every few minutes, one summary per league: "D". Copies that differ then compare per bucket ("B") and fetch what
-- they lack ("W"); one message per cycle while everything agrees
function League:sendDigests(now)
  for lid in pairs(self.store.leagues) do
    local c, s = self:total(lid, now)
    self:push(lid, table.concat({ League.V, "D", lid, "*", c, s }, "|"), 3)
  end
end

-- every kept bucket's count and sum, in as few messages as fit
function League:sendBuckets(lid, now)
  if (self.lastBuckets[lid] or -1e9) > now - 30 then return end
  self.lastBuckets[lid] = now
  local list = {}
  for key, b in pairs(self.idx[lid] and self.idx[lid].buckets or {}) do
    if self:kept(key, now) then list[#list + 1] = key .. ":" .. b.count .. ":" .. b.sum end
  end
  table.sort(list)
  local parts, cur = {}, {}
  for _, it in ipairs(list) do
    if #table.concat(cur, ",") + #it + 1 > 200 then parts[#parts + 1] = cur cur = {} end
    cur[#cur + 1] = it
  end
  parts[#parts + 1] = cur
  for k, part in ipairs(parts) do
    self:push(lid, table.concat({ League.V, "B", lid, k, #parts, table.concat(part, ",") }, "|"), 3)
  end
end

-- a peer's bucket list is complete: ask for every bucket that differs, either way
function League:onBuckets(lid, theirs, now)
  local keys = {}
  for key in pairs(theirs) do keys[key] = true end
  for key in pairs(self.idx[lid] and self.idx[lid].buckets or {}) do if self:kept(key, now) then keys[key] = true end end
  for key in pairs(keys) do
    local c, s = self:digest(lid, key)
    local t = theirs[key]
    if not t or t[1] ~= c or t[2] ~= s then self:sendWant(lid, key, now) end
  end
end

-- the ids this copy holds of a bucket, in as many messages as it takes (an addon message holds 255 bytes)
function League:sendWant(lid, key, now)
  if (self.lastWant[lid .. key] or -1e9) > now - 30 then return end
  self.lastWant[lid .. key] = now
  local b = self.idx[lid] and self.idx[lid].buckets[key]
  local ids = {}
  for id in pairs(b and b.ids or {}) do ids[#ids + 1] = id end
  table.sort(ids)
  local per = floor((248 - #table.concat({ League.V, "W", lid, key, 99, 99, "" }, "|")) / 9)
  local n = max(1, math.ceil(#ids / per))
  for k = 1, n do
    local part = {}
    for i = (k - 1) * per + 1, min(#ids, k * per) do part[#part + 1] = ids[i] end
    self:push(lid, table.concat({ League.V, "W", lid, key, k, n, table.concat(part, ",") }, "|"), 2)
  end
end

-- a peer's list is complete: send what it lacks (after a short random wait, unless someone else sends it first),
-- and ask for what this copy lacks
function League:onWant(lid, key, theirs, now)
  local b = self.idx[lid] and self.idx[lid].buckets[key]
  local L = self.store.leagues[lid]
  if not b or not L then
    if next(theirs) then self:sendWant(lid, key, now) end
    return
  end
  for id in pairs(b.ids) do
    if not theirs[id] and not self.planned[lid .. id] then
      self.planned[lid .. id] = { at = now + 0.5 + self.env.random(30) / 10, lid = lid, text = L.events[id] }
    end
  end
  for id in pairs(theirs) do
    if not b.ids[id] then self:sendWant(lid, key, now) break end
  end
end

-- ---------------------------------------------------------------- the network: receiving

-- one addon message: an event, a summary (D), a list of held ids (W) or an invitation (I)
function League:receive(text, sender, now)
  now = now or self:now()
  if type(text) ~= "string" or #text > 255 then return end
  local f = split(text)
  if f[1] ~= League.V or sender == self.env.me then return end   -- the game hands you back your own guild messages
  local kind, lid = f[2], f[3]
  if kind == "I" then
    if lid and lid:match("^p:%w+$") and not self.store.leagues[lid] then
      self.store.invites[lid] = { from = sender, name = f[4], code = f[5], at = now }
    end
    return "invite"
  end
  if not lid or not self.store.leagues[lid] then return end
  if kind == "D" then
    local c, s = tonumber(f[5]), tonumber(f[6])
    local mc, ms = self:total(lid, now)
    if c and s and (c ~= mc or s ~= ms) then self:sendBuckets(lid, now) end
    return "digest"
  elseif kind == "B" then
    local k, n = tonumber(f[4]), tonumber(f[5])
    if not k or not n or n > 20 then return end
    local slot = sender .. "|" .. lid .. "|B"
    local p = self.parts[slot]
    if not p or p.n ~= n or now - p.at > 60 then p = { n = n, got = {}, b = {}, at = now } self.parts[slot] = p end
    if not p.got[k] then
      p.got[k] = true
      for key, c, sum in (f[6] or ""):gmatch("([%w%-]+):(%d+):(%d+)") do p.b[key] = { tonumber(c), tonumber(sum) } end
    end
    local done = 0
    for _ in pairs(p.got) do done = done + 1 end
    if done == n then self.parts[slot] = nil self:onBuckets(lid, p.b, now) end
    return "buckets"
  elseif kind == "W" then
    local key, k, n = f[4], tonumber(f[5]), tonumber(f[6])
    if not key or not k or not n or n > 40 then return end
    local slot = sender .. "|" .. lid .. "|" .. key
    local p = self.parts[slot]
    if not p or p.n ~= n or now - p.at > 60 then p = { n = n, got = {}, ids = {}, at = now } self.parts[slot] = p end
    if not p.got[k] then
      p.got[k] = true
      for id in (f[7] or ""):gmatch("%x+") do p.ids[id] = true end
    end
    local done = 0
    for _ in pairs(p.got) do done = done + 1 end
    if done == n then self.parts[slot] = nil self:onWant(lid, key, p.ids, now) end
    return "want"
  end
  -- an event: anyone may pass on anyone's events; what they say is checked by what they are
  local text2 = text
  local id = eventID(text2)
  local plannedKey = lid .. id
  if self.planned[plannedKey] then self.planned[plannedKey] = nil end   -- someone sent it: no need to
  for i = #self.queue, 1, -1 do                                          -- nor to send a relay of it already queued
    local m = self.queue[i]
    if m.prio == 2 and m.text == text2 then table.remove(self.queue, i) end
  end
  local new = self:add(lid, text2)
  if new then self.dirtyAt = now end
  return new and "event" or "known"
end

-- ---------------------------------------------------------------- the clock: reveal, note prices, report, catch up

-- every copy notes TSM's market value of every item once, at its first chance within WINDOW after a lock
function League:snapshot(now)
  local lock = League.lockOf(League.roundAt(now))
  if self.store.snaps[lock] or now > lock + League.WINDOW or now < (self.snapTryAt or 0) then return end
  self.snapTryAt = now + 60
  local v, n = {}, 0
  for id in pairs(self.env.items()) do
    local p = self.env.price(id)
    if p and p > 0 then v[id], n = floor(p), n + 1 end
  end
  if n == 0 then return end                     -- TSM's prices not there yet: try again later
  self.store.snaps[lock] = { at = now, v = v }
  for t in pairs(self.store.snaps) do if t < lock - League.WEEK then self.store.snaps[t] = nil end end   -- notes use this lock's and the last
end

-- this copy's notes of the items its leagues picked, sent once per item; from the snapshot only, never the price now
function League:report(lid, r, ph)
  local snap = self.store.snaps[League.lockOf(ph == "s" and r or r + 1)]
  if not snap then return end
  local key = lid .. "|" .. r .. "|" .. ph
  local done = self.store.reported[key] or {}
  local want = {}
  for _, who in ipairs(self:members(lid)) do
    local picks = self:picksOf(lid, r, who)
    for _, p in ipairs(picks or {}) do
      if not done[p.id] and snap.v[p.id] then want[p.id] = snap.v[p.id] end
    end
  end
  local items = {}
  for id, v in pairs(want) do items[#items + 1] = id .. "=" .. v end
  table.sort(items)
  local head = table.concat({ League.V, "S", lid, r, ph, self.env.me }, "|") .. "|"
  local chunk = {}
  local function out()
    if #chunk > 0 then self:emit(lid, head .. table.concat(chunk, ",")) chunk = {} end
  end
  for _, it in ipairs(items) do
    if #head + #table.concat(chunk, ",") + #it + 1 > 240 then out() end
    chunk[#chunk + 1] = it
    done[tonumber(it:match("^(%d+)"))] = true
  end
  out()
  self.store.reported[key] = done
end

function League:tick(now)
  now = now or self:now()
  self:snapshot(now)
  local cur = League.roundAt(now)
  for lid in pairs(self.store.leagues) do
    -- your picks: revealed at your first chance after the lock
    local mine = self.store.mine[lid] or {}
    for r, m in pairs(mine) do
      if not m.revealed and now >= League.lockOf(r) then
        self:emit(lid, table.concat({ League.V, "R", lid, r, self.env.me, m.seq, m.salt, m.text }, "|"))
        m.revealed = now
      end
    end
    -- the seals of others this copy had before each lock: told once, after the lock
    local seen = self.store.seen[lid]
    for r, codes in pairs(seen or {}) do
      if now >= League.lockOf(r) then
        local list = {}
        for code in pairs(codes) do list[#list + 1] = code end
        table.sort(list)
        local head = table.concat({ League.V, "K", lid, r, self.env.me }, "|") .. "|"
        local chunk = {}
        for i, code in ipairs(list) do
          chunk[#chunk + 1] = code
          if #head + #chunk * 9 > 240 or i == #list then self:emit(lid, head .. table.concat(chunk, ",")) chunk = {} end
        end
        seen[r] = nil
      end
    end
    -- notes of prices for the round under way (its start) and the one before (its end and its start)
    self:report(lid, cur, "s")
    self:report(lid, cur - 1, "e")
    self:report(lid, cur - 1, "s")
    -- finished rounds are kept as results; old events dropped
    if now >= (self.prunedAt or 0) then self:prune(lid, cur) end
  end
  if now >= (self.prunedAt or 0) then self.prunedAt = now + 3600 end
  -- events planned for peers that lacked them, unless someone sent them first
  for key, p in pairs(self.planned) do
    if now >= p.at then
      self.planned[key] = nil
      if p.text and self.store.leagues[p.lid] then self:push(p.lid, p.text, 2) end
    end
  end
  if now >= self.nextDigestAt or (self.dirtyAt and now - self.dirtyAt > 5 and now - (self.lastDigestAt or 0) > 30) then
    self.nextDigestAt = now + League.DIGEST_EVERY + self.env.random(30)
    self.lastDigestAt, self.dirtyAt = now, nil
    self:sendDigests(now)
  end
  self:flush(now)
end

function League:prune(lid, cur)
  local L = self.store.leagues[lid]
  local cut = cur - League.KEEP_ROUNDS
  for _, r in ipairs(self:finishedRounds(lid)) do if r < cut then self:keep(lid, r) end end
  local dropped = false
  for id, text in pairs(L.events) do
    local r = tonumber(text:match("^%d|[CRSK]|[^|]*|(%d+)|"))
    if r and r < cut then L.events[id], dropped = nil, true end
  end
  if dropped then self:reindex(lid) end
  local mine = self.store.mine[lid]
  if mine then for r in pairs(mine) do if r < cut then mine[r] = nil end end end
  local seen = self.store.seen[lid]
  if seen then for r in pairs(seen) do if r < cut then seen[r] = nil end end end
end

return League
