#!/bin/bash
# One-shot setup for: Pi Zero W + 2.8" ILI9341 SPI TFT desktop mirror
#
# Usage:
#   1. Wire the TFT first (see README.md / wiring table below).
#   2. Copy this file onto the Pi (e.g. drop it in /boot/firmware/ on the SD
#      card from your computer, or scp it after first boot).
#   3. SSH into the Pi and run:
#        sudo bash setup.sh
#   4. Reboot when it finishes.
#
# Wiring (Pi physical pin -> TFT pin):
#   1  -> VCC     6  -> GND     17 -> LED (backlight)
#   18 -> DC      19 -> MOSI    22 -> RESET
#   23 -> SCK     24 -> CS
#
# Safe to re-run — every step is idempotent.

set -e

if [ "$EUID" -ne 0 ]; then
  echo "Run this with sudo: sudo bash setup.sh"
  exit 1
fi

REAL_USER="${SUDO_USER:-pi}"
REAL_HOME=$(eval echo "~$REAL_USER")
RESOLUTION="320x240"
REFRESH="60"

echo "==> [1/8] Enabling SPI"
raspi-config nonint do_spi 0

echo "==> [2/8] Installing desktop environment (skips if already present)"
apt update
apt install -y raspberrypi-ui-mods lightdm
raspi-config nonint do_boot_behaviour B4

echo "==> [3/8] Installing packages"
apt install -y python3-pip python3-venv git grim libopenblas0

echo "==> [4/8] Setting up Python environment"
sudo -u "$REAL_USER" python3 -m venv "$REAL_HOME/tft-env"
sudo -u "$REAL_USER" "$REAL_HOME/tft-env/bin/pip3" install --upgrade pip
sudo -u "$REAL_USER" "$REAL_HOME/tft-env/bin/pip3" install \
  adafruit-blinka adafruit-circuitpython-rgb-display pillow numpy

echo "==> [5/8] Writing mirror.py"
cat > "$REAL_HOME/mirror.py" << 'PYEOF'
import time, io, subprocess, os, digitalio, board
from PIL import Image
from adafruit_rgb_display import ili9341

TFT_W, TFT_H = 240, 320

env = os.environ.copy()
env['XDG_RUNTIME_DIR'] = '/run/user/1000'
env['WAYLAND_DISPLAY'] = 'wayland-0'

cs = digitalio.DigitalInOut(board.CE0)
dc = digitalio.DigitalInOut(board.D24)
rst = digitalio.DigitalInOut(board.D25)

disp = ili9341.ILI9341(
    board.SPI(), cs=cs, dc=dc, rst=rst,
    baudrate=32000000, width=TFT_W, height=TFT_H, rotation=0
)

while True:
    result = subprocess.run(
        ['grim', '-c', '-t', 'ppm', '-'],
        env=env, capture_output=True
    )
    if result.returncode != 0:
        print('grim error:', result.stderr.decode())
        time.sleep(1)
        continue
    img = Image.open(io.BytesIO(result.stdout)).convert('RGB').rotate(-90, expand=True)
    img = img.resize((TFT_W, TFT_H))
    disp.image(img)
    time.sleep(0.3)
PYEOF
chown "$REAL_USER:$REAL_USER" "$REAL_HOME/mirror.py"

echo "==> [6/8] Setting low HDMI/desktop resolution ($RESOLUTION) for speed"
mkdir -p "$REAL_HOME/.config/labwc"
cat > "$REAL_HOME/.config/labwc/autostart" << EOF
sleep 3
OUT=\$(wlr-randr | head -1 | awk '{print \$1}')
wlr-randr --output "\$OUT" --custom-mode ${RESOLUTION}@${REFRESH}Hz &
EOF
chmod +x "$REAL_HOME/.config/labwc/autostart"
chown -R "$REAL_USER:$REAL_USER" "$REAL_HOME/.config/labwc"

grep -q "hdmi_force_hotplug=1" /boot/firmware/config.txt || \
  echo "hdmi_force_hotplug=1" >> /boot/firmware/config.txt

echo "==> [7/8] Installing systemd service (auto-start on boot)"
cat > /etc/systemd/system/tft-mirror.service << EOF
[Unit]
Description=TFT Desktop Mirror
After=graphical.target

[Service]
Type=simple
ExecStart=$REAL_HOME/tft-env/bin/python3 $REAL_HOME/mirror.py
Restart=always
RestartSec=2
User=root

[Install]
WantedBy=graphical.target
EOF
systemctl daemon-reload
systemctl enable tft-mirror.service

echo "==> [8/8] Performance tuning"
systemctl disable --now bluetooth cups cups-browsed ModemManager triggerhappy 2>/dev/null || true

cat > /etc/systemd/system/cpu-performance.service << 'EOF'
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
systemctl daemon-reload
systemctl enable --now cpu-performance

echo ""
echo "Done. Wire the TFT if you haven't already (see header of this script),"
echo "then reboot:"
echo "  sudo reboot"
