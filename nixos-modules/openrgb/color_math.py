"""Pure, side-effect-free D65 sRGB <-> Oklab <-> OKLCH and per-device LED calibration."""

from __future__ import annotations

import math
from typing import Any

Vec3 = tuple[float, float, float]
Mat3 = tuple[Vec3, Vec3, Vec3]

IDENTITY_MATRIX: Mat3 = (
    (1.0, 0.0, 0.0),
    (0.0, 1.0, 0.0),
    (0.0, 0.0, 1.0),
)

DEFAULT_L_MIN = 0.55
DEFAULT_C_MIN = 0.06
ACHROMATIC_EPS = 1e-5
GAMUT_EPS = 1e-6


def normalize_hex(value: str) -> str:
    cleaned = value.strip().lstrip("#").upper()
    if len(cleaned) != 6 or any(c not in "0123456789ABCDEF" for c in cleaned):
        raise ValueError(f"invalid hex color: {value!r}")
    return cleaned


def hex_to_srgb(hex_color: str) -> Vec3:
    clean = normalize_hex(hex_color)
    return (
        int(clean[0:2], 16) / 255.0,
        int(clean[2:4], 16) / 255.0,
        int(clean[4:6], 16) / 255.0,
    )


def rgb_bytes_to_hex(rgb: tuple[int, int, int]) -> str:
    return f"{rgb[0]:02X}{rgb[1]:02X}{rgb[2]:02X}"


def srgb_to_linear_channel(c: float) -> float:
    if c <= 0.04045:
        return c / 12.92
    return ((c + 0.055) / 1.055) ** 2.4


def srgb_to_linear(rgb: Vec3) -> Vec3:
    return (
        srgb_to_linear_channel(rgb[0]),
        srgb_to_linear_channel(rgb[1]),
        srgb_to_linear_channel(rgb[2]),
    )


def linear_srgb_to_oklab(rgb: Vec3) -> Vec3:
    r, g, b = rgb
    l_val = 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b
    m_val = 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b
    s_val = 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b

    l_ = math.cbrt(l_val)
    m_ = math.cbrt(m_val)
    s_ = math.cbrt(s_val)

    L = 0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_
    a = 1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_
    b_ok = 0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_
    return (L, a, b_ok)


def oklab_to_linear_srgb(lab: Vec3) -> Vec3:
    L, a, b_ok = lab
    l_ = L + 0.3963377774 * a + 0.2158037573 * b_ok
    m_ = L - 0.1055613458 * a - 0.0638541728 * b_ok
    s_ = L - 0.0894841775 * a - 1.2914855480 * b_ok

    l_val = l_ * l_ * l_
    m_val = m_ * m_ * m_
    s_val = s_ * s_ * s_

    r = +4.0767416621 * l_val - 3.3077115913 * m_val + 0.2309699292 * s_val
    g = -1.2684380046 * l_val + 2.6097574011 * m_val - 0.3413193965 * s_val
    b = -0.0041960863 * l_val - 0.7034186147 * m_val + 1.7076147010 * s_val
    return (r, g, b)


def oklab_to_oklch(lab: Vec3) -> Vec3:
    L, a, b_ok = lab
    C = math.hypot(a, b_ok)
    if C < ACHROMATIC_EPS:
        return (L, 0.0, 0.0)
    return (L, C, math.atan2(b_ok, a))


def oklch_to_oklab(lch: Vec3) -> Vec3:
    L, C, h = lch
    if C < ACHROMATIC_EPS:
        return (L, 0.0, 0.0)
    return (L, C * math.cos(h), C * math.sin(h))


def in_gamut(v: Vec3) -> bool:
    return all(-GAMUT_EPS <= ch <= 1.0 + GAMUT_EPS for ch in v)


def mat_vec(mat: Mat3, v: Vec3) -> Vec3:
    return (
        mat[0][0] * v[0] + mat[0][1] * v[1] + mat[0][2] * v[2],
        mat[1][0] * v[0] + mat[1][1] * v[1] + mat[1][2] * v[2],
        mat[2][0] * v[0] + mat[2][1] * v[1] + mat[2][2] * v[2],
    )


def _clamp_linear(v: Vec3) -> Vec3:
    clamped = (max(0.0, v[0]), max(0.0, v[1]), max(0.0, v[2]))
    peak = max(clamped)
    if peak > 1.0:
        return (clamped[0] / peak, clamped[1] / peak, clamped[2] / peak)
    return clamped


def _gamut_map_constant_hue(
    L: float, C: float, h: float, mat: Mat3, iterations: int = 12
) -> Vec3:
    c_lin = oklab_to_linear_srgb(oklch_to_oklab((L, C, h)))
    r_d = mat_vec(mat, c_lin)
    if in_gamut(r_d) or C < ACHROMATIC_EPS:
        return _clamp_linear(r_d)

    low = 0.0
    high = C
    best = mat_vec(mat, oklab_to_linear_srgb((L, 0.0, 0.0)))
    for _ in range(iterations):
        mid = 0.5 * (low + high)
        c_try = oklab_to_linear_srgb(oklch_to_oklab((L, mid, h)))
        r_try = mat_vec(mat, c_try)
        if in_gamut(r_try):
            low = mid
            best = r_try
        else:
            high = mid
    return _clamp_linear(best)


def preprocess_theme_color(
    hex_color: str,
    *,
    boost: bool = True,
    l_min: float = DEFAULT_L_MIN,
    c_min: float = DEFAULT_C_MIN,
    scale_linear: float = 1.0,
) -> tuple[Vec3, Vec3]:
    """Stage 0: convert sRGB hex to target linear sRGB + OKLCH coordinates."""
    clean = normalize_hex(hex_color)
    if clean == "000000" or scale_linear <= 0.0:
        return (0.0, 0.0, 0.0), (0.0, 0.0, 0.0)

    c_lin = srgb_to_linear(hex_to_srgb(clean))

    if boost:
        L, C, h = oklab_to_oklch(linear_srgb_to_oklab(c_lin))
        L = max(L, l_min)
        if C > 0.015:
            C = max(C, c_min)
        c_lin = _gamut_map_constant_hue(L, C, h, IDENTITY_MATRIX, iterations=16)

    if scale_linear < 1.0:
        c_lin = (
            c_lin[0] * scale_linear,
            c_lin[1] * scale_linear,
            c_lin[2] * scale_linear,
        )

    target_lch = oklab_to_oklch(linear_srgb_to_oklab(c_lin))
    return c_lin, target_lch


def resolve_device_u_max(dev_cal: dict[str, Any]) -> tuple[int, int, int]:
    """Resolve peak channel caps u_max from explicit u_max or white_point."""
    if "u_max" in dev_cal and dev_cal["u_max"] is not None:
        raw = dev_cal["u_max"]
        return (
            max(0, min(255, int(round(raw[0])))),
            max(0, min(255, int(round(raw[1])))),
            max(0, min(255, int(round(raw[2])))),
        )
    u_min = dev_cal.get("u_min", [1, 1, 1])
    wp = dev_cal.get("white_point", [1.0, 1.0, 1.0])
    return tuple(
        max(
            0,
            min(
                255,
                int(round(u_min[i] + (255.0 - u_min[i]) * float(wp[i]))),
            ),
        )
        for i in range(3)
    )


def map_color_for_device(
    c_lin: Vec3,
    target_lch: Vec3,
    dev_cal: dict[str, Any],
) -> tuple[int, int, int]:
    """Stages 1–3: per-device matrix, constant-hue gamut map, gamma & u_min/u_max."""
    u_min_raw = dev_cal.get("u_min", [1, 1, 1])
    u_min = (int(u_min_raw[0]), int(u_min_raw[1]), int(u_min_raw[2]))
    u_max = resolve_device_u_max(dev_cal)
    gamma_raw = dev_cal.get("gamma", [1.0, 1.0, 1.0])
    gamma = (float(gamma_raw[0]), float(gamma_raw[1]), float(gamma_raw[2]))

    mat_raw = dev_cal.get("matrix")
    if mat_raw is not None:
        mat: Mat3 = (
            (float(mat_raw[0][0]), float(mat_raw[0][1]), float(mat_raw[0][2])),
            (float(mat_raw[1][0]), float(mat_raw[1][1]), float(mat_raw[1][2])),
            (float(mat_raw[2][0]), float(mat_raw[2][1]), float(mat_raw[2][2])),
        )
    else:
        mat = IDENTITY_MATRIX

    if c_lin[0] <= 1e-7 and c_lin[1] <= 1e-7 and c_lin[2] <= 1e-7:
        return (0, 0, 0)

    r_d = mat_vec(mat, c_lin)
    if not in_gamut(r_d) and target_lch[1] >= ACHROMATIC_EPS:
        r_d = _gamut_map_constant_hue(
            target_lch[0], target_lch[1], target_lch[2], mat, iterations=12
        )
    else:
        r_d = _clamp_linear(r_d)

    out: list[int] = []
    for i in range(3):
        if r_d[i] <= 1e-7:
            out.append(0)
        else:
            val = round(
                u_min[i]
                + (u_max[i] - u_min[i]) * (r_d[i] ** (1.0 / gamma[i]))
            )
            out.append(max(0, min(255, int(val))))
    return (out[0], out[1], out[2])


def transform_hex_for_device(
    hex_color: str,
    dev_cal: dict[str, Any],
    *,
    theme_preprocess: dict[str, Any] | None = None,
    boost: bool = True,
    scale_linear: float = 1.0,
) -> tuple[int, int, int]:
    tp = theme_preprocess or {}
    c_lin, target_lch = preprocess_theme_color(
        hex_color,
        boost=boost,
        l_min=float(tp.get("L_min", DEFAULT_L_MIN)),
        c_min=float(tp.get("C_min", DEFAULT_C_MIN)),
        scale_linear=scale_linear,
    )
    return map_color_for_device(c_lin, target_lch, dev_cal)
