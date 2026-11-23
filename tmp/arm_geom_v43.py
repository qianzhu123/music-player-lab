# Tonearm geometry verification for v2.9.43 (bigger QQ-proportion arm)
import math
CX, CY, R_DISC, R_ART = 160.0, 160.0, 135.0, 90.0
# Container 140x170 @ left:190, top:-12; pivot local (114,18) -> global (304,6)
PX, PY = 198 + 110, -12 + 18          # global pivot
L = 120.0                              # pivot -> needle-tip (rod 120, tip at head center)
ROD_W, HEAD = 8.0, 24.0                # rod width, head size

def tip(theta_deg):
    t = math.radians(theta_deg)
    # rest = straight down; positive swing moves tip left (Flutter clockwise rotation)
    return (PX - L * math.sin(t), PY + L * math.cos(t))

def dist(p): return math.hypot(p[0] - CX, p[1] - CY)

rest = tip(0); play = tip(22)
print(f"pivot global ({PX},{PY})  dist from disc center = {dist((PX,PY)):.1f} (must > {R_DISC})")
print(f"REST  tip ({rest[0]:.1f},{rest[1]:.1f})  dist={dist(rest):.1f}  (must > {R_DISC}, no touch)")
# head overlap check at rest: head spans tip.x +/- HEAD/2 (approx, unrotated)
disc_edge_at_tip_y = CX + math.sqrt(max(R_DISC**2 - (rest[1]-CY)**2, 0))
print(f"REST  head left edge x={rest[0]-HEAD/2:.1f} vs disc edge x={disc_edge_at_tip_y:.1f} at y={rest[1]:.1f}")
print(f"PLAY  tip ({play[0]:.1f},{play[1]:.1f})  dist={dist(play):.1f}  (must be in 92..133 band)")
# container bounds during sweep: leftmost tip x = play x; head left edge
print(f"PLAY  head left edge x={play[0]-HEAD/2:.1f}  (container left edge global x=190)")
print(f"ARM   length {L} vs disc radius {R_DISC} -> ratio {L/R_DISC:.2f} (QQ-like long arm)")
