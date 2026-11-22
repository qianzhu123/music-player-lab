# v2.9.47 QQ-style bent tonearm geometry verification (run BEFORE Flutter code).
# Disc: stack 320, disc 270 (center 160,160, r135), center art r90.
#
# QQ-style structure: pivot top-right with counterweight above; long straight
# rod; S-bend headshell angled toward the disc at the end.
#
# FINAL solution (verified below):
#   rest pose: rod vertical (tilt 0), headshell bends -40deg (toward disc),
#              tip (269.4,282.0), dist 163.9 > 135 -> hangs off disc lower-right
#   play pose: whole arm rotated -10deg (counter-clockwise about pivot),
#              tip (222.1,271.1), dist 127.3 -> ON the rim outer band
#   rod closest to disc center in play pose: 119.0 > 90 (never over cover art)
#   headshell closest: 125.0 (outside art)
#   container: 160x310 @ left:170, top:-12; pivot local (138,18)
#              AnimatedRotation alignment = (-1 + 2*138/160, -1 + 2*18/310)
#                                        = (0.725, -0.884)
import math

CX, CY, R, ART = 160.0, 160.0, 135.0, 90.0
PX, PY = 308.0, 6.0
L1, L2, BEND = 230.0, 60.0, 40.0

def pose(tilt_deg, bs=-1):
    t = math.radians(tilt_deg)
    elbow = (PX + L1 * math.sin(t), PY + L1 * math.cos(t))
    a = t + bs * math.radians(BEND)
    tip = (elbow[0] + L2 * math.sin(a), elbow[1] + L2 * math.cos(a))
    return elbow, tip

def check(name, tilt):
    e, p = pose(tilt)
    d = math.hypot(p[0] - CX, p[1] - CY)
    ok = d > R if tilt == 0 else 118 <= d <= 133
    print(f"{name}: elbow=({e[0]:.0f},{e[1]:.0f}) tip=({p[0]:.1f},{p[1]:.1f}) "
          f"dist={d:.1f} {'OK' if ok else 'FAIL'}")
    return d

check("rest", 0)
check("play", -10)

# rod & headshell clearance in play pose
t = math.radians(-10)
dx, dy = math.sin(t), math.cos(t)
wx, wy = CX - PX, CY - PY
proj = wx * dx + wy * dy
cl = (PX + proj * dx, PY + proj * dy)
print(f"rod closest dist={math.hypot(cl[0]-CX, cl[1]-CY):.1f} (want > {ART})")

e, p = pose(-10)
abx, aby = p[0] - e[0], p[1] - e[1]
apx, apy = CX - e[0], CY - e[1]
proj2 = max(0.0, min(1.0, (apx * abx + apy * aby) / (L2 * L2)))
cp = (e[0] + abx * proj2, e[1] + aby * proj2)
print(f"headshell closest dist={math.hypot(cp[0]-CX, cp[1]-CY):.1f}")

W, H, CL, CT = 160.0, 310.0, 170.0, -12.0
lx, ly = PX - CL, PY - CT
print(f"pivot local=({lx:.0f},{ly:.0f}) alignment=({-1 + 2*lx/W:.3f},{-1 + 2*ly/H:.3f})")
for name, tilt in (("rest", 0), ("play", -10)):
    _, pt = pose(tilt)
    inside = CL <= pt[0] <= CL + W and CT <= pt[1] <= CT + H
    print(f"{name} tip in container: {inside}")
