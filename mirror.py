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
