-- The Hyper key (omarchy-toggle-hyperkey). Caps Lock held is Super + Ctrl + Alt +
-- Shift at once, a plane left free for your own hotkeys (o.bind("HYPER + T", ...)).
-- Tapped on its own, it's Escape. Shift + Caps Lock stays the compose key.
--
-- Toggles load after ~/.config/hypr/input.lua, so the option joins whatever
-- kb_options are set there, and coming last, it wins over any other option that
-- remaps Caps Lock.
local kb_options = hl.get_config("input.kb_options") or ""

if not ("," .. kb_options .. ","):find(",omarchy:caps_hyper,", 1, true) then
  hl.config({
    input = {
      kb_options = kb_options == "" and "omarchy:caps_hyper" or kb_options .. ",omarchy:caps_hyper",
    },
  })
end

-- XKB has no tap, so the tap is timed here: Caps Lock pressed with nothing else
-- held, let go within tap_ms, with no other key pressed in between. Set
-- omarchy_hyperkey_escape = false near the top of ~/.config/hypr/hyprland.lua to
-- have a tap do nothing.
if _G.omarchy_hyperkey_escape ~= false then
  local caps_lock = 66 -- XKB keycodes are evdev codes plus 8
  local tap_ms = 300
  -- A key whose release was never seen, say across a VT switch, stops counting
  -- as held after this long, so it can't keep every tap from being one.
  local stale_ms = 10000

  local held = {}
  local caps_down_at = nil

  local function anything_held(now)
    for keycode, since in pairs(held) do
      local age = now - since
      if age >= 0 and age < stale_ms then
        return true
      end
      held[keycode] = nil
    end
    return false
  end

  -- Same down/up split as the clipboard shortcuts in bindings/clipboard.lua, and
  -- like them it reaches focused layer-shell surfaces such as Omarchy's menu.
  local function send_escape()
    hl.dispatch(hl.dsp.send_key_state({ mods = "", key = "Escape", state = "down" }))

    hl.timer(function()
      hl.dispatch(hl.dsp.send_key_state({ mods = "", key = "Escape", state = "up" }))
    end, { timeout = 50, type = "oneshot" })
  end

  hl.on("input.keyboard.key", function(keycode, time_ms, state)
    if state == 1 then
      if keycode == caps_lock then
        caps_down_at = not anything_held(time_ms) and time_ms or nil
      else
        caps_down_at = nil
        held[keycode] = time_ms
      end
    elseif state == 0 then
      if keycode == caps_lock then
        local tapped = caps_down_at and time_ms - caps_down_at < tap_ms
        caps_down_at = nil
        if tapped then
          send_escape()
        end
      else
        held[keycode] = nil
      end
    end
  end)
end
