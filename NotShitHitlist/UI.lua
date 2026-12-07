-- Not Shit Hitlist - UI.lua
-- Main window (List / Leaderboard / Settings), detail pane, "Killed by..."
-- popup, add-by-name dialog, Hitlist guard window, import and report
-- windows, minimap button and right-click menus.
-- Frames are created the first time they're shown.

local _, NS = ...
local UI = NS:NewModule("UI")

local WHITE = "Interface\\Buttons\\WHITE8X8"
local SKULL = "Interface\\TargetingFrame\\UI-TargetingFrame-Skull"
local SKULL_ICON = "|T" .. SKULL .. ":12:12|t"
local CHECK = "|TInterface\\RaidFrame\\ReadyCheck-Ready:12:12|t"
local ROW_H = 20
local BG = { 0.06, 0.045, 0.035, 0.97 }
local PANEL = { 0.10, 0.075, 0.055, 0.92 }
local IRON = { 0.42, 0.38, 0.34, 1 }
local CRIMSON = { 0.55, 0.06, 0.06, 1 }

local function S() return NS.db.settings end

------------------------------------------------------------------------
-- Widgets
------------------------------------------------------------------------
local function Panel(parent)
  local f = CreateFrame("Frame", nil, parent, "BackdropTemplate")
  f:SetBackdrop({ bgFile = WHITE, edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 12,
    insets = { left = 3, right = 3, top = 3, bottom = 3 } })
  f:SetBackdropColor(unpack(PANEL))
  f:SetBackdropBorderColor(unpack(IRON))
  return f
end

local function Window(name, w, h, title)
  local f = CreateFrame("Frame", name, UIParent, "BackdropTemplate")
  f:SetSize(w, h)
  f:SetPoint("CENTER")
  f:SetFrameStrata("DIALOG")
  f:SetBackdrop({ bgFile = WHITE, edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border", edgeSize = 32,
    insets = { left = 10, right = 10, top = 10, bottom = 10 } })
  f:SetBackdropColor(unpack(BG))
  f:EnableMouse(true)
  f:SetMovable(true)
  f:SetClampedToScreen(true)
  f:RegisterForDrag("LeftButton")
  f:SetScript("OnDragStart", f.StartMoving)
  f:SetScript("OnDragStop", f.StopMovingOrSizing)
  f:Hide()
  if title then
    f.title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    f.title:SetPoint("TOP", 0, -18)
    f.title:SetText(title)
  end
  local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
  close:SetPoint("TOPRIGHT", -6, -6)
  if name then tinsert(UISpecialFrames, name) end
  return f
end

local function Label(parent, text, font)
  local fs = parent:CreateFontString(nil, "OVERLAY", font or "GameFontNormalSmall")
  fs:SetText(text or "")
  fs:SetJustifyH("LEFT")
  return fs
end

local function Tip(frame, text)
  frame:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:SetText(text, 1, 1, 1, 1, true)
    GameTooltip:Show()
  end)
  frame:SetScript("OnLeave", GameTooltip_Hide)
end

local function Button(parent, text, width, onClick, tooltip)
  local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
  b:SetSize(width or 110, 22)
  b:SetText(text)
  if onClick then b:SetScript("OnClick", function(...) NS.Safe("button " .. text, onClick, ...) end) end
  if tooltip then Tip(b, tooltip) end
  return b
end

local function Check(parent, text, onClick, tooltip)
  local cb = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
  cb:SetSize(24, 24)
  cb.label = Label(cb, text, "GameFontHighlight")
  cb.label:SetPoint("LEFT", cb, "RIGHT", 2, 1)
  if onClick then
    cb:SetScript("OnClick", function(self) NS.Safe("check " .. text, onClick, self:GetChecked() and true or false) end)
  end
  if tooltip then Tip(cb, tooltip) end
  return cb
end

local function InputBox(parent, width, maxLetters)
  local eb = CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
  eb:SetSize(width, 20)
  eb:SetAutoFocus(false)
  if maxLetters then eb:SetMaxLetters(maxLetters) end
  eb:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
  return eb
end

-- Multi-line, scrollable edit box (copy / paste windows).
local function TextArea(parent)
  local sf = CreateFrame("ScrollFrame", nil, parent, "UIPanelScrollFrameTemplate")
  local eb = CreateFrame("EditBox", nil, sf)
  eb:SetMultiLine(true)
  eb:SetAutoFocus(false)
  eb:SetFontObject("ChatFontNormal")
  eb:SetWidth(400)
  eb:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
  sf:SetScrollChild(eb)
  sf:SetScript("OnSizeChanged", function(self, w) eb:SetWidth(math.max(50, (w or 400) - 4)) end)
  sf.edit = eb
  return sf
end

local function SetClassIcon(tex, classFile)
  local coords = classFile and CLASS_ICON_TCOORDS and CLASS_ICON_TCOORDS[classFile]
  if coords then
    tex:SetTexture("Interface\\GLUES\\CHARACTERCREATE\\UI-CHARACTERCREATE-CLASSES")
    tex:SetTexCoord(unpack(coords))
  else
    tex:SetTexture(SKULL)
    tex:SetTexCoord(0, 1, 0, 1)
  end
end

-- Scrolling list with sortable headers.
-- columns = { { key, label, w, justify, noSort } }
-- opts = { fill(row, item), onClick(item, button), isSelected(item), onSort(key), icon }
local function CreateList(parent, columns, opts)
  local list = Panel(parent)
  list.rows, list.data, list.offset, list.visible = {}, {}, 0, 0
  local header = CreateFrame("Frame", nil, list)
  header:SetPoint("TOPLEFT", 6, -6)
  header:SetPoint("TOPRIGHT", -22, -6)
  header:SetHeight(20)
  local hbg = header:CreateTexture(nil, "BACKGROUND")
  hbg:SetAllPoints()
  hbg:SetColorTexture(CRIMSON[1] * 0.5, CRIMSON[2], CRIMSON[3], 0.6)
  list.headers = {}
  local x = 0
  for _, col in ipairs(columns) do
    local h = CreateFrame("Button", nil, header)
    h:SetPoint("LEFT", x, 0)
    h:SetSize(col.w, 20)
    h.text = Label(h, col.label)
    h.text:SetPoint("LEFT", 4, 0)
    h.text:SetPoint("RIGHT", -2, 0)
    h.text:SetJustifyH(col.justify or "LEFT")
    local hl = h:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    hl:SetColorTexture(1, 1, 1, 0.08)
    if opts.onSort and not col.noSort then h:SetScript("OnClick", function() opts.onSort(col.key) end) end
    h.col = col
    list.headers[col.key] = h
    x = x + col.w
  end
  local body = CreateFrame("Frame", nil, list)
  body:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 0, -2)
  body:SetPoint("BOTTOMRIGHT", list, "BOTTOMRIGHT", -22, 6)
  body:EnableMouseWheel(true)
  local slider = CreateFrame("Slider", nil, list)
  slider:SetOrientation("VERTICAL")
  slider:SetPoint("TOPRIGHT", -6, -28)
  slider:SetPoint("BOTTOMRIGHT", -6, 8)
  slider:SetWidth(12)
  local track = slider:CreateTexture(nil, "BACKGROUND")
  track:SetAllPoints()
  track:SetColorTexture(0, 0, 0, 0.5)
  slider:SetThumbTexture("Interface\\Buttons\\UI-ScrollBar-Knob")
  slider:SetMinMaxValues(0, 0)
  slider:SetValueStep(1)
  slider:SetObeyStepOnDrag(true)
  slider:SetValue(0)
  local empty = Label(body, "", "GameFontDisable")
  empty:SetPoint("CENTER")
  empty:SetJustifyH("CENTER")

  function list:SetOffset(v)
    local maxOff = math.max(0, #self.data - self.visible)
    v = math.max(0, math.min(maxOff, math.floor(v + 0.5)))
    if v ~= self.offset then self.offset = v; self:Update() end
  end
  slider:SetScript("OnValueChanged", function(_, v) if not list.updating then list:SetOffset(v) end end)
  body:SetScript("OnMouseWheel", function(_, delta) list:SetOffset(list.offset - delta * 3) end)

  local function makeRow(i)
    local row = CreateFrame("Button", nil, body)
    row:SetHeight(ROW_H)
    row:SetPoint("TOPLEFT", 0, -(i - 1) * ROW_H)
    row:SetPoint("RIGHT", body, "RIGHT", 0, 0)
    row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    local stripe = row:CreateTexture(nil, "BACKGROUND")
    stripe:SetAllPoints()
    stripe:SetColorTexture(1, 1, 1, (i % 2 == 0) and 0.03 or 0)
    row.sel = row:CreateTexture(nil, "BORDER")
    row.sel:SetAllPoints()
    row.sel:SetColorTexture(CRIMSON[1], CRIMSON[2], CRIMSON[3], 0.45)
    row.sel:Hide()
    local hl = row:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    hl:SetColorTexture(1, 0.82, 0, 0.10)
    row.cells = {}
    local cx = 0
    for c, col in ipairs(columns) do
      local fs = Label(row, "", "GameFontHighlightSmall")
      local inset = (c == 1 and opts.icon) and 22 or 4
      fs:SetPoint("LEFT", cx + inset, 0)
      fs:SetWidth(col.w - inset - 4)
      fs:SetJustifyH(col.justify or "LEFT")
      fs:SetWordWrap(false)
      row.cells[c] = fs
      cx = cx + col.w
    end
    if opts.icon then
      row.icon = row:CreateTexture(nil, "ARTWORK")
      row.icon:SetSize(16, 16)
      row.icon:SetPoint("LEFT", 3, 0)
    end
    row:SetScript("OnClick", function(self, button)
      if self.item and opts.onClick then NS.Safe("row click", opts.onClick, self.item, button, self) end
    end)
    return row
  end

  function list:Layout()
    local n = math.max(1, math.floor((body:GetHeight() or 0) / ROW_H))
    for i = 1, n do if not self.rows[i] then self.rows[i] = makeRow(i) end end
    self.visible = n
    self:Update()
  end
  body:SetScript("OnSizeChanged", function() list:Layout() end)

  function list:SetData(data, emptyMessage)
    self.data = data or {}
    self.emptyMessage = emptyMessage
    if self.visible == 0 and (body:GetHeight() or 0) > 0 then self:Layout() return end
    self:SetOffset(self.offset)
    self:Update()
  end

  function list:Update()
    local maxOff = math.max(0, #self.data - self.visible)
    if self.offset > maxOff then self.offset = maxOff end
    self.updating = true
    slider:SetMinMaxValues(0, maxOff)
    slider:SetValue(self.offset)
    self.updating = false
    slider:SetShown(maxOff > 0)
    for i, row in ipairs(self.rows) do
      local item = (i <= self.visible) and self.data[self.offset + i] or nil
      row.item = item
      if item then
        opts.fill(row, item)
        row.sel:SetShown(opts.isSelected and opts.isSelected(item) or false)
        row:Show()
      else
        row:Hide()
      end
    end
    empty:SetText(#self.data == 0 and (self.emptyMessage or "") or "")
  end

  function list:SetSortIndicator(key, desc)
    for k, h in pairs(self.headers) do
      h.text:SetText(h.col.label .. ((k == key) and (desc and " v" or " ^") or ""))
    end
  end
  return list
end

------------------------------------------------------------------------
-- Confirmation dialog
------------------------------------------------------------------------
StaticPopupDialogs["NOTSHITHITLIST_CONFIRM"] = {
  text = "%s", button1 = YES, button2 = NO,
  OnAccept = function(_, data) if type(data) == "function" then NS.Safe("confirm", data) end end,
  timeout = 0, whileDead = true, hideOnEscape = true, preferredIndex = 3,
}
function UI:Confirm(text, onYes) StaticPopup_Show("NOTSHITHITLIST_CONFIRM", text, nil, onYes) end

------------------------------------------------------------------------
-- Context menus (modern Menu API; silently skipped if missing)
------------------------------------------------------------------------
local function ContextMenu(owner, build)
  if not (MenuUtil and MenuUtil.CreateContextMenu) then
    NS:Log("WARN", "MenuUtil.CreateContextMenu missing; right-click menus unavailable")
    return false
  end
  local ok, err = pcall(MenuUtil.CreateContextMenu, owner, function(_, root)
    NS.Safe("menu", build, root)
  end)
  if not ok then NS:Log("WARN", "context menu failed: ", err) end
  return ok
end

------------------------------------------------------------------------
-- Main window
------------------------------------------------------------------------
UI.tab = "list"
UI.filter = "all"
UI.search = ""

local function sortState()
  NS.db.window.sortKey = NS.db.window.sortKey or "lastSeen"
  if NS.db.window.sortDesc == nil then NS.db.window.sortDesc = true end
  return NS.db.window.sortKey, NS.db.window.sortDesc
end

function UI:Build()
  if self.main then return end
  local f = Window("NotShitHitlistFrame", 940, 580, nil)
  self.main = f
  local logo = f:CreateTexture(nil, "ARTWORK")
  logo:SetSize(22, 22)
  logo:SetPoint("TOPLEFT", 20, -16)
  logo:SetTexture(SKULL)
  local title = Label(f, NS.TITLE, "GameFontNormalLarge")
  title:SetPoint("LEFT", logo, "RIGHT", 6, 0)
  f.status = Label(f, "", "GameFontDisableSmall")
  f.status:SetPoint("LEFT", title, "RIGHT", 12, -1)

  -- tabs
  f.tabs = {}
  local tx = -40
  for _, t in ipairs({ { "settings", "Settings" }, { "leaderboard", "Leaderboard" }, { "list", "Hitlist" } }) do
    local b = Button(f, t[2], 100, function() UI:Show(t[1]) end)
    b:SetPoint("TOPRIGHT", tx, -16)
    tx = tx - 104
    f.tabs[t[1]] = b
  end

  f.pages = {}
  local function page()
    local p = CreateFrame("Frame", nil, f)
    p:SetPoint("TOPLEFT", 16, -48)
    p:SetPoint("BOTTOMRIGHT", -16, 16)
    p:Hide()
    return p
  end
  f.pages.list = page()
  f.pages.leaderboard = page()
  f.pages.settings = page()
  self:BuildListPage(f.pages.list)
  self:BuildLeaderboardPage(f.pages.leaderboard)
  self:BuildSettingsPage(f.pages.settings)
  f:SetScript("OnShow", function() UI:Refresh() end)
end

function UI:Show(tab)
  self:Build()
  if tab then self.tab = tab end
  for name, p in pairs(self.main.pages) do p:SetShown(name == self.tab) end
  for name, b in pairs(self.main.tabs) do
    if name == self.tab then b:LockHighlight() else b:UnlockHighlight() end
  end
  self.main:Show()
  self:Refresh()
end

function UI:Toggle()
  if self.main and self.main:IsShown() then self.main:Hide() else self:Show() end
end

function UI:Refresh()
  if not (self.main and self.main:IsShown()) then return end
  local idx = NS.DB:Index()
  local guild = NS.DB:GuildName() or "no guild"
  local status = string.format("<%s>  %d enemies, %d KOS guilds  -  %d guildmates online with NSH",
    guild, #idx.list, #idx.guildList, NS.Sync:PeersOnline(600))
  if not S().alertsOn then status = status .. "   |cffff5555ALERTS OFF|r" end
  if NS.paused then status = status .. "   |cffff9933PAUSED|r" end
  self.main.status:SetText(status)
  if self.tab == "list" then self:RefreshList()
  elseif self.tab == "leaderboard" then self:RefreshLeaderboard()
  elseif self.tab == "settings" then self:RefreshSettings() end
end

------------------------------------------------------------------------
-- List page
------------------------------------------------------------------------
local PLAYER_COLUMNS = {
  { key = "name", label = "Name", w = 170 },
  { key = "guild", label = "Guild", w = 130 },
  { key = "ganks", label = "Ganks", w = 62, justify = "CENTER" },
  { key = "kills", label = "Kills", w = 50, justify = "CENTER" },
  { key = "reporters", label = "Mates", w = 50, justify = "CENTER" },
  { key = "lastSeen", label = "Last seen", w = 170 },
}
local GUILD_COLUMNS = {
  { key = "name", label = "KOS guild", w = 200 },
  { key = "by", label = "Marked by", w = 200 },
  { key = "reason", label = "Reason", w = 232, noSort = true },
}

function UI:BuildListPage(p)
  -- top bar
  local search = InputBox(p, 160, 40)
  search:SetPoint("TOPLEFT", 6, -4)
  search:SetScript("OnTextChanged", function(self) UI.search = (self:GetText() or ""):lower(); UI:RefreshList() end)
  local hint = Label(search, "Search", "GameFontDisableSmall")
  hint:SetPoint("LEFT", 4, 0)
  search:HookScript("OnTextChanged", function(self) hint:SetShown((self:GetText() or "") == "") end)
  p.filters = {}
  local fx = 180
  for _, flt in ipairs({ { "all", "All" }, { "kos", "KOS" }, { "guilds", "KOS Guilds" }, { "mine", "Mine" } }) do
    local b = Button(p, flt[2], flt[1] == "guilds" and 86 or 56, function() UI.filter = flt[1]; UI.selected = nil; UI:RefreshList() end)
    b:SetPoint("TOPLEFT", fx, -3)
    fx = fx + (flt[1] == "guilds" and 90 or 60)
    p.filters[flt[1]] = b
  end
  p.addTarget = Button(p, "Add target", 90, function() NS.Detect:AddTarget() end, "Add the enemy player you're targeting.")
  p.addTarget:SetPoint("TOPRIGHT", -112, -3)
  p.addName = Button(p, "Add by name", 100, function() UI:ShowAddByName() end, "Add someone by first name and surname.")
  p.addName:SetPoint("TOPRIGHT", -6, -3)

  local function fillPlayer(row, e)
    SetClassIcon(row.icon, e.classFile)
    local mark = e.anyKOS and (SKULL_ICON .. " ") or ""
    local name = NS.ClassName(e)
    if e.muted then name = "|cff808080" .. NS.FullName(e) .. " (muted)|r" end
    row.cells[1]:SetText(mark .. name)
    row.cells[2]:SetText((e.guildKOS and "|cffff4040" or "|cffd8c8a8") .. (e.guild or "") .. "|r")
    row.cells[3]:SetText(e.ganks .. (e.verified > 0 and (" |cff40ff40(" .. e.verified .. ")|r") or ""))
    row.cells[4]:SetText(e.kills > 0 and ("|cffffd100" .. e.kills .. "|r") or "0")
    row.cells[5]:SetText(e.reporters)
    row.cells[6]:SetText(e.lastSeen > 0 and ((e.zone or "?") .. "  |cff9d9d9d" .. NS.Ago(NS.Now() - e.lastSeen) .. "|r") or "")
  end
  local function fillGuild(row, g)
    row.cells[1]:SetText((g.muted and "|cff808080" or "|cffff4040") .. g.name .. (g.muted and " (muted)" or "") .. "|r")
    row.cells[2]:SetText(table.concat(g.by, ", "))
    row.cells[3]:SetText(g.reasons[1] and g.reasons[1].text or "")
  end
  local function onSort(key)
    local k, d = sortState()
    if k == key then NS.db.window.sortDesc = not d else NS.db.window.sortKey, NS.db.window.sortDesc = key, key ~= "name" and key ~= "guild" end
    UI:RefreshList()
  end
  p.players = CreateList(p, PLAYER_COLUMNS, {
    icon = true, fill = fillPlayer, onSort = onSort,
    isSelected = function(e) return UI.selected == e.key end,
    onClick = function(e, button, row)
      UI.selected = e.key
      UI:RefreshList()
      if button == "RightButton" then UI:PlayerMenu(row, e) end
    end,
  })
  p.players:SetPoint("TOPLEFT", 0, -30)
  p.players:SetPoint("BOTTOMLEFT", 0, 0)
  p.players:SetWidth(660)
  p.guilds = CreateList(p, GUILD_COLUMNS, {
    fill = fillGuild,
    isSelected = function(g) return UI.selected == "guild:" .. g.gkey end,
    onClick = function(g, button, row)
      UI.selected = "guild:" .. g.gkey
      UI:RefreshList()
      if button == "RightButton" then UI:GuildMenu(row, g) end
    end,
  })
  p.guilds:SetPoint("TOPLEFT", 0, -30)
  p.guilds:SetPoint("BOTTOMLEFT", 0, 34)
  p.guilds:SetWidth(660)
  p.guilds:Hide()
  -- add a KOS guild
  p.guildInput = InputBox(p, 260, 64)
  p.guildInput:SetPoint("BOTTOMLEFT", 8, 6)
  p.guildAdd = Button(p, "Mark guild KOS", 130, function()
    local name = p.guildInput:GetText()
    if NS.Sanitize(name, 64) == "" then NS:Print("Enter a guild name.") return end
    if NS.DB:SetGuildKOS(name, true) then
      NS:Print("Marked <", NS.Sanitize(name, 64), "> KOS.")
      p.guildInput:SetText("")
      NS.Alerts:RefreshSkulls()
    end
  end)
  p.guildAdd:SetPoint("LEFT", p.guildInput, "RIGHT", 8, 0)
  p.guildHint = Label(p, "Exact guild name", "GameFontDisableSmall")
  p.guildHint:SetPoint("LEFT", p.guildAdd, "RIGHT", 8, 0)

  -- detail pane
  local d = Panel(p)
  d:SetPoint("TOPLEFT", p.players, "TOPRIGHT", 8, 0)
  d:SetPoint("BOTTOMRIGHT", 0, 0)
  p.detail = d
  self:BuildDetail(d)
end

local function matches(e, q)
  if q == "" then return true end
  for _, v in ipairs({ NS.FullName(e), e.guild, e.zone, e.race, NS.ClassLabel(e.classFile) }) do
    if type(v) == "string" and v:lower():find(q, 1, true) then return true end
  end
  return false
end

function UI:RefreshList()
  local p = self.main and self.main.pages.list
  if not p or not p:IsShown() then return end
  local idx = NS.DB:Index()
  for name, b in pairs(p.filters) do if name == self.filter then b:LockHighlight() else b:UnlockHighlight() end end
  local guildMode = self.filter == "guilds"
  p.players:SetShown(not guildMode)
  p.guilds:SetShown(guildMode)
  p.guildInput:SetShown(guildMode)
  p.guildAdd:SetShown(guildMode)
  p.guildHint:SetShown(guildMode)
  local q = self.search
  if guildMode then
    local data = {}
    for _, g in ipairs(idx.guildList) do
      if q == "" or g.name:lower():find(q, 1, true) then data[#data + 1] = g end
    end
    table.sort(data, function(a, b) return a.name:lower() < b.name:lower() end)
    p.guilds:SetData(data, "No KOS guilds yet. Type a guild name below, or use a player's \"KOS their guild\" button.")
  else
    local data = {}
    for _, e in ipairs(idx.list) do
      local ok = matches(e, q)
      if ok and self.filter == "kos" then ok = e.anyKOS end
      if ok and self.filter == "mine" then ok = e.mine ~= nil end
      if ok then data[#data + 1] = e end
    end
    local key, desc = sortState()
    table.sort(data, function(a, b)
      local va, vb = a[key], b[key]
      if key == "name" then va, vb = NS.FullName(a):lower(), NS.FullName(b):lower() end
      if key == "guild" then va, vb = (a.guild or ""):lower(), (b.guild or ""):lower() end
      if va == vb then return NS.FullName(a) < NS.FullName(b) end
      if va == nil then return false end
      if vb == nil then return true end
      if desc then return va > vb end
      return va < vb
    end)
    p.players:SetSortIndicator(key, desc)
    local empty = (#idx.list == 0)
      and "Nobody on the hitlist yet. Target an enemy and click Add target, or wait for a guildmate's list to sync."
      or "No matches."
    p.players:SetData(data, empty)
  end
  self:RefreshDetail()
end

------------------------------------------------------------------------
-- Detail pane
------------------------------------------------------------------------
function UI:BuildDetail(d)
  d.icon = d:CreateTexture(nil, "ARTWORK")
  d.icon:SetSize(28, 28)
  d.icon:SetPoint("TOPLEFT", 12, -12)
  d.name = Label(d, "", "GameFontNormalLarge")
  d.name:SetPoint("TOPLEFT", d.icon, "TOPRIGHT", 8, 0)
  d.name:SetPoint("RIGHT", -10, 0)
  d.name:SetWordWrap(false)
  d.sub = Label(d, "", "GameFontHighlightSmall")
  d.sub:SetPoint("TOPLEFT", d.name, "BOTTOMLEFT", 0, -3)
  d.sub:SetPoint("RIGHT", -10, 0)
  d.info = Label(d, "", "GameFontHighlightSmall")
  d.info:SetPoint("TOPLEFT", 12, -50)
  d.info:SetPoint("RIGHT", -10, 0)
  d.info:SetSpacing(3)
  d.kos = Check(d, "Kill on sight", function(on)
    local e = UI:SelectedEntry()
    if e then NS.DB:SetKOS(e, on); NS.Alerts:RefreshSkulls() end
  end, "Your own KOS mark. The player shows as KOS if any guildmate marks them.")
  d.kos:SetPoint("TOPLEFT", 8, -122)
  d.reasonLabel = Label(d, "Reason (guild sees it):", "GameFontNormalSmall")
  d.reasonLabel:SetPoint("TOPLEFT", 12, -150)
  d.reason = InputBox(d, 160, 120)
  d.reason:SetPoint("TOPLEFT", 16, -166)
  d.reason:SetPoint("RIGHT", -64, 0)
  d.reasonSave = Button(d, "Save", 50, function()
    local e = UI:SelectedEntry()
    if e then NS.DB:SetReason(e, d.reason:GetText()); d.reason:ClearFocus(); NS:Print("Reason saved.") end
  end)
  d.reasonSave:SetPoint("LEFT", d.reason, "RIGHT", 4, 0)
  d.reason:SetScript("OnEnterPressed", function() d.reasonSave:Click() end)
  d.guildBtn = Button(d, "KOS their guild", 120, function()
    local e = UI:SelectedEntry()
    if not (e and e.guild) then return end
    local g = NS.DB:Index().guilds[NS.DB.GuildKey(e.guild)]
    if g and g.mine then NS.DB:SetGuildKOS(e.guild, false) else NS.DB:SetGuildKOS(e.guild, true) end
    NS.Alerts:RefreshSkulls()
  end, "Every member of this guild becomes kill on sight for the whole guild.")
  d.guildBtn:SetPoint("TOPLEFT", 12, -196)
  d.muteBtn = Button(d, "Mute", 100, function()
    local e = UI:SelectedEntry()
    if e then NS.DB:SetMute("targets", e.key, not e.muted); NS.Alerts:RefreshSkulls() end
  end, "Muting only affects you: no alerts, popups or skull for this player. The guild still sees them.")
  d.muteBtn:SetPoint("LEFT", d.guildBtn, "RIGHT", 6, 0)
  d.removeBtn = Button(d, "Remove my report", 140, function()
    local e = UI:SelectedEntry()
    if not (e and e.mine) then return end
    UI:Confirm("Remove your report on " .. NS.FullName(e) .. "?\nOthers' reports stay.", function()
      NS.DB:RemoveMine(e.key)
    end)
  end, "Withdraws your report (ganks, kills, KOS, reason). Guildmates' reports stay.")
  d.removeBtn:SetPoint("TOPLEFT", 12, -222)
  d.reportsTitle = Label(d, "Reports", "GameFontNormal")
  d.reportsTitle:SetPoint("TOPLEFT", 12, -254)
  d.reports = Label(d, "", "GameFontHighlightSmall")
  d.reports:SetPoint("TOPLEFT", 12, -272)
  d.reports:SetPoint("RIGHT", -10, 0)
  d.reports:SetSpacing(2)
  d.empty = Label(d, "Select someone.\nRight-click for more.", "GameFontDisable")
  d.empty:SetPoint("CENTER")
  d.empty:SetJustifyH("CENTER")
end

function UI:SelectedEntry()
  local key = self.selected
  if not key or key:find("^guild:") then return nil end
  return NS.DB:Index().byKey[key]
end

function UI:SelectedGuild()
  local key = self.selected
  if not key or not key:find("^guild:") then return nil end
  return NS.DB:Index().guilds[key:sub(7)]
end

local PLAYER_WIDGETS = { "kos", "reasonLabel", "reason", "reasonSave", "guildBtn", "muteBtn", "removeBtn", "reportsTitle", "reports" }

function UI:RefreshDetail()
  local d = self.main.pages.list.detail
  local e, g = self:SelectedEntry(), self:SelectedGuild()
  local any = (e ~= nil) or (g ~= nil)
  d.empty:SetShown(not any)
  d.icon:SetShown(any)
  d.name:SetShown(any)
  d.sub:SetShown(any)
  d.info:SetShown(any)
  for _, w in ipairs(PLAYER_WIDGETS) do d[w]:SetShown(e ~= nil) end
  if g and not e then
    d.icon:SetTexture(SKULL)
    d.icon:SetTexCoord(0, 1, 0, 1)
    d.name:SetText("|cffff4040<" .. g.name .. ">|r")
    d.sub:SetText("KOS guild" .. (g.muted and "  |cff808080(muted)|r" or ""))
    local lines = { "Marked by: " .. table.concat(g.by, ", ") }
    for _, r in ipairs(g.reasons) do lines[#lines + 1] = "|cffd8c8a8" .. r.author .. ":|r " .. r.text end
    lines[#lines + 1] = ""
    lines[#lines + 1] = "|cff9d9d9dRight-click for options.|r"
    d.info:SetText(table.concat(lines, "\n"))
    return
  end
  if not e then return end
  SetClassIcon(d.icon, e.classFile)
  d.name:SetText((e.anyKOS and (SKULL_ICON .. " ") or "") .. NS.ClassName(e))
  local sub = NS.RaceClass(e) .. (e.level and (" " .. e.level) or "")
  if e.guild then sub = sub .. "  " .. (e.guildKOS and "|cffff4040" or "|cffd8c8a8") .. "<" .. e.guild .. ">" .. (e.guildKOS and " KOS" or "") .. "|r" end
  d.sub:SetText(sub)
  local lines = {
    string.format("Guild score: |cffffd100%d kills|r - |cffff6060%d ganks|r%s", e.kills, e.ganks,
      e.verified > 0 and (" (" .. e.verified .. " verified)") or ""),
    "Last seen: " .. (e.lastSeen > 0 and (NS.Location(e.zone, e.subzone, e.x, e.y) .. ", " .. NS.Ago(NS.Now() - e.lastSeen)
      .. (e.seenBy and (" by " .. tostring(e.seenBy):gsub("%-.*$", "")) or "")) or "never"),
    e.kos and ("KOS by " .. e.kosBy .. (e.kosBy == 1 and " guildmate" or " guildmates")) or (e.guildKOS and "KOS through their guild" or "Not KOS"),
  }
  d.info:SetText(table.concat(lines, "\n"))
  d.kos:SetChecked(e.mine and e.mine.kos or false)
  if not d.reason:HasFocus() then d.reason:SetText(e.mine and e.mine.reason or "") end
  local g2 = e.guild and NS.DB:Index().guilds[NS.DB.GuildKey(e.guild)]
  d.guildBtn:SetText((g2 and g2.mine) and "Un-KOS guild" or "KOS their guild")
  d.guildBtn:SetEnabled(e.guild ~= nil)
  d.muteBtn:SetText(e.muted and "Unmute" or "Mute")
  d.removeBtn:SetEnabled(e.mine ~= nil)
  local rl = {}
  table.sort(e.reports, function(a, b) return (a.updated or 0) > (b.updated or 0) end)
  for i, r in ipairs(e.reports) do
    if i > 10 then rl[#rl + 1] = "|cff9d9d9d...and " .. (#e.reports - 10) .. " more|r" break end
    local line = "|cffffd100" .. tostring(r.author) .. "|r: " .. (r.ganks or 0) .. " ganks"
      .. ((r.verified or 0) > 0 and (" (" .. r.verified .. CHECK .. ")") or "") .. ", " .. (r.kills or 0) .. " kills"
      .. (r.kos and ", |cffff2020KOS|r" or "") .. "  |cff9d9d9d" .. NS.Ago(NS.Now() - (r.updated or 0)) .. "|r"
    if r.reason and r.reason ~= "" then line = line .. "\n    |cffd8c8a8" .. r.reason .. "|r" end
    rl[#rl + 1] = line
  end
  d.reports:SetText(table.concat(rl, "\n"))
end

function UI:ShowEntry(key)
  self.filter, self.selected = "all", key
  self:Show("list")
end

------------------------------------------------------------------------
-- Right-click menus
------------------------------------------------------------------------
function UI:PlayerMenu(owner, e)
  ContextMenu(owner, function(root)
    root:CreateTitle(NS.FullName(e))
    root:CreateButton((e.mine and e.mine.kos) and "Remove my KOS mark" or "Mark kill on sight", function()
      NS.DB:SetKOS(e, not (e.mine and e.mine.kos)); NS.Alerts:RefreshSkulls()
    end)
    if e.guild then
      local g = NS.DB:Index().guilds[NS.DB.GuildKey(e.guild)]
      root:CreateButton((g and g.mine) and ("Un-KOS <" .. e.guild .. ">") or ("KOS their guild <" .. e.guild .. ">"), function()
        NS.DB:SetGuildKOS(e.guild, not (g and g.mine)); NS.Alerts:RefreshSkulls()
      end)
    end
    root:CreateButton(e.muted and "Unmute this player" or "Mute this player", function()
      NS.DB:SetMute("targets", e.key, not e.muted); NS.Alerts:RefreshSkulls()
    end)
    local others = {}
    for _, r in ipairs(e.reports) do if not NS.DB:IsMine(r) then others[#others + 1] = r.author end end
    if #others > 0 then
      local sub = root:CreateButton("Mute a reporter")
      for _, author in ipairs(others) do
        sub:CreateButton(author, function()
          NS.DB:SetMute("authors", NS.DB.AuthorKey(author), true)
          NS:Print("Muted ", author, ". Unmute in Settings.")
        end)
      end
    end
    if e.mine then
      root:CreateButton("|cffff6060Remove my report|r", function() NS.DB:RemoveMine(e.key) end)
    end
  end)
end

function UI:GuildMenu(owner, g)
  ContextMenu(owner, function(root)
    root:CreateTitle("<" .. g.name .. ">")
    if g.mine then
      root:CreateButton("Remove my KOS mark", function() NS.DB:SetGuildKOS(g.name, false); NS.Alerts:RefreshSkulls() end)
    else
      root:CreateButton("Mark KOS too", function() NS.DB:SetGuildKOS(g.name, true) end)
    end
    root:CreateButton(g.muted and "Unmute this guild" or "Mute this guild", function()
      NS.DB:SetMute("guilds", g.gkey, not g.muted); NS.Alerts:RefreshSkulls()
    end)
  end)
end

------------------------------------------------------------------------
-- Leaderboard page
------------------------------------------------------------------------
UI.boardWeek = true

function UI:BuildLeaderboardPage(p)
  local t1 = Label(p, "Hunters: kills on hitlist targets", "GameFontNormal")
  t1:SetPoint("TOPLEFT", 6, -8)
  p.week = Button(p, "This week", 90, function() UI.boardWeek = true; UI:RefreshLeaderboard() end,
    "Since the Tuesday reset.")
  p.week:SetPoint("TOPLEFT", 230, -3)
  p.all = Button(p, "All time", 80, function() UI.boardWeek = false; UI:RefreshLeaderboard() end)
  p.all:SetPoint("LEFT", p.week, "RIGHT", 4, 0)
  p.hunters = CreateList(p, {
    { key = "rank", label = "#", w = 36, justify = "CENTER", noSort = true },
    { key = "author", label = "Guildmate", w = 220, noSort = true },
    { key = "kills", label = "Kills", w = 80, justify = "CENTER", noSort = true },
  }, {
    fill = function(row, h)
      row.cells[1]:SetText(h.rank)
      row.cells[2]:SetText((h.mine and "|cff40ff40" or "|cffffffff") .. tostring(h.author) .. "|r")
      row.cells[3]:SetText("|cffffd100" .. (UI.boardWeek and h.week or h.total) .. "|r")
    end,
  })
  p.hunters:SetPoint("TOPLEFT", 0, -30)
  p.hunters:SetPoint("BOTTOMLEFT", 0, 0)
  p.hunters:SetWidth(360)
  local t2 = Label(p, "Most Wanted: most ganks on us", "GameFontNormal")
  t2:SetPoint("TOPLEFT", p.hunters, "TOPRIGHT", 12, 22)
  p.wanted = CreateList(p, {
    { key = "rank", label = "#", w = 36, justify = "CENTER", noSort = true },
    { key = "name", label = "Enemy", w = 170, noSort = true },
    { key = "guild", label = "Guild", w = 140, noSort = true },
    { key = "ganks", label = "Ganks", w = 60, justify = "CENTER", noSort = true },
    { key = "kills", label = "Kills", w = 60, justify = "CENTER", noSort = true },
  }, {
    icon = false,
    fill = function(row, e)
      row.cells[1]:SetText(e.rank)
      row.cells[2]:SetText((e.anyKOS and (SKULL_ICON .. " ") or "") .. NS.ClassName(e))
      row.cells[3]:SetText(e.guild or "")
      row.cells[4]:SetText("|cffff6060" .. e.ganks .. "|r")
      row.cells[5]:SetText("|cffffd100" .. e.kills .. "|r")
    end,
    onClick = function(e) UI:ShowEntry(e.key) end,
  })
  p.wanted:SetPoint("TOPLEFT", p.hunters, "TOPRIGHT", 8, 0)
  p.wanted:SetPoint("BOTTOMRIGHT", 0, 0)
end

function UI:RefreshLeaderboard()
  local p = self.main.pages.leaderboard
  if self.boardWeek then p.week:LockHighlight(); p.all:UnlockHighlight() else p.all:LockHighlight(); p.week:UnlockHighlight() end
  local hunters = NS.DB:Hunters(self.boardWeek)
  for i, h in ipairs(hunters) do h.rank = i end
  p.hunters:SetData(hunters, self.boardWeek and "No kills on hitlist targets this week yet." or "No kills on hitlist targets yet.")
  local wanted = NS.DB:MostWanted()
  for i, e in ipairs(wanted) do e.rank = i end
  p.wanted:SetData(wanted, "Nobody has ganked the guild yet. Lucky.")
end

------------------------------------------------------------------------
-- Settings page
------------------------------------------------------------------------
local SETTING_CHECKS = {
  { "alertsOn", "All alerts", "Master switch for popups, tooltip lines, skulls and sounds. Also /nsh alerts." },
  { "alertNearby", "Banner: listed player near you" },
  { "alertSpotted", "Popup: guildmate spots a KOS player" },
  { "alertKills", "Popup: guildmate kills a listed player" },
  { "alertGanks", "Popup: guildmate gets ganked" },
  { "deathPrompt", "\"Killed by\" window when you die", "Listed killers are logged either way." },
  { "tooltip", "Hitlist info in tooltips" },
  { "nameplateSkull", "Skull on listed players' nameplates" },
  { "targetTag", "KOS tag on target frame" },
  { "sound", "Sounds" },
  { "kosOnly", "Alert only for KOS" },
  { "autoAddKillers", "Add killers without asking" },
  { "pauseInPvP", "Off in battlegrounds and arenas" },
}

function UI:BuildSettingsPage(p)
  p.checks = {}
  local y = -4
  for i, c in ipairs(SETTING_CHECKS) do
    local key = c[1]
    local cb = Check(p, c[2], function(on)
      S()[key] = on
      if key == "pauseInPvP" then NS:UpdatePause() end
      if key == "nameplateSkull" or key == "alertsOn" then NS.Alerts:RefreshSkulls() end
      if key == "targetTag" or key == "alertsOn" then NS.Alerts:UpdateTargetTag() end
      NS:Notify()
    end, c[3])
    cb:SetPoint("TOPLEFT", (i == 1) and 4 or 24, y)
    if i == 1 then cb.label:SetFontObject("GameFontNormal") end
    p.checks[key] = cb
    y = y - ((i == 1) and 30 or 25)
  end
  p.minimap = Check(p, "Minimap button", function(on) NS.db.minimap.hide = not on; UI:UpdateMinimapButton() end)
  p.minimap:SetPoint("TOPLEFT", 24, y)
  y = y - 32
  p.soundBtn = Button(p, "KOS sound", 200, function()
    local list, cur = NS.Alerts.SOUNDS, S().kosSound
    local nexti = 1
    for i, snd in ipairs(list) do if snd.key == cur then nexti = (i % #list) + 1 end end
    S().kosSound = list[nexti].key
    NS.Alerts:PlaySound("kos")
    UI:RefreshSettings()
  end, "Click to change.")
  p.soundBtn:SetPoint("TOPLEFT", 28, y)
  p.pruneBtn = Button(p, "Forget", 230, function()
    local opts = { 90, 180, 365, 0 }
    local cur, nexti = S().pruneDays, 1
    for i, v in ipairs(opts) do if v == cur then nexti = (i % #opts) + 1 end end
    S().pruneDays = opts[nexti]
    UI:RefreshSettings()
  end, "Non-KOS players are removed after this long inactive. KOS is kept forever.")
  p.pruneBtn:SetPoint("LEFT", p.soundBtn, "RIGHT", 8, 0)

  -- right column: mutes + tools
  local rx = 470
  local mt = Label(p, "Muted (only for you)", "GameFontNormal")
  mt:SetPoint("TOPLEFT", rx, -8)
  p.muteAll = Check(p, "Hide all guildmates' reports", function(on)
    NS.DB:SetMute("allGuild", nil, on); NS.Alerts:RefreshSkulls()
  end)
  p.muteAll:SetPoint("TOPLEFT", rx - 4, -26)
  p.mutes = CreateList(p, {
    { key = "what", label = "Muted", w = 80, noSort = true },
    { key = "name", label = "Name (click to unmute)", w = 300, noSort = true },
  }, {
    fill = function(row, m)
      row.cells[1]:SetText(m.label)
      row.cells[2]:SetText(m.name)
    end,
    onClick = function(m)
      NS.DB:SetMute(m.kind, m.key, false)
      NS.Alerts:RefreshSkulls()
      UI:RefreshSettings()
    end,
  })
  p.mutes:SetPoint("TOPLEFT", rx, -54)
  p.mutes:SetSize(420, 220)

  local tools = Label(p, "Tools", "GameFontNormal")
  tools:SetPoint("TOPLEFT", rx, -290)
  local b1 = Button(p, "Import from Hitlist", 170, function() NS.Import:Start() end,
    "Copies your Hitlist list and guildmates' reports. Your UI reloads twice.")
  b1:SetPoint("TOPLEFT", rx, -310)
  local b2 = Button(p, "Sync now", 110, function()
    local ok, why = NS.Sync:SyncNow()
    NS:Print(ok and "Asking online guildmates for anything you're missing..." or why)
  end)
  b2:SetPoint("LEFT", b1, "RIGHT", 6, 0)
  local b3 = Button(p, "Diagnostic report", 170, function() UI:ShowReport() end,
    "Copyable text for bug reports.")
  b3:SetPoint("TOPLEFT", rx, -336)
  local b4 = Button(p, "Test popups", 110, function()
    NS.Alerts:Test("banner")
    C_Timer.After(0.5, function() NS.Alerts:Test("kill") end)
    C_Timer.After(1.0, function() NS.Alerts:Test("spot") end)
  end, "Preview popups. Nothing is sent.")
  b4:SetPoint("LEFT", b3, "RIGHT", 6, 0)
  local b5 = Button(p, "Paste a Hitlist backup...", 170, function() UI:ShowImport() end,
    "Paste a string from Hitlist's Back Up List.")
  b5:SetPoint("TOPLEFT", rx, -362)
  p.version = Label(p, "", "GameFontDisableSmall")
  p.version:SetPoint("BOTTOMRIGHT", -6, 4)
end

function UI:RefreshSettings()
  local p = self.main.pages.settings
  for key, cb in pairs(p.checks) do
    cb:SetChecked(S()[key] and true or false)
    if key ~= "alertsOn" then cb:SetAlpha(S().alertsOn and 1 or 0.5) end
  end
  p.minimap:SetChecked(not NS.db.minimap.hide)
  local label = S().kosSound
  for _, snd in ipairs(NS.Alerts.SOUNDS) do if snd.key == S().kosSound then label = snd.label end end
  p.soundBtn:SetText("KOS sound: " .. label)
  p.pruneBtn:SetText("Forget non-KOS after: " .. ((S().pruneDays or 0) == 0 and "never" or (S().pruneDays .. " days")))
  p.muteAll:SetChecked(NS.db.mutes.allGuild)
  local list = {}
  local idx = NS.DB:Index()
  for key in pairs(NS.db.mutes.authors) do list[#list + 1] = { kind = "authors", key = key, label = "Guildmate", name = key } end
  for key in pairs(NS.db.mutes.targets) do
    local e = idx.byKey[key]
    list[#list + 1] = { kind = "targets", key = key, label = "Enemy", name = e and NS.FullName(e) or key }
  end
  for key in pairs(NS.db.mutes.guilds) do
    local g = idx.guilds[key]
    list[#list + 1] = { kind = "guilds", key = key, label = "Guild", name = g and g.name or key }
  end
  table.sort(list, function(a, b) return a.label .. a.name < b.label .. b.name end)
  p.mutes:SetData(list, "Nothing muted.")
  p.version:SetText("v" .. NS.version)
end

------------------------------------------------------------------------
-- "Killed by..." popup
------------------------------------------------------------------------
function UI:ShowDeathPrompt(entries, title)
  if not self.deathFrame then
    local f = CreateFrame("Frame", "NotShitHitlistDeathFrame", UIParent, "BackdropTemplate")
    f:SetSize(400, 80)
    f:SetPoint("TOP", 0, -260)
    f:SetFrameStrata("DIALOG")
    f:EnableMouse(true)
    f:SetMovable(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    f:SetBackdrop({ bgFile = WHITE, edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border", edgeSize = 32,
      insets = { left = 10, right = 10, top = 10, bottom = 10 } })
    f:SetBackdropColor(unpack(BG))
    local skull = f:CreateTexture(nil, "ARTWORK")
    skull:SetSize(20, 20)
    skull:SetPoint("TOPLEFT", 18, -16)
    skull:SetTexture(SKULL)
    f.title = Label(f, "", "GameFontNormal")
    f.title:SetPoint("LEFT", skull, "RIGHT", 6, 0)
    f.title:SetWidth(340)
    f.title:SetWordWrap(false)
    f.rows = {}
    for i = 1, 5 do
      local r = CreateFrame("Frame", nil, f)
      r:SetSize(360, 22)
      r:SetPoint("TOPLEFT", 20, -40 - (i - 1) * 24)
      r.text = Label(r, "", "GameFontHighlightSmall")
      r.text:SetPoint("LEFT", 0, 0)
      r.text:SetWidth(270)
      r.text:SetWordWrap(false)
      r.add = Button(r, "Add", 80)
      r.add:SetPoint("RIGHT", 0, 0)
      f.rows[i] = r
    end
    f.dismiss = Button(f, "Dismiss", 100, function() f:Hide() end)
    f.dismiss:SetPoint("BOTTOM", 0, 16)
    self.deathFrame = f
  end
  local f = self.deathFrame
  f.title:SetText(title or "Killed by")
  local shown = 0
  for i, r in ipairs(f.rows) do
    local e = entries[i]
    if e then
      shown = i
      local info = e.info
      r.text:SetText((e.verified and (CHECK .. " ") or "") .. NS.ClassName(info) .. "  |cff9d9d9d" .. (e.note or NS.RaceClass(info)) .. "|r")
      if e.done then
        r.add:SetText("Logged")
        r.add:Disable()
      else
        r.add:Enable()
        r.add:SetText("Add")
        r.add:SetScript("OnClick", function()
          if e.test then NS:Print("(test) Would add ", NS.FullName(info), ".")
          else NS.Detect:RecordGank(info, e.opts or { verified = e.verified }) end
          e.done = true
          r.add:SetText("Added")
          r.add:Disable()
        end)
      end
      r:Show()
    else
      r:Hide()
    end
  end
  f:SetHeight(40 + shown * 24 + 46)
  f:Show()
  NS:Log("ui", "death prompt: ", title, " (", #entries, " entries)")
end

------------------------------------------------------------------------
-- Add by name
------------------------------------------------------------------------
function UI:ShowAddByName()
  if not self.addFrame then
    local f = Window("NotShitHitlistAddFrame", 360, 300, "Add by name")
    local l1 = Label(f, "First name", "GameFontNormalSmall")
    l1:SetPoint("TOPLEFT", 24, -50)
    f.first = InputBox(f, 140, 40)
    f.first:SetPoint("TOPLEFT", 28, -66)
    local l2 = Label(f, "Surname", "GameFontNormalSmall")
    l2:SetPoint("TOPLEFT", 184, -50)
    f.last = InputBox(f, 140, 40)
    f.last:SetPoint("TOPLEFT", 188, -66)
    local function add()
      local r = NS.Detect:AddByName(f.first:GetText(), f.last:GetText())
      if r then f:Hide(); UI:ShowEntry(r.key) end
    end
    f.first:SetScript("OnEnterPressed", add)
    f.last:SetScript("OnEnterPressed", add)
    f.first:SetScript("OnTabPressed", function() f.last:SetFocus() end)
    local ok = Button(f, "Add", 100, add)
    ok:SetPoint("TOPLEFT", 28, -94)
    local rl = Label(f, "Recently seen (click to add):", "GameFontNormalSmall")
    rl:SetPoint("TOPLEFT", 24, -128)
    f.recent = {}
    for i = 1, 6 do
      local b = CreateFrame("Button", nil, f)
      b:SetSize(300, 18)
      b:SetPoint("TOPLEFT", 28, -146 - (i - 1) * 20)
      b.text = Label(b, "", "GameFontHighlightSmall")
      b.text:SetPoint("LEFT")
      local hl = b:CreateTexture(nil, "HIGHLIGHT")
      hl:SetAllPoints()
      hl:SetColorTexture(1, 0.82, 0, 0.12)
      b:SetScript("OnClick", function(self)
        if not self.info then return end
        local r = NS.DB:AddPlayer(self.info)
        if r then NS:Print("Added ", NS.ClassName(self.info), "."); f:Hide(); UI:ShowEntry(r.key) end
      end)
      f.recent[i] = b
    end
    self.addFrame = f
  end
  local f = self.addFrame
  f.first:SetText("")
  f.last:SetText("")
  local list = NS.Detect:RecentList()
  for i, b in ipairs(f.recent) do
    local e = list[i]
    b.info = e and e.info
    b.text:SetText(e and (NS.ClassName(e.info) .. "  |cff9d9d9d" .. (e.info.guild and ("<" .. e.info.guild .. "> ") or "")
      .. NS.Ago(GetTime() - e.seen) .. "|r") or (i == 1 and "|cff9d9d9dnone this session|r" or ""))
    b:SetShown(e ~= nil or i == 1)
  end
  f:Show()
  f.first:SetFocus()
end

------------------------------------------------------------------------
-- Hitlist guard window
------------------------------------------------------------------------
function UI:ShowHitlistGuard()
  if not self.guardFrame then
    local f = Window("NotShitHitlistGuardFrame", 460, 250, NS.TITLE)
    local text = Label(f, "", "GameFontHighlight")
    text:SetPoint("TOPLEFT", 28, -50)
    text:SetPoint("RIGHT", -28, 0)
    text:SetJustifyH("CENTER")
    text:SetSpacing(3)
    text:SetText("|cffff9933Hitlist is enabled.|r\n\nNot Shit Hitlist replaces Hitlist and can't run alongside it.\n\n"
      .. "Import copies your Hitlist data first.")
    local b1 = Button(f, "Import and disable Hitlist", 330, function()
      NS.Import:ImportAndDisableHitlist(true)
    end, "Copies your Hitlist data, disables Hitlist, reloads.")
    b1:SetPoint("BOTTOM", 0, 70)
    local b2 = Button(f, "Disable Hitlist", 160, function() NS.Import:ImportAndDisableHitlist(false) end,
      "Disables Hitlist without importing, reloads.")
    b2:SetPoint("BOTTOMRIGHT", f, "BOTTOM", -4, 40)
    local b3 = Button(f, "Not now", 160, function() f:Hide() end, "Keeps Hitlist. Not Shit Hitlist stays off.")
    b3:SetPoint("BOTTOMLEFT", f, "BOTTOM", 4, 40)
    if not NS.blocked then
      b1:Disable(); b2:Disable()
      local note = Label(f, "(preview)", "GameFontDisableSmall")
      note:SetPoint("BOTTOM", 0, 20)
    end
    self.guardFrame = f
  end
  self.guardFrame:Show()
end

------------------------------------------------------------------------
-- Import (paste a backup)
------------------------------------------------------------------------
function UI:ShowImport()
  if not self.importFrame then
    local f = Window("NotShitHitlistImportFrame", 560, 360, "Import from Hitlist")
    local text = Label(f, "Paste a backup from Hitlist > Settings > Back Up List (Ctrl+V):", "GameFontHighlightSmall")
    text:SetPoint("TOPLEFT", 24, -48)
    local box = Panel(f)
    box:SetPoint("TOPLEFT", 20, -66)
    box:SetPoint("BOTTOMRIGHT", -20, 52)
    local area = TextArea(box)
    area:SetPoint("TOPLEFT", 8, -8)
    area:SetPoint("BOTTOMRIGHT", -28, 8)
    f.area = area
    local go = Button(f, "Import", 120, function()
      local ok, res = NS.Import:FromBackupText(area.edit:GetText())
      if ok then NS:Print("Imported ", res, " players."); f:Hide() else NS:Print("|cffff5555", res, "|r") end
    end)
    go:SetPoint("BOTTOM", 0, 20)
    self.importFrame = f
  end
  self.importFrame.area.edit:SetText("")
  self.importFrame:Show()
  self.importFrame.area.edit:SetFocus()
end

------------------------------------------------------------------------
-- Diagnostic report (copyable)
------------------------------------------------------------------------
function UI:ReportText()
  local lines = {}
  local _, build, _, toc = NS.Read(GetBuildInfo)
  lines[#lines + 1] = "Not Shit Hitlist v" .. NS.version .. "  build " .. tostring(build) .. "  toc " .. tostring(toc)
    .. "  " .. (date and date("%Y-%m-%d %H:%M") or "")
  lines[#lines + 1] = "Blocked by Hitlist: " .. tostring(NS.blocked) .. "   paused: " .. tostring(NS.paused)
  if not NS.blocked and NS.Sync then
    for _, l in ipairs(NS.Sync:StatusLines()) do lines[#lines + 1] = l end
  end
  local s = {}
  for k, v in pairs(NS.db.settings) do s[#s + 1] = k .. "=" .. tostring(v) end
  table.sort(s)
  lines[#lines + 1] = "Settings: " .. table.concat(s, " ")
  lines[#lines + 1] = "--- last log lines ---"
  local log = NotShitHitlistLog and NotShitHitlistLog.lines or {}
  for i = math.max(1, #log - 150), #log do lines[#lines + 1] = log[i] end
  return table.concat(lines, "\n")
end

function UI:ShowReport()
  if not self.reportFrame then
    local f = Window("NotShitHitlistReportFrame", 720, 460, "Diagnostic report")
    local text = Label(f, "Ctrl+A, Ctrl+C to copy.", "GameFontHighlightSmall")
    text:SetPoint("TOPLEFT", 24, -48)
    local box = Panel(f)
    box:SetPoint("TOPLEFT", 20, -66)
    box:SetPoint("BOTTOMRIGHT", -20, 20)
    local area = TextArea(box)
    area:SetPoint("TOPLEFT", 8, -8)
    area:SetPoint("BOTTOMRIGHT", -28, 8)
    f.area = area
    self.reportFrame = f
  end
  local f = self.reportFrame
  f.area.edit:SetText(self:ReportText())
  f:Show()
  f.area.edit:SetFocus()
  f.area.edit:HighlightText()
end

------------------------------------------------------------------------
-- Minimap button (no library)
------------------------------------------------------------------------
function UI:CreateMinimapButton()
  if self.minimapButton or not Minimap then return end
  local b = CreateFrame("Button", "NotShitHitlistMinimapButton", Minimap)
  b:SetSize(31, 31)
  b:SetFrameStrata("MEDIUM")
  b:SetFrameLevel(8)
  b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
  b:RegisterForDrag("LeftButton")
  b:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")
  local bg = b:CreateTexture(nil, "BACKGROUND")
  bg:SetSize(20, 20)
  bg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
  bg:SetPoint("TOPLEFT", 7, -5)
  local icon = b:CreateTexture(nil, "ARTWORK")
  icon:SetSize(17, 17)
  icon:SetTexture(SKULL)
  icon:SetPoint("TOPLEFT", 7, -6)
  b.icon = icon
  local border = b:CreateTexture(nil, "OVERLAY")
  border:SetSize(53, 53)
  border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
  border:SetPoint("TOPLEFT")
  local function place()
    local angle = NS.db.minimap.angle or 3.6
    local r = (Minimap:GetWidth() / 2) + 10
    b:ClearAllPoints()
    b:SetPoint("CENTER", Minimap, "CENTER", math.cos(angle) * r, math.sin(angle) * r)
  end
  local function onUpdate()
    local mx, my = Minimap:GetCenter()
    local px, py = GetCursorPosition()
    local scale = Minimap:GetEffectiveScale()
    if not (mx and px) then return end
    NS.db.minimap.angle = math.atan2(py / scale - my, px / scale - mx)
    place()
  end
  b:SetScript("OnDragStart", function(self) self:SetScript("OnUpdate", onUpdate) end)
  b:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)
  b:SetScript("OnClick", function(self, button)
    if button == "RightButton" then UI:MinimapMenu(self) else UI:Toggle() end
  end)
  b:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:SetText(NS.TITLE)
    GameTooltip:AddLine("Left-click: open / close", 1, 1, 1)
    GameTooltip:AddLine("Right-click: quick options", 1, 1, 1)
    GameTooltip:AddLine("Drag: move", 1, 1, 1)
    if not S().alertsOn then GameTooltip:AddLine("Alerts are OFF", 1, 0.3, 0.3) end
    GameTooltip:Show()
  end)
  b:SetScript("OnLeave", GameTooltip_Hide)
  self.minimapButton = b
  place()
end

function UI:UpdateMinimapButton()
  if not self.minimapButton then self:CreateMinimapButton() end
  local b = self.minimapButton
  if not b then return end
  b:SetShown(not NS.db.minimap.hide)
  b.icon:SetDesaturated(not S().alertsOn)
end

function UI:MinimapMenu(owner)
  local shown = ContextMenu(owner, function(root)
    root:CreateTitle("Not Shit Hitlist")
    root:CreateButton(S().alertsOn and "Turn all alerts OFF" or "Turn alerts back ON", function()
      S().alertsOn = not S().alertsOn
      NS.Alerts:RefreshSkulls(); NS.Alerts:UpdateTargetTag(); UI:UpdateMinimapButton(); NS:Notify()
      NS:Print("Alerts ", S().alertsOn and "on." or "off.")
    end)
    root:CreateButton(NS.manualPause and "Resume" or "Pause everything", function()
      NS.manualPause = not NS.manualPause
      NS:UpdatePause()
    end)
    root:CreateButton("Sync now", function()
      local ok, why = NS.Sync:SyncNow()
      NS:Print(ok and "Asking online guildmates for anything you're missing..." or why)
    end)
    root:CreateButton("Leaderboard", function() UI:Show("leaderboard") end)
    root:CreateButton("Settings", function() UI:Show("settings") end)
  end)
  if not shown then UI:Show("settings") end
end

------------------------------------------------------------------------
-- Blizzard Options > AddOns entry pointing at the in-window settings
------------------------------------------------------------------------
local function registerOptions()
  if not (Settings and Settings.RegisterCanvasLayoutCategory) then return end
  local panel = CreateFrame("Frame")
  local title = Label(panel, NS.TITLE, "GameFontNormalLarge")
  title:SetPoint("TOPLEFT", 16, -16)
  local open = Button(panel, "Open settings", 160, function()
    if SettingsPanel and SettingsPanel:IsShown() then HideUIPanel(SettingsPanel) end
    UI:Show("settings")
  end)
  open:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -12)
  local category = Settings.RegisterCanvasLayoutCategory(panel, "Not Shit Hitlist")
  Settings.RegisterAddOnCategory(category)
end

function UI:OnLogin()
  self:UpdateMinimapButton()
  local ok, err = pcall(registerOptions)
  if not ok then NS:Log("ui", "options panel not registered: ", err) end
end
