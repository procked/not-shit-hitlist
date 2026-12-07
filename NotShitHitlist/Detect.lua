-- Not Shit Hitlist - Detect.lua
-- Reading enemy players, spotting them (nameplates / target / mouseover /
-- focus), working out who killed you (death recap, then a targeting
-- fallback) and noticing your killing blows (PARTY_KILL).
-- The combat log is closed to addons on Forever, so none of this uses it.

local _, NS = ...
local Detect = NS:NewModule("Detect")
local Read, Clean = NS.Read, NS.Clean

Detect.recent = {}              -- key -> { info, seen = GetTime() }
local RECENT_MAX, RECENT_LIFETIME = 60, 30 * 60
local DEATH_WINDOW = 120        -- enemies seen this recently are offered after an unconfirmed death
local MANUAL_COOLDOWN = 600     -- one manual gank report per player per 10 minutes
local TARGET_WINDOW = 6         -- targeting fallback: seconds before death
local RETRY_DELAYS = { 0.5, 1.5, 3 }
local KILL_DEDUPE = 3

local targetedMe = {}           -- key -> { info, t }
local lastManual = {}           -- key -> time() of last manual gank report
local recentKills = {}          -- target GUID -> GetTime()
local lastSignature

local function isPlayerGUID(g) return type(g) == "string" and g:sub(1, 7) == "Player-" end

------------------------------------------------------------------------
-- Reading a unit
------------------------------------------------------------------------
function Detect:IsEnemy(unit)
  local mine, theirs = Read(UnitFactionGroup, "player"), Read(UnitFactionGroup, unit)
  if mine and theirs and theirs ~= "Neutral" then return theirs ~= mine end
  return Read(UnitIsEnemy, "player", unit) == true
end

-- Returns an info table for a hostile player, or nil plus a reason.
function Detect:ReadUnit(unit)
  if not Read(UnitExists, unit) then return nil, "none" end
  if not Read(UnitIsPlayer, unit) then return nil, "notplayer" end
  local name, surname = Read(UnitName, unit)
  if type(name) ~= "string" or name == "" or name == UNKNOWNOBJECT then return nil, "hidden" end
  if not self:IsEnemy(unit) then return nil, "friendly" end
  if surname == "" then surname = nil end
  local info = { name = name, surname = surname }
  info.key = NS.DB.MakeKey(name, surname)
  info.guid = Read(UnitGUID, unit)
  info.race = Read(UnitRace, unit)
  local _, classFile = Read(UnitClass, unit)
  info.classFile = classFile
  info.level = Read(UnitLevel, unit)
  info.guild = Read(GetGuildInfo, unit)
  info.faction = Read(UnitFactionGroup, unit)
  if type(info.level) ~= "number" or info.level < 1 then info.level = nil end
  if info.guild == "" then info.guild = nil end
  return info
end

function Detect:GetLocation()
  local loc = {}
  local zone, sub = Read(GetZoneText), Read(GetSubZoneText)
  loc.zone = (zone and zone ~= "") and zone or nil
  loc.subzone = (sub and sub ~= "") and sub or nil
  local mapID = C_Map and Read(C_Map.GetBestMapForUnit, "player")
  if mapID then
    local pos = Read(C_Map.GetPlayerMapPosition, mapID, "player")
    if pos and pos.GetXY then
      local x, y = Read(pos.GetXY, pos)
      if type(x) == "number" and type(y) == "number" and (x > 0 or y > 0) then
        loc.x = math.floor(x * 1000 + 0.5) / 10
        loc.y = math.floor(y * 1000 + 0.5) / 10
      end
    end
  end
  return loc
end

------------------------------------------------------------------------
-- Recently seen enemies (session only)
------------------------------------------------------------------------
function Detect:Seen(info)
  if not info.key then return end
  local e = self.recent[info.key] or {}
  e.info, e.seen = info, GetTime()
  self.recent[info.key] = e
  local now, n, oldestKey, oldest = GetTime(), 0, nil, nil
  for key, r in pairs(self.recent) do
    if now - r.seen > RECENT_LIFETIME then
      self.recent[key] = nil
    else
      n = n + 1
      if not oldest or r.seen < oldest then oldest, oldestKey = r.seen, key end
    end
  end
  if n > RECENT_MAX and oldestKey then self.recent[oldestKey] = nil end
end

function Detect:RecentList(maxAge)
  local list, now = {}, GetTime()
  for _, e in pairs(self.recent) do
    if not maxAge or now - e.seen <= maxAge then list[#list + 1] = e end
  end
  table.sort(list, function(a, b) return a.seen > b.seen end)
  return list
end

function Detect:FindRecentByGUID(guid)
  for _, e in pairs(self.recent) do if e.info.guid == guid then return e.info end end
  for _, e in pairs(targetedMe) do if e.info.guid == guid then return e.info end end
  return nil
end

------------------------------------------------------------------------
-- Spotting
------------------------------------------------------------------------
function Detect:OnUnit(unit, source)
  if NS:IsPaused() then return end
  local info = self:ReadUnit(unit)
  if not info then return end
  self:Seen(info)
  local e, g = NS.DB:Lookup(info)
  if e then
    NS.DB:RefreshIdentity(info)
    local loc = self:GetLocation()
    NS.DB:NoteSeen(e.key, { t = NS.Now(), zone = loc.zone, subzone = loc.subzone, x = loc.x, y = loc.y, by = NS.Sync:Me() })
  end
  if e or g then NS.Alerts:OnSpotted(info, e, g, source, unit) end
end

------------------------------------------------------------------------
-- Manual adds
------------------------------------------------------------------------
local REASONS = {
  none = "You have no target.",
  notplayer = "Target isn't a player.",
  friendly = "Target isn't an enemy player.",
  hidden = "Names are hidden here.",
}

function Detect:AddTarget()
  local info, why = self:ReadUnit("target")
  if not info then
    NS:Print(REASONS[why] or "Couldn't read your target.")
    return
  end
  self:Seen(info)
  local r = NS.DB:AddPlayer(info)
  if r then
    NS:Print("Added ", NS.ClassName(info), ".")
    if NS.UI.ShowEntry then NS.UI:ShowEntry(r.key) end
  end
end

function Detect:AddByName(name, surname)
  name, surname = NS.Sanitize(name, 40), NS.Sanitize(surname, 40)
  if name == "" then NS:Print("Enter a name first.") return end
  -- Proper capitalization: "shadowblade" -> "Shadowblade"
  name = name:sub(1, 1):upper() .. name:sub(2)
  if surname == "" then surname = nil else surname = surname:sub(1, 1):upper() .. surname:sub(2) end
  local key = NS.DB.MakeKey(name, surname)
  local info = (self.recent[key] and self.recent[key].info) or { name = name, surname = surname, key = key }
  local r = NS.DB:AddPlayer(info)
  if r then
    NS:Print("Added ", NS.ClassName(info), ".")
    return r
  end
end

-- Logs a gank. Manual (unverified) reports: once per player per 10 minutes.
function Detect:RecordGank(info, opts)
  opts = opts or {}
  local key = info.key or NS.DB.MakeKey(info.name, info.surname)
  if not opts.verified then
    local last = lastManual[key]
    if last and time() - last < MANUAL_COOLDOWN then
      NS:Print(NS.ClassName(info), " already reported in the last 10 minutes.")
      return nil
    end
    lastManual[key] = time()
  end
  local loc = self:GetLocation()
  local r = NS.DB:RecordGank(info, opts, loc)
  if r then
    NS:Print(opts.verified and "|cff40ff40Gank logged|r" or "Gank reported", ": ", NS.ClassName(info),
      " (", r.ganks, " total), ", NS.Location(loc.zone, loc.subzone, loc.x, loc.y))
    if opts.killingBlow then
      NS.Sync:SendEvent("g", { key = r.key, name = r.name, surname = r.surname, classFile = r.classFile,
        guild = r.guild, zone = loc.zone, subzone = loc.subzone, x = loc.x, y = loc.y })
    end
  end
  return r
end

------------------------------------------------------------------------
-- Deaths: who killed me?
------------------------------------------------------------------------
function Detect:NoteTargeting(unit)
  if type(unit) ~= "string" or NS:IsPaused() then return end
  if not Read(UnitIsUnit, unit .. "target", "player") then return end
  local info = self:ReadUnit(unit)
  if info and info.key then targetedMe[info.key] = { info = info, t = GetTime() } end
end

function Detect:RecentTargeters()
  local now, list = GetTime(), {}
  for key, e in pairs(targetedMe) do
    if now - e.t <= TARGET_WINDOW then list[#list + 1] = e
    elseif now - e.t > 60 then targetedMe[key] = nil end
  end
  return list
end

local function splitName(full)
  if type(full) ~= "string" or full == "" then return nil end
  local first, rest = full:match("^(%S+)%s+(.+)$")
  if first then return first, rest end
  return full, nil
end

-- result = { players = { {guid, name, spell, damage, killingBlow} }, killerKind, killerName, signature }
function Detect:ReadRecap()
  if not (C_DeathRecap and C_DeathRecap.GetRecapEvents) then return nil, "no death recap API" end
  local events = Read(C_DeathRecap.GetRecapEvents)
  if type(events) ~= "table" then return nil, "no recap yet" end
  local ok, result = pcall(function()
    local byGUID, order, sig = {}, {}, {}
    local killer, killerScore
    local myGUID = Read(UnitGUID, "player")
    for i, e in ipairs(events) do
      if type(e) == "table" then
        local guid, name = Clean(e.sourceGUID), Clean(e.sourceName)
        local amount = tonumber(Clean(e.amount)) or 0
        local overkill = tonumber(Clean(e.overkill)) or -1
        local ts = tonumber(Clean(e.timestamp)) or 0
        local spell = Clean(e.spellName)
        sig[#sig + 1] = tostring(guid or name) .. ":" .. amount .. ":" .. ts
        local score = (overkill > 0 and 1e12 or 0) + ts * 1000 + i
        if not killerScore or score > killerScore then
          killerScore, killer = score, { guid = guid, name = name, spell = spell }
        end
        if isPlayerGUID(guid) and guid ~= myGUID then
          local entry = byGUID[guid]
          if not entry then
            entry = { guid = guid, name = name, damage = 0 }
            byGUID[guid] = entry
            order[#order + 1] = entry
          end
          entry.damage = entry.damage + amount
          entry.spell = entry.spell or spell
          entry.name = entry.name or name
        end
      end
    end
    if #sig == 0 then return nil end
    local kind = "other"
    if killer and isPlayerGUID(killer.guid) then
      kind = "player"
      if byGUID[killer.guid] then byGUID[killer.guid].killingBlow = true end
    elseif killer and type(killer.guid) == "string" then
      kind = "creature"
    end
    table.sort(order, function(a, b)
      if (a.killingBlow and 1 or 0) ~= (b.killingBlow and 1 or 0) then return a.killingBlow == true end
      return a.damage > b.damage
    end)
    return { players = order, killerKind = kind, killerName = killer and killer.name, signature = table.concat(sig, "|"),
      eventCount = #events }
  end)
  if not ok then
    NS:Log("death", "recap read failed: ", result)
    return nil, "recap unreadable"
  end
  if not result then return nil, "recap empty" end
  return result
end

-- Best identity for a player from the recap.
function Detect:InfoFor(guid, recapName)
  local known = self:FindRecentByGUID(guid)
  if known then return known end
  local e = NS.DB:Index().byGuid[guid]
  if e then return { name = e.name, surname = e.surname, key = e.key, guid = guid, classFile = e.classFile, guild = e.guild, race = e.race } end
  local _, classFile, race, _, _, gname = Read(GetPlayerInfoByGUID, guid)
  local first, surname = splitName(recapName)
  local gfirst, gsur = splitName(gname)
  local info = { guid = guid, classFile = classFile, race = race }
  info.name, info.surname = first or gfirst, surname or gsur
  if not info.name then return nil end
  info.key = NS.DB.MakeKey(info.name, info.surname)
  return info
end

function Detect:OnDeath()
  if NS:IsPaused() then return end
  if self.deathAt and GetTime() - self.deathAt < 5 then return end
  for i = 1, 40 do
    local unit = "nameplate" .. i
    if Read(UnitExists, unit) then self:NoteTargeting(unit) end
  end
  self:NoteTargeting("target")
  self:NoteTargeting("mouseover")
  self.attempt, self.deathAt = 0, GetTime()
  self:TryRecap()
end

function Detect:TryRecap()
  self.attempt = self.attempt + 1
  local final = self.attempt > #RETRY_DELAYS
  local recap, why = self:ReadRecap()
  if recap and recap.signature == lastSignature then recap, why = nil, "recap still shows the previous death" end
  if recap then
    lastSignature = recap.signature
    NS.Safe("HandleRecap", self.HandleRecap, self, recap)
    return
  end
  if not final then
    C_Timer.After(RETRY_DELAYS[self.attempt], function() NS.Safe("TryRecap", Detect.TryRecap, Detect) end)
    return
  end
  NS.Safe("HandleFallback", self.HandleFallback, self, why)
end

local function promptAllowed()
  local s = NS.db.settings
  return s.alertsOn and s.deathPrompt
end

-- Listed on the guild list (or member of a KOS guild): logged automatically.
local function isListed(info)
  local e, g = NS.DB:Lookup(info)
  return e ~= nil or g ~= nil
end

function Detect:HandleRecap(recap)
  local s = NS.db.settings
  local entries, logged = {}, {}
  NS:Log("death", "recap: killer '", tostring(recap.killerName), "' (", recap.killerKind, "), ",
    #recap.players, " enemy players, ", recap.eventCount, " events")
  for _, pl in ipairs(recap.players) do
    local info = self:InfoFor(pl.guid, pl.name)
    NS:Log("death", "  player ", tostring(pl.name), " guid ", tostring(pl.guid), " dmg ", pl.damage,
      pl.killingBlow and " KB" or "", " -> ", info and info.key or "unreadable")
    if info then
      local note = pl.killingBlow and "killing blow" or "helped kill you"
      local opts = { verified = true, killingBlow = pl.killingBlow }
      if isListed(info) or s.autoAddKillers then
        self:RecordGank(info, opts)
        logged[#logged + 1] = NS.FullName(info)
        entries[#entries + 1] = { info = info, verified = true, done = true, note = note }
      else
        entries[#entries + 1] = { info = info, verified = true, opts = opts, note = note }
      end
    end
  end
  self.last = { at = time(), method = "death recap", killerKind = recap.killerKind, killerName = recap.killerName,
    players = recap.players, logged = logged }
  if #entries == 0 then return end
  if promptAllowed() then
    local first = entries[1]
    local title = recap.killerKind == "player" and ("Killed by " .. NS.ClassName(first.info)) or "Enemy players in your death recap:"
    NS.UI:ShowDeathPrompt(entries, title)
  end
end

function Detect:HandleFallback(why)
  local s = NS.db.settings
  local targeters = self:RecentTargeters()
  NS:Log("death", "no recap (", tostring(why), "); ", #targeters, " enemies were targeting me")
  self.last = { at = time(), method = "fallback", reason = why, targeters = #targeters }
  if #targeters == 1 then
    local info = targeters[1].info
    self.last.method = "targeting"
    local opts = { verified = true, killingBlow = true }
    local entry = { info = info, verified = true, note = "was targeting you" }
    if isListed(info) or s.autoAddKillers then
      self:RecordGank(info, opts)
      entry.done = true
    else
      entry.opts = opts
    end
    if promptAllowed() then NS.UI:ShowDeathPrompt({ entry }, "Likely killed by " .. NS.ClassName(info)) end
    return
  end
  if not promptAllowed() then return end
  local list = self:RecentList(DEATH_WINDOW)
  if #list == 0 then return end
  local entries = {}
  for _, e in ipairs(list) do
    entries[#entries + 1] = { info = e.info, verified = false, note = NS.Ago(GetTime() - e.seen) }
  end
  NS.UI:ShowDeathPrompt(entries, "Killed by? (unconfirmed)")
end

------------------------------------------------------------------------
-- Kills (PARTY_KILL: attackerGUID, targetGUID)
------------------------------------------------------------------------
local function groupMemberName(guid)
  local prefix, count = "party", 4
  if Read(IsInRaid) then prefix, count = "raid", 40 end
  for i = 1, count do
    if Read(UnitGUID, prefix .. i) == guid then return Read(UnitName, prefix .. i) end
  end
  return nil
end

function Detect:OnKill(attackerGUID, targetGUID)
  if NS:IsPaused() then return end
  attackerGUID, targetGUID = Clean(attackerGUID), Clean(targetGUID)
  if not isPlayerGUID(targetGUID) or type(attackerGUID) ~= "string" then return end
  local now = GetTime()
  if recentKills[targetGUID] and now - recentKills[targetGUID] < KILL_DEDUPE then return end

  local byMe = attackerGUID == Read(UnitGUID, "player")
  local pet = Read(UnitGUID, "pet")
  if pet and attackerGUID == pet then byMe = true end
  local killer = not byMe and groupMemberName(attackerGUID) or nil
  if not byMe and not killer then return end

  local info = self:InfoFor(targetGUID, nil)
  if not info then
    NS:Log("kill", "killing blow on ", targetGUID, " but couldn't read who it was")
    return
  end
  local e, g = NS.DB:Lookup(info)
  if not (e or g) then return end -- only people on the list (or in a KOS guild) count
  recentKills[targetGUID] = now
  NS:Log("kill", byMe and "my" or (tostring(killer) .. "'s"), " kill on ", info.key, e and " (listed)" or " (KOS guild)")

  if not byMe then
    -- A groupmate's kill: they log it themselves if they run the addon. Show it locally.
    NS.Alerts:ShowKill({ key = info.key, name = info.name, surname = info.surname, classFile = info.classFile,
      guild = info.guild or (e and e.guild), zone = self:GetLocation().zone,
      kills = e and e.kills, ganks = e and e.ganks }, killer, false)
    return
  end
  local loc = self:GetLocation()
  local r = NS.DB:RecordKill(info, loc)
  if not r then return end
  local entry = NS.DB:Index().byKey[r.key]
  local data = { key = r.key, name = r.name, surname = r.surname, classFile = r.classFile, guild = r.guild,
    zone = loc.zone, kills = entry and entry.kills or r.kills, ganks = entry and entry.ganks or r.ganks }
  NS.Alerts:ShowKill(data, NS.Sync:Me(), true)
  NS.Sync:SendEvent("k", data)
end

function Detect:PrintLast()
  local l = self.last
  if not l then NS:Print("No death recorded this session.") return end
  NS:Print("Last death (", NS.Ago(time() - l.at), "), read by ", l.method, l.reason and (" - " .. l.reason) or "")
end

function Detect:OnLogin()
  NS:On("NAME_PLATE_UNIT_ADDED", function(_, unit) Detect:OnUnit(unit, "nameplate") end)
  NS:On("NAME_PLATE_UNIT_REMOVED", function(_, unit) NS.Alerts:OnNameplateRemoved(unit) end)
  NS:On("PLAYER_TARGET_CHANGED", function()
    Detect:OnUnit("target", "target")
    NS.Alerts:UpdateTargetTag()
  end)
  NS:On("UPDATE_MOUSEOVER_UNIT", function() Detect:OnUnit("mouseover", "mouseover") end)
  NS:On("PLAYER_FOCUS_CHANGED", function() Detect:OnUnit("focus", "focus") end)
  NS:On("UNIT_TARGET", function(_, unit)
    if type(unit) == "string" and (unit:find("^nameplate") or unit == "target" or unit == "mouseover" or unit == "focus") then
      Detect:NoteTargeting(unit)
    end
  end)
  NS:On("PLAYER_DEAD", function() Detect:OnDeath() end)
  NS:On("PARTY_KILL", function(_, attackerGUID, targetGUID) Detect:OnKill(attackerGUID, targetGUID) end)
  -- The recap that already exists at login isn't a new death.
  local recap = self:ReadRecap()
  if recap then lastSignature = recap.signature end
end
