import sys
from PIL import Image, ImageDraw

src = r"C:\Users\Varka\Doubao\chats\2026-12-15\new-chat\_build\mod\artwork\icon_1024.png"
out_clean = r"C:\Users\Varka\Doubao\chats\2026-12-15\new-chat\_build\mod\artwork\icon_clean_1024.png"
res = r"C:\Users\Varka\Doubao\chats\2026-12-15\new-chat\_build\mod\res"

im = Image.open(src).convert("RGB").resize((1024, 1024), Image.LANCZOS)
# 从四边泛洪，把与边缘连通的近白区域标成品红
seeds = [(0, 0), (1023, 0), (0, 1023), (1023, 1023),
         (512, 0), (0, 512), (1023, 512), (512, 1023)]
for p in seeds:
    try:
        ImageDraw.floodfill(im, p, (255, 0, 255), thresh=70)
    except Exception as e:
        print("skip", p, e)

px = im.load()
alpha = Image.new("L", im.size, 255)
ap = alpha.load()
cleared = 0
for y in range(1024):
    for x in range(1024):
        r, g, b = px[x, y]
        if r > 245 and g < 15 and b > 245:
            ap[x, y] = 0
            cleared += 1
out = im.convert("RGBA")
out.putalpha(alpha)
out.save(out_clean)
print("cleared", cleared, "of", 1024 * 1024)

for name, size in [("mdpi", 48), ("hdpi", 72), ("xhdpi", 96), ("xxhdpi", 144), ("xxxhdpi", 192)]:
    im2 = out.resize((size, size), Image.LANCZOS)
    im2.save(rf"{res}\mipmap-{name}\ic_launcher.png")
    print("mipmap", name, size)
out.resize((512, 512), Image.LANCZOS).save(
    r"C:\Users\Varka\Doubao\chats\2026-12-15\new-chat\_build\mod\artwork\icon_512.png")
