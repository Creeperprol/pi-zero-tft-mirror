# Raspberry Pi Zero W — 2.8" SPI TFT Desktop Mirror

Mirrors the Raspberry Pi's HDMI/desktop output onto a 2.8" ILI9341 SPI TFT screen,
auto-starting on boot. Built and tested on a Pi Zero W running Raspberry Pi OS
(Bookworm).

This approach exists because the "standard" kernel-level tools
(`fbtft`, `fbcp-ili9341`) either don't work reliably on modern Bookworm kernels
or conflict with the desktop package set. Instead this uses a simple userspace
Python loop: screenshot the Wayland desktop with `grim`, then push it to the
TFT over SPI with `adafruit_rgb_display`.

## Quick setup (one script)

Instead of doing steps 2-10 below by hand, download
[`setup.sh`](./setup.sh) and run it on the Pi:

```bash
curl -O https://raw.githubusercontent.com/Creeperprol/pi-zero-tft-mirror/main/setup.sh
sudo bash setup.sh
sudo reboot
```

Or copy it onto the SD card's boot partition (the `bootfs` drive visible
on your computer after flashing) before first boot, then run it over SSH
once the Pi is up. It's idempotent — safe to re-run.

It handles: enabling SPI, installing the desktop, Python env, the mirror
script, low-resolution output, the auto-start service, and performance
tuning. You still need to **wire the TFT by hand** (see below) — no
software can do that part for you.

## Hardware

- Raspberry Pi Zero W
- 2.8" SPI TFT, ILI9341 driver chip, 240x320 resolution

## Wiring

| TFT pin | Pi physical pin | GPIO |
|---|---|---|
| VCC   | 1  | 3.3V |
| GND   | 6  | GND |
| LED (backlight) | 17 | 3.3V |
| DC    | 18 | GPIO24 |
| MOSI  | 19 | GPIO10 |
| RESET | 22 | GPIO25 |
| SCK   | 23 | GPIO11 |
| CS    | 24 | GPIO8 (CE0) |

## Step 1 — Flash the OS

Use **Raspberry Pi Imager**:

1. Choose device: Raspberry Pi Zero
2. Choose OS: Raspberry Pi OS (other) → Raspberry Pi OS Lite or Full (32-bit)
   - Lite is fine; the desktop packages get installed in a later step.
3. Choose your SD card
4. Click the gear icon (OS customisation) before writing:
   - Set hostname, username, password
   - Configure Wi-Fi
   - Enable SSH (password auth)
5. Write and boot the Pi.

## Step 2 — Enable SPI

```bash
sudo raspi-config nonint do_spi 0
```

Confirm `/boot/firmware/config.txt` contains:
```
dtparam=spi=on
```

## Step 3 — Wire the TFT

Power off the Pi, wire it per the table above, power back on.

## Step 4 — Install the desktop environment

If you flashed Lite:
```bash
sudo apt update
sudo apt install -y raspberrypi-ui-mods lightdm
sudo raspi-config nonint do_boot_behaviour B4   # boot to desktop, autologin
sudo reboot
```

> Note: installing `libraspberrypi-dev` (needed by legacy tools like
> `fbcp-ili9341`) **conflicts** with `raspberrypi-ui-mods` on Bookworm — apt
> will silently remove one when you install the other. This is why this repo
> avoids `fbcp-ili9341` entirely and uses a userspace Python approach instead.

## Step 5 — Python environment

```bash
sudo apt install -y python3-pip python3-venv git grim libopenblas0
python3 -m venv ~/tft-env
source ~/tft-env/bin/activate
pip3 install --upgrade pip
pip3 install adafruit-blinka adafruit-circuitpython-rgb-display pillow numpy
```

## Step 6 — Test the display

```bash
cat > ~/tft_test.py << 'EOF'
import digitalio, board
from PIL import Image
from adafruit_rgb_display import ili9341

cs = digitalio.DigitalInOut(board.CE0)
dc = digitalio.DigitalInOut(board.D24)
rst = digitalio.DigitalInOut(board.D25)

disp = ili9341.ILI9341(
    board.SPI(), cs=cs, dc=dc, rst=rst,
    baudrate=24000000, width=240, height=320, rotation=0
)

img = Image.new('RGB', (240, 320), (255, 0, 0))
disp.image(img)
EOF
python3 ~/tft_test.py
```

Screen should go solid red. If it's only partially filled, your panel's
resolution may differ (check whether it's 240x320 vs 320x240 before
troubleshooting further).

## Step 7 — Lower the HDMI/desktop resolution

The desktop normally renders at your monitor's native resolution (often
1366x768+), which then has to be scaled way down to fit the tiny TFT —
this makes everything tiny and mirroring slow. Force a small resolution
instead.

Find your output name and available modes:
```bash
export XDG_RUNTIME_DIR=/run/user/1000 WAYLAND_DISPLAY=wayland-0
wlr-randr
```

Set a small resolution (use `--custom-mode` if the exact size you want,
e.g. 320x240, isn't in the listed modes):
```bash
wlr-randr --output HDMI-A-1 --custom-mode 320x240@60Hz
```

Make it persistent across reboots via labwc's autostart file:
```bash
mkdir -p ~/.config/labwc
cat > ~/.config/labwc/autostart << 'EOF'
sleep 3
wlr-randr --output HDMI-A-1 --custom-mode 320x240@60Hz &
EOF
```

(The `sleep 3` avoids a race where wlr-randr runs before the compositor has
finished enumerating outputs.)

Also add to `/boot/firmware/config.txt` so a physically-disconnected/absent
monitor doesn't break rendering:
```
hdmi_force_hotplug=1
```

## Step 8 — The mirror script

Copy [`mirror.py`](./mirror.py) to `~/mirror.py` on the Pi. It:

1. Screenshots the Wayland desktop with `grim -c` (`-c` includes the mouse
   cursor — without it, the cursor is invisible on the mirrored screen)
2. Rotates it to match the TFT's portrait orientation
3. Resizes it to the panel's resolution
4. Pushes it over SPI via `adafruit_rgb_display`
5. Repeats, ~3 times/second

```bash
source ~/tft-env/bin/activate
python3 ~/mirror.py
```

## Step 9 — Auto-start on boot

Copy [`tft-mirror.service`](./tft-mirror.service) to
`/etc/systemd/system/tft-mirror.service` (edit the `ExecStart` path/username
if different from `pi`), then:

```bash
sudo systemctl daemon-reload
sudo systemctl enable --now tft-mirror.service
```

## Step 10 — Performance tuning (Pi Zero W is slow)

The Zero W is single-core ARMv6 — running a desktop compositor, screenshot
capture, image processing, and SPI push all on one core is a lot. A few
things help:

**Disable unused background services:**
```bash
sudo systemctl disable --now bluetooth cups cups-browsed ModemManager triggerhappy
```

**Force the performance CPU governor:**
```bash
sudo tee /etc/systemd/system/cpu-performance.service > /dev/null << 'EOF'
[Unit]
Description=Set CPU governor to performance
After=multi-user.target

[Service]
Type=oneshot
ExecStart=/bin/sh -c 'echo performance > /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor'
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
sudo systemctl daemon-reload
sudo systemctl enable --now cpu-performance
```

**Lower the resolution further** (see Step 7) — less data to capture,
process, and transfer per frame is the single biggest lever you have.

If you need genuinely smooth mirroring, consider a **Pi Zero 2 W** instead —
same 40-pin header and form factor (drop-in swap, no rewiring), but a
quad-core Cortex-A53 instead of a single-core ARM1176. Roughly 4-5x more
compute, and the compositor/capture/processing load can spread across
multiple cores instead of fighting for one.

## Known issues / things that didn't work

- **`fbtft` kernel overlay**: broken on modern (6.1+) Bookworm kernels —
  probes but fails with `Missing info about 'dc' gpio` / error -22
  regardless of parameter syntax.
- **`fbcp-ili9341`**: requires `libraspberrypi-dev`, which conflicts with
  the desktop package set (`raspberrypi-ui-mods`) — installing one removes
  the other via apt.
- **`ads7846` touch overlay + `dtparam=spi=on` together**: the generic
  spidev binding claims both chip-selects (CE0 and CE1) by default, so the
  touch overlay never gets to bind CE1. Switching to `dtoverlay=spi0-1cs`
  to free CE1 instead disables **both** default spidev nodes, breaking the
  display's spidev0.0 access too. No clean resolution found — this repo
  does not include touch support.
- **`/dev/fb0` framebuffer reading**: doesn't work under the Wayland
  compositor (labwc) used by modern Raspberry Pi OS — it doesn't write to
  the legacy fbdev layer at all. Use `grim` instead (this repo's approach).
