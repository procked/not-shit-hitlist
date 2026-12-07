-- Not Shit Hitlist - Data.lua
-- SavedVariables, record store, the merged guild view, mutes, leaderboard,
-- pruning, and the local actions (record a gank / kill, KOS, remove...).
--
-- Every record is owned by its author and carries an "updated" server time;
-- the newest version of a record wins. You only ever create or change your own.
--   P  player report   "P:<author>:<target key>"  ganks/kills/KOS/reason/last seen
--   G  guild mark      "G:<author>:<guild key>"   kill on sight for a whole guild
--   K  kill stats      "K:<author>"               leaderboard totals

local _, NS = ...
local DB = NS:NewModule("DB")
local Read = NS.Read

local SCHEMA_VERSION = 1
local TOMBSTONE_DAYS = 60
local SEEN_DAYS = 30
local MAX_RECORDS = 6000

local DEFAULTS = {
  settings = {
    alertsOn = true,        -- master switch for every alert
    alertNearby = true,     -- banner when a listed / KOS player is near you
    alertSpotted = true,    -- popup when a guildmate spots a KOS player
    alertKills = true,      -- popup when a guildmate kills someone on the list
    alertGanks = false,     -- popup when a guildmate gets ganked
    deathPrompt = true,     -- "Killed by..." window after you die
    tooltip = true,
    nameplateSkull = true,
    targetTag = true,
    sound = true,
    kosSound = "RAID_WARNING",
    kosOnly = false,        -- alert only for KOS players / KOS guild members
    alertCooldown = 60,     -- seconds per enemy
    autoAddKillers = false, -- add unlisted killers without asking
    pauseInPvP = true,
    pruneDays = 180,        -- drop non-KOS entries idle this long (0 = never)
    debug = false,
  },
  minimap = { hide = false, angle = 3.6 },
  window = {},
  mutes = { authors = {}, targets = {}, guilds = {}, allGuild = false },
  guilds = {},
}

local function applyDefaults(t, d)
  for k, v in pairs(d) do
    if type(v) == "table" then
      if type(t[k]) ~= "table" then t[k] = {} end
      applyDefaults(t[k], v)
    elseif t[k] == nil then
      t[k] = v
    end
  end
end

function DB:Init()
  if type(NotShitHitlistDB) ~= "table" then NotShitHitlistDB = {} end
  local db = NotShitHitlistDB
  applyDefaults(db, DEFAULTS)
  db.schema = db.schema or SCHEMA_VERSION
  NS.db = db
end

------------------------------------------------------------------------
-- Keys
------------------------------------------------------------------------
-- Some sources (death recap, older data) give "First Surname" as one
-- string with no surname; split it so every source builds the same key.
function DB.NormalizeName(name, surname)
  if type(name) ~= "string" then return name, surname end
  if (surname == nil or surname == "") and name:find(" ", 1, true) then
    local first, rest = name:match("^(%S+)%s+(.+)$")
    if first then return first, rest end
  end
  if surname == "" then surname = nil end
  return name, surname
end

-- Forever is realmless: "First Surname", unique per region.
function DB.MakeKey(name, surname)
  name, surname = DB.NormalizeName(name, surname)
  if type(name) ~= "string" or name == "" then return nil end
  local k = name
  if type(surname) == "string" and surname ~= "" then k = k .. "-" .. surname end
  return (string.lower(k):gsub("%s+", "_"))
end

-- Normalized author / sender name: lowercase; spaces and hyphens -> "_",
-- so "First Surname" and "First-Surname" compare equal.
function DB.AuthorKey(name)
  if type(name) ~= "string" then return nil end
  name = name:gsub("^[%s%-]+", ""):gsub("[%s%-]+$", "")
  if name == "" then return nil end
  return (name:lower():gsub("[%s%-]+", "_"))
end

function DB.GuildKey(name)
  if type(name) ~= "string" then return nil end
  name = name:gsub("^%s+", ""):gsub("%s+$", "")
  if name == "" then return nil end
  return name:lower()
end

------------------------------------------------------------------------
-- Record schemas (shared with Comm.lua for the wire format)
-- type: s = string (max length), n = number (min, max), b = boolean, e = enum
------------------------------------------------------------------------
local STATUS = { active = 1, removed = 1 }
-- The record id is not sent: the receiver rebuilds it from author + key.
-- New fields may only ever be appended (older clients ignore extras).
DB.SCHEMA = {
  P = {
    { "author", "s", 64 }, { "updated", "n" },
    { "key", "s", 81 }, { "name", "s", 40 }, { "surname", "s", 40 }, { "guid", "s", 64 },
    { "guild", "s", 64 }, { "race", "s", 32 }, { "classFile", "s", 20 },
    { "level", "n", 1, 100 }, { "faction", "s", 16 },
    { "ganks", "n", 0, 99999 }, { "verified", "n", 0, 99999 }, { "kills", "n", 0, 99999 },
    { "kos", "b" }, { "reason", "s", 120 },
    { "zone", "s", 64 }, { "subzone", "s", 64 }, { "x", "n", 0, 100 }, { "y", "n", 0, 100 },
    { "lastSeen", "n" }, { "status", "e", STATUS },
  },
  G = {
    { "author", "s", 64 }, { "updated", "n" },
    { "gkey", "s", 64 }, { "gname", "s", 64 }, { "kos", "b" }, { "reason", "s", 120 },
    { "status", "e", STATUS },
  },
  K = {
    { "author", "s", 64 }, { "updated", "n" },
    { "total", "n", 0, 9999999 }, { "week", "n", 0, 99999 }, { "weekKills", "n", 0, 9999999 },
  },
}

function DB.ExpectedId(r)
  local a = DB.AuthorKey(r.author)
  if not a then return nil end
  if r.kind == "P" and r.key then return "P:" .. a .. ":" .. r.key end
  if r.kind == "G" and r.gkey then return "G:" .. a .. ":" .. r.gkey end
  if r.kind == "K" then return "K:" .. a end
  return nil
end

-- Structural checks shared by received and locally built records.
function DB.Check(r)
  if not (r.id and r.author and r.updated) then return nil, "missing id/author/time" end
  if r.updated < 1600000000 or r.updated > NS.Now() + 900 then return nil, "bad time" end
  if r.id ~= DB.ExpectedId(r) then return nil, "id mismatch" end
  if r.kind == "P" then
    if not (r.name and r.key) then return nil, "report without target" end
    if r.key ~= DB.MakeKey(r.name, r.surname) then return nil, "key mismatch" end
    if r.verified and r.ganks and r.verified > r.ganks then r.verified = r.ganks end
  elseif r.kind == "G" then
    if not (r.gname and r.gkey) or r.gkey ~= DB.GuildKey(r.gname) then return nil, "bad guild mark" end
  end
  return r
end

------------------------------------------------------------------------
-- Per-guild storage
------------------------------------------------------------------------
function DB:GuildName()
  local name = Read(GetGuildInfo, "player")
  if type(name) == "string" and name ~= "" then return name end
  return nil
end

-- Records live per guild. Not in a guild: a local "~solo" list.
-- In a guild but its name hasn't loaded yet (just after login): nil.
function DB:Cache()
  local name = self:GuildName()
  local gkey = DB.GuildKey(name)
  if not gkey then
    if Read(IsInGuild) then return nil end
    name, gkey = "(no guild)", "~solo"
  end
  local c = NS.db.guilds[gkey]
  if type(c) ~= "table" then
    c = { name = name }
    NS.db.guilds[gkey] = c
  end
  if type(c.records) ~= "table" then c.records = {} end
  if type(c.seen) ~= "table" then c.seen = {} end
  return c
end

local EMPTY = {}
function DB:Records()
  local c = self:Cache()
  return c and c.records or EMPTY
end

function DB:IsExpired(r, now)
  now = now or NS.Now()
  if r.status == "removed" then return r.updated < now - TOMBSTONE_DAYS * 86400 end
  if r.kind == "P" and not r.kos then
    local days = tonumber(NS.db.settings.pruneDays) or 180
    if days > 0 then return math.max(r.updated, r.lastSeen or 0) < now - days * 86400 end
  end
  return false
end

-- Merges a record. Returns true if stored (new or newer).
function DB:Store(r, from)
  local c = self:Cache()
  if not c then return false end
  local old = c.records[r.id]
  if old and (old.updated or 0) >= r.updated then return false end
  if not old and self:IsExpired(r) then return false end
  r._from = from
  c.records[r.id] = r
  self.storedSincePrune = (self.storedSincePrune or 0) + 1
  if self.storedSincePrune >= 300 then self:Prune() end
  self:Changed()
  return true
end

function DB:Changed()
  self.idx = nil
  if NS.Sync then NS.Sync.digestCache = nil end
  NS:Notify()
end

function DB:Prune()
  self.storedSincePrune = 0
  local c = self:Cache()
  if not c then return 0 end
  local now, list, dropped = NS.Now(), {}, 0
  for id, r in pairs(c.records) do
    if type(r) ~= "table" or not r.updated or self:IsExpired(r, now) then
      c.records[id] = nil
      dropped = dropped + 1
    else
      list[#list + 1] = r
    end
  end
  if #list > MAX_RECORDS then
    table.sort(list, function(a, b)
      local wa = a.updated + ((a.kos or a.kind ~= "P") and 3e8 or 0)
      local wb = b.updated + ((b.kos or b.kind ~= "P") and 3e8 or 0)
      return wa < wb
    end)
    for i = 1, #list - MAX_RECORDS do c.records[list[i].id] = nil; dropped = dropped + 1 end
  end
  for key, s in pairs(c.seen) do
    if type(s) ~= "table" or (s.t or 0) < now - SEEN_DAYS * 86400 then c.seen[key] = nil end
  end
  if dropped > 0 then
    NS:Log("data", "pruned ", dropped, " records")
    self:Changed()
  end
  return dropped
end

------------------------------------------------------------------------
-- Merged view (one entry per enemy), guild marks and leaderboard.
-- Mutes only change what YOU see; data still syncs.
------------------------------------------------------------------------
local IDENTITY = { "name", "surname", "guid", "guild", "race", "classFile", "level", "faction" }
DB.IDENTITY = IDENTITY

function DB:IsMine(r)
  return DB.AuthorKey(r.author) == DB.AuthorKey(NS.Sync:Me())
end

function DB:Index()
  if self.idx then return self.idx end
  local idx = { list = {}, byKey = {}, byGuid = {}, guilds = {}, guildList = {}, hunters = {} }
  local mutes = NS.db.mutes
  local myKey = DB.AuthorKey(NS.Sync:Me())
  local week = NS.WeekId()
  local function visible(r)
    local a = DB.AuthorKey(r.author)
    if a == myKey then return true, true end
    if mutes.allGuild or mutes.authors[a] then return false end
    return true, false
  end
  for _, r in pairs(self:Records()) do
    local show, mine = visible(r)
    if show and r.kind == "P" and r.status == "active" then
      local e = idx.byKey[r.key]
      if not e then
        e = { key = r.key, reports = {}, ganks = 0, verified = 0, kills = 0, kos = false, kosBy = 0,
              updated = 0, lastSeen = 0 }
        idx.byKey[r.key] = e
        idx.list[#idx.list + 1] = e
      end
      e.reports[#e.reports + 1] = r
      e.ganks = e.ganks + (r.ganks or 0)
      e.verified = e.verified + (r.verified or 0)
      e.kills = e.kills + (r.kills or 0)
      if r.kos then e.kos = true; e.kosBy = e.kosBy + 1 end
      if mine then e.mine = r end
      if r.updated > e.updated then
        e.updated = r.updated
        for _, f in ipairs(IDENTITY) do if r[f] ~= nil then e[f] = r[f] end end
      end
      if (r.lastSeen or 0) > e.lastSeen then
        e.lastSeen = r.lastSeen
        e.zone, e.subzone, e.x, e.y, e.seenBy = r.zone, r.subzone, r.x, r.y, r.author
      end
    elseif show and r.kind == "G" and r.status == "active" and r.kos then
      local g = idx.guilds[r.gkey]
      if not g then
        g = { gkey = r.gkey, name = r.gname, by = {}, reasons = {}, updated = 0 }
        idx.guilds[r.gkey] = g
        idx.guildList[#idx.guildList + 1] = g
      end
      g.by[#g.by + 1] = r.author
      if r.reason and r.reason ~= "" then g.reasons[#g.reasons + 1] = { author = r.author, text = r.reason } end
      if mine then g.mine = r end
      if r.updated > g.updated then g.updated = r.updated; g.name = r.gname end
    elseif show and r.kind == "K" then
      idx.hunters[#idx.hunters + 1] = { author = r.author, total = r.total or 0,
        week = (r.week == week) and (r.weekKills or 0) or 0, mine = mine }
    end
  end
  local c = self:Cache()
  local seen = c and c.seen or EMPTY
  for key, e in pairs(idx.byKey) do
    local s = seen[key]
    if s and (s.t or 0) > e.lastSeen then
      e.lastSeen, e.zone, e.subzone, e.x, e.y, e.seenBy = s.t, s.zone, s.subzone, s.x, s.y, s.by
    end
    if e.guid then idx.byGuid[e.guid] = e end
    e.reporters = #e.reports
    local gk = DB.GuildKey(e.guild)
    e.guildKOS = gk and idx.guilds[gk] ~= nil or false
    e.anyKOS = e.kos or e.guildKOS
    e.muted = mutes.targets[key] and true or false
  end
  for _, g in ipairs(idx.guildList) do g.muted = mutes.guilds[g.gkey] and true or false end
  self.idx = idx
  return idx
end

-- Entry (merged) and KOS guild mark for a seen player's info, if any.
function DB:Lookup(info)
  if not info then return nil end
  local idx = self:Index()
  local e = (info.guid and idx.byGuid[info.guid]) or idx.byKey[info.key or DB.MakeKey(info.name, info.surname) or ""]
  local gk = DB.GuildKey(info.guild or (e and e.guild))
  local g = gk and idx.guilds[gk] or nil
  return e, g
end

-- Remembers where a listed player was last seen (locally, and from
-- guildmates' sightings). Updates the live index in place: no rebuild.
function DB:NoteSeen(key, s)
  local c = self:Cache()
  if not (c and key) then return end
  local old = c.seen[key]
  if old and (old.t or 0) > s.t then return end
  c.seen[key] = s
  local e = self.idx and self.idx.byKey[key]
  if e and s.t > e.lastSeen then
    e.lastSeen, e.zone, e.subzone, e.x, e.y, e.seenBy = s.t, s.zone, s.subzone, s.x, s.y, s.by
  end
end

function DB:Hunters(byWeek)
  local list = {}
  for _, h in ipairs(self:Index().hunters) do
    if (byWeek and h.week or h.total) > 0 then list[#list + 1] = h end
  end
  table.sort(list, function(a, b)
    local va, vb = byWeek and a.week or a.total, byWeek and b.week or b.total
    if va ~= vb then return va > vb end
    return tostring(a.author) < tostring(b.author)
  end)
  return list
end

function DB:MostWanted()
  local list = {}
  for _, e in ipairs(self:Index().list) do if e.ganks > 0 then list[#list + 1] = e end end
  table.sort(list, function(a, b)
    if a.ganks ~= b.ganks then return a.ganks > b.ganks end
    return a.kills < b.kills
  end)
  return list
end

------------------------------------------------------------------------
-- Local actions. Each builds a new version of one of MY records and
-- publishes it (stored here and sent to the guild right away).
------------------------------------------------------------------------
local function copy(r)
  local t = {}
  if r then for k, v in pairs(r) do if type(k) == "string" and k:sub(1, 1) ~= "_" then t[k] = v end end end
  return t
end

function DB:MyRecord(id) return self:Records()[id] end

function DB:MyReportFor(key)
  local me = DB.AuthorKey(NS.Sync:Me())
  return me and key and self:Records()["P:" .. me .. ":" .. key] or nil
end

-- A fresh copy of my report on this player, identity updated from info.
local function myReportDraft(info)
  local key = info.key or DB.MakeKey(info.name, info.surname)
  if not key then return nil end
  local old = DB:MyReportFor(key)
  local r = copy(old)
  r.kind, r.key = "P", key
  for _, f in ipairs(IDENTITY) do if info[f] ~= nil then r[f] = info[f] end end
  if not r.name then r.name, r.surname = info.name, info.surname end
  r.ganks, r.verified, r.kills = r.ganks or 0, r.verified or 0, r.kills or 0
  if r.status ~= "active" then
    -- re-adding after removal starts clean
    if old and old.status == "removed" then r.ganks, r.verified, r.kills, r.kos, r.reason = 0, 0, 0, false, nil end
    r.status = "active"
  end
  if r.kos == nil then r.kos = false end
  return r, old
end

local function sanitizeInfo(info)
  local out = {}
  for _, f in ipairs(IDENTITY) do
    local v = info[f]
    if type(v) == "string" then v = NS.Sanitize(v, 64); if v == "" then v = nil end end
    if f == "level" and (type(v) ~= "number" or v < 1 or v > 100) then v = nil end
    out[f] = v
  end
  out.name, out.surname = DB.NormalizeName(out.name, out.surname)
  out.key = DB.MakeKey(out.name, out.surname)
  return out
end

-- Adds (or re-activates) a player without logging a gank.
function DB:AddPlayer(info)
  local r = myReportDraft(sanitizeInfo(info))
  if not r then return nil end
  return NS.Sync:Publish(r)
end

-- opts.verified: confirmed by the death recap / targeting fallback.
function DB:RecordGank(info, opts, loc)
  opts = opts or {}
  local r = myReportDraft(sanitizeInfo(info))
  if not r then return nil end
  r.ganks = r.ganks + 1
  if opts.verified then r.verified = r.verified + 1 end
  loc = loc or NS.Detect:GetLocation()
  r.zone, r.subzone, r.x, r.y, r.lastSeen = loc.zone, loc.subzone, loc.x, loc.y, NS.Now()
  return NS.Sync:Publish(r)
end

function DB:RecordKill(info, loc)
  local r = myReportDraft(sanitizeInfo(info))
  if not r then return nil end
  r.kills = r.kills + 1
  loc = loc or NS.Detect:GetLocation()
  r.zone, r.subzone, r.x, r.y, r.lastSeen = loc.zone, loc.subzone, loc.x, loc.y, NS.Now()
  local out = NS.Sync:Publish(r)
  -- leaderboard totals
  local me = DB.AuthorKey(NS.Sync:Me())
  local k = copy(me and self:Records()["K:" .. me])
  k.kind = "K"
  local week = NS.WeekId()
  if k.week ~= week then k.week, k.weekKills = week, 0 end
  k.total = (k.total or 0) + 1
  k.weekKills = (k.weekKills or 0) + 1
  NS.Sync:Publish(k)
  return out
end

-- Updates identity fields (guild, level...) on my report when they change.
function DB:RefreshIdentity(info)
  local key = DB.MakeKey(info.name, info.surname)
  local mine = self:MyReportFor(key)
  if not mine or mine.status ~= "active" then return end
  local clean = sanitizeInfo(info)
  for _, f in ipairs(IDENTITY) do
    if clean[f] ~= nil and clean[f] ~= mine[f] then
      NS:Log("data", "identity change for ", key, ": ", f, " ", tostring(mine[f]), " -> ", tostring(clean[f]))
      local r = myReportDraft(clean)
      NS.Sync:Publish(r)
      return
    end
  end
end

function DB:SetKOS(info, kos)
  local r = myReportDraft(sanitizeInfo(info))
  if not r then return nil end
  r.kos = kos and true or false
  return NS.Sync:Publish(r)
end

function DB:SetReason(info, text)
  local r = myReportDraft(sanitizeInfo(info))
  if not r then return nil end
  text = NS.Sanitize(text, 120)
  r.reason = text ~= "" and text or nil
  return NS.Sync:Publish(r)
end

function DB:RemoveMine(key)
  local old = self:MyReportFor(key)
  if not old or old.status ~= "active" then return nil end
  local r = copy(old)
  r.status = "removed"
  return NS.Sync:Publish(r)
end

function DB:SetGuildKOS(gname, kos, reason)
  gname = NS.Sanitize(gname, 64)
  local gkey = DB.GuildKey(gname)
  if not gkey then return nil end
  local me = DB.AuthorKey(NS.Sync:Me())
  local r = copy(me and self:Records()["G:" .. me .. ":" .. gkey])
  r.kind, r.gkey, r.gname = "G", gkey, gname
  r.kos = kos and true or false
  r.status = kos and "active" or "removed"
  if reason ~= nil then
    reason = NS.Sanitize(reason, 120)
    r.reason = reason ~= "" and reason or nil
  end
  return NS.Sync:Publish(r)
end

------------------------------------------------------------------------
-- Mutes (local only)
------------------------------------------------------------------------
function DB:SetMute(kind, key, on)
  local m = NS.db.mutes
  if kind == "allGuild" then
    m.allGuild = on and true or false
  elseif m[kind] and key then
    m[kind][key] = on and true or nil
  else
    return
  end
  NS:Log("mute", kind, " ", tostring(key), " -> ", tostring(on))
  self:Changed()
end

function DB:IsMuted(kind, key)
  local m = NS.db.mutes
  if kind == "allGuild" then return m.allGuild end
  return m[kind] and key and m[kind][key] or false
end
