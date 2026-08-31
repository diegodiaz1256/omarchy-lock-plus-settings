# Lock Screen+ settings

The settings panel for
[Lock Screen+](https://github.com/diegodiaz1256/omarchy-lock-plus), an
[Omarchy](https://omarchy.org/) lock screen replacement.

Install the lock screen first — this plugin on its own does nothing.

## Install

```bash
omarchy plugin add https://github.com/diegodiaz1256/omarchy-lock-plus
omarchy plugin add https://github.com/diegodiaz1256/omarchy-lock-plus-settings
omarchy plugin disable omarchy.lock
omarchy restart shell
```

Open it with:

```bash
omarchy-shell shell summon zeroge.lock-settings
```

or add a menu entry in `~/.config/omarchy/extensions/omarchy-menu.jsonc`:

```jsonc
"lockscreen": {
  "icon": "󰌾",
  "label": "Lock Screen",
  "aliases": ["lock"],
  "description": "Idle face, background, and unlock methods",
  "action": "omarchy-shell shell summon zeroge.lock-settings"
}
```

## What it configures

- **Appearance** — lock background from the current theme's wallpapers or any
  image on disk, and how much the background blurs once the password field
  appears.
- **Idle screen** — which of date, weather, battery, network and the unlock
  hint the idle face shows. The clock is always there.
- **Unlock** — fingerprint and face on or off, and whether they arm on your
  first keypress or the moment the screen locks. Methods your machine cannot do
  are greyed out with the reason.
- **Optional setups** — face unlock and fingerprint reader recovery, each of
  which installs a root service and explains the trade-off before asking.

Settings are written to `~/.config/omarchy/lockface.json`, which the lock
screen watches, so changes apply without a restart.

## Why it is a separate plugin

Omarchy's host mounts on-demand panels through a loader and calls their `open()`
when summoned, but a plugin marked `keepLoaded` never gets a loader entry. The
lock service has to be `keepLoaded` to stay resident, so a panel bundled into it
would never open. `omarchy plugin add` also installs one plugin per repository,
so they ship as two.

## Licence

MIT.
