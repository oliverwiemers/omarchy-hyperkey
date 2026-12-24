<img src="assets/icon.svg" width="64" height="64" alt="">

# omarchy-hyperkey

The Hyper key for [Omarchy](https://omarchy.org): hold Caps Lock and it's `Super + Ctrl + Alt + Shift` at once. You get a fifth modifier plane that no app and almost no Omarchy hotkey uses, free for your own shortcuts. It's the [Hyperkey](https://hyperkey.app) idea, done the Omarchy way.

This is an unofficial add-on. The same feature is proposed for Omarchy itself in [#24030](https://github.com/omacom/omarchy/pull/24030) (see [Upstream](#upstream)); once Omarchy ships it, you won't need this.

- **Hold Caps Lock** for `Super + Ctrl + Alt + Shift`.
- **Tap Caps Lock** on its own for Escape.
- **Shift + Caps Lock** stays Omarchy's compose key, so emoji and completions keep working.

It's built from parts Omarchy already has, so no daemon runs and nothing needs root. An XKB option makes Caps Lock hold all four modifiers inside the compositor, the same way Omarchy's own `omarchy:shift_caps_compose` works. A Hyprland toggle file adds that option to your `kb_options` and times the tap.

## Install

Needs Omarchy 4 (Hyprland's Lua config).

```bash
git clone https://github.com/oliverwiemers/omarchy-hyperkey.git ~/.local/src/omarchy-hyperkey
cd ~/.local/src/omarchy-hyperkey
./install
```

This puts four files in your home directory and turns the Hyper key on. Nothing else on the system changes:

| File | What it is |
| --- | --- |
| `~/.config/xkb/rules/evdev` | Omarchy's XKB rules plus the `omarchy:caps_hyper` option |
| `~/.config/xkb/symbols/omarchy-hyperkey` | What Caps Lock does as the Hyper key |
| `~/.local/share/omarchy-hyperkey/hypr/hyperkey.lua` | The Hyprland toggle file |
| `~/.local/bin/omarchy-toggle-hyperkey` | Turns it on and off |

To install without turning it on, run `./install --no-enable`. To remove everything again, run `./uninstall`.

libxkbcommon reads only one `rules/evdev`, so XKB options of your own go into the same file, below its last line, `// omarchy-hyperkey ends here.` `./install` replaces only what is above that line. `./uninstall` removes only that part, and your rules stay behind with the `! include` line they need.

## Use

```bash
omarchy-toggle-hyperkey          # toggle
omarchy-toggle-hyperkey on
omarchy-toggle-hyperkey off      # Caps Lock is Caps Lock again
```

Add your own hotkeys under _Setup > Keyboard > Keybindings_ (`~/.config/hypr/bindings.lua`):

```lua
o.bind("SUPER + CTRL + ALT + SHIFT + B", "Browser", "omarchy-launch-browser")
o.bind("SUPER + CTRL + ALT + SHIFT + O", "Obsidian", o.launch_sole("obsidian", "obsidian"))
```

Omarchy itself only puts one hotkey on this plane: `Super + Shift + Ctrl + Alt + C`, screen recording without audio.

To have it in the Omarchy menu under _Setup > Keyboard_, add these two rows to your menu extension, `~/.config/omarchy/extensions/omarchy-menu.jsonc`, inside its outer braces. They show _Hyper Key On_ while it's off and _Hyper Key Off_ while it's on, with the same ids as the upstream patch, so nothing shows twice once Omarchy has them:

```jsonc
"setup.keyboard.hyperkey-on": {"icon":"󰘲","label":"Hyper Key On","when":"[[ ! -f ~/.local/state/omarchy/toggles/hypr/hyperkey.lua ]]","action":"omarchy-toggle-hyperkey"},
"setup.keyboard.hyperkey-off": {"icon":"󰘲","label":"Hyper Key Off","when":"[[ -f ~/.local/state/omarchy/toggles/hypr/hyperkey.lua ]]","action":"omarchy-toggle-hyperkey"},
```

To keep a tap from sending Escape, set this near the top of `~/.config/hypr/hyprland.lua`:

```lua
omarchy_hyperkey_escape = false
```

## How it works

- **XKB** (`share/xkb`): Caps Lock gets the keysym `Hyper_L` and the action `SetMods(Shift+Control+Mod1+Mod4)` on its first level, so the compositor and every app see all four modifiers while it's held. On the Shift level it is `Multi_key` with no action, which keeps `Shift + Caps Lock` as compose without ever locking Caps.
- **Caps Lock left on**: if Caps Lock is on when you turn the Hyper key on, Hyprland keeps it locked in the new keymap (it does with `numlock_by_default`). The key type `FOUR_LEVEL_PLUS_LOCK` gives that case a level of its own, where the key is Caps Lock one last time: press it once and Caps Lock goes off, and from then on it's the Hyper key.
- **Hyprland** (`share/hypr/hyperkey.lua`): Omarchy loads every file in `~/.local/state/omarchy/toggles/hypr/` after your own config. The toggle file reads the `kb_options` in effect, yours included, and appends `omarchy:caps_hyper`. It also watches `input.keyboard.key`. If Caps Lock is pressed with nothing else held and let go within 300 ms, with no other key in between, it sends Escape to the focused window or panel. Escape goes down and up while Hyprland handles the Caps Lock release, so the modifiers it sends right after keep Num Lock and your layout as they were. An input method such as fcitx5 hands keys back with the same timestamp; those copies don't count as a second tap.
- **Updating**: Hyprland only builds a new keymap when the layout or options change. Running `./install` again while the Hyper key is on turns it off and on, so new XKB files take effect right away.

## Upstream

`upstream/` holds the same feature as patches for [Omarchy](https://github.com/omacom/omarchy), written to the repo's conventions:

- the `caps_hyper` section in `etc/xkb/symbols/omarchy`
- the `omarchy toggle hyperkey` command
- _Setup > Keyboard > Hyper Key On/Off_ in the menu
- `HYPER` as shorthand in `o.bind("HYPER + T", ...)`
- docs in the manual
- `test/shell.d/hyperkey-test.sh`

It's proposed in [omacom/omarchy#24030](https://github.com/omacom/omarchy/pull/24030). Apply them to a checkout of the `quattro` branch with `git am upstream/*.patch`. Once Omarchy ships the Hyper key, run `./uninstall` and use `omarchy toggle hyperkey` instead.

## Tests

On an Omarchy 4 machine:

```bash
./test/hyperkey-test.sh
```

The tests compile real keymaps with libxkbcommon and check which modifiers Caps Lock holds. They also run the toggle file's tap timing against recorded key events and install into a scratch home.

## License

[MIT](LICENSE), like Omarchy.
