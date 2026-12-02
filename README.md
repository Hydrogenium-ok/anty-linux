# anty-linux

<p align="center">
  <img width="2473" height="1075" alt="banner" src="https://github.com/user-attachments/assets/576fdb99-f722-4150-a2e1-fa54b66a2076" />
</p>

<p align="center">
  <b>Zero bloat. Pure Wayland.</b><br>
  Ultra-lightweight, monochrome brutalist Linux distribution based on <b>Alpine Linux</b> &amp; <b>Sway</b>.
</p>

---

### Overview

**anty** is a minimalist, keyboard-driven Linux distribution engineered for speed, low resource usage (~60–150 MB RAM at idle), and distraction-free work. Built from scratch on top of Alpine Linux with OpenRC, musl libc, and a custom monochrome Wayland environment.

### Features

* **Base:** Alpine Linux (`linux-lts`, `musl`, `OpenRC`) — fast boot, tiny footprint, zero systemd bloat.
* **Window Manager:** Sway (Wayland) with sharp `1px` monochrome borders and zero window rounding.
* **Status Bar:** Custom pill-style monochrome Waybar configuration.
* **Built-in Toolset:** `foot` terminal, `fuzzel` app launcher, `cava` audio visualizer, `fastfetch`, `iwd` Wi-Fi daemon, and `doas` (`sudo` shim).
* **Custom TUI Installer:** Interactive console installer (`anty-install`) supporting UEFI/GPT partitioning, GRUB bootloader, and instant deployment to bare metal or VMs.

### Screenshot

<img width="1916" height="1074" alt="Desktop" src="https://github.com/user-attachments/assets/5fe8605e-6085-45ca-8b05-4819a867eca4" />

### Keybindings

| Shortcut | Action |
| :--- | :--- |
| `Win + Enter` | Open terminal (`foot`) |
| `Win + D` | Open application launcher (`fuzzel`) |
| `Win + C` | Launch audio visualizer (`cava`) |
| `Win + W` | Switch wallpaper |
| `Win + Shift + Q` | Close focused window |
| `Win + Shift + Space` | Toggle floating window mode |
| `Win + 1..5` | Switch workspace |
| `Win + Shift + E` | Exit Sway session |

### Build & Run (QEMU)

1. **Build the UEFI ISO image:**
   ```sh
   chmod +x build.sh run.sh
   sudo ./build.sh
   ```

2. **Test in QEMU (Live mode):**
   ```sh
   ./run.sh
   ```

3. **Install to a virtual or physical disk:**
   Boot the ISO, open a terminal (`Win + Enter`), and run:
   ```sh
   anty-install
   ```
