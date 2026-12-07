-- Not Shit Hitlist - Sync.lua
-- Keeps every guildmate's copy of the list the same, automatically.
--
--  * Every local change is published at once (type D, my own record).
--  * Catch-up: a "hello" carries 32 bucket fingerprints of everything I hold.
--    Peers whose fingerprints differ answer with a summary of just those
--    buckets (S); each side then asks for (Q) or pushes (R) what's missing.
--    Hello runs at login, every ~2 minutes, after lockdowns / instances, and
--    on /nsh sync. It's skipped while a guildmate's hello already matched mine,
--    so a guild that is in sync sends about one small message per 2 minutes.
--  * Live events (E) drive the on-screen popups: kills, KOS sightings, ganks.

local _, NS = ...
local Sync = NS:NewModule("Sync")
local Read, Clean = NS.Read, NS.Clean

local BUCKETS = 32
local HELLO_EVERY, HELLO_JITTER = 120, 20
local SUPPRESS = 110
local REPLY_DELAY_MIN, REPLY_DELAY_MAX = 1, 5
local SPOT_SHARE_COOLDOWN = 300
local BATCH_BYTES = 1800
local GS = "\029" -- separates records in a batch

Sync.peers = {}       -- sender -> { t = GetTime(), version }
Sync.roster = {}      -- AuthorKey -> { name, rank, online }
Sync.rosterCount = 0
Sync.lastHello = nil
Sync.lastMatchingHello = 0
Sync.stats = { stored = 0, pushes = 0, relays = 0, hellos = 0, helloIn = 0, events = 0, eventsIn = 0 }

local spotShared = {} -- target key -> GetTime() of the last sighting shared (by anyone)

local function Comm() return NS.Comm end
local function DB() return NS.DB end
local function split(s, sep) return NS.Comm.Split(s, sep) end

------------------------------------------------------------------------
-- Identity: the name guildmates see as the sender of my messages.
------------------------------------------------------------------------
function Sync:RefreshRoster()
  local n = Read(GetNumGuildMembers) or 0
  local roster, myGUID = {}, Read(UnitGUID, "player")
  for i = 1, math.min(tonumber(n) or 0, 1000) do
    local ok, name, _, rankIndex, _, _, _, _, _, online, _, _, _, _, _, _, _, guid = pcall(GetGuildRosterInfo, i)
    name, guid = ok and Clean(name), ok and Clean(guid)
    if type(name) == "string" and name ~= "" then
      roster[DB().AuthorKey(name)] = { name = name, rank = tonumber(Clean(rankIndex)) or 99, online = Clean(online) and true or false }
      if guid and guid == myGUID and self.myName ~= name then
        self.myName = name
        NS:Log("sync", "my name from guild roster: '", name, "' (UnitName: '", NS.PlayerName(), "')")
      end
    end
  end
  self.roster, self.rosterCount = roster, n
end

function Sync:Me()
  return self.myName or self.echoName or NS.PlayerName()
end

function Sync:IsMe(name)
  local k = DB().AuthorKey(name)
  if not k then return false end
  return k == DB().AuthorKey(self:Me()) or k == DB().AuthorKey(NS.PlayerName())
    or (self.echoName ~= nil and k == DB().AuthorKey(self.echoName))
end

-- Guild addon messages only ever come from guild members (the server
-- guarantees that), so this only logs unknown names for diagnostics.
local unknownLogged = {}
function Sync:InGuildRoster(sender)
  if self.rosterCount > 0 and not self.roster[DB().AuthorKey(sender) or ""] and not unknownLogged[sender] then
    unknownLogged[sender] = true
    NS:Log("sync", "sender '", sender, "' not in my roster copy (", self.rosterCount, " members); accepting")
  end
  return true
end

-- My own guild messages echo back to me: learn how guildmates see my name.
function Sync:OnOwnEcho(text, sender)
  if self.echoName == sender then return end
  self.echoName = sender
  local mine = DB().AuthorKey(self:Me())
  if DB().AuthorKey(sender) ~= mine then
    NS:Log("WARN", "guild sees me as '", sender, "' but I sign records as '", self:Me(), "'")
  else
    NS:Log("sync", "echo confirms my sender name '", sender, "'")
  end
end

------------------------------------------------------------------------
-- Publishing my own records
------------------------------------------------------------------------
-- noSend: store only (the caller sends a batch afterwards, e.g. an import).
function Sync:Publish(r, noSend)
  r.author = self:Me()
  local id = DB().ExpectedId(r)
  local c = DB():Cache()
  if not c then
    NS:Log("sync", "not publishing ", tostring(id), ": guild not loaded yet")
    NS:Print("Guild not loaded yet. Try again in a moment.")
    return nil, "guild not loaded"
  end
  local old = id and c.records[id]
  r.updated = math.max(NS.Now(), ((old and old.updated) or 0) + 1)
  r.id = id
  local ok, why = DB().Check(r)
  if not ok then
    NS:Log("sync", "not publishing invalid record ", tostring(id), ": ", why)
    return nil, why
  end
  r._mine = true
  c.records[id] = r
  DB():Changed()
  self.stats.pushes = self.stats.pushes + 1
  NS:Log("sync", "publish ", id, " ganks=", tostring(r.ganks), " kills=", tostring(r.kills or r.total),
    " kos=", tostring(r.kos), " status=", tostring(r.status))
  if not noSend then
    local text = Comm().Serialize(r)
    if text then Sync.MarkRecent(r); Comm():Send("D", text, "normal") end
  end
  return r
end

------------------------------------------------------------------------
-- Digests
------------------------------------------------------------------------
function Sync:Digests()
  if self.digestCache then return self.digestCache end
  local sums, members, count = {}, {}, 0
  for b = 0, BUCKETS - 1 do sums[b] = 0; members[b] = {} end
  local Hash = Comm().Hash
  for id, r in pairs(DB():Records()) do
    local h = Hash(id)
    local b = h % BUCKETS
    sums[b] = (sums[b] + Hash(id .. ":" .. r.updated)) % 4294967296
    members[b][#members[b] + 1] = r
    count = count + 1
  end
  local hexes = {}
  for b = 0, BUCKETS - 1 do hexes[b] = Comm().Hex8(sums[b]) end
  self.digestCache = { hex = hexes, members = members, count = count }
  return self.digestCache
end

function Sync:FindByShort(short)
  if not self.shortIndex or self.shortIndexFor ~= self.digestCache then
    self.shortIndex = {}
    for id, r in pairs(DB():Records()) do self.shortIndex[Comm().ShortId(id)] = r end
    self.shortIndexFor = self:Digests()
  end
  return self.shortIndex[short]
end

------------------------------------------------------------------------
-- Hello / catch-up
------------------------------------------------------------------------
function Sync:SendHello(why)
  if not DB():GuildName() or NS:IsPaused() then return false end
  local d = self:Digests()
  local hexes = {}
  for b = 0, BUCKETS - 1 do hexes[#hexes + 1] = d.hex[b] end
  self.helloNonce = Comm().NewId()
  self.lastHello = GetTime()
  self.stats.hellos = self.stats.hellos + 1
  NS:Log("sync", "hello (", why or "?", ") ", d.count, " records")
  local FS = Comm().FS
  return Comm():Send("H", table.concat({ self.helloNonce, d.count, table.concat(hexes, ","), NS.version }, FS), "normal")
end

local pendingReplies = {} -- requester -> { nonce, buckets = { [b] = digestAtHello } }

local function versionNewer(a, b) -- is a newer than b?
  local pa, pb = {}, {}
  for n in tostring(a):gmatch("%d+") do pa[#pa + 1] = tonumber(n) end
  for n in tostring(b):gmatch("%d+") do pb[#pb + 1] = tonumber(n) end
  for i = 1, math.max(#pa, #pb) do
    local x, y = pa[i] or 0, pb[i] or 0
    if x ~= y then return x > y end
  end
  return false
end
Sync.VersionNewer = versionNewer

function Sync:OnHello(payload, sender)
  local f = split(payload, Comm().FS)
  local nonce, count, hexes, version = f[1], tonumber(f[2]), f[3], f[4]
  if not (nonce and nonce:match("^[%w]+$") and #nonce <= 8 and count and type(hexes) == "string") then
    return Comm():Reject("bad hello", sender)
  end
  local theirs = split(hexes, ",")
  if #theirs ~= BUCKETS then return Comm():Reject("bad hello digests", sender) end
  self.stats.helloIn = self.stats.helloIn + 1
  local peer = self.peers[sender] or {}
  peer.version, peer.count = version, count
  self.peers[sender] = peer
  if version and versionNewer(version, NS.version) and not self.warnedVersion then
    self.warnedVersion = true
    NS:Print("A newer Not Shit Hitlist (v", NS.Sanitize(version, 12), ") is available.")
  end
  local mine = self:Digests()
  local diff, any = {}, false
  for b = 0, BUCKETS - 1 do
    local h = theirs[b + 1]
    if not h:match("^%x%x%x%x%x%x%x%x$") then return Comm():Reject("bad hello digest", sender) end
    if h ~= mine.hex[b] then diff[b] = mine.hex[b]; any = true end
  end
  if not any then
    self.lastMatchingHello = GetTime()
    NS:Log("sync", "hello from ", sender, " matches (", count, " records)")
    return true
  end
  local n = 0
  for _ in pairs(diff) do n = n + 1 end
  NS:Log("sync", "hello from ", sender, ": ", n, " buckets differ (they have ", count, ", I have ", mine.count, ")")
  pendingReplies[sender] = { nonce = nonce, buckets = diff }
  local delay = REPLY_DELAY_MIN + math.random() * (REPLY_DELAY_MAX - REPLY_DELAY_MIN)
  C_Timer.After(delay, function() Sync:SendSummaries(sender) end)
  return true
end

function Sync:SendSummaries(requester)
  local pend = pendingReplies[requester]
  pendingReplies[requester] = nil
  if not pend then return end
  local mine = self:Digests()
  local FS, RS = Comm().FS, Comm().RS
  local sent = 0
  for b, hexAtHello in pairs(pend.buckets) do
    if mine.hex[b] == hexAtHello then -- still current, and nobody else covered it
      local entries = {}
      for _, r in ipairs(mine.members[b]) do entries[#entries + 1] = Comm().ShortId(r.id) .. ":" .. r.updated end
      Comm():Send("S", table.concat({ requester, pend.nonce, b, mine.hex[b], table.concat(entries, RS) }, FS), "normal")
      sent = sent + 1
    end
  end
  if sent > 0 then NS:Log("sync", "sent ", sent, " bucket summaries to ", requester) end
end

function Sync:OnSummary(payload, sender)
  local FS, RS = Comm().FS, Comm().RS
  local f = split(payload, FS)
  if #f < 5 then return Comm():Reject("bad summary", sender) end
  local to, nonce, bucket, digest, list = f[1], f[2], tonumber(f[3]), f[4], f[5]
  if not bucket or bucket < 0 or bucket >= BUCKETS or not digest:match("^%x%x%x%x%x%x%x%x$") then
    return Comm():Reject("bad summary", sender)
  end
  -- Someone else already answered this bucket with the data I'd send: don't repeat it.
  local pend = pendingReplies[to]
  if pend and pend.nonce == nonce and pend.buckets[bucket] == digest then pend.buckets[bucket] = nil end
  if not self:IsMe(to) then return true end

  local theirs = {}
  if list ~= "" then
    for _, e in ipairs(split(list, RS)) do
      local short, upd = e:match("^(%x%x%x%x%x%x%x%x):(%d+)$")
      if not short then return Comm():Reject("bad summary entry", sender) end
      theirs[short] = tonumber(upd)
    end
  end
  local mine = self:Digests()
  local want, have, push = {}, {}, {}
  for _, r in ipairs(mine.members[bucket]) do have[Comm().ShortId(r.id)] = r end
  for short, upd in pairs(theirs) do
    local r = have[short]
    if not r or r.updated < upd then want[#want + 1] = short end
  end
  for short, r in pairs(have) do
    if not theirs[short] or theirs[short] < r.updated then push[#push + 1] = r end
  end
  if #push > 0 then self:SendBatch(push, sender) end
  for i = 1, #want, 40 do
    local slice = {}
    for j = i, math.min(#want, i + 39) do slice[#slice + 1] = want[j] end
    Comm():Send("Q", sender .. FS .. table.concat(slice, ","), "normal")
  end
  NS:Log("sync", "summary b", bucket, " from ", sender, ": want ", #want, ", pushing ", #push)
  return true
end

function Sync:OnRequest(payload, sender)
  local f = split(payload, Comm().FS)
  if #f < 2 then return Comm():Reject("bad request", sender) end
  if not self:IsMe(f[1]) then return true end
  local out = {}
  for _, short in ipairs(split(f[2], ",")) do
    if not short:match("^%x%x%x%x%x%x%x%x$") then return Comm():Reject("bad request entry", sender) end
    local r = self:FindByShort(short)
    if r and #out < 80 then out[#out + 1] = r end
  end
  NS:Log("sync", sender, " asked for ", #out, " records")
  self:SendBatch(out, sender)
  return true
end

-- Sends records (anyone's) in batches as R messages on the bulk lane.
-- Every record broadcast on the guild channel (by me or anyone) in the last
-- RECENT seconds: id -> updated + time. GUILD messages reach everyone online,
-- so re-sending a version the requester already heard wastes the send budget.
local RECENT = 120
local recent = {}
local function markRecent(r)
  local id = r.id or DB().ExpectedId(r)
  if id then recent[id] = { u = r.updated, t = GetTime() } end
end
-- True if this version went out after `requester` was first heard from,
-- so they already got it.
local function isRecent(r, requester)
  local id = r.id or DB().ExpectedId(r)
  local x = id and recent[id]
  local peer = requester and Sync.peers[requester]
  if not (x and peer and peer.first) then return false end
  return x.u == r.updated and GetTime() - x.t < RECENT and x.t > peer.first
end
Sync.MarkRecent = markRecent

function Sync:SendBatch(records, requester)
  local batch, size = {}, 0
  local function flush()
    if #batch == 0 then return end
    Comm():Send("R", table.concat(batch, GS), "bulk")
    self.stats.relays = self.stats.relays + #batch
    batch, size = {}, 0
  end
  local skipped = 0
  for _, r in ipairs(records) do
    local text = not isRecent(r, requester) and Comm().Serialize(r)
    if not text then skipped = skipped + 1 end
    if text then
      markRecent(r)
      if size + #text > BATCH_BYTES then flush() end
      batch[#batch + 1] = text
      size = size + #text + 1
    end
  end
  flush()
  if skipped > 0 then NS:Log("sync", "skipped ", skipped, " records already sent in the last ", RECENT, "s") end
end

-- D: the sender's own record (must be its author). R: relayed records.
function Sync:OnData(payload, sender, own)
  local stored = 0
  for _, text in ipairs(own and { payload } or split(payload, GS)) do
    local r, why = Comm().Deserialize(text)
    if r then markRecent(r) end
    if not r then
      Comm():Reject(why, sender)
    elseif own and DB().AuthorKey(r.author) ~= DB().AuthorKey(sender) then
      Comm():Reject("record author '" .. tostring(r.author) .. "' is not the sender", sender)
    elseif DB():Store(r, sender) then
      stored = stored + 1
      self.stats.stored = self.stats.stored + 1
      if own then NS:Log("sync", "got ", r.id, " from ", sender) end
    end
  end
  if not own and stored > 0 then NS:Log("sync", "stored ", stored, " relayed records from ", sender) end
  return stored > 0
end

------------------------------------------------------------------------
-- Live events (not stored; they drive the popups)
--   k  kill:  key, name, surname, classFile, guild, zone, guildKills, guildGanks
--   s  spot:  key, name, surname, classFile, guild, zone, subzone, x, y, why
--   g  gank:  key, name, surname, classFile, guild, zone, subzone, x, y
------------------------------------------------------------------------
local EVENT_FIELDS = {
  k = { "key", "name", "surname", "classFile", "guild", "zone", "kills", "ganks" },
  s = { "key", "name", "surname", "classFile", "guild", "zone", "subzone", "x", "y", "why" },
  g = { "key", "name", "surname", "classFile", "guild", "zone", "subzone", "x", "y" },
}
local NUMERIC = { kills = true, ganks = true, x = true, y = true }

function Sync:SendEvent(kind, data)
  local fields = EVENT_FIELDS[kind]
  if not fields then return end
  local parts = { kind }
  for _, f in ipairs(fields) do
    local v = data[f]
    if type(v) == "number" then
      v = (v == math.floor(v)) and string.format("%d", v) or string.format("%.1f", v)
    end
    parts[#parts + 1] = NS.Sanitize(v ~= nil and tostring(v) or "", 64)
  end
  self.stats.events = self.stats.events + 1
  NS:Log("event", "send ", kind, " ", tostring(data.key))
  Comm():Send("E", table.concat(parts, Comm().FS), "urgent")
end

function Sync:OnEvent(payload, sender)
  local f = split(payload, Comm().FS)
  local kind = f[1]
  local fields = EVENT_FIELDS[kind]
  if not fields or #f < #fields + 1 then return Comm():Reject("bad event", sender) end
  local data = {}
  for i, name in ipairs(fields) do
    local v = f[i + 1]
    if v ~= "" then
      if #v > 64 or v:find("[%c|]") then return Comm():Reject("bad event field " .. name, sender) end
      if NUMERIC[name] then
        v = tonumber(v)
        if not v then return Comm():Reject("bad event number " .. name, sender) end
      end
      data[name] = v
    end
  end
  if not data.key or not data.name or data.key ~= DB().MakeKey(data.name, data.surname) then
    return Comm():Reject("event without a valid target", sender)
  end
  self.stats.eventsIn = self.stats.eventsIn + 1
  NS:Log("event", "got ", kind, " ", data.key, " from ", sender)
  if kind == "s" then
    spotShared[data.key] = GetTime()
    DB():NoteSeen(data.key, { t = NS.Now(), zone = data.zone, subzone = data.subzone, x = data.x, y = data.y, by = sender })
  end
  NS.Alerts:OnGuildEvent(kind, data, sender)
  return true
end

-- Shares a KOS sighting unless someone in the guild already did recently.
function Sync:ShareSpot(info, loc, why)
  local key = info.key or DB().MakeKey(info.name, info.surname)
  if not key or NS:IsPaused() then return end
  local now = GetTime()
  if spotShared[key] and now - spotShared[key] < SPOT_SHARE_COOLDOWN then return end
  spotShared[key] = now
  self:SendEvent("s", { key = key, name = info.name, surname = info.surname, classFile = info.classFile,
    guild = info.guild, zone = loc.zone, subzone = loc.subzone, x = loc.x, y = loc.y, why = why })
end

------------------------------------------------------------------------
-- Dispatch
------------------------------------------------------------------------
function Sync:OnMessage(mtype, payload, sender)
  local peer = self.peers[sender] or {}
  peer.t = GetTime()
  peer.first = peer.first or GetTime()
  self.peers[sender] = peer
  if mtype == "H" then return self:OnHello(payload, sender) end
  if mtype == "S" then return self:OnSummary(payload, sender) end
  if mtype == "Q" then return self:OnRequest(payload, sender) end
  if mtype == "D" then return self:OnData(payload, sender, true) end
  if mtype == "R" then return self:OnData(payload, sender, false) end
  if mtype == "E" then return self:OnEvent(payload, sender) end
  return Comm():Reject("unknown type " .. tostring(mtype), sender)
end

------------------------------------------------------------------------
-- Scheduling
------------------------------------------------------------------------
function Sync:ScheduleHello(minDelay, maxDelay, why)
  if self.helloScheduled then return end
  self.helloScheduled = true
  C_Timer.After(minDelay + math.random() * (maxDelay - minDelay), function()
    Sync.helloScheduled = false
    Sync:SendHello(why)
  end)
end

-- Periodic check: skipped while a guildmate's recent hello matched mine.
function Sync:Tick()
  local now = GetTime()
  if DB():GuildName() and not NS:IsPaused() then
    if now - (self.lastMatchingHello or 0) < SUPPRESS then
      NS:Log("sync", "periodic hello skipped (in sync with a guildmate ", math.floor(now - self.lastMatchingHello), "s ago)")
    else
      self:SendHello("periodic")
    end
  end
  C_Timer.After(HELLO_EVERY + (math.random() * 2 - 1) * HELLO_JITTER, function() NS.Safe("Sync:Tick", Sync.Tick, Sync) end)
end

-- After a pause, lockdown or instance: catch up soon.
function Sync:Resume(why)
  self:ScheduleHello(3, 10, why or "resume")
end

function Sync:SyncNow()
  if not DB():GuildName() then return false, "You're not in a guild." end
  if self.lastHello and GetTime() - self.lastHello < 10 then return false, "Just synced." end
  self:SendHello("manual")
  return true
end

function Sync:PeersOnline(window)
  local n, now = 0, GetTime()
  for _, p in pairs(self.peers) do if p.t and now - p.t <= (window or 600) then n = n + 1 end end
  return n
end

function Sync:StatusLines()
  local c, s = Comm().stats, self.stats
  local d = self:Digests()
  local lines = {
    string.format("Guild: %s   records: %d   me: %s (echo: %s)", tostring(DB():GuildName()), d.count, self:Me(), tostring(self.echoName)),
    string.format("Guildmates running NSH seen (10 min): %d   queued parts: %d", self:PeersOnline(600), Comm():Queued()),
    string.format("Sent %d parts, received %d, rejected %d, failed %d, throttled %d, locked %d",
      c.sent, c.received, c.rejected, c.failed, c.throttled, c.locked),
    string.format("Published %d, stored %d from others, relayed %d, hellos %d out / %d in, events %d out / %d in",
      s.pushes, s.stored, s.relays, s.hellos, s.helloIn, s.events, s.eventsIn),
    "Last hello: " .. (self.lastHello and (math.floor(GetTime() - self.lastHello) .. "s ago") or "never")
      .. "   last in-sync with a guildmate: " .. ((self.lastMatchingHello or 0) > 0 and (math.floor(GetTime() - self.lastMatchingHello) .. "s ago") or "never"),
  }
  local peers = {}
  for name, p in pairs(self.peers) do
    peers[#peers + 1] = name .. " v" .. tostring(p.version or "?") .. " (" .. (p.t and math.floor(GetTime() - p.t) or "?") .. "s ago)"
  end
  table.sort(peers)
  if #peers > 0 then lines[#lines + 1] = "Peers: " .. table.concat(peers, ", ") end
  return lines
end

function Sync:PrintStatus()
  NS:Print("Sync status:")
  for _, l in ipairs(self:StatusLines()) do DEFAULT_CHAT_FRAME:AddMessage("  " .. l) end
end

function Sync:OnLogin()
  local function guildReady(event)
    self:RefreshRoster()
    if DB():GuildName() then
      if not self.started then
        self.started = true
        NS:Log("sync", "guild ready (", event, "): ", DB():GuildName())
        DB():Prune()
        DB():Changed()
        if NS.Import then NS.Safe("Import:ProcessPending", NS.Import.ProcessPending, NS.Import) end
        self:ScheduleHello(4, 12, "login")
        C_Timer.After(HELLO_EVERY, function() NS.Safe("Sync:Tick", Sync.Tick, Sync) end)
      end
    elseif self.started then
      DB():Changed()
    end
  end
  NS:On("GUILD_ROSTER_UPDATE", function(e) guildReady(e) end)
  NS:On("PLAYER_GUILD_UPDATE", function(e) DB():Changed(); guildReady(e) end)
  if C_GuildInfo and C_GuildInfo.GuildRoster then pcall(C_GuildInfo.GuildRoster) end
  guildReady("login")
  if not self.started then
    -- Not in a guild (or guild info is slow): still prune / import the solo list.
    C_Timer.After(15, function()
      if not Sync.started and NS.Import then NS.Safe("Import:ProcessPending", NS.Import.ProcessPending, NS.Import) end
    end)
  end
  -- Leaving an instance or battleground: catch up.
  local wasInstance = false
  NS:On("PLAYER_ENTERING_WORLD", function()
    local inInstance = Read(IsInInstance) and true or false
    if wasInstance and not inInstance then self:Resume("left instance") end
    wasInstance = inInstance
  end)
end
