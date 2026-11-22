# v2.9.46 tonearm geometry verification (run BEFORE writing Flutter code).
# Disc: stack 320, disc 270 (center 160,160, r135), center art r90.
# Goals (user 11-22):
#   1. Longer arm, QQ-like; playing needle tip touches disc LOWER black edge.
#   2. Rest tip hangs off disc (>135 from center).
#   3. Rod may cross vinyl surface but never the center art (r90).
import math

CX, CY, R, ART = 160.0, 160.0, 135.0, 90.0
PX, PY = 308.0, 6.0          # pivot (base axle) global
THETA = math.radians(50)     # play tip direction below horizontal from center
D = 132.0                    # tip distance from center (just inside rim = touch)

tip = (CX + D * math.cos(THETA), CY + D * math.sin(THETA))
vx, vy = tip[0] - PX, tip[1] - PY
L = math.hypot(vx, vy)
phi = math.degrees(math.acos(vy / L))  # clockwise swing from vertical rest
print(f"play tip=({tip[0]:.1f},{tip[1]:.1f}) dist={D} L={L:.1f} swing={phi:.1f}deg")

rest_tip = (PX, PY + L)
rd = math.hypot(rest_tip[0] - CX, rest_tip[1] - CY)
print(f"rest tip=({rest_tip[0]:.1f},{rest_tip[1]:.1f}) dist={rd:.1f} -> {'OK off-disc' if rd > R else 'FAIL'}")

# rod-to-center closest distance (play pose): must be > ART (not over cover art)
w = (CX - PX, CY - PY)
proj = (w[0] * vx + w[1] * vy) / L
cl = (PX + proj / L * vx, PY + proj / L * vy)
cd = math.hypot(cl[0] - CX, cl[1] - CY)
print(f"rod closest point=({cl[0]:.1f},{cl[1]:.1f}) dist={cd:.1f} -> {'OK' if cd > ART else 'FAIL crosses art'}")

# container layout: W=140 H=295 left=185 top=-12  => pivot local (123,18)
W, H, CL, CT = 140.0, 295.0, 185.0, -12.0
lx, ly = PX - CL, PY - CT
print(f"pivot local=({lx:.0f},{ly:.0f}); alignment=({-1 + 2*lx/W:.3f},{-1 + 2*ly/H:.3f})")
print(f"rod: left={lx-3:.0f} top={ly:.0f} height={L:.0f}")
print(f"head(rest): left={lx-11:.0f} top={ly + L - 11:.0f} (bottom {ly + L + 11:.1f} vs H={H})")
head_left = tip[0] - 11
edge_dx = math.sqrt(R * R - (tip[1] - CY) ** 2)
print(f"play head left x={head_left:.1f} vs disc right edge at that y={CX + edge_dx:.1f} (head sits on rim)")
