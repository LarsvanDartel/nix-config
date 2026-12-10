--!nonstrict
-- cosmos/fleet-dns widget — resolver status glyph; click toggles the bypass, right-click refreshes.

local POLL_MS = 10000
-- An unreachable forwarder costs its whole probe timeout; the 5 s default is too tight.
local RUN_TIMEOUT_MS = 15000

local LOOKS = {
  fleet = { glyph = "shield-check", color = "tertiary", text = "Fleet resolvers" },
  recursing = { glyph = "shield-exclamation", color = "secondary", text = "Fleet unreachable, resolving locally" },
  bypass = { glyph = "shield-off", color = "error", text = "Bypassed to the network's resolvers" },
  down = { glyph = "shield-x", color = "error", text = "Local unbound not answering" },
  unknown = { glyph = "shield-half", color = "on_surface_variant", text = "Status unavailable" },
}

local status = nil
local polling = false
local pollAgain = false
local toggling = false

local function firstLine(text)
  for line in tostring(text or ""):gmatch("[^\r\n]+") do
    local t = noctalia.string.trim(line)
    if t ~= "" then
      return t
    end
  end
  return ""
end

local function state()
  if status == nil then
    return "unknown"
  elseif status.bypass then
    return "bypass"
  elseif not status.unbound then
    return "down"
  end
  for _, f in ipairs(status.forwarders) do
    if type(f.ms) == "number" then
      return "fleet"
    end
  end
  return "recursing"
end

local function render()
  local look = LOOKS[state()]
  barWidget.setGlyph(look.glyph)
  barWidget.setGlyphColor(look.color)

  local rows = { { "DNS", look.text } }
  if status ~= nil then
    for _, f in ipairs(status.forwarders) do
      table.insert(rows, { f.name, type(f.ms) == "number" and `{f.ms} ms` or "unreachable" })
    end
  end
  local bypassed = status ~= nil and status.bypass
  table.insert(rows, { "Click", bypassed and "Restore fleet DNS" or "Bypass for a captive portal" })
  barWidget.setTooltip(rows)
end

local function poll()
  if polling then
    pollAgain = true
    return
  end
  polling = true

  local function finish(data)
    status = type(data) == "table" and type(data.forwarders) == "table" and data or nil
    polling = false
    render()
    if pollAgain then
      pollAgain = false
      poll()
    end
  end

  local ok = noctalia.runAsync({ "fleet-dns", "status" }, function(result)
    if result.exitCode ~= 0 or result.timedOut then
      finish(nil)
    else
      finish(noctalia.json.decode(result.stdout or ""))
    end
  end, RUN_TIMEOUT_MS)
  if not ok then
    finish(nil)
  end
end

function onClick()
  if toggling then
    return
  end
  toggling = true
  local action = (status ~= nil and status.bypass) and "restore" or "bypass"

  local function done(err)
    toggling = false
    if err ~= nil then
      noctalia.notifyError("Fleet DNS", err)
    end
    poll()
  end

  local ok = noctalia.runAsync({ "fleet-dns", action }, function(result)
    if result.exitCode ~= 0 or result.timedOut then
      local err = firstLine(result.stderr)
      done(err ~= "" and err or `{action} failed`)
    else
      done(nil)
    end
  end)
  if not ok then
    done("could not start fleet-dns")
  end
end

function onRightClick()
  poll()
end

function update()
  poll()
end

noctalia.setUpdateInterval(POLL_MS)
render()
poll()
