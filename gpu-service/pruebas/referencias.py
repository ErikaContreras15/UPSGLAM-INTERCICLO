"""Versiones NumPy (CPU) de los 6 filtros, SOLO para VALIDAR la GPU.
"""
import os
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import filtros  # noqa: E402  (mismas máscaras, geometría del logo y opacidad que usa la GPU)


# ---------- Convolución: media, nitidez, laplaciano----------
def convolucion(plano, mascara, k):
    """Misma regla que convolucionGPU (kernel de la P02):
    - bordes: EXTENSIÓN CON CEROS (np.pad rellena con 0 los r = k//2 píxeles de alrededor)
    - un plano a la vez (la GPU también lanza el kernel una vez por canal)
    En vez de recorrer píxel por píxel, suma k*k copias desplazadas de la imagen, cada una
    multiplicada por su coeficiente: es la misma suma de productos, escrita de otra forma."""
    r = k // 2
    alto, ancho = plano.shape
    p = np.pad(plano.astype(np.float64), r)               # ceros alrededor
    m = mascara.reshape(k, k).astype(np.float64)
    out = np.zeros((alto, ancho))
    for i in range(k):
        for j in range(k):
            out += m[i, j] * p[i:i + alto, j:j + ancho]   # vecino (i-r, j-r) de todos los píxeles
    return out.astype(np.float32)


# ---------- Remolino ----------
def remolino(planos, intensidad):
    """Misma regla que remolinoGPU: mapeo inverso con rotación alrededor del centro,
    ángulo = angulo_max·(1 − d/radio)² dentro del radio, recorte al borde y muestreo BILINEAL."""
    _, alto, ancho = planos.shape
    angulo_max, radio = filtros.remolino_geometria(ancho, alto, intensidad)
    yy, xx = np.mgrid[0:alto, 0:ancho].astype(np.float64)
    cx, cy = (ancho - 1) * 0.5, (alto - 1) * 0.5
    dx, dy = xx - cx, yy - cy
    d = np.sqrt(dx * dx + dy * dy)
    a = np.where(d < radio, angulo_max * (1 - d / radio) ** 2, 0.0)
    sx = np.clip(cx + np.cos(a) * dx - np.sin(a) * dy, 0, ancho - 1)
    sy = np.clip(cy + np.sin(a) * dx + np.cos(a) * dy, 0, alto - 1)
    x0, y0 = sx.astype(int), sy.astype(int)
    x1, y1 = np.minimum(x0 + 1, ancho - 1), np.minimum(y0 + 1, alto - 1)
    fx, fy = sx - x0, sy - y0
    P = planos.astype(np.float64)
    out = ((1 - fx) * (1 - fy) * P[:, y0, x0] + fx * (1 - fy) * P[:, y0, x1]
           + (1 - fx) * fy * P[:, y1, x0] + fx * fy * P[:, y1, x1])
    return out.astype(np.float32)


# ---------- Cartoon ----------
def cartoon(planos, intensidad):
    """Misma regla que cartoonGPU (los 3 canales juntos, borde replicado):
    1) Sobel sobre la luminancia, 2) colores cuantizados a NIVELES_CARTOON por canal,
    3) oscurecer con t = clamp((borde − umbral)/50, 0, 1): salida = c'·(1 − 0.85·t)."""
    P = planos.astype(np.float64)
    lum = 0.299 * P[0] + 0.587 * P[1] + 0.114 * P[2]
    p = np.pad(lum, 1, mode="edge")
    alto, ancho = lum.shape
    v = lambda i, j: p[i:i + alto, j:j + ancho]           # noqa: E731  vecino (i-1, j-1)
    gx = (v(0, 2) + 2 * v(1, 2) + v(2, 2)) - (v(0, 0) + 2 * v(1, 0) + v(2, 0))
    gy = (v(2, 0) + 2 * v(2, 1) + v(2, 2)) - (v(0, 0) + 2 * v(0, 1) + v(0, 2))
    borde = np.sqrt(gx * gx + gy * gy)
    t = np.clip((borde - filtros.umbral_cartoon(intensidad)) / 50.0, 0, 1)
    paso = 255.0 / (filtros.NIVELES_CARTOON - 1)
    plano_cuant = np.floor(planos.astype(np.float64) / paso + 0.5) * paso
    return (plano_cuant * (1 - 0.85 * t)).astype(np.float32)


# ---------- Efecto UPS (filtro institucional) ----------
# Colores tomados del logotipo oficial (deben coincidir con los #define de efecto_ups.cu)
AZUL = np.array([18.0, 54.0, 114.0])        # #123672
AMARILLO = np.array([247.0, 191.0, 26.0])   # #F7BF1A


def efecto_ups(planos, logo_rgba, intensidad, opacidad=filtros.OPACIDAD_LOGO):
    """Misma regla que efectoUPS. Es TRANSFORMACIÓN DE COLOR + COMPOSICIÓN (no convolución).
    planos: (3, alto, ancho) float32; logo_rgba: (h, w, 4) en 0..255.
    Pasos en el mismo orden que el kernel: 1) duotono, 2) marco, 3a) placa, 3b) logo."""
    _, alto, ancho = planos.shape
    lh_, lw_ = logo_rgba.shape[:2]
    g = filtros.geometria_ups(ancho, alto, lw_, lh_)       # MISMA región que recibe el kernel
    img = planos.astype(np.float64).transpose(1, 2, 0)     # (alto, ancho, 3)

    # 1) Duotono: luminancia (pesos estándar ITU-R BT.601) -> degradado azul (oscuro) a amarillo (claro),
    #    mezclado con el color original según la intensidad (0 = original, 1 = solo duotono)
    lum = 0.299 * img[..., 0] + 0.587 * img[..., 1] + 0.114 * img[..., 2]
    t = np.clip(lum / 255.0, 0, 1)[..., None]
    duo = AZUL + (AMARILLO - AZUL) * t
    out = (1 - intensidad) * img + intensidad * duo

    # 2) Marco azul UPS de 'marco' píxeles en los cuatro lados
    yy, xx = np.mgrid[0:alto, 0:ancho]
    m = g["marco"]
    en_marco = (xx < m) | (xx >= ancho - m) | (yy < m) | (yy >= alto - m)
    out[en_marco] = AZUL

    # 3) Solo si la imagen es suficientemente grande para el logo (lw > 0)
    if g["lw"] > 0:
        x0, y0, lw, lh, pad = g["lx0"], g["ly0"], g["lw"], g["lh"], g["pad"]

        # 3a) Placa blanca al 85 % detrás del logo (para que el logo azul se lea sobre el duotono)
        placa = (xx >= x0 - pad) & (xx < x0 + lw + pad) & (yy >= y0 - pad) & (yy < y0 + lh + pad)
        out[placa] = 0.15 * out[placa] + 0.85 * 255.0

        # 3b) Logo: cada píxel de la región busca su posición (u, v) en el logo original
        #     (escalado) y mezcla los 4 vecinos más cercanos (muestreo BILINEAL)
        ys, xs = np.mgrid[y0:y0 + lh, x0:x0 + lw]
        u = np.clip((xs - x0 + 0.5) * lw_ / lw - 0.5, 0, lw_ - 1)
        v = np.clip((ys - y0 + 0.5) * lh_ / lh - 0.5, 0, lh_ - 1)
        u0, v0 = u.astype(int), v.astype(int)
        u1, v1 = np.minimum(u0 + 1, lw_ - 1), np.minimum(v0 + 1, lh_ - 1)
        fu, fv = (u - u0)[..., None], (v - v0)[..., None]
        L = logo_rgba.astype(np.float64)
        # Alfa PREMULTIPLICADO: el color se multiplica por su transparencia antes de mezclar,
        # así los bordes transparentes del logo no dejan un halo oscuro
        prem = lambda a, b: np.concatenate([L[a, b, :3] * L[a, b, 3:] / 255.0,   # noqa: E731
                                            L[a, b, 3:] / 255.0], -1)
        s = ((1 - fu) * (1 - fv) * prem(v0, u0) + fu * (1 - fv) * prem(v0, u1)
             + (1 - fu) * fv * prem(v1, u0) + fu * fv * prem(v1, u1)) * opacidad
        # Regla de mezcla: resultado = color_logo·alfa + (1 − alfa)·fondo
        reg = out[y0:y0 + lh, x0:x0 + lw]
        out[y0:y0 + lh, x0:x0 + lw] = s[..., :3] + (1 - s[..., 3:]) * reg
    return out.transpose(2, 0, 1).astype(np.float32)        # de vuelta a planos (3, alto, ancho)


# ---------- Punto de entrada que usa probar_filtros.py ----------
def aplicar(planos, filtro, params, logo_rgba=None):
    """Aplica la referencia del filtro pedido (mismo reparto que la GPU:
    convolución plano por plano; remolino, cartoon y UPS con los 3 canales juntos)."""
    if filtro in ("media", "nitidez", "laplaciano"):
        k = params["k"]
        return np.stack([convolucion(p, filtros.mascara(filtro, k), k) for p in planos])
    if filtro == "remolino":
        return remolino(planos, params["intensidad"])
    if filtro == "cartoon":
        return cartoon(planos, params["intensidad"])
    if filtro == "ups":
        return efecto_ups(planos, logo_rgba, params["intensidad"])
    raise ValueError(f"Filtro sin referencia: {filtro}")
