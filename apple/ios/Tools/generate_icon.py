"""Render Pocket's existing 108-unit mark into the required opaque iOS icon."""
from pathlib import Path
from PIL import Image, ImageDraw
import math

root = Path(__file__).resolve().parents[1]
size = 1024
image = Image.new("RGB", (size, size))
pixels = image.load()
for y in range(size):
    for x in range(size):
        t = (x + y) / (size * 2)
        glow = max(0, 1 - math.hypot(x - 850, y - 60) / 860) ** 2 * .24
        a, b, c = (46, 37, 71), (18, 16, 23), (154, 120, 230)
        pixels[x, y] = tuple(int((a[i] * (1-t) + b[i] * t) * (1-glow) + c[i] * glow) for i in range(3))

scale = size / 72
def point(x, y): return ((x - 18) * scale, (y - 18) * scale)
outline = []
def move(x,y): outline.append(point(x,y))
def curve(start, c1, c2, end):
    for i in range(1, 33):
        t=i/32; u=1-t
        move(u*u*u*start[0]+3*u*u*t*c1[0]+3*u*t*t*c2[0]+t*t*t*end[0], u*u*u*start[1]+3*u*u*t*c1[1]+3*u*t*t*c2[1]+t*t*t*end[1])
move(32,37); curve((32,37),(32,33.7),(34.7,31),(38,31)); move(70,31)
curve((70,31),(73.3,31),(76,33.7),(76,37)); move(76,61)
curve((76,61),(76,66),(73.4,69.6),(69,72)); move(58,78.2)
curve((58,78.2),(55.5,79.6),(52.5,79.6),(50,78.2)); move(39,72)
curve((39,72),(34.6,69.6),(32,66),(32,61)); move(32,37)
mask=Image.new("L", (size,size)); ImageDraw.Draw(mask).polygon(outline, fill=255)
paper=Image.new("RGB", (size,size))
for y in range(size):
    t=max(0,min(1,(y/scale+18-31)/48))
    ImageDraw.Draw(paper).line((0,y,size,y),fill=tuple(round(255*(1-t)+c*t) for c in (228,221,242)))
image.paste(paper,(0,0),mask)
draw=ImageDraw.Draw(image)
def stroke(points, color, width):
    coords=[point(*p) for p in points]; w=round(width*scale)
    draw.line(coords, fill=color, width=w, joint="curve")
    for x,y in coords: draw.ellipse((x-w/2,y-w/2,x+w/2,y+w/2), fill=color)
stroke([(44,45),(53,53.5),(44,62)],(27,23,36),5.2)
stroke([(57.5,62),(66,62)],(130,87,216),5.2)
output=root / "Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
image.save(output)
print(output)
