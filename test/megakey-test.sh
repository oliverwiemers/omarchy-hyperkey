#!/bin/bash

# Tests for the standalone build. Run on Omarchy 4: ./test/megakey-test.sh
# Needs lua and python3 (with libxkbcommon), both part of Omarchy.

set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
unset XDG_CONFIG_HOME XDG_STATE_HOME

pass() { printf 'ok - %s\n' "$1"; }
fail() {
  [[ -n ${2:-} ]] && printf '%s\n' "$2" >&2
  printf 'not ok - %s\n' "$1" >&2
  exit 1
}

assert_equal() {
  local description="$1" expected="$2" actual="$3"
  [[ $actual == "$expected" ]] || fail "$description" "expected: $expected"$'\n'"actual:   $actual"
  pass "$description"
}

for command in lua python3; do
  command -v "$command" >/dev/null || fail "$command is installed"
done

scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

# --- XKB: the keymap Hyprland builds, driven through libxkbcommon itself ------

# The user's xkb directory is megakey's share/xkb here. Its rules include
# Omarchy's from /etc/xkb, which need to be there as on any Omarchy 4 install.
[[ -f /etc/xkb/rules/evdev ]] || fail "Omarchy's XKB rules are in /etc/xkb"

xkb_check() {
  MEGAKEY_XKB="$ROOT/share/xkb" python3 - "$@" <<'PY'
import ctypes, os, sys

layout, options, *keys = sys.argv[1:]
xkb = ctypes.CDLL("libxkbcommon.so.0")
xkb.xkb_context_new.restype = ctypes.c_void_p
xkb.xkb_context_include_path_append.argtypes = [ctypes.c_void_p, ctypes.c_char_p]
xkb.xkb_keymap_new_from_names.restype = ctypes.c_void_p
xkb.xkb_keymap_new_from_names.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_int]
xkb.xkb_keymap_mod_get_index.argtypes = [ctypes.c_void_p, ctypes.c_char_p]
xkb.xkb_state_new.restype = ctypes.c_void_p
xkb.xkb_state_new.argtypes = [ctypes.c_void_p]
xkb.xkb_state_update_key.argtypes = [ctypes.c_void_p, ctypes.c_uint32, ctypes.c_int]
xkb.xkb_state_serialize_mods.restype = ctypes.c_uint32
xkb.xkb_state_serialize_mods.argtypes = [ctypes.c_void_p, ctypes.c_int]
xkb.xkb_state_key_get_one_sym.restype = ctypes.c_uint32
xkb.xkb_state_key_get_one_sym.argtypes = [ctypes.c_void_p, ctypes.c_uint32]
xkb.xkb_keysym_get_name.argtypes = [ctypes.c_uint32, ctypes.c_char_p, ctypes.c_size_t]

class RuleNames(ctypes.Structure):
  _fields_ = [(name, ctypes.c_char_p) for name in ("rules", "model", "layout", "variant", "options")]

# The order libxkbcommon itself uses: the user's directory, then /etc/xkb, then
# the system's. The real ~/.config/xkb is left out so an install can't mask a bug.
context = xkb.xkb_context_new(1 | 2)
for path in (os.environ["MEGAKEY_XKB"], "/etc/xkb", "/usr/share/xkeyboard-config-2", "/usr/share/X11/xkb"):
  if os.path.isdir(path):
    xkb.xkb_context_include_path_append(context, path.encode())
names = RuleNames(b"evdev", b"pc105", layout.encode(), b"", options.encode())
keymap = xkb.xkb_keymap_new_from_names(context, ctypes.byref(names), 0)
if not keymap:
  sys.exit(f"keymap did not compile for {layout} with {options}")
state = xkb.xkb_state_new(keymap)

codes = {"caps": 66, "shift": 50, "t": 28}
bits = {name: 1 << xkb.xkb_keymap_mod_get_index(keymap, name.encode()) for name in ("Shift", "Lock", "Control", "Mod1", "Mod4")}

def held():
  mask = xkb.xkb_state_serialize_mods(state, 1 << 3)
  return "+".join(name for name, bit in bits.items() if mask & bit) or "none"

def sym(key):
  buffer = ctypes.create_string_buffer(64)
  xkb.xkb_keysym_get_name(xkb.xkb_state_key_get_one_sym(state, codes[key]), buffer, 64)
  return buffer.value.decode()

out = []
for step in keys:
  key = step[1:]
  if step[0] == "+":
    out.append(sym(key))
  xkb.xkb_state_update_key(state, codes[key], 1 if step[0] == "+" else 0)
  out.append(held())
print(" ".join(out))
PY
}

assert_xkb() {
  local description="$1" expected="$2" actual
  shift 2
  actual=$(xkb_check "$@") || fail "$description" "$actual"
  assert_equal "$description" "$expected" "$actual"
}

hyper="Shift+Control+Mod1+Mod4"

assert_xkb "Caps Lock holds all four modifiers and lets go of them all" \
  "Hyper_L $hyper none" us omarchy:caps_hyper +caps -caps
assert_xkb "a key pressed with Caps Lock held carries the Hyper modifiers" \
  "Hyper_L $hyper T $hyper $hyper none" us omarchy:caps_hyper +caps +t -t -caps
assert_xkb "Shift + Caps Lock is still the compose key, without locking anything" \
  "Shift_L Shift Multi_key Shift Shift none" us omarchy:caps_hyper +shift +caps -caps -shift
assert_xkb "the Hyper key wins over Omarchy's compose option listed before it" \
  "Hyper_L $hyper none" us omarchy:shift_caps_compose,omarchy:caps_hyper +caps -caps
assert_xkb "the Hyper key works with a second, non-Latin layout" \
  "Hyper_L $hyper none" us,ru omarchy:shift_caps_compose,grp:alts_toggle,omarchy:caps_hyper +caps -caps
assert_xkb "Omarchy's own option still works through megakey's rules" \
  "Caps_Lock Lock Lock Caps_Lock Lock none" us omarchy:shift_caps_compose +caps -caps +caps -caps

# --- The Hyprland toggle file -----------------------------------------------

toggle_load() {
  TOGGLE="$ROOT/share/hypr/hyperkey.lua" KB_OPTIONS="$1" lua - <<'LUA'
local set, tap = nil, false
hl = {
  get_config = function(key)
    assert(key == "input.kb_options", "reads kb_options")
    return os.getenv("KB_OPTIONS")
  end,
  config = function(config) set = config.input.kb_options end,
  on = function(event) tap = event == "input.keyboard.key" end,
}
dofile(os.getenv("TOGGLE"))
print(("[%s] [%s]"):format(set or "unchanged", tap and "tap" or "no tap"))
LUA
}

assert_equal "the option joins Omarchy's default kb_options" \
  "[omarchy:shift_caps_compose,omarchy:caps_hyper] [tap]" "$(toggle_load omarchy:shift_caps_compose)"
assert_equal "the option joins kb_options set under Setup > Input" \
  "[omarchy:shift_caps_compose,grp:alts_toggle,omarchy:caps_hyper] [tap]" "$(toggle_load omarchy:shift_caps_compose,grp:alts_toggle)"
assert_equal "the option stands alone when kb_options are empty" "[omarchy:caps_hyper] [tap]" "$(toggle_load "")"
assert_equal "the option is not added twice" "[unchanged] [tap]" "$(toggle_load grp:alts_toggle,omarchy:caps_hyper)"

# Each step is "<keycode> <time_ms> <state>"; prints the Escape states sent.
tap_events() {
  TOGGLE="$ROOT/share/hypr/hyperkey.lua" EVENTS="$1" lua - <<'LUA'
local handler, sent = nil, {}
hl = {
  get_config = function() return "" end,
  config = function() end,
  on = function(_, fn) handler = fn end,
  dsp = { send_key_state = function(args) return args end },
  dispatch = function(args)
    assert(args.mods == "" and args.key == "Escape", "sends a plain Escape")
    table.insert(sent, args.state)
  end,
  timer = function(fn) fn() end,
}
dofile(os.getenv("TOGGLE"))
for keycode, time, state in os.getenv("EVENTS"):gmatch("(%d+) (%d+) (%d+)") do
  handler(tonumber(keycode), tonumber(time), tonumber(state))
end
print(#sent == 0 and "nothing" or table.concat(sent, " "))
LUA
}

caps=66 shift=50 t=28
assert_equal "a quick tap on Caps Lock is Escape" "down up" "$(tap_events "$caps 1000 1 $caps 1120 0")"
assert_equal "a key pressed during the hold makes it Hyper, not a tap" "nothing" "$(tap_events "$caps 1000 1 $t 1050 1 $t 1080 0 $caps 1120 0")"
assert_equal "Shift + Caps Lock composes without sending Escape" "nothing" "$(tap_events "$shift 900 1 $caps 1000 1 $caps 1100 0 $shift 1150 0")"
assert_equal "holding Caps Lock and letting go is not a tap" "nothing" "$(tap_events "$caps 1000 1 $caps 1400 0")"

# --- install, toggle and uninstall in a scratch home ---------------------------

home="$scratch/home"
omarchy="$scratch/omarchy"
mkdir -p "$home/.config/hypr" "$omarchy/default/hypr" "$scratch/stubs"
touch "$home/.config/hypr/hyprland.lua" "$omarchy/default/hypr/toggles.lua"
for stub in omarchy-restart-hyprctl omarchy-notification-send; do
  printf '#!/bin/bash\necho "%s $*" >>"%s/calls"\n' "$stub" "$scratch" >"$scratch/stubs/$stub"
  chmod +x "$scratch/stubs/$stub"
done

in_home() {
  HOME="$home" OMARCHY_PATH="$omarchy" PATH="$scratch/stubs:$home/.local/bin:$PATH" "$@"
}

toggle_file="$home/.local/state/omarchy/toggles/hypr/hyperkey.lua"

in_home "$ROOT/install" >/dev/null
for file in .config/xkb/rules/evdev .config/xkb/symbols/omarchy-hyperkey .local/share/megakey/hypr/hyperkey.lua .local/bin/omarchy-toggle-hyperkey; do
  [[ -f $home/$file ]] || fail "install puts $file in place"
done
cmp -s "$ROOT/share/hypr/hyperkey.lua" "$toggle_file" || fail "install turns the Hyper key on"
grep -q "omarchy-restart-hyprctl" "$scratch/calls" || fail "turning it on reloads Hyprland"
pass "install puts everything in place and turns the Hyper key on"

in_home omarchy-toggle-hyperkey off
[[ ! -e $toggle_file ]] || fail "off removes the toggle file"
in_home omarchy-toggle-hyperkey
[[ -f $toggle_file ]] || fail "toggle turns it back on"
pass "omarchy-toggle-hyperkey turns it off and on"

in_home "$ROOT/uninstall" >/dev/null
[[ ! -e $toggle_file && ! -e $home/.config/xkb && ! -e $home/.local/share/megakey && ! -e $home/.local/bin/omarchy-toggle-hyperkey ]] ||
  fail "uninstall removes everything" "$(cd "$home" && find . -type f)"
pass "uninstall turns it off and removes everything"

in_home "$ROOT/install" --no-enable >/dev/null
[[ ! -e $toggle_file ]] || fail "--no-enable leaves the Hyper key off"
in_home "$ROOT/uninstall" >/dev/null
pass "--no-enable installs without turning it on"

mkdir -p "$home/.config/xkb/rules"
echo "// mine" >"$home/.config/xkb/rules/evdev"
if in_home "$ROOT/install" >/dev/null 2>&1; then
  fail "install leaves a rules file of the user's own alone"
fi
[[ $(cat "$home/.config/xkb/rules/evdev") == "// mine" ]] || fail "install leaves a rules file of the user's own alone"
in_home "$ROOT/uninstall" >/dev/null
[[ -f $home/.config/xkb/rules/evdev ]] || fail "uninstall leaves a rules file of the user's own alone"
pass "a rules file of the user's own is never replaced or removed"
