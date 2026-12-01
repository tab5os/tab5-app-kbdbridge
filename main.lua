-- Keyboard Bridge (M6, M8). Start it, pair "Tab5 Keyboard" from the computer
-- or phone, then type into the area on the right: every key goes to the host.
-- Alt shortcuts still belong to the Tab5 (Alt+Tab, Alt+Q...); Esc twice
-- leaves the typing area. While on, it holds screen and net wake locks so
-- the link stays up.
-- Two targets: Bluetooth (Ctrl+B; tb.bridge for keys, tb.ble's HID device for
-- the pointer, media keys and host switching) and USB-C (Ctrl+U; tb.usbdev).
-- One macro list for both (data:/macros.txt), played into whichever is live.
local ui     = require "tb.ui"
local apps   = require "tb.apps"
local bridge = require "tb.bridge"
local power  = require "tb.power"
local timer  = require "tb.timer"
local fs     = require "tb.fs"
local ble    = require "tb.ble"         -- M8: pointer, media keys, hosts (the bridge's HID device)
local usbdev = require "tb.usbdev"      -- M8.4: the USB target (USB-C device mode)

local s = ui.state{ state = "", short = "", detail = "", echo = "", usb = "", macros = "", hosts = "" }

-- Set a state value only when it changed (every set repaints the bound widgets).
local function set(k, v)
  if s[k] ~= v then s[k] = v end
end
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

-- ---- Bluetooth HID device (M8) ----------------------------------------------------
-- tb.bridge starts it; a built-in app may drive it through tb.ble.
local hdev = ble.hid_device()
local function ble_connected() local b = bridge.status() return b.connected and b.encrypted end

local function hosts_text()
  local hs = hdev:hosts() or {}
  if #hs == 0 then return "Hosts: none paired yet" end
  local t = {}
  for _, h in ipairs(hs) do
    t[#t + 1] = string.format("%d  %s%s%s", h.index + 1, h.addr, h.connected and " · connected" or "",
                              h.selected and " · only this one" or "")
  end
  return "Hosts:\n" .. table.concat(t, "\n")
end

-- ---- USB target (M8.4) -------------------------------------------------------------
-- The USB-C cable makes the Tab5 a USB keyboard (plus media keys). While it is
-- on, the USB console and audio are off (the shell shows USB-DEV); Stop gives
-- them back.
local usb = { dev = nil, lock = nil }
local pad_sens = { { name = "Slow", k = 0.35 }, { name = "Normal", k = 0.6 }, { name = "Fast", k = 1.0 } }
local sens_i = 2

-- ---- macros (both targets) -----------------------------------------------------------
-- data:/macros.txt, one per line "1 = text{Enter}" (digit 1-9, then the macro:
-- text plus {Enter} {Tab} {Esc} {Ctrl+c} {Cmd+v} {F5} {wait 200}; "\n" is
-- Enter too). Ctrl+digit (outside the typing area) or the palette plays one;
-- the field plays or saves free text.
local macros = {}
local MACRO_FILE = "data:/macros.txt"
local DEFAULT_MACROS = "1 = Hello from Tab5{Enter}\n2 = {Cmd+Space}{wait 300}TextEdit{Enter}\n"

local function load_macros()
  macros = {}
  local ok, text = pcall(fs.read, MACRO_FILE)
  if not ok or not text then
    pcall(fs.write, MACRO_FILE, DEFAULT_MACROS)
    text = DEFAULT_MACROS
  end
  local names = {}
  for line in text:gmatch("[^\n]+") do
    local d, m = line:match("^%s*(%d)%s*=%s*(.-)%s*$")
    if d and m ~= "" then
      macros[tonumber(d)] = m
      names[#names + 1] = "Ctrl+" .. d .. "  " .. (#m > 28 and m:sub(1, 28) .. "…" or m)
    end
  end
  set("macros", #names > 0 and ("Macros:\n" .. table.concat(names, "\n")) or "No macros yet: type one below, then Save")
end

local function save_macro(text)
  local slot
  for d = 1, 9 do if not macros[d] then slot = d break end end
  if not slot then return nil end
  macros[slot] = text
  local lines = {}
  for d = 1, 9 do if macros[d] then lines[#lines + 1] = d .. " = " .. macros[d] end end
  pcall(fs.write, MACRO_FILE, table.concat(lines, "\n") .. "\n")
  load_macros()
  return slot
end

-- The macro syntax as tb.ble HID macro steps: "text", {key, mods}, {delay}.
local function ble_steps(m)
  m = m:gsub("\\n", "{Enter}")
  local steps, i = {}, 1
  while i <= #m do
    local a, b, tok = m:find("{([^}]+)}", i)
    if not a then steps[#steps + 1] = m:sub(i) break end
    if a > i then steps[#steps + 1] = m:sub(i, a - 1) end
    local ms = tok:match("^wait%s+(%d+)$")
    if ms then
      steps[#steps + 1] = { delay = tonumber(ms) }
    else
      local parts = {}
      for p in tok:gmatch("[^+]+") do parts[#parts + 1] = p end
      local key = table.remove(parts)
      for k, p in ipairs(parts) do parts[k] = p:lower() end
      steps[#steps + 1] = { key = key, mods = #parts > 0 and table.concat(parts, "+") or nil }
    end
    i = b + 1
  end
  return steps
end

-- Into the USB host if the USB target is on, else the Bluetooth host.
local function play(m)
  if not m then return end
  if usb.dev then
    local ok, err = usb.dev:type((m:gsub("\\n", "{Enter}")))
    s.echo = ok and ("Playing into USB: " .. m) or ("Macro: " .. tostring(err))
  elseif ble_connected() then
    local ok, err = hdev:macro(ble_steps(m))
    s.echo = ok and ("Playing into Bluetooth: " .. m) or ("Macro: " .. tostring(err))
  else
    s.echo = "Macro: no host connected (pair over Bluetooth, or Ctrl+U for USB)"
  end
end

-- ---- status ----------------------------------------------------------------------------

local usb_label
local function usb_button(text)
  if text == usb_label or not win then return end
  usb_label = text
  for _, id in ipairs({ "usb", "usb2" }) do
    local b = win:find(id)
    if b then b:set_text(text) end
  end
end

local function usb_refresh()
  if not usb.dev then
    if not s.usb:match("^USB%-C: off %(") then set("usb", "USB-C: off") end
    usb_button("USB")
    return
  end
  local st = usb.dev:status()
  if st.mode ~= "device" then
    usb.dev = nil
    if usb.lock then power.unlock(usb.lock); usb.lock = nil end
    bridge.usb(false)
    usb_button("USB")
    set("usb", "USB-C: off (" .. (st.error ~= "" and st.error or "back to the USB console") .. ")")
    return
  end
  usb_button("Stop USB")
  set("usb", string.format("USB-C: %s · %d key%s%s", st.mounted and "typing into the computer" or
    "waiting for the computer…", st.keys, st.keys == 1 and "" or "s", (usb.dev:leds() & 2) ~= 0 and " · Caps Lock" or ""))
end

local toggle_label
local function refresh()
  local b = bridge.status()
  local st, short
  if not b.on then st, short = "Off — Ctrl+B pairs over Bluetooth, Ctrl+U types over the USB-C cable", "Off"
  elseif b.connected and b.encrypted then
    st = "Typing into " .. (b.peer ~= "" and b.peer or "the host")
    short = "Typing: Bluetooth"
  elseif b.connected then st, short = "Pairing with " .. b.peer .. "…", "Pairing…"
  elseif b.advertising then st, short = "Waiting: pick \"Tab5 Keyboard\" in the computer's Bluetooth settings", "Waiting for a host"
  elseif not b.ble then st, short = "Starting Bluetooth…", "Starting…"
  else st, short = "Starting…", "Starting…" end
  if usb.dev then short = "Typing: USB-C" end
  set("state", st)
  set("short", short)
  set("detail", string.format("%d key%s · %d reports · %d dropped%s%s", b.keys, b.keys == 1 and "" or "s", b.reports, b.dropped,
    b.boot_protocol and " · boot protocol" or "", (b.leds & 2) ~= 0 and " · Caps Lock" or ""))
  local label = b.on and "Stop" or "Start"
  if label ~= toggle_label then
    toggle_label = label
    win:find("toggle"):set_text(label)
    local t2 = win:find("toggle2")
    if t2 then t2:set_text(label) end
  end
  if b.on then
    local ok, t = pcall(hosts_text)
    if ok then set("hosts", t) end
  else
    set("hosts", "")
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

local function usb_toggle()
  if usb.dev then
    usb.dev:close()
    usb.dev = nil
    if usb.lock then power.unlock(usb.lock); usb.lock = nil end
    bridge.usb(false)
  else
    set("usb", "USB-C: switching…")
    local dev, err = usbdev.device{ hid = { "keyboard", "consumer" }, cdc = true, name = "Tab5 Keyboard" }
    if not dev then
      set("usb", "USB-C: couldn't start: " .. tostring(err))
      return
    end
    usb.dev = dev
    usb.lock = power.lock("screen")
    bridge.usb(true)
    win:find("keys"):focus()
  end
  usb_refresh()
end

local function on_key(_, key, text)
  -- Keys reach here only while no host is connected (or the bridge is off).
  echo[#echo + 1] = (#text == 1) and text or ("[" .. text .. "]")
  if #echo > 60 then table.remove(echo, 1) end
  s.echo = "Not sent (no host connected): " .. table.concat(echo)
end

-- Tap-pad: a tap moves the pointer toward the tap; farther from the centre moves farther.
local function pad_press(c, x, y)
  if not ble_connected() then s.echo = "Pointer: pair a Bluetooth host first" return end
  local w, h = c:size()
  local k = pad_sens[sens_i].k
  hdev:move(math.floor((x - w / 2) * k), math.floor((y - h / 2) * k))
end

local function pad_draw(c, w, h)
  c:clear("surface")
  c:rect(1, 1, w - 2, h - 2, "border", 1, 8)
  c:line(w / 2 - 10, h / 2, w / 2 + 10, h / 2, "dim", 1)
  c:line(w / 2, h / 2 - 10, w / 2, h / 2 + 10, "dim", 1)
  c:text(w / 2, 12, "Tap to move the pointer · " .. pad_sens[sens_i].name, "dim", "small", "ct")
end

-- A consumer-page usage (0xCD play/pause, 0xE9 volume up...) into whichever host is live.
local function send_media(code)
  if usb.dev then usb.dev:consumer(code)
  elseif ble_connected() then hdev:media(code)
  else s.echo = "Media keys: no host connected" end
end

local function hid(fn)
  return function()
    if ble_connected() then fn() else s.echo = "Pointer: pair a Bluetooth host first" end
  end
end

local function next_host()
  if not bridge.status().on then s.echo = "Start Bluetooth first (Ctrl+B)" return end
  local hs = hdev:hosts() or {}
  local sel = -1
  for _, h in ipairs(hs) do if h.selected then sel = h.index end end
  local nxt = (#hs == 0 or sel + 1 >= #hs) and -1 or sel + 1
  hdev:select(nxt)
  s.echo = #hs == 0 and "No paired hosts yet" or nxt < 0 and "Any paired host may connect"
           or ("Typing into host " .. (nxt + 1) .. " only")
  set("hosts", hosts_text())
end

local function save_field()
  local f = win:find("macro"):text() or ""
  if f == "" then s.echo = "Type a macro in the field first" return end
  local d = save_macro(f)
  s.echo = d and ("Saved as Ctrl+" .. d) or "Macro slots 1-9 are full (Edit macros in the palette)"
end

load_macros()

local compact = false

win = ui.window{ title = "Keyboard Bridge",
  on_resize = function(_, w)
    local c = w > 0 and w < 900               -- the status column needs ~440 px beside the typing area
    if c == compact then return end
    compact = c
    -- Narrow: the status column hides; a one-line status with Start / USB tops the typing area.
    win:find("split").left:hide(c)
    win:find("chead"):hide(not c)
    win:find("pad"):hide(c)
    win:find("ptr"):hide(c)
    win:find("save"):hide(c)
  end,
  ui.split{ id = "split", ratio = 0.37,
    ui.column{ grow = 1,
      ui.text{ "Keyboard Bridge", style = "title" },
      ui.text{ s.bind.state, wrap = true },
      ui.text{ s.bind.detail, style = "small", wrap = true },
      ui.row{
        ui.button{ id = "toggle", "Start", key = "Ctrl+B", hint = "Ctrl+B", on_press = toggle },
        ui.button{ id = "usb", "USB", key = "Ctrl+U", hint = "Ctrl+U", on_press = usb_toggle },
      },
      ui.text{ s.bind.usb, style = "small", wrap = true },
      ui.text{ s.bind.hosts, style = "small", wrap = true },
      ui.text{ s.bind.macros, style = "small", wrap = true },
      ui.text{ "Esc twice leaves the typing area; Alt shortcuts stay on the Tab5.", style = "small", wrap = true },
    },
    ui.column{ grow = 1,
      ui.row{ id = "chead", hidden = true,
        ui.text{ s.bind.short, grow = 1 },
        ui.button{ id = "toggle2", "Start", on_press = toggle },
        ui.button{ id = "usb2", "USB", on_press = usb_toggle },
      },
      ui.keys{ id = "keys", "Type here to send keys", grow = 1, on_key = on_key },
      ui.text{ s.bind.echo, style = "small", wrap = true },
      ui.canvas{ id = "pad", height = 26, on_draw = pad_draw, on_press = pad_press },
      ui.row{ id = "ptr",
        ui.button{ "Click", on_press = hid(function() hdev:click("left") end) },
        ui.button{ "Right-click", on_press = hid(function() hdev:click("right") end) },
        ui.button{ "Scroll up", on_press = hid(function() hdev:scroll(3) end) },
        ui.button{ "Scroll down", on_press = hid(function() hdev:scroll(-3) end) },
      },
      ui.row{
        ui.button{ "Prev", on_press = function() send_media(0xB6) end },
        ui.button{ "Play/Pause", on_press = function() send_media(0xCD) end },
        ui.button{ "Next", on_press = function() send_media(0xB5) end },
        ui.button{ "Vol -", on_press = function() send_media(0xEA) end },
        ui.button{ "Vol +", on_press = function() send_media(0xE9) end },
      },
      ui.row{
        ui.field{ id = "macro", grow = 1, placeholder = "Macro: text, {Enter}, {Ctrl+c}, {wait 200}",
                  on_submit = function(_, t) if t ~= "" then play(t) end end },
        ui.button{ "Play", key = "Ctrl+P", hint = "Ctrl+P", on_press = function()
          local f = win:find("macro"):text() or ""
          play(f ~= "" and f or macros[1])
        end },
        ui.button{ id = "save", "Save", on_press = save_field },
      },
    },
  },
}

win:command{ id = "next_host", title = "Next paired host", keys = "Ctrl+H", fn = next_host }
win:command{ id = "forget", title = "Forget the paired host…", fn = function()
  if ui.confirm("Forget the host?", "The computer has to pair again.") then bridge.forget(); refresh() end
end }
win:command{ id = "mute", title = "Mute", fn = function() send_media(0xE2) end }
win:command{ id = "speed", title = "Pointer speed: slow / normal / fast", fn = function()
  sens_i = sens_i % #pad_sens + 1
  win:find("pad"):redraw()
  s.echo = "Pointer speed: " .. pad_sens[sens_i].name
end }
win:command{ id = "save_macro", title = "Save the field as a macro", fn = save_field }
win:command{ id = "edit_macros", title = "Edit macros (data:/macros.txt)", keys = "Ctrl+E", fn = function()
  local ok, err = apps.open(MACRO_FILE)
  if not ok and err ~= "cancelled" then s.echo = "Edit macros: " .. tostring(err) end
end }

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
  -- M8.4: the USB target's composite fits the endpoint budget; macros parse.
  local fits, n_in = usbdev.check{ hid = { "keyboard", "consumer" }, cdc = true }
  sc:check("usb_fits", fits, "keyboard+consumer+CDC: " .. n_in .. " IN endpoints")
  load_macros()
  sc:check("macros", macros[1] ~= nil, s.macros)
  -- M8: the same macro as Bluetooth HID steps.
  local st = ble_steps("ab{Ctrl+c}{wait 50}\\n")
  local steps_ok = #st == 4 and st[1] == "ab" and st[2].key == "c" and st[2].mods == "ctrl" and st[3].delay == 50
                   and st[4].key == "Enter"
  sc:check("macro_steps", steps_ok, #st .. " steps for Bluetooth")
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
  local hok, hs = pcall(hosts_text)
  sc:check("hosts", hok, hok and hs or tostring(hs))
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

-- Macros: palette commands with Ctrl+1..9 (outside the typing area, where
-- every key goes to the host).
for d = 1, 9 do
  win:command{ id = "macro" .. d, title = "Play macro " .. d .. " into the connected host", keys = "Ctrl+" .. d,
               fn = function() play(macros[d]) end }
end
-- Status refresh once a second while on screen; the bridge itself runs in the system.
local tick
local function start_tick()
  if not tick then tick = timer.every(1000, function() refresh(); usb_refresh() end) end
end
function on_suspend()
  if tick then timer.cancel(tick) tick = nil end
end
function on_resume()
  load_macros()                 -- macros.txt may have been edited meanwhile
  refresh(); usb_refresh()
  start_tick()
end

usb_refresh()
refresh()
start_tick()
win:find("toggle"):focus()
