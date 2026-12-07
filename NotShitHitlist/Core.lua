-- Not Shit Hitlist - Core.lua
-- Namespace, diagnostic log, events, secret-safe reads, Hitlist guard, pause, slash commands.

local ADDON, NS = ...
_G.NotShitHitlist = NS

NS.name = ADDON
local getMeta = (C_AddOns and C_AddOns.GetAddOnMetadata) or _G.GetAddOnMetadata
NS.version = (getMeta and getMeta(ADDON, "Version")) or "0.1.0"
NS.TITLE = "|cffc41e3aNot Shit Hitlist|r"

------------------------------------------------------------------------
-- Secret-value safety. Forever (like Midnight) can hand addons "secret"
-- values that may not be compared or indexed. Every game value goes
-- through Clean / Read, which turn secrets and errors into nil.
------------------------------------------------------------------------
local issecretvalue = _G.issecretvalue

function NS.Clean(v)
  if issecretvalue and issecretvalue(v) then return nil end
  return v
end
local Clean = NS.Clean

function NS.Read(fn, ...)
  if type(fn) ~= "function" then return end
  local ok, a, b, c, d, e, f, g, h = pcall(fn, ...)
  if not ok then
    NS:Log("api", "call failed: ", a)
    return
  end
  return Clean(a), Clean(b), Clean(c), Clean(d), Clean(e), Clean(f), Clean(g), Clean(h)
end

------------------------------------------------------------------------
-- Diagnostic log. Saved in NotShitHitlistLog (written on /reload or
-- logout) so problems can be read straight from the SavedVariables file.
------------------------------------------------------------------------
local LOG_MAX = 4000
local pendingLog = {} -- lines logged before SavedVariables load

local function join(...)
  local parts = {}
  for i = 1, select("#", ...) do
    local v = select(i, ...)
    if issecretvalue and issecretvalue(v) then v = "<secret>" end
    parts[#parts + 1] = tostring(v)
  end
  return table.concat(parts, "")
end

local function stamp()
  local t = GetTime and GetTime() or 0
  return (date and date("%m-%d %H:%M:%S") or "?") .. string.format(".%02d", math.floor((t % 1) * 100))
end

function NS:Log(cat, ...)
  local line = stamp() .. " [" .. tostring(cat) .. "] " .. join(...)
  local log = NotShitHitlistLog
  if type(log) == "table" and type(log.lines) == "table" then
    local lines = log.lines
    lines[#lines + 1] = line
    if #lines > LOG_MAX + 500 then -- trim in batches, not on every line
      local keep, first = {}, #lines - LOG_MAX + 1
      for i = first, #lines do keep[#keep + 1] = lines[i] end
      log.lines = keep
    end
  else
    pendingLog[#pendingLog + 1] = line
  end
  if self.db and self.db.settings and self.db.settings.debug then
    DEFAULT_CHAT_FRAME:AddMessage("|cff888888[NSH " .. tostring(cat) .. "]|r " .. join(...))
  end
end

function NS:InitLog()
  if type(NotShitHitlistLog) ~= "table" then NotShitHitlistLog = {} end
  local log = NotShitHitlistLog
  if type(log.lines) ~= "table" then log.lines = {} end
  for _, l in ipairs(pendingLog) do log.lines[#log.lines + 1] = l end
  wipe(pendingLog)
  log.session = (tonumber(log.session) or 0) + 1
end

local PREFIX = "|cffc41e3aNSH|r: "
function NS:Print(...)
  local msg = join(...)
  DEFAULT_CHAT_FRAME:AddMessage(PREFIX .. msg)
  self:Log("chat", msg)
end

-- Errors inside the addon are logged with a stack trace and announced
-- once per session in chat.
local errorCount = 0
function NS:Error(where, err)
  errorCount = errorCount + 1
  local stack = debugstack and debugstack(3, 12, 0) or ""
  self:Log("ERROR", where, ": ", err, "\n", stack)
  if errorCount == 1 then
    DEFAULT_CHAT_FRAME:AddMessage(PREFIX .. "|cffff5555an error happened and was logged.|r Type /nsh report to see it.")
  end
end

function NS.Safe(where, fn, ...)
  local args, n = { ... }, select("#", ...)
  local ok, a, b, c, d = xpcall(function() return fn(unpack(args, 1, n)) end, function(e)
    NS:Error(where, e)
    return e
  end)
  if ok then return a, b, c, d end
end

------------------------------------------------------------------------
-- Events and modules
------------------------------------------------------------------------
local eventFrame = CreateFrame("Frame")
local handlers = {}

function NS:On(event, fn)
  if not handlers[event] then
    local ok, err = pcall(eventFrame.RegisterEvent, eventFrame, event)
    if not ok then
      self:Log("event", "could not register ", event, ": ", err)
      return false
    end
    handlers[event] = {}
  end
  table.insert(handlers[event], fn)
  return true
end

eventFrame:SetScript("OnEvent", function(_, event, ...)
  local list = handlers[event]
  if not list then return end
  for i = 1, #list do NS.Safe(event, list[i], event, ...) end
end)

NS.modules = {}
function NS:NewModule(name)
  local m = { name = name }
  NS[name] = m
  table.insert(NS.modules, m)
  return m
end

local function callAll(method)
  for _, m in ipairs(NS.modules) do
    if m[method] then NS.Safe(m.name .. ":" .. method, m[method], m) end
  end
end

------------------------------------------------------------------------
-- Hitlist guard: never run alongside the original Hitlist addon.
------------------------------------------------------------------------
function NS:HitlistLoaded()
  local isLoaded = C_AddOns and C_AddOns.IsAddOnLoaded or _G.IsAddOnLoaded
  if isLoaded then
    local ok, loaded = pcall(isLoaded, "Hitlist")
    if ok and loaded then return true end
  end
  return false
end

NS.blocked = false

NS:On("ADDON_LOADED", function(_, name)
  if name ~= ADDON then return end
  NS:InitLog()
  NS.DB:Init()
  NS.blocked = NS:HitlistLoaded()
  NS:Log("boot", "loaded v", NS.version, NS.blocked and " (BLOCKED: Hitlist is enabled)" or "")
  if not NS.blocked then callAll("OnInit") end
end)

local function sessionHeader()
  local _, build, _, toc = NS.Read(GetBuildInfo)
  local name = NS.PlayerName()
  local guild = NS.Read(GetGuildInfo, "player")
  NS:Log("session", "=== session ", NotShitHitlistLog.session, " v", NS.version, " build ", tostring(build),
    " toc ", tostring(toc), " char ", name, " guild ", tostring(guild), " zone ", tostring((NS.Read(GetZoneText))))
end

NS:On("PLAYER_LOGIN", function()
  sessionHeader()
  if NS.blocked then
    if NS.Import:ContinueHandoff() then return end
    NS:Print("|cffff9933Not Shit Hitlist is off while Hitlist is enabled.|r")
    NS.UI:ShowHitlistGuard()
    return
  end
  if NS.db.importHandoff then
    NS.db.importHandoff = nil
    NS:Log("import", "handoff: Hitlist didn't load after enabling it")
    NS:Print("|cffff5555Hitlist import failed:|r Hitlist didn't load. Enable it in the AddOns list and reload.")
  end
  callAll("OnLogin")
  NS:On("PLAYER_ENTERING_WORLD", function() NS:UpdatePause() end)
  NS:On("ZONE_CHANGED_NEW_AREA", function() NS:UpdatePause() end)
  NS:UpdatePause()
end)

------------------------------------------------------------------------
-- Pause: battlegrounds / arenas (automatic) or /nsh pause (manual).
------------------------------------------------------------------------
NS.paused, NS.manualPause = false, false

function NS:InPvPInstance()
  local inInstance, instanceType = NS.Read(IsInInstance)
  if inInstance and (instanceType == "pvp" or instanceType == "arena") then return true, instanceType end
  return false, instanceType
end

function NS:IsPaused()
  if self.manualPause then return true, "manual" end
  if self.db and self.db.settings.pauseInPvP then
    local pvp, kind = self:InPvPInstance()
    if pvp then return true, kind end
  end
  return false
end

function NS:UpdatePause()
  local paused, why = self:IsPaused()
  if paused == self.paused then return end
  self.paused = paused
  self:Log("pause", paused and ("paused: " .. tostring(why)) or "resumed")
  if paused then
    if why == "manual" then
      self:Print("|cffff9933Paused.|r /nsh pause to resume.")
    else
      self:Print("|cffff9933Off in ", why == "arena" and "arenas" or "battlegrounds", "|r. Back on when you leave.")
    end
  else
    self:Print("|cff40ff40Resumed.|r")
    if self.Sync then self.Sync:Resume("pause ended") end
  end
  self:Notify()
end

-- Ask the UI to redraw after data changes (coalesced).
local notifyPending = false
function NS:Notify()
  if notifyPending then return end
  notifyPending = true
  C_Timer.After(0.3, function()
    notifyPending = false
    if NS.UI and NS.UI.Refresh then NS.Safe("UI:Refresh", NS.UI.Refresh, NS.UI) end
  end)
end

------------------------------------------------------------------------
-- Formatting helpers
------------------------------------------------------------------------
function NS.FullName(p)
  if not p or not p.name then return "Unknown" end
  if p.surname and p.surname ~= "" then return p.name .. " " .. p.surname end
  return p.name
end

function NS.ClassHex(classFile)
  local c = classFile and RAID_CLASS_COLORS and RAID_CLASS_COLORS[classFile]
  if c then
    if c.colorStr then return c.colorStr end
    return string.format("ff%02x%02x%02x", c.r * 255, c.g * 255, c.b * 255)
  end
  return "ffd8c8a8"
end

function NS.Colored(text, hex) return "|c" .. hex .. tostring(text) .. "|r" end

function NS.ClassName(p) return NS.Colored(NS.FullName(p), NS.ClassHex(p and p.classFile)) end

function NS.ClassLabel(classFile)
  local names = LOCALIZED_CLASS_NAMES_MALE
  if classFile and names and names[classFile] then return names[classFile] end
  if type(classFile) == "string" then return classFile:sub(1, 1) .. classFile:sub(2):lower() end
  return nil
end

function NS.RaceClass(p)
  local race, class = p and p.race, p and (p.class or NS.ClassLabel(p.classFile))
  if race and class then return race .. " " .. class end
  return race or class or "Unknown"
end

function NS.Location(zone, subzone, x, y)
  local text = zone or "Unknown zone"
  if subzone and subzone ~= "" and subzone ~= zone then text = text .. " - " .. subzone end
  if type(x) == "number" and type(y) == "number" then text = text .. string.format(" (%.1f, %.1f)", x, y) end
  return text
end

function NS.Ago(seconds)
  if type(seconds) ~= "number" or seconds < 0 then return "?" end
  if seconds < 60 then return "just now" end
  if seconds < 3600 then return math.floor(seconds / 60) .. "m ago" end
  if seconds < 86400 then return math.floor(seconds / 3600) .. "h ago" end
  return math.floor(seconds / 86400) .. "d ago"
end

-- Cuts to at most maxLen bytes without splitting a UTF-8 character.
function NS.Truncate(s, maxLen)
  if #s <= maxLen then return s end
  local cut = maxLen
  while cut > 0 do
    local b = s:byte(cut + 1)
    if not b or b < 128 or b >= 192 then break end -- byte after the cut starts a character
    cut = cut - 1
  end
  return s:sub(1, cut)
end

-- Removes characters that break chat or escape codes, trims, caps length.
function NS.Sanitize(s, maxLen)
  if type(s) ~= "string" then return "" end
  s = s:gsub("|", "/"):gsub("[%c]", " "):gsub("^%s+", ""):gsub("%s+$", "")
  if maxLen then s = NS.Truncate(s, maxLen) end
  return s
end

function NS.PlayerName()
  local name, second = NS.Read(UnitName, "player")
  if not name then return "Unknown" end
  if second and second ~= "" then return name .. " " .. second end
  return name
end

function NS.Now()
  local t = NS.Read(GetServerTime)
  return (type(t) == "number" and t > 0) and math.floor(t) or time()
end

-- Weeks start at the NA weekly reset (Tuesday 15:00 UTC).
local WEEK_ORIGIN = 5 * 86400 + 15 * 3600
function NS.WeekId(t) return math.floor(((t or NS.Now()) - WEEK_ORIGIN) / 604800) end

------------------------------------------------------------------------
-- Slash commands
------------------------------------------------------------------------
local HELP = {
  "/nsh - open / close",
  "/nsh add - add your target",
  "/nsh alerts - alerts on / off",
  "/nsh pause - pause / resume",
  "/nsh sync - sync now",
  "/nsh status - sync status",
  "/nsh note <text> - add a note to the bug log",
  "/nsh report - bug report text",
  "/nsh probe - test game APIs (to bug log)",
  "/nsh test banner|kill|spot|gank|death|guard - preview a popup",
  "/nsh debug - show bug log in chat",
}

local function slash(msg)
  msg = msg or ""
  local cmd, rest = msg:match("^%s*(%S*)%s*(.-)%s*$")
  cmd = (cmd or ""):lower()
  NS:Log("slash", "/nsh ", msg)
  if NS.blocked then
    if cmd == "report" then NS.UI:ShowReport() return end
    if cmd == "note" then NS:Log("NOTE", rest) NS:Print("Noted.") return end
    NS.UI:ShowHitlistGuard()
    return
  end
  if cmd == "" then
    NS.UI:Toggle()
  elseif cmd == "add" then
    NS.Detect:AddTarget()
  elseif cmd == "alerts" then
    NS.db.settings.alertsOn = not NS.db.settings.alertsOn
    NS:Print("Alerts ", NS.db.settings.alertsOn and "|cff40ff40on|r." or "|cffff5555off|r. /nsh alerts to turn on.")
    NS:Notify()
  elseif cmd == "pause" or cmd == "resume" then
    if cmd == "pause" then NS.manualPause = not NS.manualPause else NS.manualPause = false end
    NS:UpdatePause()
  elseif cmd == "sync" then
    local ok, why = NS.Sync:SyncNow()
    NS:Print(ok and "Syncing with online guildmates." or why)
  elseif cmd == "status" then
    NS.Sync:PrintStatus()
  elseif cmd == "note" then
    NS:Log("NOTE", rest)
    NS:Print("Noted: ", rest)
  elseif cmd == "report" then
    NS.UI:ShowReport()
  elseif cmd == "probe" then
    NS:Probe()
  elseif cmd == "test" then
    NS.Alerts:Test(rest:lower())
  elseif cmd == "debug" then
    NS.db.settings.debug = not NS.db.settings.debug
    NS:Print("Debug output ", NS.db.settings.debug and "on." or "off.")
  else
    NS:Print("Commands (v", NS.version, "):")
    for _, line in ipairs(HELP) do DEFAULT_CHAT_FRAME:AddMessage("  " .. line) end
  end
end

SLASH_NOTSHITHITLIST1 = "/nsh"
SLASH_NOTSHITHITLIST2 = "/notshit"
SlashCmdList["NOTSHITHITLIST"] = function(msg) NS.Safe("slash", slash, msg) end

function NotShitHitlist_OnAddonCompartmentClick()
  if NS.blocked then NS.UI:ShowHitlistGuard() else NS.UI:Toggle() end
end

------------------------------------------------------------------------
-- Probe: what does this client let us do? Results go to the log and a
-- short summary to chat. Used to verify API assumptions in game.
------------------------------------------------------------------------
function NS:Probe()
  local results = {}
  local function check(label, value) results[#results + 1] = label .. "=" .. tostring(value) end
  check("issecretvalue", type(_G.issecretvalue))
  check("C_DeathRecap.GetRecapEvents", type(C_DeathRecap and C_DeathRecap.GetRecapEvents))
  check("C_ChatInfo.SendAddonMessage", type(C_ChatInfo and C_ChatInfo.SendAddonMessage))
  check("InChatMessagingLockdown", tostring((NS.Read(C_ChatInfo and C_ChatInfo.InChatMessagingLockdown))))
  check("AreOutgoingAddonChatMessagesRestricted", tostring((NS.Read(C_ChatInfo and C_ChatInfo.AreOutgoingAddonChatMessagesRestricted))))
  check("C_NamePlate.GetNamePlateForUnit", type(C_NamePlate and C_NamePlate.GetNamePlateForUnit))
  check("TooltipDataProcessor", type(TooltipDataProcessor))
  check("MenuUtil.CreateContextMenu", type(MenuUtil and MenuUtil.CreateContextMenu))
  check("C_AddOns.DisableAddOn", type(C_AddOns and C_AddOns.DisableAddOn))
  check("SetRaidTarget", type(SetRaidTarget))
  check("TargetFrame", type(TargetFrame))
  check("InCombat", tostring((NS.Read(InCombatLockdown))))
  if Enum and Enum.SendAddonMessageResult then
    local parts = {}
    for k, v in pairs(Enum.SendAddonMessageResult) do parts[#parts + 1] = k .. "=" .. tostring(v) end
    table.sort(parts)
    check("SendAddonMessageResult", table.concat(parts, ","))
  else
    check("SendAddonMessageResult", "missing")
  end
  local nameplates = 0
  for i = 1, 40 do if NS.Read(UnitExists, "nameplate" .. i) then nameplates = nameplates + 1 end end
  check("nameplatesVisible", nameplates)
  if NS.Read(UnitExists, "target") then
    local function show(label, fn, ...)
      local r = { pcall(fn, ...) }
      local parts = {}
      for i = 2, #r do
        local v = r[i]
        parts[#parts + 1] = (issecretvalue and issecretvalue(v)) and "<secret>" or tostring(v)
      end
      check("target." .. label, (r[1] and "" or "ERR ") .. table.concat(parts, "/"))
    end
    show("UnitName", UnitName, "target")
    show("UnitGUID", UnitGUID, "target")
    show("UnitClass", UnitClass, "target")
    show("UnitRace", UnitRace, "target")
    show("UnitLevel", UnitLevel, "target")
    show("GetGuildInfo", GetGuildInfo, "target")
    show("UnitFactionGroup", UnitFactionGroup, "target")
    show("UnitIsEnemy", UnitIsEnemy, "player", "target")
    if C_NamePlate and C_NamePlate.GetNamePlateForUnit then
      show("nameplate", C_NamePlate.GetNamePlateForUnit, "target")
    end
  else
    check("target", "none (target an enemy player and probe again for more detail)")
  end
  for _, r in ipairs(results) do self:Log("probe", r) end
  self:Print("Probe done: ", #results, " checks logged. /reload to save.")
end
