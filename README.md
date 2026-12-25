<img width="5120" height="4016" alt="banner" src="https://github.com/user-attachments/assets/b81a36d1-46f2-4107-bf55-48e3aab4acca" />

# anty

**Zero bloat. Pure Wayland.**

**Same Alpine... but easier..**

anty is an ultra-light Linux distribution built on Alpine Linux. It boots with
OpenRC, runs Sway on Wayland, and keeps the whole desktop monochrome. No
systemd, no heavy daemons, no unnecessary services — just a fast graphical
environment that stays under 150 MB of RAM in everyday use.

## What's new in 0.6

- **Modular environments (`.squashfs`)** — the live image is split into a
  shared `00-base.squashfs` (Alpine, OpenRC, seatd, PipeWire/WirePlumber,
  `darkmono` theme, wallpapers, `anty-install` and `anty-config`) plus
  swappable environment modules:
  - `01-sway.squashfs` — monochrome Wayland flagship (Sway, yambar, swaybg,
    foot, fuzzel, grim, wlr-randr);
  - `02-openbox.squashfs` — ultra-light X11 for weak hardware (Xorg, Openbox,
    tint2, dmenu, xrandr, feh, imv) with a square `darkmono` Openbox theme;
  - `03-kde.squashfs` — minimal monochrome KDE Plasma with `DarkMono.colors`
    (built on demand with `ANTY_BUILD_KDE=1`).
- **Boot-time environment switch** — the initramfs reads `anty.de=sway|openbox|kde`
  (default `sway`) and overlays only the base plus the chosen module. GRUB and
  Syslinux menus list the available environments in the monochrome style.
- **Installer environment selection** — `anty-install` now has an environment
  step, unpacks only the base and the selected module, writes
  `/etc/anty/environment`, and configures the user session autostart.
- **Display control in every session** — the `anty-config` Display & Scaling
  section uses `wlr-randr` on Wayland and `xrandr` on X11.
- **Strict `darkmono` everywhere** — `#000000` background, `#FFFFFF` text and
  1px borders with zero radius across Sway, Openbox/tint2 and KDE.
- **Previous 0.5 toolkit preserved** — yambar bar, TUI configuration center,
  `lf`, `imv`, archive tools and full Unicode/icon font coverage.

Thanks to **@sn4il** for the feedback and testing that shaped earlier releases.

## Stack

| Layer | Choice |
| --- | --- |
| Base | Alpine Linux `latest-stable`, x86_64 |
| Init | OpenRC |
| Kernel | `linux-lts` |
| Display | Modular: Sway (Wayland), Openbox (X11), KDE Plasma (optional) |
| Bar | yambar (Sway), tint2 (Openbox) |
| Terminal | foot (Sway), xterm (Openbox), konsole (KDE) |
| Launcher | fuzzel (Sway), dmenu (Openbox) |
| Audio | PipeWire + WirePlumber |
| Network | iwd |
| Devices | eudev + seatd |
| Theme | `darkmono` for GTK3 / GTK4 |
| Font | JetBrains Mono, DejaVu, Noto Emoji, Font Awesome |
| Files | lf, imv, 7zip / unzip / xz / zstd / tar |

Live session: user `anty` with passwordless login, `doas`/`sudo` for members of
`wheel`, and passwordless root. These credentials are for the live image only —
the installer asks you to create a user and set a password for the target
system.

## Build

The build host is expected to be CachyOS or another Arch-based system.

```sh
sudo pacman -S --needed \
  curl tar gzip cpio squashfs-tools xorriso grub mtools \
  python qemu-system-x86 edk2-ovmf

sudo ./build.sh
```

The build needs root because it prepares an offline root filesystem and runs
commands inside `chroot`. The result is:

- `anty.iso` — hybrid bootable image (UEFI + Legacy BIOS: CD/DVD, `dd` to a
  USB stick, Ventoy);
- `anty.iso.sha256` — checksum;
- `build/` — cached Alpine packages and intermediate files.

Environment overrides:

```sh
ALPINE_VERSION=3.22 BRANCH=v3.22 OUT_ISO=/tmp/anty.iso sudo -E ./build.sh

# Default: base + sway + openbox. Add KDE, or skip individual modules:
ANTY_BUILD_KDE=1 sudo -E ./build.sh
ANTY_BUILD_OPENBOX=0 sudo -E ./build.sh
```

Available variables: `ALPINE_VERSION`, `BRANCH`, `WORK_DIR`, `OUT_ISO`,
`ARCH`, `ANTY_BUILD_SWAY`, `ANTY_BUILD_OPENBOX`, `ANTY_BUILD_KDE`.
By default `build.sh` builds `00-base.squashfs`, `01-sway.squashfs`,
`02-openbox.squashfs` and `firmware.squashfs`; set `ANTY_BUILD_KDE=1` to add
`03-kde.squashfs`.

## Run in QEMU

```sh
./run.sh
```

`run.sh` uses UEFI (OVMF), 512 MB of RAM and a graphical window. For a serial
console instead:

```sh
ANTY_HEADLESS=1 ./run.sh
```

Pass a different ISO path as the first argument, or set `QEMU` and `OVMF_CODE`
to override the defaults.

## Install

1. Boot the ISO — UEFI or Legacy BIOS both work. Writing it with `dd` to a
   USB stick and booting from Ventoy are supported as well.
2. Run `anty-install` from the live session.
3. Pick the interface language (English or Русский), then follow the
   eight-step wizard: welcome, user account and hostname, password,
   timezone, keyboard layout, desktop environment (Sway / Openbox / KDE from
   the modules available on the ISO), disk & partitioning (auto GPT/UEFI
   layout or manual `cfdisk`), then review the summary and confirm the
   install. Each step shows its progress in the backtitle, and Cancel goes
   one step back. Only the base image and the chosen environment module are
   unpacked to disk; the keyboard layout and session autostart are written
   for the installed system.
   On boot, pass `anty.de=sway`, `anty.de=openbox` or `anty.de=kde` to the
   kernel (also selectable in the GRUB/Syslinux menu) to choose the live
   environment.
4. Reboot into the installed system.
5. Run `anty-config` to set up Wi-Fi, Bluetooth, display scaling, audio or to
   update the system. The same tool is available on the live medium.

The installer detects the live boot medium and does not offer its disk as an
installation target, so the USB stick or CD you booted from cannot be erased by
accident.

> **Warning:** the installer still erases the selected target disk completely.
> Back up anything important first. The installed system targets UEFI: the auto
> layout is GPT with a 512 MiB EFI partition plus an ext4 root partition,
> while manual mode lets you partition the disk yourself in `cfdisk`.

## Keys

| Shortcut | Action |
| --- | --- |
| `Alt+Return` | Open foot |
| `Alt+D` | Open fuzzel |
| `Alt+E` | Open the `lf` file manager |
| `Alt+Shift+C` | Open `anty-config` |
| `Alt+C` | Open cava in foot |
| `Alt+W` | Next wallpaper |
| `Print` | Take a screenshot |
| `Alt+Q` / `Alt+Shift+Q` | Close the focused window |
| `Alt+F` | Toggle fullscreen |
| `Alt+Shift+Space` | Toggle floating |
| `Alt+1…5` | Switch workspace |
| `Alt+Shift+1…5` | Move window to workspace |
| `Alt+Shift+R` | Reload Sway |
| `Alt+Space` | Switch US / RU layout |
| `XF86Audio*` | Volume up / down / mute |

All shortcuts use physical key codes (`bindsym --to-code`), so they work the
same on both the US and RU layouts.

## Project layout

```text
anty/
├── build.sh              # builds the live ISO from Alpine packages
├── run.sh                # QEMU launcher
├── assets/
│   ├── banner.png        # README banner
│   ├── logo.txt          # ASCII ant used by the live console and installer
│   └── wallpapers/       # wallpapers copied into the base image
├── README.md
└── anty.iso              # generated by build.sh
```

`anty.iso`, `anty.iso.sha256` and `build/` are build artifacts and can be
removed at any time; `build.sh` recreates them.

### ☕ Support Development / Поддержать разработку
* **Поддержка из РФ (ЮMoney / СБП):** [Перевести через ЮMoney](https://yoomoney.ru/to/4100119662863791)
* **Crypto Support (TON / USDT TON):** `UQBZKaPSbiL112IJN5ziumTrT_bTzKhtfrx9kcIlyBLteWOY`

