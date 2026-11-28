-- Keyboard Bridge (M6). Start it, pair "Tab5 Keyboard" from the computer or
-- phone, then type into the area on the right: every key goes to the host.
-- Alt shortcuts still belong to the Tab5 (Alt+Tab, Alt+Q...); Esc twice
-- leaves the typing area. While on, it holds screen and net wake locks so
-- the link stays up.
local ui     = require "tb.ui"
local bridge = require "tb.bridge"
local power  = require "tb.power"
local timer  = require "tb.timer"
local ble    = require "tb.ble"     -- M8: pointer, media keys, macros, hosts (the bridge's HID device)

local s = ui.state{ state = "", detail = "", echo = "", hosts = "" }
local locks = {}
local echo = {}
local win

local function hold(on)
  if on and #locks == 0 then
    locks[1] = power.lock("screen")
    locks[2] = power.lock("net")
  elseif not on then
    for _, h in ipairs(locks) do power.unlock(h) end
    locks = {}
  end
end

local function refresh()
  local b = bridge.status()
  local st
  if not b.on then st = "Off"
  elseif b.connected and b.encrypted then st = "Typing into " .. (b.peer ~= "" and b.peer or "the host")
  elseif b.connected then st = "Pairing with " .. b.peer .. "..."
  elseif b.advertising then st = "Waiting: pair \"Tab5 Keyboard\" in the computer's Bluetooth settings"
  elseif not b.ble then st = "Starting Bluetooth..."
  else st = "Starting..." end
  s.state = st
  s.detail = string.format("Keys sent %d · reports %d · dropped %d%s%s", b.keys, b.reports, b.dropped,
    b.boot_protocol and " · boot protocol" or "", (b.leds & 2) ~= 0 and " · Caps Lock on the host" or "")
  win:find("toggle"):set_text(b.on and "Stop" or "Start")
  if b.on then
    local ok, t = pcall(hosts_text)
    if ok then s.hosts = t end
  else
    s.hosts = ""
  end
  return b
end

local function toggle()
  local b = bridge.status()
  if b.on then
    bridge.stop()
    hold(false)
  else
    s.state = "Starting..."
    local ok, err = bridge.start()
    if not ok then s.state = "Couldn't start: " .. tostring(err) else hold(true) end
    win:find("keys"):focus()
  end
  refresh()
end

local function on_key(_, key, text)
  -- Keys reach here only while no host is connected (or the bridge is off).
  echo[#echo + 1] = (#text == 1) and text or ("[" .. text .. "]")
  if #echo > 60 then table.remove(echo, 1) end
  s.echo = "Not sent (no host connected): " .. table.concat(echo)
end

-- M8: the pointer, media keys, macros and hosts: the rest of the bridge's
-- HID device (tb.bridge starts it; a built-in app may drive it through tb.ble).
local hdev = ble.hid_device()
local function connected() local b = bridge.status() return b.connected and b.encrypted end
local MACRO_FILE = "data:/macros.txt"
local macros = {}

local function load_macros()
  local fs = require "tb.fs"
  local ok, text = pcall(fs.read, MACRO_FILE)
  macros = {}
  if ok and text then
    for line in text:gmatch("[^\n]+") do macros[#macros + 1] = line end
  end
  if #macros == 0 then macros = { "Hello from the Tab5 Keyboard Bridge" } end
end

local function save_macros()
  pcall(require("tb.fs").write, MACRO_FILE, table.concat(macros, "\n") .. "\n")
end

local function play(text)
  if not connected() then s.echo = "Macro: no host connected" return end
  -- "\n" in a macro line is Enter.
  local ok, err = hdev:type((text:gsub("\\n", "\n")))
  s.echo = ok and ("Playing: " .. text) or ("Macro: " .. tostring(err))
end

-- Tap-pad: a tap moves the pointer toward the tap; farther from the centre moves farther.
local function pad_press(c, x, y)
  if not connected() then s.echo = "Pointer: no host connected" return end
  local w, h = c:size()
  hdev:move(math.floor((x - w / 2) * 0.6), math.floor((y - h / 2) * 0.6))
end

local function pad_draw(c, w, h)
  c:clear("surface")
  c:rect(1, 1, w - 2, h - 2, "border", 1, 8)
  c:line(w / 2 - 10, h / 2, w / 2 + 10, h / 2, "dim", 1)
  c:line(w / 2, h / 2 - 10, w / 2, h / 2 + 10, "dim", 1)
  c:text(w / 2, 12, "Tap to move the pointer", "dim", "small", "ct")
end

local function hosts_text()
  local hs = hdev:hosts() or {}
  if #hs == 0 then return "Hosts: none paired yet" end
  local t = {}
  for _, h in ipairs(hs) do
    t[#t + 1] = string.format("%d %s%s%s", h.index + 1, h.addr, h.connected and " (connected)" or "", h.selected and " *" or "")
  end
  return "Hosts: " .. table.concat(t, ", ")
end

load_macros()

win = ui.window{ title = "Keyboard Bridge",
  ui.split{ ratio = 0.36,
    ui.column{ grow = 1,
      ui.text{ "Keyboard Bridge", style = "title" },
      ui.text{ s.bind.state, wrap = true },
      ui.text{ s.bind.detail, style = "small", wrap = true },
      ui.row{
        ui.button{ id = "toggle", "Start", key = "Ctrl+B", hint = "Ctrl+B", on_press = toggle },
        ui.button{ "Forget host", on_press = function()
          if ui.confirm("Forget the host?", "The computer has to pair again.") then bridge.forget(); refresh() end
        end },
      },
      ui.text{ "Pair once: on the computer open Bluetooth settings and pick \"Tab5 Keyboard\". "
               .. "Esc twice leaves the typing area; Alt shortcuts stay on the Tab5.", style = "small", wrap = true },
    },
    ui.column{ grow = 1,
      ui.keys{ id = "keys", "Typing area: keys typed here go to the paired computer", grow = 1, on_key = on_key },
      ui.text{ s.bind.echo, style = "small", wrap = true },
      ui.canvas{ id = "pad", height = 30, on_draw = pad_draw, on_press = pad_press },
      ui.row{
        ui.button{ "Click", on_press = function() if connected() then hdev:click("left") end end },
        ui.button{ "Right click", on_press = function() if connected() then hdev:click("right") end end },
        ui.button{ "Scroll up", on_press = function() if connected() then hdev:scroll(3) end end },
        ui.button{ "Scroll down", on_press = function() if connected() then hdev:scroll(-3) end end },
        ui.button{ "Play/pause", on_press = function() if connected() then hdev:media("play") end end },
      },
      ui.row{
        ui.field{ id = "macro", grow = 1, placeholder = "macro text (Enter plays it; \\n = Enter)",
                  on_submit = function(_, t) if t ~= "" then play(t) end end },
        ui.button{ "Play saved", key = "Ctrl+P", hint = "Ctrl+P", on_press = function()
          local f = win:find("macro"):text() or ""
          play(f ~= "" and f or macros[1])
        end },
        ui.button{ "Save", on_press = function()
          local f = win:find("macro"):text() or ""
          if f ~= "" then table.insert(macros, 1, f) save_macros() s.echo = "Saved macro" end
        end },
      },
      ui.row{
        ui.text{ s.bind.hosts, style = "small", grow = 1 },
        ui.button{ "Next host", key = "Ctrl+H", hint = "Ctrl+H", on_press = function()
          local hs = hdev:hosts() or {}
          local sel = -1
          for _, h in ipairs(hs) do if h.selected then sel = h.index end end
          local nxt = (#hs == 0 or sel + 1 >= #hs) and -1 or sel + 1
          hdev:select(nxt)
          s.echo = nxt < 0 and "Any paired host may connect" or ("Typing into host " .. (nxt + 1) .. " only")
          s.hosts = hosts_text()
        end },
      },
    },
  },
}

local function selfcheck()
  local sc = require("tb.selfcheck").new()
  local function u(ch, ctrl)
    local usage, mods = bridge.usage(ch, ctrl)
    return usage, mods
  end
  local cases = { { "a", 0x04, 0 }, { "A", 0x04, 2 }, { "1", 0x1E, 0 }, { "!", 0x1E, 2 }, { "0", 0x27, 0 },
                  { "?", 0x38, 2 }, { " ", 0x2C, 0 }, { "Enter", 0x28, 0 }, { "Esc", 0x29, 0 }, { "Up", 0x52, 0 } }
  local bad = {}
  for _, c in ipairs(cases) do
    local usage, mods = u(c[1])
    if usage ~= c[2] or mods ~= c[3] then bad[#bad + 1] = c[1] end
  end
  local cu, cm = u("c", true)
  if cu ~= 0x06 or cm ~= 1 then bad[#bad + 1] = "Ctrl+c" end
  sc:check("hid_map", #bad == 0, #bad == 0 and (#cases + 1) .. " keys" or ("wrong: " .. table.concat(bad, " ")))
  local was_on = bridge.status().on
  local settings = require "tb.settings"
  local ble_was_on = settings.ble().on
  local ok, err = bridge.start()
  sc:check("start", ok, ok and "" or tostring(err))
  local b
  for _ = 1, 50 do
    timer.sleep(100)
    b = bridge.status()
    if b.advertising or b.connected then break end
  end
  sc:check("advertise", b.advertising or b.connected, b.connected and ("connected " .. b.peer) or
           (b.advertising and "advertising as \"Tab5 Keyboard\"" or ("ble=" .. tostring(b.ble) .. " err=" .. b.last_err)))
  sc:check("attached", b.attached, "keys from this window are forwarded")
  if b.connected and b.encrypted then
    sc:pass("host", "paired host " .. b.peer .. " (type on the keyboard to see it arrive)")
  else
    sc:skip("host", "no paired computer connected")
  end
  if not was_on then
    bridge.stop()
    timer.sleep(200)
    sc:check("stop", not bridge.status().on and not bridge.status().advertising, "")
    if not ble_was_on then settings.ble_enable(false) end      -- leave Bluetooth as it was
  end
  refresh()
  return sc:done()
end

function on_command(id)
  if id == "selfcheck" then selfcheck() end
end

refresh()
timer.every(1000, refresh)
win:find("toggle"):focus()
