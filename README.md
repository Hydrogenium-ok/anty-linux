<img width="5120" height="4016" alt="banner" src="https://github.com/user-attachments/assets/b81a36d1-46f2-4107-bf55-48e3aab4acca" />

# anty

**Zero bloat. Pure Wayland.**

**Same Alpine... but easier..**

anty is an ultra-light Linux distribution built on Alpine Linux. It boots with
OpenRC, runs Sway on Wayland, and keeps the whole desktop monochrome. No
systemd, no heavy daemons, no unnecessary services — just a fast graphical
environment that stays under 150 MB of RAM in everyday use.

## What's new in 0.5

- **Ultra-light `yambar` bar** — the GTK-based Waybar is replaced by `yambar`
  (~0.27 MB instead of ~1.9 MB). The bar keeps the strict `darkmono` look:
  `#000000` background, `#FFFFFF` text and 1px borders, zero radius, no
  coloured accents. It shows Sway workspaces, the active EN/RU layout,
  PipeWire volume, network state, battery and the clock.
- **`anty-config` post-install center** — a console TUI (whiptail, same
  monochrome palette as the installer) for Network & Wi-Fi, Bluetooth,
  Display & Scaling, Audio and System Update & Info, without remembering
  `iwctl`, `bluetoothctl`, `wlr-randr` or `wpctl` commands.
- **Daily toolkit** — `lf` file manager, `imv` image viewer, `7zip`, `unzip`,
  `xz`, `zstd` and `tar`, plus DejaVu, Noto Emoji and Font Awesome for full
  Unicode and icon coverage.
- **One strict palette everywhere** — `darkmono` now uses pure black and white
  for Sway borders and the bar as well.

Thanks to **@sn4il** for the feedback and testing that shaped earlier releases.

## Stack

| Layer | Choice |
| --- | --- |
| Base | Alpine Linux `latest-stable`, x86_64 |
| Init | OpenRC |
| Kernel | `linux-lts` |
| Display | Sway on Wayland |
| Bar | yambar (no GTK) |
| Terminal | foot |
| Launcher | fuzzel |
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
```

Available variables: `ALPINE_VERSION`, `BRANCH`, `WORK_DIR`, `OUT_ISO`,
`ARCH`.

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
   seven-step wizard: welcome, user account and hostname, password,
   timezone, keyboard layout, disk & partitioning (auto GPT/UEFI layout or
   manual `cfdisk`), then review the summary and confirm the install. Each
   step shows its progress in the backtitle, and Cancel goes one step back.
   The chosen keyboard layout is written into the Sway config of the
   installed system.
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
│   ├── logo.txt          # ASCII ant used by the live console and installer
│   └── wallpapers/       # wallpapers copied into the image
├── README.md
└── anty.iso              # generated by build.sh
```

`anty.iso`, `anty.iso.sha256` and `build/` are build artifacts and can be
removed at any time; `build.sh` recreates them.

### ☕ Support Development / Поддержать разработку
* **Поддержка из РФ (ЮMoney / СБП):** [Перевести через ЮMoney](https://yoomoney.ru/to/4100119662863791)
* **Crypto Support (TON / USDT TON):** `UQBZKaPSbiL112IJN5ziumTrT_bTzKhtfrx9kcIlyBLteWOY`

