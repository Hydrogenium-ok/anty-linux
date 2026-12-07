# anty

**Zero bloat. Pure Wayland.**

<img width="2473" height="1075" alt="anty2" src="https://github.com/user-attachments/assets/75bcb2b7-4b8e-4259-b51b-cdcae6140802" />

**Same Alpine... but easier..**

anty is an ultra-light Linux distribution built on Alpine Linux. It boots with
OpenRC, runs Sway on Wayland, and keeps the whole desktop monochrome. No
systemd, no heavy daemons, no unnecessary services — just a fast graphical
environment that stays under 150 MB of RAM in everyday use.

## What's new in 0.2

<img width="1846" height="1011" alt="изображение" src="https://github.com/user-attachments/assets/1ef86ddb-5651-421f-9891-ec3261b16b66" />

- **New ASCII ant** — the updated logo is used on the live console and in the
  installer welcome screen.
- **`darkmono` for GTK3 and GTK4** — one strict monochrome theme for both
  toolkit generations. Palette: `#0d0d0d`, `#d4d4d4`, `#4a4a4a`; 1px borders,
  no rounded corners, no visual noise.
- **US / RU keyboard layouts** — switch with `Alt+Space`.
- **PipeWire audio** — PipeWire, WirePlumber and `pipewire-pulse`, with volume
  and mute keys wired through `pamixer`.
- **Wi-Fi firmware** — Intel, rtw88, ath10k and Broadcom firmware packages are
  included when Alpine provides them.
- **Screenshots on `Print`** — saves a full-screen PNG to
  `~/screenshot-YYYYmmdd-HHMMSS.png` using `grim`.
- **More reliable wallpapers** — delayed and final `swaybg` restarts make sure
  the background appears after login. `Alt+W` cycles through wallpapers.
- **Smaller ISO** — SquashFS is built with XZ compression and the x86 BCJ
  filter.
- **Polished installer** — a fixed 24×78 welcome window with the ant on the
  left and a clear English introduction on the right.
- **Safer, clearer installer** — the live boot medium is excluded from the
  disk list, hostname and timezone are configured, and the root filesystem
  copy shows a live progress bar.

Thanks to **@sn4il** for the feedback and testing that shaped v0.2.

## Stack

| Layer | Choice |
| --- | --- |
| Base | Alpine Linux `latest-stable`, x86_64 |
| Init | OpenRC |
| Kernel | `linux-lts` |
| Display | Sway on Wayland |
| Bar | Waybar |
| Terminal | foot |
| Launcher | fuzzel |
| Audio | PipeWire + WirePlumber |
| Network | iwd |
| Devices | eudev + seatd |
| Theme | `darkmono` for GTK3 / GTK4 |
| Font | JetBrains Mono |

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
