-- Not Shit Hitlist - Import.lua
-- Brings an existing Hitlist list over, two ways:
--  1. While Hitlist is still enabled (the guard window): its saved data
--     (HitlistDB) is loaded, so it's copied into a pending import, Hitlist
--     is disabled and the UI reloads. After the reload the import is applied.
--  2. A pasted Hitlist backup string ("HITLIST1:...", Hitlist > Back Up List).
-- Imported: your players (name, identity, ganks, verified, kills, KOS,
-- reason, last seen) and the guildmates' reports Hitlist had cached.
-- Dropped: priority, bounty tier, settled, encounter history.

local _, NS = ...
local Import = NS:NewModule("Import")

local function str(v, max)
  if type(v) ~= "string" then return nil end
  v = NS.Sanitize(v, max or 64)
  return v ~= "" and v or nil
end
local function num(v, lo, hi)
  v = tonumber(v)
  if not v or v ~= v then return nil end
  if lo and v < lo then v = lo end
  if hi and v > hi then v = hi end
  return v
end
local function coord(v)
  v = tonumber(v)
  if not v or v < 0 or v > 100 then return nil end
  return math.floor(v * 10 + 0.5) / 10
end

-- A Hitlist personal profile -> plain fields for one of my reports.
local function fromProfile(p)
  if type(p) ~= "table" or p.isTest then return nil end
  local name, surname = NS.DB.NormalizeName(str(p.name, 40), str(p.surname, 40))
  if not name then return nil end
  local ganks = num(p.count, 0, 99999) or 0
  local week, weekKills = NS.WeekId(), 0
  if type(p.killLog) == "table" then
    for _, k in ipairs(p.killLog) do
      if type(k) == "table" and type(k.t) == "number" and NS.WeekId(k.t) == week and not k.group then weekKills = weekKills + 1 end
    end
  end
  return {
    key = NS.DB.MakeKey(name, surname), name = name, surname = surname,
    guid = str(p.guid), guild = str(p.guild), race = str(p.race, 32), classFile = str(p.classFile, 20),
    level = num(p.level, 1, 100), faction = str(p.faction, 16),
    ganks = ganks, verified = math.min(ganks, num(p.verified, 0, 99999) or 0), kills = num(p.kills, 0, 99999) or 0,
    kos = p.kos == true, reason = str(p.reason, 120),
    zone = str(p.lastZone), subzone = str(p.lastSubzone), x = coord(p.lastX), y = coord(p.lastY),
    lastSeen = num(p.lastSeen), weekKills = weekKills,
  }
end

-- A Hitlist guild "R" report (a guildmate's) -> a P record under its author.
local function fromGuildReport(r)
  if type(r) ~= "table" or r.kind ~= "R" or r._test or r.status ~= "active" then return nil end
  local name, surname = NS.DB.NormalizeName(str(r.name, 40), str(r.surname, 40))
  local author = str(r.author, 64)
  if not (name and author and type(r.updated) == "number") then return nil end
  local ganks = num(r.count, 0, 99999) or 0
  local rec = {
    kind = "P", author = author, updated = math.floor(r.updated),
    key = NS.DB.MakeKey(name, surname), name = name, surname = surname,
    guid = str(r.guid), guild = str(r.guild), race = str(r.race, 32), classFile = str(r.classFile, 20),
    level = num(r.level, 1, 100), faction = str(r.faction, 16),
    ganks = ganks, verified = math.min(ganks, num(r.verified, 0, 99999) or 0), kills = num(r.kills, 0, 99999) or 0,
    kos = r.kos == true, reason = str(r.reason, 120),
    zone = str(r.zone), subzone = str(r.subzone), x = coord(r.x), y = coord(r.y),
    lastSeen = num(r.lastSeen), status = "active",
  }
  rec.id = NS.DB.ExpectedId(rec)
  return NS.DB.Check(rec)
end

------------------------------------------------------------------------
-- Collecting
------------------------------------------------------------------------
-- From the live HitlistDB (only loaded while Hitlist is enabled).
function Import:CollectFromHitlistDB(src)
  src = src or _G.HitlistDB
  if type(src) ~= "table" then return nil, "Hitlist's saved data isn't loaded." end
  local pending = { at = time(), source = "Hitlist", personal = {}, guilds = {} }
  for _, p in pairs(type(src.personal) == "table" and src.personal or {}) do
    local f = fromProfile(p)
    if f then pending.personal[#pending.personal + 1] = f end
  end
  local foreign = 0
  for gkey, c in pairs(type(src.guilds) == "table" and src.guilds or {}) do
    if type(c) == "table" and type(c.records) == "table" and type(gkey) == "string" then
      local list = {}
      for _, r in pairs(c.records) do
        local rec = fromGuildReport(r)
        if rec then list[#list + 1] = rec end
      end
      if #list > 0 then
        pending.guilds[NS.DB.GuildKey(gkey)] = list
        foreign = foreign + #list
      end
    end
  end
  return pending, #pending.personal, foreign
end

-- Hitlist backup format: "HITLIST1:" + its own ASCII serialization.
local function fromHex(h)
  if #h % 2 == 1 or h:find("[^%x]") then error("bad string data") end
  return (h:gsub("..", function(x) return string.char(tonumber(x, 16)) end))
end

local function des(s, i, depth)
  if depth > 20 then error("data too deep") end
  local c = s:sub(i, i)
  if c == "n" then
    local j = s:find(";", i, true)
    if not j then error("unterminated number") end
    local n = tonumber(s:sub(i + 1, j - 1))
    if not n then error("bad number") end
    return n, j + 1
  elseif c == "T" then return true, i + 1
  elseif c == "F" then return false, i + 1
  elseif c == "s" then
    local j = s:find(";", i, true)
    if not j then error("unterminated string") end
    return fromHex(s:sub(i + 1, j - 1)), j + 1
  elseif c == "{" then
    local t = {}
    i = i + 1
    while true do
      local nc = s:sub(i, i)
      if nc == "}" then return t, i + 1 end
      if nc == "" then error("unterminated table") end
      local k, v
      k, i = des(s, i, depth + 1)
      v, i = des(s, i, depth + 1)
      if type(k) == "table" then error("bad key") end
      t[k] = v
    end
  end
  error("unexpected data at position " .. i)
end

function Import:CollectFromBackup(text)
  if type(text) ~= "string" then return nil, "Nothing to import." end
  text = text:gsub("%s", "")
  local HEADER = "HITLIST1:"
  if text:sub(1, #HEADER) ~= HEADER then return nil, "That isn't a Hitlist backup (it should start with HITLIST1:)." end
  local ok, data = pcall(des, text, #HEADER + 1, 0)
  if not ok or type(data) ~= "table" or type(data.personal) ~= "table" then
    return nil, "The backup is damaged (" .. tostring(ok and "no records" or data) .. ")."
  end
  local pending = { at = time(), source = "Hitlist backup", personal = {}, guilds = {} }
  for _, p in pairs(data.personal) do
    local f = fromProfile(p)
    if f then pending.personal[#pending.personal + 1] = f end
  end
  return pending, #pending.personal, 0
end

------------------------------------------------------------------------
-- Applying (needs the guild to be known, so it runs after login)
------------------------------------------------------------------------
function Import:ProcessPending()
  local pending = NS.db.pendingImport
  if type(pending) ~= "table" then return end
  local c = NS.DB:Cache()
  if not c then return end -- guild not loaded yet; called again when it is
  local Sync, DB = NS.Sync, NS.DB
  local mine, foreign, totalKills, weekKills = {}, 0, 0, 0

  if type(pending.personal) == "table" then
    for _, f in ipairs(pending.personal) do
      if f.key then
        local old = DB:MyReportFor(f.key)
        local r = {}
        if old then for k, v in pairs(old) do if k:sub(1, 1) ~= "_" then r[k] = v end end end
        for _, k in ipairs(DB.IDENTITY) do if r[k] == nil then r[k] = f[k] end end
        r.kind, r.key, r.status = "P", f.key, "active"
        r.ganks = math.max(r.ganks or 0, f.ganks)
        r.verified = math.max(r.verified or 0, f.verified)
        r.kills = math.max(r.kills or 0, f.kills)
        r.kos = r.kos or f.kos
        r.reason = r.reason or f.reason
        if (f.lastSeen or 0) > (r.lastSeen or 0) then
          r.zone, r.subzone, r.x, r.y, r.lastSeen = f.zone, f.subzone, f.x, f.y, f.lastSeen
        end
        local out = Sync:Publish(r, true)
        if out then mine[#mine + 1] = out end
        totalKills = totalKills + (f.kills or 0)
        weekKills = weekKills + (f.weekKills or 0)
      end
    end
    pending.personal = nil
  end

  -- Guildmates' Hitlist reports for this guild (stored as theirs; newest wins later).
  local gkey = DB.GuildKey(DB:GuildName())
  local list = gkey and type(pending.guilds) == "table" and pending.guilds[gkey]
  if list then
    local me = DB.AuthorKey(Sync:Me())
    for _, rec in ipairs(list) do
      if DB.AuthorKey(rec.author) ~= me and DB:Store(rec, "import") then foreign = foreign + 1 end
    end
    pending.guilds[gkey] = nil
  end

  -- Leaderboard: your Hitlist kills count once.
  if totalKills > 0 and not NS.db.importedKills then
    NS.db.importedKills = true
    local k = {}
    local old = DB:MyRecord("K:" .. (DB.AuthorKey(Sync:Me()) or "?"))
    if old then for key, v in pairs(old) do if key:sub(1, 1) ~= "_" then k[key] = v end end end
    k.kind = "K"
    local week = NS.WeekId()
    if k.week ~= week then k.week, k.weekKills = week, 0 end
    k.total = (k.total or 0) + totalKills
    k.weekKills = (k.weekKills or 0) + weekKills
    local out = Sync:Publish(k, true)
    if out then mine[#mine + 1] = out end
  end

  if not next(pending.guilds or {}) then NS.db.pendingImport = nil end
  if #mine > 0 then Sync:SendBatch(mine) end
  NS:Log("import", "applied: ", #mine, " of my records, ", foreign, " guildmates' reports, ", totalKills, " kills")
  if #mine + foreign > 0 then
    NS:Print("Imported from Hitlist: ", #mine, " entries, ", foreign, " guildmates' reports.")
    Sync:ScheduleHello(5, 10, "after import")
  end
  DB:Changed()
end

-- Guard window button: copy HitlistDB, disable Hitlist, reload.
function Import:ImportAndDisableHitlist(doImport)
  if doImport then
    local pending, mine, foreign = self:CollectFromHitlistDB()
    if not pending then NS:Print(mine) return end
    NS.db.pendingImport = pending
    NS:Log("import", "collected from HitlistDB: ", mine, " personal, ", foreign, " guild reports")
  end
  self:DisableHitlist()
  NS:Log("import", "reloading UI")
  if C_UI and C_UI.Reload then C_UI.Reload() else ReloadUI() end
end

function Import:DisableHitlist()
  local disable = C_AddOns and C_AddOns.DisableAddOn or _G.DisableAddOn
  local state = C_AddOns and C_AddOns.GetAddOnEnableState or _G.GetAddOnEnableState
  if not disable then NS:Log("import", "no DisableAddOn API") return end
  local ok, err = pcall(disable, "Hitlist")
  local me = NS.Read(UnitName, "player")
  local st = state and select(2, pcall(state, "Hitlist", me))
  NS:Log("import", "DisableAddOn(Hitlist): ", tostring(ok), " ", tostring(err), "; enable state now ", tostring(st))
  if st and st ~= 0 and me then
    pcall(disable, "Hitlist", me)
    NS:Log("import", "retried for character ", me, "; state ", tostring(state and select(2, pcall(state, "Hitlist", me))))
  end
end

-- Hitlist's saved data only loads while Hitlist is enabled. So once someone
-- has already turned Hitlist off, Settings > Import does a handoff: enable
-- Hitlist, reload (both addons load, NSH stays blocked), copy HitlistDB,
-- disable Hitlist, reload again. One click, two quick reloads.
local HANDOFF_WINDOW = 600

function Import:HitlistInstalled()
  local exists = C_AddOns and C_AddOns.DoesAddOnExist
  if exists then
    local ok, yes = pcall(exists, "Hitlist")
    if ok then return yes and true or false end
  end
  local info = C_AddOns and C_AddOns.GetAddOnInfo or _G.GetAddOnInfo
  if info then
    local ok, name, _, _, _, reason = pcall(info, "Hitlist")
    return ok and name ~= nil and reason ~= "MISSING"
  end
  return false
end

function Import:StartHandoff()
  local enable = C_AddOns and C_AddOns.EnableAddOn or _G.EnableAddOn
  local state = C_AddOns and C_AddOns.GetAddOnEnableState or _G.GetAddOnEnableState
  if not enable then NS:Print("Can't enable Hitlist from here. Enable it in the AddOns list and reload.") return end
  local me = NS.Read(UnitName, "player")
  local ok, err = pcall(enable, "Hitlist")
  local st = state and select(2, pcall(state, "Hitlist", me))
  if (not st or st == 0) and me then
    pcall(enable, "Hitlist", me)
    st = state and select(2, pcall(state, "Hitlist", me))
  end
  NS:Log("import", "handoff: EnableAddOn(Hitlist) ", tostring(ok), " ", tostring(err), "; state ", tostring(st))
  NS.db.importHandoff = time()
  NS:Print("Enabling Hitlist to copy its data. Your UI reloads twice.")
  if C_UI and C_UI.Reload then C_UI.Reload() else ReloadUI() end
end

-- Called at login while blocked. True if a handoff is in progress (and runs it).
function Import:ContinueHandoff()
  local t = NS.db.importHandoff
  if not t then return false end
  NS.db.importHandoff = nil -- never loop, whatever happens next
  if time() - t > HANDOFF_WINDOW then
    NS:Log("import", "handoff flag too old, ignored")
    return false
  end
  if type(_G.HitlistDB) ~= "table" then
    NS:Log("import", "handoff: Hitlist loaded but HitlistDB missing")
    return false
  end
  NS:Log("import", "handoff: Hitlist data loaded, importing")
  NS:Print("Copying Hitlist data...")
  C_Timer.After(1, function() NS.Safe("handoff", self.ImportAndDisableHitlist, self, true) end)
  return true
end

-- Settings > "Import from Hitlist": whatever state Hitlist is in.
function Import:Start()
  if type(_G.HitlistDB) == "table" then
    return self:ImportAndDisableHitlist(true)
  end
  if self:HitlistInstalled() then
    NS.UI:Confirm("Import from Hitlist?\n\nYour UI reloads twice: once to read Hitlist's data, once to disable it.",
      function() self:StartHandoff() end)
  else
    NS.UI:ShowImport()
  end
end

-- Settings > Import: paste a backup string.
function Import:FromBackupText(text)
  local pending, n = self:CollectFromBackup(text)
  if not pending then return false, n end
  NS.db.pendingImport = pending
  self:ProcessPending()
  return true, n
end
