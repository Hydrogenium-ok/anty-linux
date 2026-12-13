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

### `v0.5` — Daily Driver Polish & Post-Install Tooling *(Current — Dec 13, 2026)*
* **Ultra-light non-GTK bar** (`yambar`, ~0.27 MB vs ~1.9 MB for Waybar) with the strict `darkmono` palette: `#000000` background, `#FFFFFF` text, 1px borders, zero radius; Sway workspaces, EN/RU layout, PipeWire volume, network, battery and clock.
* **Post-install TUI configuration center (`anty-config`):** manage Wi-Fi, Bluetooth, displays/scaling, audio, and system updates in one place, using the installer's monochrome whiptail palette.
* **Essential daily toolkit:** `lf` file manager, `imv` image viewer, archive tools (`7zip`, `unzip`, `xz`, `zstd`, `tar`), and complete Unicode/icon font coverage (`font-dejavu`, `font-noto-emoji`, `font-awesome`).

### `v0.7` — Multi-Environment Profiles & Project Support
* **Modular DE/WM build profiles** in `build.sh` and `anty-install`:
  * `sway` (default zero-radius monochrome flagship);
  * `kde` (minimal monochrome KDE Plasma edition);
  * `openbox` / `dwm` (lightweight X11 edition for legacy laptops).
* **Community Support:** voluntary coffee/donation links via `.github/FUNDING.yml` and `README.md`.

### `v1.0` — Stable Release
* Dedicated `apk` repository for `anty` packages (`anty-themes`, `anty-install`, `anty-config`) for seamless `apk upgrade` updates.
* Full disk encryption (`LUKS`) support in `anty-install` and polished laptop power/brightness/hybrid-GPU behavior.
* Public submission to **DistroWatch** and major release announcements — followed exclusively by security patches and major `v2.0+` milestones.
