#!/usr/bin/env python3
"""Kalibrierwürfel für den Genauigkeitstest des Scanners als STL (Millimeter).

50 mm Kante mit unregelmäßigen, 1 mm tiefen Vertiefungen auf fünf Seiten: Glatte Flächen
findet die Photogrammetrie nicht wieder, die Muster geben ihr Anhaltspunkte und machen jede
Seite unterscheidbar. Vertiefungen statt Noppen, damit die Außenmaße exakt 50 mm bleiben;
ein 4 mm breiter Rand bleibt frei, damit der Messschieber an den Kanten sauber anliegt.

    python3 scripts/calibration_cube.py ~/Downloads/kalibrierwuerfel-50mm.stl
"""
import random
import struct
import sys
from collections import Counter

SIZE = 50          # Kantenlänge in mm, ein Voxel = 1 mm
BORDER = 4         # freier Rand
POCKETS = 22       # Vertiefungen je Seite
SEED = 50          # fest, damit jeder Druck gleich aussieht

# Seiten: (Achse, Richtung). Unterseite (z, -1) bleibt glatt — sie liegt auf dem Druckbett.
FACES = [(0, -1), (0, 1), (1, -1), (1, 1), (2, 1)]


def pocket_voxels():
    """Voxel, die an der jeweiligen Oberfläche entfernt werden."""
    rng = random.Random(SEED)
    removed = set()
    for axis, direction in FACES:
        layer = 0 if direction < 0 else SIZE - 1
        u_axis, v_axis = [a for a in range(3) if a != axis]
        for _ in range(POCKETS):
            w, h = rng.randint(2, 6), rng.randint(2, 6)
            u0 = rng.randint(BORDER, SIZE - BORDER - w)
            v0 = rng.randint(BORDER, SIZE - BORDER - h)
            for u in range(u0, u0 + w):
                for v in range(v0, v0 + h):
                    p = [0, 0, 0]
                    p[axis], p[u_axis], p[v_axis] = layer, u, v
                    removed.add(tuple(p))
    return removed


def triangles():
    removed = pocket_voxels()

    def solid(p):
        return all(0 <= c < SIZE for c in p) and p not in removed

    tris = []
    for x in range(SIZE):
        for y in range(SIZE):
            for z in range(SIZE):
                p = (x, y, z)
                if not solid(p):
                    continue
                for axis in range(3):
                    for direction in (-1, 1):
                        n = list(p)
                        n[axis] += direction
                        if solid(tuple(n)):
                            continue
                        tris.extend(quad(p, axis, direction))
    return tris


def quad(p, axis, direction):
    """Zwei Dreiecke der Voxelseite, gegen den Uhrzeigersinn von außen gesehen."""
    u_axis, v_axis = [a for a in range(3) if a != axis]
    corners = []
    for du, dv in ((0, 0), (1, 0), (1, 1), (0, 1)):
        c = list(p)
        c[axis] += 1 if direction > 0 else 0
        c[u_axis] += du
        c[v_axis] += dv
        corners.append(tuple(float(x) for x in c))
    a, b, c, d = corners
    # Reihenfolge so wählen, dass die Normale nach außen zeigt.
    if normal((a, b, c))[axis] * direction > 0:
        return [(a, b, c), (a, c, d)]
    return [(a, c, b), (a, d, c)]


def normal(t):
    (ax, ay, az), (bx, by, bz), (cx, cy, cz) = t
    ux, uy, uz = bx - ax, by - ay, bz - az
    vx, vy, vz = cx - ax, cy - ay, cz - az
    return (uy * vz - uz * vy, uz * vx - ux * vz, ux * vy - uy * vx)


def check(tris):
    """Wasserdicht und richtig orientiert: jede gerichtete Kante genau einmal, ihr Gegenstück auch."""
    edges = Counter()
    for t in tris:
        for i in range(3):
            edges[(t[i], t[(i + 1) % 3])] += 1
    bad = [e for e, n in edges.items() if n != 1 or edges[(e[1], e[0])] != 1]
    if bad:
        raise SystemExit(f"Netz nicht wasserdicht: {len(bad)} fehlerhafte Kanten")
    volume = sum(
        a[0] * (b[1] * c[2] - b[2] * c[1]) - a[1] * (b[0] * c[2] - b[2] * c[0]) + a[2] * (b[0] * c[1] - b[1] * c[0])
        for a, b, c in tris
    ) / 6
    if volume <= 0:
        raise SystemExit(f"Normalen zeigen nach innen (Volumen {volume:.0f} mm³)")
    return volume


def write_stl(path, tris):
    with open(path, "wb") as f:
        f.write(b"Replicam Kalibrierwuerfel 50 mm".ljust(80, b" "))
        f.write(struct.pack("<I", len(tris)))
        for t in tris:
            f.write(struct.pack("<3f", *normal(t)))
            for v in t:
                f.write(struct.pack("<3f", *v))
            f.write(b"\0\0")


def main():
    if len(sys.argv) != 2:
        raise SystemExit(f"Aufruf: {sys.argv[0]} <ziel.stl>")
    tris = triangles()
    volume = check(tris)
    write_stl(sys.argv[1], tris)
    print(f"{sys.argv[1]}: {len(tris)} Dreiecke, {volume / 1000:.2f} cm³, {SIZE} × {SIZE} × {SIZE} mm")


if __name__ == "__main__":
    main()
