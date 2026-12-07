-- Minimal World of Warcraft API stand-in for offline tests.
-- One Lua state = one simulated game client. The Python harness drives
-- time (_advance), events (_fire) and moves addon messages between clients.

-- WoW's string.lower/upper leave non-ASCII bytes alone (C locale). Python
-- may have set a Latin-1 locale for this process; force C like the game.
os.setlocale("C")

_STUB = {
  now = 0,
  timers = {},
  outbox = {},
  chat = {},
  events = {},
  sent = 0,
  throttled = 0,
  tokens = 10,
  disabled = {}, enabled = {},
  reloaded = false,
  cfg = {
    name = "Tester One", guid = "Player-1-00000001", faction = "Alliance", guild = "Test Guild",
    zone = "Hillsbrad Foothills", subzone = "Southshore",
    units = {}, byGuid = {}, roster = {}, addons = {}, installed = {}, locked = false, recap = nil,
  },
}
local S = _STUB
local BASE_TIME = 1795600000

------------------------------------------------------------------------
-- Frames
------------------------------------------------------------------------
local Obj = {}
local function newObj(kind, name)
  local o = setmetatable({ _kind = kind, _shown = true, _scripts = {}, _text = "", _name = name }, Obj)
  if name then _G[name] = o end
  return o
end
local M = {}
Obj.__index = function(t, k)
  local m = M[k]
  if m then return m end
  return function() return nil end
end
function M:CreateTexture() return newObj("Texture") end
function M:CreateFontString() return newObj("FontString") end
function M:CreateAnimationGroup() return newObj("AnimationGroup") end
function M:CreateAnimation() return newObj("Animation") end
function M:GetHeight() return 300 end
function M:GetWidth() return 300 end
function M:GetCenter() return 0, 0 end
function M:GetEffectiveScale() return 1 end
function M:Show() self._shown = true; local f = self._scripts.OnShow; if f then f(self) end end
function M:Hide()
  local was = self._shown
  self._shown = false
  local f = self._scripts.OnHide
  if f and was then f(self) end
end
function M:SetShown(v) if v then self:Show() else self:Hide() end end
function M:IsShown() return self._shown end
function M:IsVisible() return self._shown end
function M:SetScript(name, fn) self._scripts[name] = fn end
function M:GetScript(name) return self._scripts[name] end
function M:HookScript(name, fn)
  local old = self._scripts[name]
  self._scripts[name] = function(...) if old then old(...) end fn(...) end
end
function M:RegisterEvent(ev)
  S.events[ev] = S.events[ev] or {}
  table.insert(S.events[ev], self)
end
function M:UnregisterEvent() end
function M:SetText(t) self._text = t end
function M:GetText() return self._text end
function M:SetChecked(v) self._checked = v end
function M:GetChecked() return self._checked end
function M:HasFocus() return false end
function M:GetThumbTexture() return newObj("Texture") end
function M:Click() local f = self._scripts.OnClick; if f then f(self, "LeftButton") end end

function CreateFrame(kind, name) return newObj(kind or "Frame", name) end
UIParent = newObj("Frame", "UIParent")
Minimap = newObj("Frame", "Minimap")
GameTooltip = newObj("GameTooltip", "GameTooltip")
TargetFrame = newObj("Frame", "TargetFrame")
DEFAULT_CHAT_FRAME = { AddMessage = function(_, msg) table.insert(S.chat, msg) end }

function _fire(ev, ...)
  local list = S.events[ev]
  if not list then return 0 end
  for _, f in ipairs(list) do
    local h = f._scripts.OnEvent
    if h then h(f, ev, ...) end
  end
  return #list
end

------------------------------------------------------------------------
-- Time
------------------------------------------------------------------------
function GetTime() return S.now end
function GetServerTime() return BASE_TIME + math.floor(S.now) end
local realTime = os.time
function time(t) if t then return realTime(t) end return BASE_TIME + math.floor(S.now) end
date = os.date

C_Timer = {}
function C_Timer.After(delay, fn)
  table.insert(S.timers, { due = S.now + math.max(0, delay or 0), fn = fn })
end
function C_Timer.NewTicker(every, fn)
  local t = { cancelled = false }
  local function tick() if not t.cancelled then fn(); C_Timer.After(every, tick) end end
  C_Timer.After(every, tick)
  function t:Cancel() self.cancelled = true end
  return t
end

-- Advances the clock, running due timers in order. Errors are collected.
S.errors = {}
function _advance(dt)
  local target = S.now + dt
  while true do
    local nextI, nextDue
    for i, t in ipairs(S.timers) do
      if t.due <= target and (not nextDue or t.due < nextDue) then nextI, nextDue = i, t.due end
    end
    if not nextI then break end
    local t = table.remove(S.timers, nextI)
    if t.due > S.now then S.now = t.due end
    local ok, err = pcall(t.fn)
    if not ok then table.insert(S.errors, tostring(err)) end
  end
  -- addon message allowance regenerates 1/s up to 10
  S.tokens = math.min(10, S.tokens + (target - S.now))
  S.now = target
end

------------------------------------------------------------------------
-- Units, guild, chat
------------------------------------------------------------------------
local function U(unit) return S.cfg.units[unit] end
function UnitExists(unit) return unit == "player" or U(unit) ~= nil end
function UnitIsPlayer(unit) return unit == "player" or (U(unit) and U(unit).player ~= false) or false end
function UnitName(unit)
  if unit == "player" then return S.cfg.name end
  local u = U(unit)
  if u then return u.name, u.surname end
  return nil
end
function UnitGUID(unit)
  if unit == "player" then return S.cfg.guid end
  local u = U(unit)
  return u and u.guid
end
function UnitFactionGroup(unit)
  if unit == "player" then return S.cfg.faction end
  local u = U(unit)
  return u and u.faction
end
function UnitIsEnemy(_, unit) local u = U(unit) return u and u.faction ~= S.cfg.faction end
function UnitRace(unit) local u = U(unit) return u and u.race, u and u.race end
function UnitClass(unit) local u = U(unit) return u and u.class, u and u.classFile end
function UnitLevel(unit) local u = U(unit) return u and u.level or 60 end
function UnitIsUnit(a, b) return a == b end
function GetGuildInfo(unit)
  if unit == "player" then return S.cfg.guild end
  local u = U(unit)
  return u and u.guild
end
function IsInGuild() return S.cfg.guild ~= nil end
function GetNumGuildMembers() return #S.cfg.roster end
function GetGuildRosterInfo(i)
  local m = S.cfg.roster[i]
  if not m then return nil end
  return m.name, "Member", m.rank or 3, 60, "Warrior", "Zone", "", "", true, 0, "WARRIOR", 0, 0, false, false, 0, m.guid
end
function GetPlayerInfoByGUID(guid)
  local u = S.cfg.byGuid[guid]
  if not u then return nil end
  return u.class, u.classFile, u.race, u.race, 2, u.name .. (u.surname and (" " .. u.surname) or ""), ""
end
function IsInInstance() return S.cfg.instance or false, S.cfg.instanceType or "none" end
function IsInRaid() return false end
function InCombatLockdown() return false end
function GetZoneText() return S.cfg.zone end
function GetSubZoneText() return S.cfg.subzone end
function GetBuildInfo() return "1.60.1", "70938", "Nov 1 2026", 16001 end
function GetCursorPosition() return 0, 0 end
UNKNOWNOBJECT = "Unknown"

C_ChatInfo = {}
function C_ChatInfo.RegisterAddonMessagePrefix() return true end
function C_ChatInfo.InChatMessagingLockdown() return S.cfg.locked end
function C_ChatInfo.SendAddonMessage(prefix, msg, chan)
  assert(type(msg) == "string" and #msg <= 255, "addon message too long: " .. tostring(msg and #msg))
  assert(#prefix <= 16, "prefix too long")
  if S.cfg.instance then return 11 end
  if S.cfg.sendError then return S.cfg.sendError end
  if S.tokens < 1 then S.throttled = S.throttled + 1 return 3 end
  S.tokens = S.tokens - 1
  S.sent = S.sent + 1
  table.insert(S.outbox, { prefix = prefix, msg = msg, chan = chan })
  return 0
end

C_AddOns = {}
function C_AddOns.IsAddOnLoaded(name) return S.cfg.addons[name] == true end
function C_AddOns.GetAddOnMetadata(_, field) if field == "Version" then return S.cfg.version or "0.1.0" end end
function C_AddOns.DisableAddOn(name) S.disabled[name] = true end
function C_AddOns.GetAddOnEnableState(name) return S.disabled[name] and 0 or 2 end
function C_AddOns.EnableAddOn(name) S.disabled[name] = nil; S.enabled[name] = true end
function C_AddOns.DoesAddOnExist(name) return S.cfg.installed[name] == true end
C_UI = { Reload = function() S.reloaded = true end }
ReloadUI = C_UI.Reload

C_DeathRecap = { GetRecapEvents = function() return S.cfg.recap end }
C_NamePlate = { GetNamePlateForUnit = function(unit) return U(unit) and newObj("Frame") or nil end }
C_GuildInfo = { GuildRoster = function() end }

------------------------------------------------------------------------
-- Misc globals
------------------------------------------------------------------------
SOUNDKIT = { RAID_WARNING = 8959, READY_CHECK = 8960, TELL_MESSAGE = 3081, ALARM_CLOCK_WARNING_3 = 12889 }
function PlaySound() end
RAID_CLASS_COLORS = {}
LOCALIZED_CLASS_NAMES_MALE = { ROGUE = "Rogue", HUNTER = "Hunter", MAGE = "Mage", WARRIOR = "Warrior", PRIEST = "Priest" }
CLASS_ICON_TCOORDS = {}
UISpecialFrames = {}
StaticPopupDialogs = {}
function StaticPopup_Show() end
function GameTooltip_Hide() end
function hooksecurefunc() end
YES, NO = "Yes", "No"
SlashCmdList = {}
Enum = {}
tinsert, tremove = table.insert, table.remove
function wipe(t) for k in pairs(t) do t[k] = nil end return t end
function debugstack() return debug.traceback() end
function geterrorhandler() return function(e) table.insert(S.errors, tostring(e)) end end

------------------------------------------------------------------------
-- Loading the addon and saving SavedVariables
------------------------------------------------------------------------
NS_TABLE = {}
function _load(code, chunkname)
  local fn, err = loadstring(code, "@" .. chunkname)
  if not fn then error(err) end
  fn("NotShitHitlist", NS_TABLE)
end

local function ser(v, indent, out)
  local t = type(v)
  if t == "string" then out[#out + 1] = string.format("%q", v)
  elseif t == "number" or t == "boolean" then out[#out + 1] = tostring(v)
  elseif t == "table" then
    out[#out + 1] = "{\n"
    for k, val in pairs(v) do
      local kt, vt = type(k), type(val)
      if (kt == "string" or kt == "number") and (vt == "string" or vt == "number" or vt == "boolean" or vt == "table") then
        out[#out + 1] = indent .. "  ["
        ser(k, "", out)
        out[#out + 1] = "] = "
        ser(val, indent .. "  ", out)
        out[#out + 1] = ",\n"
      end
    end
    out[#out + 1] = indent .. "}"
  else out[#out + 1] = "nil" end
end

function _dumpSV(...)
  local out = {}
  for i = 1, select("#", ...) do
    local name = select(i, ...)
    out[#out + 1] = name .. " = "
    ser(_G[name], "", out)
    out[#out + 1] = "\n"
  end
  return table.concat(out)
end
