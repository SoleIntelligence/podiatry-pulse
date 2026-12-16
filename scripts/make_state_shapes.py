# Converts us-atlas states-albers-10m.json (TopoJSON) into Sources/PulseCore/Geo/StateShapeData.swift.
# Usage: python3 scripts/make_state_shapes.py states-albers-10m.json Sources/PulseCore/Geo/StateShapeData.swift
# Source: https://cdn.jsdelivr.net/npm/us-atlas@3/states-albers-10m.json (ISC; US Census Bureau boundaries).
import json, sys
src, out = sys.argv[1], sys.argv[2]
t = json.load(open(src))
sx, sy = t["transform"]["scale"]; tx, ty = t["transform"]["translate"]
arcs = []
for arc in t["arcs"]:
    x = y = 0; pts = []
    for dx, dy in arc:
        x += dx; y += dy
        pts.append((x * sx + tx, y * sy + ty))
    arcs.append(pts)
def arc_pts(i):
    return arcs[i] if i >= 0 else list(reversed(arcs[~i]))
def ring(idx):
    pts = []
    for i in idx:
        p = arc_pts(i)
        pts.extend(p if not pts else p[1:])
    # light simplification: drop points within 0.5 units of the last kept point
    kept = [pts[0]]
    for p in pts[1:-1]:
        if abs(p[0]-kept[-1][0]) + abs(p[1]-kept[-1][1]) >= 0.5: kept.append(p)
    kept.append(pts[-1])
    return kept
lines = []
for g in t["objects"]["states"]["geometries"]:
    polys = g["arcs"] if g["type"] == "MultiPolygon" else [g["arcs"]]
    rings = []
    for poly in polys:
        for r in poly:
            rr = ring(r)
            if len(rr) >= 4: rings.append(" ".join(f"{x:.1f},{y:.1f}" for x, y in rr))
    lines.append(f'{g["id"]}|{g["properties"]["name"]}|' + ";".join(rings))
bbox = t["bbox"]
with open(out, "w") as f:
    f.write("// Generated from us-atlas 3.0.1 states-albers-10m (ISC licence; US Census Bureau cartographic boundaries,\n")
    f.write("// public domain). Albers USA projection with Alaska and Hawaii inset, 975 x 610 units.\n")
    f.write("// One line per state: FIPS|Name|ring;ring, each ring \"x,y x,y ...\". Regenerate with scripts/make_state_shapes.py.\n\n")
    f.write("enum StateShapeData {\n    static let width = 975.0\n    static let height = 610.0\n    static let text = \"\"\"\n")
    f.write("\n".join(lines))
    f.write("\n\"\"\"\n}\n")
print(len(lines), "states", sum(len(l) for l in lines)//1024, "KB")
