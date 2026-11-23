# Verify v2.9.50 tonearm geometry (continuous S-curve rod, QQ reference style)
# Container 160x310 @ left:170, top:-12. Pivot global (308,6) = local (138,18).
# Playing: whole arm rotates +10 deg clockwise about pivot (AnimatedRotation turns:+10/360).
# Rest: rod hangs vertical from pivot down to elbow (138,248), then S-bend to
# headshell center at local (96,286) -> tip near (92,290).
# Disc: center global (192, 187)? Actually disc center from earlier scripts:
import math

# From tmp/arm_geom_v47.py results: pivot global (308,6), disc center such that
# rest tip dist 163.9, play tip dist 127.3. Disc center global = (308-?)...
# v47 verified: play tip (222.1,271.1) dist 127.3 -> disc center solves:
# dist((222.1,271.1),(cx,cy))=127.3 and dist((269.4,282.0),(cx,cy))=163.9
# and disc radius 135 (rim band 118-133).
# Assume disc center (192.8, 187.2) from earlier work; verify:
cx, cy = 192.8, 187.2
def dist(x1,y1,x2,y2): return math.hypot(x2-x1, y2-y1)

# v2.9.50 geometry: container local coords, global = local + (170,-12)
# Pivot local (138,18) -> global (308,6). Rest pose:
# rod: pivot (138,18) straight down to elbow (138,248) (len 230)
# S-bend: cubic bezier from elbow (138,248) with control points
#   c1 (138,278) (continue straight down 30), c2 (96,268), end (96,286)
# headshell center (96,286), tip below at (96,296)
elbow = (138, 248)
head = (96, 286)
tip_rest_local = (96, 296)
tip_rest_global = (tip_rest_local[0]+170, tip_rest_local[1]-12)
print("rest tip global:", tip_rest_global,
      "dist:", round(dist(*tip_rest_global, cx, cy),1))

# Playing: rotate about pivot by +10 deg clockwise (Flutter turns:+10/360).
# In y-down coords, clockwise rotation matrix: (x,y)->(px + dx*cos - dy*(-sin)?)...
# Flutter rotation by angle t (positive = clockwise on screen with y-down):
# standard matrix [cos t, -sin t; sin t, cos t] applied in y-down space
# rotates (0,1)->(-sin t, cos t): down vector swings LEFT (toward disc). Good.
def rot(px, py, x, y, deg):
    t = math.radians(deg)
    dx, dy = x-px, y-py
    return (px + dx*math.cos(t) - dy*math.sin(t),
            py + dx*math.sin(t) + dy*math.cos(t))

tip_play_global = rot(308, 6, *tip_rest_global, 10)
print("play tip global:", tuple(round(v,1) for v in tip_play_global),
      "dist:", round(dist(*tip_play_global, cx, cy),1))

# rod closest approach to disc center (sample the path)
pts = []
# straight segment
for i in range(0, 101):
    f = i/100
    pts.append((138 + (elbow[0]-138)*f, 18 + (elbow[1]-18)*f))
# bezier segment
c1, c2 = (138, 278), (96, 268)
for i in range(0, 101):
    f = i/100
    x = (1-f)**3*elbow[0] + 3*(1-f)**2*f*c1[0] + 3*(1-f)*f**2*c2[0] + f**3*head[0]
    y = (1-f)**3*elbow[1] + 3*(1-f)**2*f*c1[1] + 3*(1-f)*f**2*c2[1] + f**3*head[1]
    pts.append((x, y))

def min_dist(pts, deg):
    m = 1e9
    for (x,y) in pts:
        g = (x+170, y-12)
        g = rot(308, 6, *g, deg)
        m = min(m, dist(*g, cx, cy))
    return m

print("rod min dist rest:", round(min_dist(pts, 0),1))
print("rod min dist play:", round(min_dist(pts, 10),1))
