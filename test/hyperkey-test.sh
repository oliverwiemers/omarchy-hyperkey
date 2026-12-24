#!/bin/bash

# Tests for the standalone build. Run on Omarchy 4: ./test/hyperkey-test.sh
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

# The user's xkb directory is omarchy-hyperkey's share/xkb here. Its rules include
# Omarchy's from /etc/xkb, which need to be there as on any Omarchy 4 install.
[[ -f /etc/xkb/rules/evdev ]] || fail "Omarchy's XKB rules are in /etc/xkb"

# Each step is +key (press) or -key (release), *lock: Caps Lock locked the way
# Hyprland carries it over into a new keymap, or @N: switch to layout N, which
# may name a variant as in de(neo). Prints what each step leaves.
# With ROUNDTRIP=1 the keymap first goes through the text apps receive.
xkb_check() {
  HYPERKEY_XKB="$ROOT/share/xkb" python3 - "$@" <<'PY'
import ctypes, os, sys

layout, options, *keys = sys.argv[1:]
xkb = ctypes.CDLL("libxkbcommon.so.0")
xkb.xkb_context_new.restype = ctypes.c_void_p
xkb.xkb_context_include_path_append.argtypes = [ctypes.c_void_p, ctypes.c_char_p]
xkb.xkb_keymap_new_from_names.restype = ctypes.c_void_p
xkb.xkb_keymap_new_from_names.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_int]
xkb.xkb_keymap_get_as_string.restype = ctypes.c_char_p
xkb.xkb_keymap_get_as_string.argtypes = [ctypes.c_void_p, ctypes.c_int]
xkb.xkb_keymap_new_from_string.restype = ctypes.c_void_p
xkb.xkb_keymap_new_from_string.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_int, ctypes.c_int]
xkb.xkb_keymap_mod_get_index.argtypes = [ctypes.c_void_p, ctypes.c_char_p]
xkb.xkb_state_new.restype = ctypes.c_void_p
xkb.xkb_state_new.argtypes = [ctypes.c_void_p]
xkb.xkb_state_update_key.argtypes = [ctypes.c_void_p, ctypes.c_uint32, ctypes.c_int]
xkb.xkb_state_update_mask.argtypes = [ctypes.c_void_p] + [ctypes.c_uint32] * 6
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
for path in (os.environ["HYPERKEY_XKB"], "/etc/xkb", "/usr/share/xkeyboard-config-2", "/usr/share/X11/xkb"):
  if os.path.isdir(path):
    xkb.xkb_context_include_path_append(context, path.encode())
parts = [part.rstrip(")").split("(") + [""] for part in layout.split(",")]
names = RuleNames(b"evdev", b"pc105", ",".join(p[0] for p in parts).encode(), ",".join(p[1] for p in parts).encode(), options.encode())
keymap = xkb.xkb_keymap_new_from_names(context, ctypes.byref(names), 0)
if not keymap:
  sys.exit(f"keymap did not compile for {layout} with {options}")
if os.environ.get("ROUNDTRIP"):
  keymap = xkb.xkb_keymap_new_from_string(context, xkb.xkb_keymap_get_as_string(keymap, 1), 1, 0)
  if not keymap:
    sys.exit("the keymap apps receive did not compile")
state = xkb.xkb_state_new(keymap)

codes = {"caps": 66, "shift": 50, "t": 28, "altgr": 108}
bits = {name: 1 << xkb.xkb_keymap_mod_get_index(keymap, name.encode()) for name in ("Shift", "Lock", "Control", "Mod1", "Mod4", "Mod5")}

def held():
  mask = xkb.xkb_state_serialize_mods(state, 1 << 3)
  return "+".join(name for name, bit in bits.items() if mask & bit) or "none"

def sym(key):
  buffer = ctypes.create_string_buffer(64)
  xkb.xkb_keysym_get_name(xkb.xkb_state_key_get_one_sym(state, codes[key]), buffer, 64)
  return buffer.value.decode()

out = []
for step in keys:
  if step == "*lock":
    xkb.xkb_state_update_mask(state, 0, 0, bits["Lock"], 0, 0, 0)
  elif step[0] == "@":
    xkb.xkb_state_update_mask(state, 0, 0, 0, 0, 0, int(step[1:]) - 1)
  else:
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
assert_xkb "the Hyper key works on every later layout, even one that sets Caps Lock itself" \
  "none Hyper_L $hyper none none Hyper_L $hyper none none Hyper_L $hyper none none Shift_L Shift Multi_key Shift Shift none" \
  "us,jp,de(neo),us(colemak)" omarchy:shift_caps_compose,grp:alts_toggle,omarchy:caps_hyper \
  @2 +caps -caps @3 +caps -caps @4 +caps -caps @2 +shift +caps -caps -shift
assert_xkb "the Hyper key works on a German layout, with AltGr held too" \
  "Hyper_L $hyper none ISO_Level3_Shift Mod5 Hyper_L $hyper+Mod5 Mod5 none" \
  de omarchy:shift_caps_compose,omarchy:caps_hyper +caps -caps +altgr +caps -caps -altgr
assert_xkb "a Caps Lock left on when the Hyper key comes on goes off with one press" \
  "Lock Caps_Lock Lock none Hyper_L $hyper none" \
  us omarchy:shift_caps_compose,omarchy:caps_hyper '*lock' +caps -caps +caps -caps
assert_xkb "Shift + Caps Lock still composes while a Caps Lock left on waits" \
  "Lock Shift_L Shift+Lock Multi_key Shift+Lock Shift+Lock Lock" \
  us omarchy:shift_caps_compose,omarchy:caps_hyper '*lock' +shift +caps -caps -shift
ROUNDTRIP=1 assert_xkb "apps get the same keymap: Hyper, compose and the way out of Caps Lock" \
  "Hyper_L $hyper none Shift_L Shift Multi_key Shift Shift none Lock Caps_Lock Lock none" \
  de omarchy:shift_caps_compose,omarchy:caps_hyper +caps -caps +shift +caps -caps -shift '*lock' +caps -caps
assert_xkb "Omarchy's own option still works through omarchy-hyperkey's rules" \
  "Caps_Lock Lock Lock Caps_Lock Lock none" us omarchy:shift_caps_compose +caps -caps +caps -caps

# --- The Hyprland toggle file -----------------------------------------------

toggle_load() {
  TOGGLE="$ROOT/share/hypr/hyperkey.lua" KB_OPTIONS="$1" ESCAPE="${2:-}" lua - <<'LUA'
local set, tap = nil, false
hl = {
  get_config = function(key)
    assert(key == "input.kb_options", "reads kb_options")
    return os.getenv("KB_OPTIONS")
  end,
  config = function(config) set = config.input.kb_options end,
  on = function(event) tap = event == "input.keyboard.key" end,
}
if os.getenv("ESCAPE") == "false" then
  omarchy_hyperkey_escape = false
end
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
assert_equal "omarchy_hyperkey_escape = false leaves taps alone" "[omarchy:caps_hyper] [no tap]" "$(toggle_load "" false)"

# Each step is "<keycode> <time_ms> <state>"; prints the Escape states sent.
# CAPS_LOCK=on has a keyboard report a Caps Lock left on from before.
tap_events() {
  TOGGLE="$ROOT/share/hypr/hyperkey.lua" EVENTS="$1" CAPS_LOCK="${2:-off}" lua - <<'LUA'
local handler, sent = nil, {}
-- No hl.timer: Escape has to go down and up while the Caps Lock release is
-- being handled, before Hyprland sends the window the modifiers for it.
hl = {
  get_config = function() return "" end,
  config = function() end,
  on = function(_, fn) handler = fn end,
  dsp = { send_key_state = function(args) return args end },
  dispatch = function(args)
    assert(args.mods == "" and args.key == "Escape", "sends a plain Escape")
    table.insert(sent, args.state)
  end,
  get_devices = function()
    return { { name = "keyboard", caps_lock = os.getenv("CAPS_LOCK") == "on" }, { name = "mouse" } }
  end,
}
dofile(os.getenv("TOGGLE"))
for keycode, time, state in os.getenv("EVENTS"):gmatch("(%d+) (%d+) (%d+)") do
  local before = #sent
  handler(tonumber(keycode), tonumber(time), tonumber(state))
  assert((#sent - before) % 2 == 0, "Escape goes down and up within one key event")
end
print(#sent == 0 and "nothing" or table.concat(sent, " "))
LUA
}

caps=66 shift=50 t=28 escape="down up"
assert_equal "a quick tap on Caps Lock is Escape" "$escape" "$(tap_events "$caps 1000 1 $caps 1120 0")"
assert_equal "a key pressed during the hold makes it Hyper, not a tap" "nothing" "$(tap_events "$caps 1000 1 $t 1050 1 $t 1080 0 $caps 1120 0")"
assert_equal "a key still held from before makes it a chord, not a tap" "nothing" "$(tap_events "$t 900 1 $caps 1000 1 $caps 1120 0")"
assert_equal "Shift + Caps Lock composes without sending Escape" "nothing" "$(tap_events "$shift 900 1 $caps 1000 1 $caps 1100 0 $shift 1150 0")"
assert_equal "holding Caps Lock and letting go is not a tap" "nothing" "$(tap_events "$caps 1000 1 $caps 1400 0")"
assert_equal "key repeat does not end a tap" "$escape" "$(tap_events "$caps 1000 1 $caps 1100 2 $caps 1200 0")"
assert_equal "a key released before Caps Lock goes down doesn't count" "$escape" "$(tap_events "$t 900 1 $t 950 0 $caps 1000 1 $caps 1100 0")"
assert_equal "a key whose release was missed stops counting as held" "$escape" "$(tap_events "$t 1000 1 $caps 20000 1 $caps 20100 0")"
assert_equal "each tap is its own" "$escape $escape" "$(tap_events "$caps 1000 1 $caps 1100 0 $caps 2000 1 $caps 2100 0")"
assert_equal "an input method handing the keys back is no second tap" "$escape" \
  "$(tap_events "$caps 1000 1 $caps 1000 1 $caps 1100 0 $caps 1100 0")"
assert_equal "...not even when its copy comes after the tap" "$escape" \
  "$(tap_events "$caps 1000 1 $caps 1100 0 $caps 1000 1 $caps 1100 0")"
assert_equal "the press that turns off a Caps Lock left on is not a tap" "nothing" \
  "$(tap_events "$caps 1000 1 $caps 1100 0" on)"

# --- install, toggle and uninstall in a scratch home ---------------------------

home="$scratch/home"
omarchy="$scratch/omarchy"
toggle_file="$home/.local/state/omarchy/toggles/hypr/hyperkey.lua"
mkdir -p "$home/.config/hypr" "$omarchy/default/hypr" "$scratch/stubs"
touch "$home/.config/hypr/hyprland.lua" "$omarchy/default/hypr/toggles.lua"
# A reload notes whether the Hyper key was on for it.
cat >"$scratch/stubs/omarchy-restart-hyprctl" <<STUB
#!/bin/bash
if [[ -f "$toggle_file" ]]; then echo "reload with the Hyper key"; else echo "reload without it"; fi >>"$scratch/calls"
STUB
printf '#!/bin/bash\necho "notify $*" >>"%s/calls"\n' "$scratch" >"$scratch/stubs/omarchy-notification-send"
chmod +x "$scratch/stubs/"*

in_home() {
  HOME="$home" OMARCHY_PATH="$omarchy" PATH="$scratch/stubs:$home/.local/bin:$PATH" "$@"
}

reloads() { grep reload "$scratch/calls" | paste -sd ',' -; }

in_home "$ROOT/install" >/dev/null
for file in .config/xkb/rules/evdev .config/xkb/symbols/omarchy-hyperkey .local/share/omarchy-hyperkey/hypr/hyperkey.lua .local/bin/omarchy-toggle-hyperkey; do
  [[ -f $home/$file ]] || fail "install puts $file in place"
done
cmp -s "$ROOT/share/hypr/hyperkey.lua" "$toggle_file" || fail "install turns the Hyper key on"
[[ $(reloads) == "reload with the Hyper key" ]] || fail "turning it on reloads Hyprland" "$(reloads)"
pass "install puts everything in place and turns the Hyper key on"

rm -f "$scratch/calls"
in_home "$ROOT/install" >/dev/null
[[ $(reloads) == "reload without it,reload with the Hyper key" ]] ||
  fail "installing again while on reloads without the option first" "$(reloads)"
[[ -f $toggle_file ]] || fail "installing again while on leaves it on"
pass "installing again while on rebuilds the keymap: off, then on"

in_home omarchy-toggle-hyperkey off
[[ ! -e $toggle_file ]] || fail "off removes the toggle file"
in_home omarchy-toggle-hyperkey
[[ -f $toggle_file ]] || fail "toggle turns it back on"
pass "omarchy-toggle-hyperkey turns it off and on"

in_home "$ROOT/uninstall" >/dev/null
[[ ! -e $toggle_file && ! -e $home/.config/xkb && ! -e $home/.local/share/omarchy-hyperkey && ! -e $home/.local/bin/omarchy-toggle-hyperkey ]] ||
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

# Rules of the user's own below omarchy-hyperkey's part stay: in a file an
# older install wrote, whose part was the first 7 lines, and in today's.
rules_file="$home/.config/xkb/rules/evdev"
own=$'\n// mine\n! option = symbols\n  mine:x = +mine(x)'
{ head -n 7 "$ROOT/share/xkb/rules/evdev"; printf '%s\n' "$own"; } >"$rules_file"
in_home "$ROOT/install" --no-enable >/dev/null
expected="$(cat "$ROOT/share/xkb/rules/evdev")"$'\n'"$own"
[[ $(cat "$rules_file") == "$expected" ]] || fail "install keeps rules of the user's own from an older install" "$(cat "$rules_file")"
in_home "$ROOT/install" --no-enable >/dev/null
[[ $(cat "$rules_file") == "$expected" ]] || fail "installing again keeps them once" "$(cat "$rules_file")"
pass "install keeps rules of the user's own below its part, once"

in_home "$ROOT/uninstall" >/dev/null
[[ $(cat "$rules_file") == "! include %E/evdev"$'\n'"$own" ]] ||
  fail "uninstall keeps rules of the user's own, with the include they need" "$(cat "$rules_file")"
pass "uninstall keeps rules of the user's own, with the include they need"

# A file of omarchy-hyperkey's that changed in a way neither can sort out.
printf '// %s\n// changed by hand\n' "omarchy-hyperkey: the Hyper key for Omarchy" >"$rules_file"
before=$(cat "$rules_file")
if in_home "$ROOT/install" --no-enable >/dev/null 2>&1; then
  fail "install refuses a rules file it can't sort out"
fi
in_home "$ROOT/uninstall" >/dev/null 2>&1
[[ $(cat "$rules_file") == "$before" ]] || fail "uninstall leaves a rules file it can't sort out alone" "$(cat "$rules_file")"
pass "a rules file neither can sort out is left as it is"
