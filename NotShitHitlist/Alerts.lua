-- Not Shit Hitlist - Alerts.lua
-- Everything you see or hear: the "enemy nearby" banner, popup toasts for
-- guild events (kills, KOS sightings, ganks), the tooltip line, the skull
-- over listed players' nameplates and the KOS tag on the target frame.
-- Nothing here posts to chat.

local _, NS = ...
local Alerts = NS:NewModule("Alerts")
local Read = NS.Read

local SKULL = "Interface\\TargetingFrame\\UI-TargetingFrame-Skull"
local WHITE = "Interface\\Buttons\\WHITE8X8"
local lastAlert = {}

Alerts.SOUNDS = {
  { key = "RAID_WARNING", label = "Raid warning" },
  { key = "READY_CHECK", label = "Ready check" },
  { key = "ALARM_CLOCK_WARNING_3", label = "Alarm clock" },
  { key = "PVP_THROUGH_QUEUE", label = "PvP queue pop" },
}

local function s() return NS.db.settings end
local function alertsOn() return s().alertsOn end

function Alerts:PlaySound(kind)
  if not s().sound then return end
  local name = (kind == "kos") and s().kosSound or (kind == "kill" and "READY_CHECK") or "TELL_MESSAGE"
  local kit = SOUNDKIT and (SOUNDKIT[name] or SOUNDKIT.RAID_WARNING)
  if kit then pcall(PlaySound, kit, "Master") end
end

local function guildMuted(gname)
  local gk = NS.DB.GuildKey(gname)
  return gk and NS.DB:IsMuted("guilds", gk)
end

------------------------------------------------------------------------
-- Banner (enemy nearby)
------------------------------------------------------------------------
local function fader(f, hold, fade)
  local anim = f:CreateAnimationGroup()
  local a1 = anim:CreateAnimation("Alpha")
  a1:SetFromAlpha(1); a1:SetToAlpha(1); a1:SetDuration(hold); a1:SetOrder(1)
  local a2 = anim:CreateAnimation("Alpha")
  a2:SetFromAlpha(1); a2:SetToAlpha(0); a2:SetDuration(fade); a2:SetOrder(2)
  anim:SetScript("OnFinished", function() f:Hide() end)
  f.anim = anim
end

function Alerts:CreateBanner()
  local f = CreateFrame("Frame", "NotShitHitlistBanner", UIParent)
  f:SetSize(700, 64)
  f:SetPoint("TOP", UIParent, "TOP", 0, -150)
  f:SetFrameStrata("HIGH")
  f:Hide()
  local glow = f:CreateTexture(nil, "BACKGROUND")
  glow:SetPoint("TOPLEFT", 60, -6)
  glow:SetPoint("BOTTOMRIGHT", -60, 6)
  glow:SetColorTexture(0.25, 0.01, 0.01, 0.6)
  f.glow = glow
  local skull = f:CreateTexture(nil, "ARTWORK")
  skull:SetSize(28, 28)
  skull:SetPoint("LEFT", glow, "LEFT", 10, 0)
  skull:SetTexture(SKULL)
  f.title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
  f.title:SetPoint("TOP", glow, "TOP", 0, -8)
  f.sub = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  f.sub:SetPoint("TOP", f.title, "BOTTOM", 0, -4)
  fader(f, 3.5, 1.2)
  self.banner = f
end

local SOURCE = { nameplate = "nearby", target = "targeted", mouseover = "spotted", focus = "focused" }

function Alerts:ShowBanner(info, e, g, source)
  if not self.banner then self:CreateBanner() end
  local f = self.banner
  local label
  if e and e.kos then
    label = "|cffff2020KILL ON SIGHT|r"
  elseif g or (e and e.guildKOS) then
    label = "|cffff2020KOS GUILD|r"
  else
    label = "|cffffd100ON THE HITLIST|r"
  end
  f.title:SetText(label .. "  " .. NS.ClassName(info))
  local parts = {}
  local guild = info.guild or (e and e.guild)
  if guild then parts[#parts + 1] = "<" .. guild .. ">" end
  parts[#parts + 1] = NS.RaceClass(e or info)
  if e then
    parts[#parts + 1] = e.ganks .. " ganks" .. (e.verified > 0 and (" (" .. e.verified .. " verified)") or "")
    if e.kills > 0 then parts[#parts + 1] = e.kills .. " kills" end
    parts[#parts + 1] = e.reporters .. (e.reporters == 1 and " guildmate" or " guildmates")
  end
  parts[#parts + 1] = SOURCE[source] or "seen"
  f.sub:SetText(table.concat(parts, "  -  "))
  f.anim:Stop()
  f:SetAlpha(1)
  f:Show()
  f.anim:Play()
end

-- Called by Detect when a listed player or KOS-guild member is seen.
function Alerts:OnSpotted(info, e, g, source, unit)
  local kosLike = (e and e.anyKOS) or g ~= nil
  -- Sightings of KOS players are shared with the guild (mutes are local only).
  if kosLike then
    local why = (e and e.kos) and "kos" or "guild"
    NS.Sync:ShareSpot(info, NS.Detect:GetLocation(), why)
  end
  local muted = (e and e.muted) or guildMuted(info.guild or (e and e.guild))
  if source == "nameplate" then self:AttachSkull(unit, info, e, g, muted) end
  if source == "target" then self:UpdateTargetTag() end
  if not alertsOn() or not s().alertNearby or muted then return end
  if s().kosOnly and not kosLike then return end
  local key = info.key
  local now = GetTime()
  if lastAlert[key] and now - lastAlert[key] < (s().alertCooldown or 60) then return end
  lastAlert[key] = now
  self:ShowBanner(info, e, g, source)
  self:PlaySound(kosLike and "kos" or "listed")
  NS:Log("alert", "banner ", key, " (", source, ")")
end

------------------------------------------------------------------------
-- Toasts (guild popups)
------------------------------------------------------------------------
local toasts = {}
local TOAST_W, TOAST_H, MAX_TOASTS = 460, 46, 4

local function layoutToasts()
  local y = -222
  for _, t in ipairs(toasts) do
    t:ClearAllPoints()
    t:SetPoint("TOP", UIParent, "TOP", 0, y)
    y = y - TOAST_H - 6
  end
end

local function newToast()
  local f = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
  f:SetSize(TOAST_W, TOAST_H)
  f:SetFrameStrata("HIGH")
  f:SetBackdrop({ bgFile = WHITE, edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 12,
    insets = { left = 3, right = 3, top = 3, bottom = 3 } })
  f.icon = f:CreateTexture(nil, "ARTWORK")
  f.icon:SetSize(26, 26)
  f.icon:SetPoint("LEFT", 10, 0)
  f.icon:SetTexture(SKULL)
  f.title = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  f.title:SetPoint("TOPLEFT", f.icon, "TOPRIGHT", 8, 2)
  f.title:SetPoint("RIGHT", -10, 0)
  f.title:SetJustifyH("LEFT")
  f.text = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  f.text:SetPoint("TOPLEFT", f.title, "BOTTOMLEFT", 0, -3)
  f.text:SetPoint("RIGHT", -10, 0)
  f.text:SetJustifyH("LEFT")
  f.text:SetWordWrap(false)
  f:EnableMouse(true)
  f:SetScript("OnMouseUp", function(self) self:Hide() end) -- click to dismiss
  fader(f, 6, 1.5)
  f:SetScript("OnHide", function(self)
    for i, t in ipairs(toasts) do if t == self then table.remove(toasts, i) break end end
    self.free = true
    layoutToasts()
  end)
  return f
end

local pool = {}
function Alerts:Toast(title, text, color)
  local f
  for _, t in ipairs(pool) do if t.free then f = t break end end
  if not f then f = newToast(); pool[#pool + 1] = f end
  f.free = false
  color = color or { 0.55, 0.06, 0.06 }
  f:SetBackdropColor(color[1] * 0.35, color[2] * 0.35, color[3] * 0.35, 0.92)
  f:SetBackdropBorderColor(color[1], color[2], color[3], 1)
  f.title:SetText(title)
  f.text:SetText(text or "")
  table.insert(toasts, 1, f)
  while #toasts > MAX_TOASTS do toasts[#toasts]:Hide() end
  layoutToasts()
  f.anim:Stop()
  f:SetAlpha(1)
  f:Show()
  f.anim:Play()
  NS:Log("alert", "toast: ", title, " | ", text)
end

local function who(data)
  return NS.Colored(NS.FullName(data), NS.ClassHex(data.classFile)) .. (data.guild and (" <" .. data.guild .. ">") or "")
end

local function nameOf(sender)
  return (tostring(sender):gsub("%-.*$", ""))
end

-- killer: name of the guildmate; mine: it was my own kill.
function Alerts:ShowKill(data, killer, mine)
  if not (alertsOn() and s().alertKills) then return end
  if NS.DB:IsMuted("targets", data.key) or guildMuted(data.guild) then return end
  local score = (data.kills and data.ganks) and ("   Guild: " .. data.kills .. " kills, " .. data.ganks .. " ganks") or ""
  local title = mine and "|cffffd100YOU KILLED|r " .. who(data) or ("|cffffd100" .. nameOf(killer) .. " killed|r " .. who(data))
  self:Toast(title, (data.zone or "") .. score, { 0.9, 0.7, 0.15 })
  self:PlaySound("kill")
end

function Alerts:OnGuildEvent(kind, data, sender)
  if not alertsOn() then return end
  local DB = NS.DB
  if DB:IsMuted("allGuild") or DB:IsMuted("authors", DB.AuthorKey(sender)) then return end
  if DB:IsMuted("targets", data.key) or guildMuted(data.guild) then return end
  if kind == "k" then
    self:ShowKill(data, sender, false)
  elseif kind == "s" and s().alertSpotted then
    local label = data.why == "guild" and "|cffff2020KOS GUILD SPOTTED|r " or "|cffff2020KOS SPOTTED|r "
    self:Toast(label .. who(data), NS.Location(data.zone, data.subzone, data.x, data.y) .. "  -  seen by " .. nameOf(sender),
      { 0.8, 0.1, 0.1 })
    self:PlaySound("kos")
  elseif kind == "g" and s().alertGanks then
    self:Toast("|cffb48cff" .. nameOf(sender) .. " was ganked by|r " .. who(data),
      NS.Location(data.zone, data.subzone, data.x, data.y), { 0.6, 0.4, 0.9 })
  end
end

------------------------------------------------------------------------
-- Nameplate skull (only you see it; real raid markers are protected)
------------------------------------------------------------------------
local skulls = {}  -- unit token -> frame
local skullPool = {}

function Alerts:AttachSkull(unit, info, e, g, muted)
  self:OnNameplateRemoved(unit)
  if not (alertsOn() and s().nameplateSkull) or muted then return end
  if not (C_NamePlate and C_NamePlate.GetNamePlateForUnit) then return end
  local ok, err = pcall(function()
    local plate = C_NamePlate.GetNamePlateForUnit(unit)
    if not plate then return end
    local f = table.remove(skullPool) or CreateFrame("Frame", nil, UIParent)
    f:SetParent(plate)
    f:SetSize(24, 24)
    f:ClearAllPoints()
    f:SetPoint("BOTTOM", plate, "TOP", 0, 2)
    f:SetFrameStrata("HIGH")
    if not f.tex then
      f.tex = f:CreateTexture(nil, "OVERLAY")
      f.tex:SetAllPoints()
      f.tex:SetTexture(SKULL)
    end
    local kos = (e and e.anyKOS) or g
    f.tex:SetVertexColor(1, kos and 0.25 or 0.85, kos and 0.25 or 0.3)
    f:Show()
    skulls[unit] = f
  end)
  if not ok and not self.skullErrorLogged then
    self.skullErrorLogged = true
    NS:Log("WARN", "nameplate skull failed: ", err)
  end
end

function Alerts:OnNameplateRemoved(unit)
  local f = skulls[unit]
  if not f then return end
  skulls[unit] = nil
  f:Hide()
  pcall(f.SetParent, f, UIParent)
  skullPool[#skullPool + 1] = f
end

function Alerts:RefreshSkulls()
  for unit in pairs(skulls) do self:OnNameplateRemoved(unit) end
  for i = 1, 40 do
    local unit = "nameplate" .. i
    if Read(UnitExists, unit) then
      local info = NS.Detect:ReadUnit(unit)
      if info then
        local e, g = NS.DB:Lookup(info)
        if e or g then self:AttachSkull(unit, info, e, g, (e and e.muted) or guildMuted(info.guild)) end
      end
    end
  end
end

------------------------------------------------------------------------
-- Target frame tag
------------------------------------------------------------------------
function Alerts:UpdateTargetTag()
  if not self.tag then
    if not TargetFrame then return end
    local ok = pcall(function()
      local f = CreateFrame("Frame", nil, TargetFrame)
      f:SetSize(160, 18)
      f:SetPoint("BOTTOM", TargetFrame, "TOP", 0, -6)
      f:SetFrameStrata("HIGH")
      f.text = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
      f.text:SetPoint("CENTER")
      self.tag = f
    end)
    if not ok or not self.tag then return end
  end
  local text
  if alertsOn() and s().targetTag then
    local info = NS.Detect:ReadUnit("target")
    if info then
      local e, g = NS.DB:Lookup(info)
      if not ((e and e.muted) or guildMuted(info.guild)) then
        if e and e.kos then text = "|cffff2020KILL ON SIGHT|r"
        elseif g or (e and e.guildKOS) then text = "|cffff2020KOS GUILD|r"
        elseif e then text = "|cffffd100ON THE HITLIST|r" end
      end
    end
  end
  self.tag.text:SetText(text or "")
  self.tag:SetShown(text ~= nil)
end

------------------------------------------------------------------------
-- Tooltip line
------------------------------------------------------------------------
local function onTooltip(tooltip)
  if tooltip ~= GameTooltip or NS:IsPaused() then return end
  if not (alertsOn() and s().tooltip) then return end
  local _, unit = Read(tooltip.GetUnit, tooltip)
  if type(unit) ~= "string" then return end
  local info = NS.Detect:ReadUnit(unit)
  if not info then return end
  local e, g = NS.DB:Lookup(info)
  if not (e or g) then return end
  local parts = {}
  if e and e.kos then parts[#parts + 1] = "|cffff2020KOS|r" end
  if g or (e and e.guildKOS) then parts[#parts + 1] = "|cffff2020KOS guild|r" end
  if e then
    parts[#parts + 1] = e.ganks .. " ganks" .. (e.verified > 0 and (" (" .. e.verified .. " verified)") or "")
      .. " by " .. e.reporters .. (e.reporters == 1 and " guildmate" or " guildmates")
    if e.kills > 0 then parts[#parts + 1] = e.kills .. " kills" end
  end
  pcall(tooltip.AddLine, tooltip, "|cffc41e3aHitlist:|r " .. table.concat(parts, ", "), 1, 1, 1, true)
  local reason
  if e then for _, r in ipairs(e.reports) do if r.reason and r.reason ~= "" then reason = r.reason break end end end
  if not reason and g and g.reasons[1] then reason = g.reasons[1].text end
  if reason then pcall(tooltip.AddLine, tooltip, "|cffd8c8a8" .. reason .. "|r", 1, 1, 1, true) end
end

------------------------------------------------------------------------
-- Previews (/nsh test ...): local only, nothing is sent.
------------------------------------------------------------------------
local FAKE = { key = "shadowblade-testmark", name = "Shadowblade", surname = "Testmark", classFile = "ROGUE",
  race = "Human", guild = "No Mercy (test)", zone = "Hillsbrad Foothills", subzone = "Southshore", x = 50.4, y = 57.2,
  kills = 3, ganks = 7 }

function Alerts:Test(what)
  if what == "banner" or what == "" then
    self:ShowBanner(FAKE, { kos = true, anyKOS = true, ganks = 7, verified = 4, kills = 3, reporters = 3, race = "Human",
      classFile = "ROGUE" }, nil, "nameplate")
    self:PlaySound("kos")
  elseif what == "kill" then
    self:Toast("|cffffd100Testbuddy killed|r " .. who(FAKE), FAKE.zone .. "   Guild: 4 kills, 7 ganks", { 0.9, 0.7, 0.15 })
    self:PlaySound("kill")
  elseif what == "spot" then
    self:Toast("|cffff2020KOS SPOTTED|r " .. who(FAKE), NS.Location(FAKE.zone, FAKE.subzone, FAKE.x, FAKE.y) .. "  -  seen by Testbuddy",
      { 0.8, 0.1, 0.1 })
    self:PlaySound("kos")
  elseif what == "gank" then
    self:Toast("|cffb48cffTestbuddy was ganked by|r " .. who(FAKE), NS.Location(FAKE.zone, FAKE.subzone, FAKE.x, FAKE.y),
      { 0.6, 0.4, 0.9 })
  elseif what == "death" then
    NS.UI:ShowDeathPrompt({
      { info = FAKE, verified = true, note = "killing blow", test = true },
      { info = { name = "Brightfang", surname = "Testmark", classFile = "HUNTER", key = "brightfang-testmark" },
        verified = true, note = "helped kill you", test = true },
    }, "Killed by " .. NS.ClassName(FAKE) .. " (test)")
  elseif what == "guard" then
    NS.UI:ShowHitlistGuard()
  else
    NS:Print("Try: /nsh test banner | kill | spot | gank | death | guard")
    return
  end
  NS:Log("test", "preview ", what)
end

function Alerts:OnLogin()
  if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall and Enum and Enum.TooltipDataType then
    TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Unit, function(tooltip)
      NS.Safe("tooltip", onTooltip, tooltip)
    end)
  else
    NS:Log("WARN", "tooltip hook unavailable on this client")
  end
end
