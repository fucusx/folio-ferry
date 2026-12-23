#!/usr/bin/env python3
"""Deterministic parametric generator for folio-ferry brand assets.

Primary mark: 01 · Riley Continuum (Op-Art Phase Lattice).
Outputs standalone SVGs for four print editions (klein, ikeda, cruzdiez, turrell)
across dark and light surfaces, plus monochrome (currentColor) and favicon assets.

Usage:
    python3 assets/brand/generate.py           # Generate / overwrite all brand SVGs
    python3 assets/brand/generate.py --check   # Verify workspace SVGs match generator
"""

from __future__ import annotations

import argparse
import math
import sys
from pathlib import Path

BRAND_DIR = Path(__file__).resolve().parent
MARK_DIR = BRAND_DIR / "mark"
LOCKUP_DIR = BRAND_DIR / "lockup"

# Geometric invariants of 01 · Riley Continuum (in 120x120 canonical coordinate space)
RIBBON_COUNT = 8
CENTER_X = 60.0
CENTER_Y = 60.0
SPAN_HALF_X = 31.0
Y_TOP = 22.0
Y_BOTTOM = 98.0
WAVE_TILT = 13.5
WAVE_WIDTH = 9.5
FOLD_SHIFT = 5.4
SAMPLES_PER_RIBBON = 40

# Five gallery print editions x (dark, light) surface palettes
# Default flagship edition: verdigris (aligned with Knowledge Runtime v2 architecture design)
EDITIONS: dict[str, dict[str, dict[str, str]]] = {
    "verdigris": {
        "label": "Verdigris Waterway",
        "dark": {
            "pri_hi": "#F8FAFC",
            "pri_mid": "#CCFBF1",
            "trough": "#0F766E",
            "trough_op": "0.56",
            "gleam": "#FFFFFF",
            "tail": "#5EEAD4",
            "tail_op": "0.92",
            "wordmark": "#F8FAFC",
            "hyphen": "#5EEAD4",
        },
        "light": {
            "pri_hi": "#0B1D26",
            "pri_mid": "#134E4A",
            "trough": "#14B8A6",
            "trough_op": "0.48",
            "gleam": "#0F3F3C",
            "tail": "#0D9488",
            "tail_op": "0.94",
            "wordmark": "#0B1D26",
            "hyphen": "#0D9488",
        },
    },
    "klein": {
        "label": "Klein Ultramarine",
        "dark": {
            "pri_hi": "#FFFFFF",
            "pri_mid": "#E2E8F0",
            "trough": "#4F46E5",
            "trough_op": "0.54",
            "gleam": "#FFFFFF",
            "tail": "#818CF8",
            "tail_op": "0.88",
            "wordmark": "#FAFAFA",
            "hyphen": "#818CF8",
        },
        "light": {
            "pri_hi": "#09090B",
            "pri_mid": "#1E1B4B",
            "trough": "#6366F1",
            "trough_op": "0.46",
            "gleam": "#1E1B4B",
            "tail": "#4F46E5",
            "tail_op": "0.92",
            "wordmark": "#09090B",
            "hyphen": "#4F46E5",
        },
    },
    "ikeda": {
        "label": "Ikeda Monochrome",
        "dark": {
            "pri_hi": "#FFFFFF",
            "pri_mid": "#D4D4D8",
            "trough": "#3F3F46",
            "trough_op": "0.52",
            "gleam": "#FFFFFF",
            "tail": "#A1A1AA",
            "tail_op": "0.86",
            "wordmark": "#FAFAFA",
            "hyphen": "#A1A1AA",
        },
        "light": {
            "pri_hi": "#09090B",
            "pri_mid": "#27272A",
            "trough": "#A1A1AA",
            "trough_op": "0.46",
            "gleam": "#18181B",
            "tail": "#52525B",
            "tail_op": "0.90",
            "wordmark": "#09090B",
            "hyphen": "#71717A",
        },
    },
    "cruzdiez": {
        "label": "Cruz-Diez Vermilion",
        "dark": {
            "pri_hi": "#FFFFFF",
            "pri_mid": "#FED7AA",
            "trough": "#C2410C",
            "trough_op": "0.56",
            "gleam": "#FFFFFF",
            "tail": "#FF5526",
            "tail_op": "0.90",
            "wordmark": "#FAFAFA",
            "hyphen": "#FF5526",
        },
        "light": {
            "pri_hi": "#09090B",
            "pri_mid": "#431407",
            "trough": "#FF5526",
            "trough_op": "0.48",
            "gleam": "#431407",
            "tail": "#EA580C",
            "tail_op": "0.92",
            "wordmark": "#09090B",
            "hyphen": "#EA580C",
        },
    },
    "turrell": {
        "label": "Turrell Cyan",
        "dark": {
            "pri_hi": "#FFFFFF",
            "pri_mid": "#BAE6FD",
            "trough": "#0369A1",
            "trough_op": "0.56",
            "gleam": "#FFFFFF",
            "tail": "#38BDF8",
            "tail_op": "0.90",
            "wordmark": "#FAFAFA",
            "hyphen": "#38BDF8",
        },
        "light": {
            "pri_hi": "#09090B",
            "pri_mid": "#0C4A6E",
            "trough": "#38BDF8",
            "trough_op": "0.48",
            "gleam": "#0C4A6E",
            "tail": "#0284C7",
            "tail_op": "0.92",
            "wordmark": "#09090B",
            "hyphen": "#0284C7",
        },
    },
}


def ribbon_outline(samples: list[tuple[float, float, float]]) -> str:
    """Convert centerline samples (x, y, half_width) into a closed SVG path with flat top/bottom cuts."""
    left_pts: list[tuple[float, float]] = []
    right_pts: list[tuple[float, float]] = []
    n = len(samples)

    for i, (x, y, hw) in enumerate(samples):
        if i == 0 or i == n - 1:
            left_pts.append((x - hw, y))
            right_pts.append((x + hw, y))
            continue
        dx = samples[i + 1][0] - samples[i - 1][0]
        dy = samples[i + 1][1] - samples[i - 1][1]
        length = math.hypot(dx, dy) or 1.0
        nx, ny = -dy / length, dx / length
        left_pts.append((x + nx * hw, y + ny * hw))
        right_pts.append((x - nx * hw, y - ny * hw))

    cmds = [f"M{left_pts[0][0]:.2f} {left_pts[0][1]:.2f}"]
    cmds.extend(f"L{px:.2f} {py:.2f}" for px, py in left_pts[1:])
    cmds.extend(f"L{px:.2f} {py:.2f}" for px, py in reversed(right_pts))
    cmds.append("Z")
    return " ".join(cmds)


def build_ribbon_geometry(base_hw: float = 2.38) -> list[tuple[float, str]]:
    """Compute (y_crease, path_d) for each of the 8 continuous ribbons."""
    ribbons: list[tuple[float, str]] = []
    height = Y_BOTTOM - Y_TOP

    for i in range(RIBBON_COUNT):
        u = (i / (RIBBON_COUNT - 1)) * 2.0 - 1.0
        x0 = CENTER_X + u * SPAN_HALF_X
        y_c = CENTER_Y - u * WAVE_TILT

        samples: list[tuple[float, float, float]] = []
        for s in range(SAMPLES_PER_RIBBON + 1):
            y = Y_TOP + (s / SAMPLES_PER_RIBBON) * height
            d = (y - y_c) / WAVE_WIDTH
            shift = FOLD_SHIFT * math.tanh(d)
            modulation = (
                1.0
                - 0.52 * math.exp(-((d + 0.18) ** 2) * 1.8)
                + 0.24 * math.exp(-((d - 0.60) ** 2) * 1.5)
            )
            samples.append((x0 + shift, y, base_hw * modulation))

        ribbons.append((y_c, ribbon_outline(samples)))

    return ribbons


def build_gradient_defs(prefix: str, pal: dict[str, str], ribbons: list[tuple[float, str]]) -> str:
    height = Y_BOTTOM - Y_TOP
    lines = ["  <defs>"]
    for i, (y_c, _) in enumerate(ribbons):
        p_pre = max(0.05, min(0.85, (y_c - 10.0 - Y_TOP) / height)) * 100.0
        p_shadow = max(0.10, min(0.90, (y_c - 2.0 - Y_TOP) / height)) * 100.0
        p_gleam = max(0.15, min(0.95, (y_c + 5.5 - Y_TOP) / height)) * 100.0
        gid = f"{prefix}-r{i}"
        lines.append(
            f'    <linearGradient id="{gid}" gradientUnits="userSpaceOnUse" '
            f'x1="0" y1="{Y_TOP:.0f}" x2="0" y2="{Y_BOTTOM:.0f}">'
        )
        lines.append(f'      <stop offset="0%" stop-color="{pal["pri_hi"]}" stop-opacity="0.95"/>')
        lines.append(f'      <stop offset="{p_pre:.1f}%" stop-color="{pal["pri_mid"]}" stop-opacity="0.90"/>')
        lines.append(
            f'      <stop offset="{p_shadow:.1f}%" stop-color="{pal["trough"]}" '
            f'stop-opacity="{pal["trough_op"]}"/>'
        )
        lines.append(f'      <stop offset="{p_gleam:.1f}%" stop-color="{pal["gleam"]}" stop-opacity="1"/>')
        lines.append(
            f'      <stop offset="100%" stop-color="{pal["tail"]}" stop-opacity="{pal["tail_op"]}"/>'
        )
        lines.append("    </linearGradient>")
    lines.append("  </defs>")
    return "\n".join(lines)


def render_mark_svg(edition: str, surface: str, ribbons: list[tuple[float, str]]) -> str:
    pal = EDITIONS[edition][surface]
    label = EDITIONS[edition]["label"]
    prefix = f"ff-m-{edition}-{surface}"
    defs = build_gradient_defs(prefix, pal, ribbons)
    paths = "\n".join(
        f'  <path d="{d}" fill="url(#{prefix}-r{i})"/>'
        for i, (_, d) in enumerate(ribbons)
    )
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 120 120" fill="none" role="img">\n'
        f'  <title>folio-ferry — Riley Continuum ({label}, {surface})</title>\n'
        f"{defs}\n"
        f"{paths}\n"
        f"</svg>\n"
    )


def render_lockup_svg(edition: str, surface: str, ribbons: list[tuple[float, str]]) -> str:
    pal = EDITIONS[edition][surface]
    label = EDITIONS[edition]["label"]
    prefix = f"ff-l-{edition}-{surface}"
    defs = build_gradient_defs(prefix, pal, ribbons)
    paths = "\n".join(
        f'    <path d="{d}" fill="url(#{prefix}-r{i})"/>'
        for i, (_, d) in enumerate(ribbons)
    )
    # 288x96 horizontal lockup: optically balanced margins (~23px left, ~24px right) around icon + wordmark
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 288 96" fill="none" role="img">\n'
        f'  <title>folio-ferry — Wordmark Lockup ({label}, {surface})</title>\n'
        f"{defs}\n"
        f'  <g transform="translate(8, 4.8) scale(0.72)">\n'
        f"{paths}\n"
        f"  </g>\n"
        f'  <text x="98" y="61" fill="{pal["wordmark"]}" '
        f'font-family="ui-sans-serif, system-ui, -apple-system, BlinkMacSystemFont, \'Inter\', \'Segoe UI\', sans-serif" '
        f'font-size="40" font-weight="600" letter-spacing="-1.2">'
        f'folio<tspan fill="{pal["hyphen"]}">-</tspan>ferry</text>\n'
        f"</svg>\n"
    )


def render_mono_svg(ribbons: list[tuple[float, str]]) -> str:
    paths = "\n".join(f'  <path d="{d}" fill="currentColor"/>' for _, d in ribbons)
    return (
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 120 120" fill="none" role="img">\n'
        "  <title>folio-ferry — Riley Continuum (Monochrome currentColor)</title>\n"
        f"{paths}\n"
        "</svg>\n"
    )


def render_favicon_svg() -> str:
    # Slightly bolder optical weight (base_hw=2.55) inside a deep waterway squircle for 16px/32px crispness
    ribbons = build_ribbon_geometry(base_hw=2.55)
    pal = EDITIONS["verdigris"]["dark"]
    prefix = "ff-fav"
    defs = build_gradient_defs(prefix, pal, ribbons)
    paths = "\n".join(
        f'    <path d="{d}" fill="url(#{prefix}-r{i})"/>'
        for i, (_, d) in enumerate(ribbons)
    )
    return (
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 120 120" fill="none" role="img">\n'
        "  <title>folio-ferry favicon</title>\n"
        f"{defs}\n"
        '  <rect x="0.75" y="0.75" width="118.5" height="118.5" rx="25.25" fill="#0B1D26" stroke="#5EEAD4" stroke-opacity="0.18" stroke-width="1.5"/>\n'
        '  <g transform="translate(60, 60) scale(0.96) translate(-60, -60)">\n'
        f"{paths}\n"
        "  </g>\n"
        "</svg>\n"
    )


def desired_files() -> dict[Path, str]:
    ribbons = build_ribbon_geometry(base_hw=2.38)
    outputs: dict[Path, str] = {
        BRAND_DIR / "logo-mono.svg": render_mono_svg(ribbons),
        BRAND_DIR / "favicon.svg": render_favicon_svg(),
    }
    for edition in EDITIONS:
        for surface in ("dark", "light"):
            outputs[MARK_DIR / f"folio-ferry-mark-{edition}-{surface}.svg"] = render_mark_svg(
                edition, surface, ribbons
            )
            outputs[LOCKUP_DIR / f"folio-ferry-lockup-{edition}-{surface}.svg"] = render_lockup_svg(
                edition, surface, ribbons
            )
    return outputs


def main() -> int:
    parser = argparse.ArgumentParser(description="Generate or verify folio-ferry brand SVGs.")
    parser.add_argument(
        "--check",
        action="store_true",
        help="Exit non-zero if any workspace SVG is missing or out of date.",
    )
    args = parser.parse_args()

    outputs = desired_files()

    if args.check:
        mismatches: list[Path] = []
        for path, expected in outputs.items():
            if not path.exists() or path.read_text(encoding="utf-8") != expected:
                mismatches.append(path)
        if mismatches:
            for m in mismatches:
                print(f"OUT OF DATE: {m.relative_to(BRAND_DIR.parent.parent)}", file=sys.stderr)
            return 1
        print(f"OK: {len(outputs)} brand SVGs match generator.")
        return 0

    for path, content in outputs.items():
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding="utf-8")

    print(f"Generated {len(outputs)} brand SVGs under {BRAND_DIR.relative_to(BRAND_DIR.parent.parent)}/")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
