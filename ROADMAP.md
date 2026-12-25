# anty Roadmap

**Zero bloat. Pure Wayland.**  
*Same Alpine... but easier — Alpine with a human face.*

---

### `v0.1` — Foundation & First Boot *(Released: Dec 3, 2026)*
* Core build pipeline (`build.sh`) built on Alpine Linux + OpenRC + `seatd`.
* Minimal monochrome Wayland environment (`Sway` + `Waybar` + `foot` + `fuzzel`).
* Initial TUI installer (`anty-install`) with automatic partitioning and UEFI GRUB setup.

### `v0.2` — Refinements, Theme & Installer Overhaul *(Released: Dec 5, 2026)*
* Built-in zero-radius monochrome GTK3/GTK4 theme (`darkmono`).
* Out-of-the-box `PipeWire` / `WirePlumber` audio, Wi-Fi firmware, `Alt + Space` layout switching, and `grim` screenshots.
* Redesigned 6-step TUI installer with `<Back>` navigation, `cfdisk` support, live-media protection, and strict `mesa`/`LLVM` integrity checks.

### `v0.3` — Modularity, Hybrid Boot & Internationalization *(Released: Dec 6, 2026)*
* **Slax-style `.squashfs` modules (`/anty/modules/`):** separated base rootfs (`278 MiB`) from drop-in `firmware.squashfs` (`265 MiB`), cutting ISO size to **571 MiB**.
* **Hybrid Boot (`UEFI` + `Legacy BIOS` + `dd` + `Ventoy`):** full boot compatibility across modern and legacy hardware.
* **Bilingual Installer (`EN` / `RU`) & Keyboard Layout Selector:** choose installer language and XKB layout (`us`, `us,ru`, `us,de`, `us,fr`, etc.) during setup.

### `v0.5` — Daily Driver Polish & Post-Install Tooling *(Released: Dec 13, 2026)*
* **Ultra-light non-GTK bar** (`yambar`, ~0.27 MB vs ~1.9 MB for Waybar) with the strict `darkmono` palette: `#000000` background, `#FFFFFF` text, 1px borders, zero radius; Sway workspaces, EN/RU layout, PipeWire volume, network, battery and clock.
* **Post-install TUI configuration center (`anty-config`):** manage Wi-Fi, Bluetooth, displays/scaling, audio, and system updates in one place, using the installer's monochrome whiptail palette.
* **Essential daily toolkit:** `lf` file manager, `imv` image viewer, archive tools (`7zip`, `unzip`, `xz`, `zstd`, `tar`), and complete Unicode/icon font coverage (`font-dejavu`, `font-noto-emoji`, `font-awesome`).

### `v0.6` — Modular Environment Architecture *(Current — Dec 24, 2026)*
* **Base + environment `.squashfs` modules:** `00-base.squashfs` (Alpine, OpenRC, seatd, PipeWire/WirePlumber, `darkmono` theme, wallpapers, `anty-install`, `anty-config`) plus `01-sway.squashfs` (Wayland flagship), `02-openbox.squashfs` (ultra-light X11 with square Openbox theme and tint2), and optional `03-kde.squashfs` (minimal monochrome Plasma with `DarkMono.colors`).
* **Boot-time selection:** initramfs reads `anty.de=sway|openbox|kde` (default `sway`) and overlays only the base + chosen module; GRUB and Syslinux menus list the environments in the monochrome style.
* **Installer integration:** `anty-install` adds an environment selection step, unpacks only the base and selected module, writes `/etc/anty/environment` and sets up session autostart.
* **Display & Scaling everywhere:** `anty-config` supports `wlr-randr` on Wayland and `xrandr` on X11. Build flags `ANTY_BUILD_SWAY`, `ANTY_BUILD_OPENBOX`, `ANTY_BUILD_KDE` control which modules are produced.

### `v0.7` — Project Support & Community
* **Community Support:** voluntary coffee/donation links via `.github/FUNDING.yml` and `README.md`.

### `v1.0` — Stable Release
* Dedicated `apk` repository for `anty` packages (`anty-themes`, `anty-install`, `anty-config`) for seamless `apk upgrade` updates.
* Full disk encryption (`LUKS`) support in `anty-install` and polished laptop power/brightness/hybrid-GPU behavior.
* Public submission to **DistroWatch** and major release announcements — followed exclusively by security patches and major `v2.0+` milestones.
