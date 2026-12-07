-- Not Shit Hitlist - Comm.lua
-- Wire layer over the hidden guild addon channel:
--   serialization, chunking (255-byte limit), a paced send queue that
--   respects the client's throttle, and receiving / reassembly / validation.
--
-- Wire format of one part:  <proto><type><msgid>:<part>/<total>:<payload chunk>
--   types: H hello  S summary  Q request  D my own record  R relayed record  E live event

local _, NS = ...
local Comm = NS:NewModule("Comm")
local Clean = NS.Clean

Comm.PREFIX = "NSHit"
Comm.PROTO = 1
local PREFIX, PROTO = Comm.PREFIX, Comm.PROTO

local MAX_LEN = 255
local HEADER_ROOM = 24
local CHUNK = MAX_LEN - HEADER_ROOM
local MAX_PARTS = 32
local SEND_BURST, SEND_EVERY = 8, 1.05 -- the client allows ~10 per prefix, then ~1/s
local RATE_WINDOW, RATE_MAX = 10, 80  -- parts per sender per window
local LOCK_RETRY = 30

Comm.FS, Comm.RS = "\031", "\030" -- field / list separators (never in sanitized text)
local FS = Comm.FS

Comm.stats = { sent = 0, received = 0, rejected = 0, failed = 0, throttled = 0, locked = 0, results = {} }
Comm.capture = nil -- tests: a table to collect outgoing parts instead of sending

local function split(s, sep)
  local out, start = {}, 1
  while true do
    local i = s:find(sep, start, true)
    if not i then out[#out + 1] = s:sub(start); break end
    out[#out + 1] = s:sub(start, i - 1)
    start = i + #sep
  end
  return out
end
Comm.Split = split

-- djb2 string hash -> 0..2^32-1
function Comm.Hash(s)
  local h = 5381
  for i = 1, #s do h = (h * 33 + s:byte(i)) % 4294967296 end
  return h
end
function Comm.Hex8(n) return string.format("%08x", n) end
function Comm.ShortId(id) return Comm.Hex8(Comm.Hash(id)) end

------------------------------------------------------------------------
-- Record serialization + validation
------------------------------------------------------------------------
local function encodeField(kind, v)
  if v == nil then return "" end
  if kind == "b" then return v and "1" or "0" end
  if kind == "n" then
    if v == math.floor(v) then return string.format("%d", v) end
    return string.format("%.1f", v)
  end
  return NS.Sanitize(tostring(v), 250)
end

function Comm.Serialize(r)
  local schema = NS.DB.SCHEMA[r.kind]
  if not schema then return nil end
  local parts = { r.kind }
  for _, f in ipairs(schema) do parts[#parts + 1] = encodeField(f[2], r[f[1]]) end
  return table.concat(parts, FS)
end

-- Returns a validated record or nil, reason.
function Comm.Deserialize(text)
  if type(text) ~= "string" or #text > 3000 then return nil, "bad payload" end
  local fields = split(text, FS)
  local kind = fields[1]
  local schema = NS.DB.SCHEMA[kind]
  if not schema then return nil, "unknown kind " .. tostring(kind) end
  -- Newer versions may append fields: accept extras, require the known ones.
  if #fields < #schema + 1 then return nil, "too few fields" end
  local r = { kind = kind }
  for i, f in ipairs(schema) do
    local name, t, a, b = f[1], f[2], f[3], f[4]
    local raw = fields[i + 1]
    if raw ~= "" then
      if t == "s" then
        if #raw > a or raw:find("[%c|]") then return nil, "bad " .. name end
        r[name] = raw
      elseif t == "n" then
        local n = tonumber(raw)
        if not n or n ~= n or (a and n < a) or (b and n > b) then return nil, "bad " .. name end
        r[name] = n
      elseif t == "b" then
        if raw ~= "0" and raw ~= "1" then return nil, "bad " .. name end
        r[name] = raw == "1"
      elseif t == "e" then
        if not a[raw] then return nil, "bad " .. name end
        r[name] = raw
      end
    end
  end
  r.id = NS.DB.ExpectedId(r)
  return NS.DB.Check(r)
end

------------------------------------------------------------------------
-- Outgoing: chunking + paced queue (events jump ahead)
------------------------------------------------------------------------
-- Three lanes: live events first, then my own changes / handshakes, then
-- bulk catch-up replies, so a big catch-up never delays a kill popup.
local lanes = { urgent = {}, normal = {}, bulk = {} }
local LANE_ORDER = { lanes.urgent, lanes.normal, lanes.bulk }
local tokens, pumping, msgCounter = SEND_BURST, false, 0
local heldUntil, heldReason = 0, nil
Comm.lanes = lanes

function Comm:Queued()
  return #lanes.urgent + #lanes.normal + #lanes.bulk
end

local function nextLane()
  for _, lane in ipairs(LANE_ORDER) do if #lane > 0 then return lane end end
  return nil
end

local function b36(n, w)
  local s = ""
  for _ = 1, w do
    local d = n % 36
    s = string.sub("0123456789abcdefghijklmnopqrstuvwxyz", d + 1, d + 1) .. s
    n = math.floor(n / 36)
  end
  return s
end

function Comm.NewId()
  msgCounter = (msgCounter + 1) % 1679616
  return b36(msgCounter, 4) .. b36(math.random(0, 1295), 2)
end

-- Splits a payload into chunks of at most CHUNK bytes, never inside a
-- UTF-8 character (each part must be valid text on its own).
local function chunks(payload)
  local out, pos, n = {}, 1, #payload
  if n == 0 then return { "" } end
  while pos <= n do
    local piece = NS.Truncate(payload:sub(pos, pos + CHUNK), CHUNK)
    if piece == "" then piece = payload:sub(pos, pos + CHUNK - 1) end -- malformed input: cut anyway
    out[#out + 1] = piece
    pos = pos + #piece
  end
  return out
end

function Comm.Encode(mtype, payload)
  local pieces = chunks(payload)
  local total = #pieces
  if total > MAX_PARTS then return nil end
  local id, parts = Comm.NewId(), {}
  for i = 1, total do
    parts[i] = PROTO .. mtype .. id .. ":" .. i .. "/" .. total .. ":" .. pieces[i]
  end
  return parts
end

-- lane: "urgent" | "normal" (default) | "bulk"
function Comm:Send(mtype, payload, lane)
  if not NS.DB:GuildName() then return false end
  local parts = Comm.Encode(mtype, payload)
  if not parts then
    NS:Log("comm", "message too large, dropped (", mtype, ", ", #payload, " bytes)")
    return false
  end
  if self.capture then
    for _, p in ipairs(parts) do table.insert(self.capture, p) end
    return true
  end
  local q = lanes[lane or "normal"] or lanes.normal
  for _, p in ipairs(parts) do q[#q + 1] = p end
  self:Pump()
  return true
end

-- Result codes that mean the message itself is invalid (retrying can't help).
local BAD_MESSAGE = { [1] = true, [2] = true, [4] = true, [7] = true }
local failStreak = 0
local retryHead, retryCount = nil, 0

function Comm.ResultName(code)
  local e = Enum and Enum.SendAddonMessageResult
  if type(e) == "table" then
    for k, v in pairs(e) do if v == code then return k .. " " .. tostring(code) end end
  end
  return "code " .. tostring(code)
end

local function sendRaw(msg)
  local send = C_ChatInfo and C_ChatInfo.SendAddonMessage
  if type(send) ~= "function" then return -1 end
  local ok, result = pcall(send, PREFIX, msg, "GUILD")
  if not ok then
    NS:Log("comm", "send error: ", result)
    return -1
  end
  if result == nil or result == true then return 0 end
  if result == false then return -1 end
  return tonumber(Clean(result)) or 0
end

local function chatLocked()
  local f = C_ChatInfo and C_ChatInfo.InChatMessagingLockdown
  return f and NS.Read(f) == true
end

function Comm:Hold(seconds, why)
  heldUntil = GetTime() + seconds
  if heldReason ~= why then NS:Log("comm", "holding sends ", seconds, "s: ", why, " (", self:Queued(), " queued)") end
  heldReason = why
end

-- Called when a lockdown may have ended (zone change, combat end...).
function Comm:Release(why)
  if heldUntil > GetTime() then
    NS:Log("comm", "released hold: ", why)
    heldUntil = 0
    heldReason = nil
  end
  if self:Queued() > 0 then self:Pump() end
end

function Comm:Pump()
  if pumping then return end
  pumping = true
  local function step()
    local now = GetTime()
    if NS:IsPaused() then C_Timer.After(5, step) return end
    if now < heldUntil then C_Timer.After(math.min(5, heldUntil - now), step) return end
    if Comm:Queued() > 0 and chatLocked() then
      Comm:Hold(LOCK_RETRY, "chat messaging lockdown")
      C_Timer.After(5, step)
      return
    end
    local queue = nextLane()
    while queue and tokens >= 1 do
      local result = sendRaw(queue[1])
      Comm.stats.results[result] = (Comm.stats.results[result] or 0) + 1
      if result == 0 then
        failStreak = 0
        table.remove(queue, 1)
        tokens = tokens - 1
        Comm.stats.sent = Comm.stats.sent + 1
        queue = nextLane()
      elseif result == 3 or result == 8 then -- throttled: wait for tokens
        Comm.stats.throttled = Comm.stats.throttled + 1
        tokens = 0
        break
      elseif result == 11 then -- addon message lockdown (instances, encounters)
        Comm.stats.locked = Comm.stats.locked + 1
        Comm:Hold(LOCK_RETRY, "addon message lockdown (result 11)")
        break
      elseif result == 10 then -- not in a guild
        NS:Log("comm", "not in a guild: dropping ", Comm:Queued(), " queued parts")
        for _, lane in ipairs(LANE_ORDER) do wipe(lane) end
        break
      elseif BAD_MESSAGE[result] then -- our bug: this message can never send
        table.remove(queue, 1)
        queue = nextLane()
        Comm.stats.failed = Comm.stats.failed + 1
        NS:Log("ERROR", "send rejected: ", Comm.ResultName(result), "; dropped one part")
      else -- anything else (general error, unknown code): keep it and retry later
        Comm.stats.failed = Comm.stats.failed + 1
        failStreak = failStreak + 1
        if retryHead == queue[1] then retryCount = retryCount + 1 else retryHead, retryCount = queue[1], 1 end
        NS:Log("comm", "send failed: ", Comm.ResultName(result), " (streak ", failStreak, ", try ", retryCount, ")")
        if retryCount >= 5 then table.remove(queue, 1); retryHead = nil end
        if failStreak >= 5 and not Comm.warned then
          Comm.warned = true
          NS:Print("|cffff5555Guild sync can't send right now|r (", Comm.ResultName(result), "). It keeps retrying.")
        end
        Comm:Hold(math.min(120, 10 * failStreak), "send failed: " .. Comm.ResultName(result))
        break
      end
    end
    if Comm:Queued() > 0 or tokens < SEND_BURST then
      C_Timer.After(SEND_EVERY, function()
        tokens = math.min(SEND_BURST, tokens + 1)
        step()
      end)
      return
    end
    pumping = false
  end
  step()
end

------------------------------------------------------------------------
-- Incoming
------------------------------------------------------------------------
local buffers, rates = {}, {}

function Comm:Reject(why, sender)
  self.stats.rejected = self.stats.rejected + 1
  NS:Log("reject", tostring(sender), ": ", why)
  return false, why
end

local function rateOK(sender)
  local now = GetTime()
  local r = rates[sender]
  if not r or now - r.start > RATE_WINDOW then
    r = { start = now, n = 0 }
    rates[sender] = r
  end
  r.n = r.n + 1
  return r.n <= RATE_MAX
end

-- Entry point for CHAT_MSG_ADDON. Returns true, or false + reason.
function Comm:OnAddonMessage(prefix, text, channel, sender)
  prefix, text, channel, sender = Clean(prefix), Clean(text), Clean(channel), Clean(sender)
  if prefix ~= PREFIX then return false, "other addon" end
  if channel ~= "GUILD" then return self:Reject("not the guild channel (" .. tostring(channel) .. ")", sender) end
  if type(text) ~= "string" or type(sender) ~= "string" or sender == "" then return self:Reject("bad message", sender) end
  if NS.Sync:IsMe(sender) then
    NS.Sync:OnOwnEcho(text, sender)
    return false, "own message"
  end
  if not rateOK(sender) then return self:Reject("sending too fast", sender) end
  if not NS.Sync:InGuildRoster(sender) then return self:Reject("not in guild roster", sender) end

  local proto, mtype, mid, part, total, body = text:match("^(%d+)(%u)([%w]+):(%d+)/(%d+):(.*)$")
  if not proto then return self:Reject("malformed header", sender) end
  proto, part, total = tonumber(proto), tonumber(part), tonumber(total)
  if proto ~= PROTO then
    if proto > PROTO and not self.warnedProto then
      self.warnedProto = true
      NS:Print("A guildmate has a newer Not Shit Hitlist. Update to keep syncing.")
    end
    return self:Reject("protocol " .. proto, sender)
  end
  if #mid > 8 or part < 1 or total < 1 or total > MAX_PARTS or part > total then
    return self:Reject("bad part numbers", sender)
  end
  self.stats.received = self.stats.received + 1

  local payload = body
  if total > 1 then
    local key = sender .. "\0" .. mid
    local buf = buffers[key]
    local now = GetTime()
    for k, b in pairs(buffers) do if now - b.t > 60 then buffers[k] = nil end end
    if not buf then
      local open = 0
      for k in pairs(buffers) do if k:sub(1, #sender + 1) == sender .. "\0" then open = open + 1 end end
      if open >= 12 then return self:Reject("too many unfinished messages", sender) end
      buf = { t = now, total = total, got = 0, parts = {}, mtype = mtype }
      buffers[key] = buf
    end
    if buf.total ~= total or buf.mtype ~= mtype then
      buffers[key] = nil
      return self:Reject("inconsistent parts", sender)
    end
    if not buf.parts[part] then
      buf.parts[part] = body
      buf.got = buf.got + 1
    end
    if buf.got < total then return true end
    buffers[key] = nil
    payload = table.concat(buf.parts)
  end
  return NS.Sync:OnMessage(mtype, payload, sender)
end

function Comm:OnLogin()
  local ok, res = pcall(C_ChatInfo.RegisterAddonMessagePrefix, PREFIX)
  NS:Log("comm", "register prefix ", PREFIX, ": ", tostring(ok), " ", tostring(Clean(res)))
  NS:On("CHAT_MSG_ADDON", function(_, prefix, text, channel, sender)
    if Clean(prefix) == PREFIX then Comm:OnAddonMessage(prefix, text, channel, sender) end
  end)
  local function release(event) Comm:Release(event) end
  NS:On("PLAYER_REGEN_ENABLED", release)
  NS:On("ZONE_CHANGED_NEW_AREA", release)
  NS:On("ENCOUNTER_END", release)
  NS:On("ADDON_RESTRICTION_STATE_CHANGED", release)
end
