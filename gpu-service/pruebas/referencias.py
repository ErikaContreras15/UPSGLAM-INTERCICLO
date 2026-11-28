"""VALIDAR la GPU / Validación funcional, fila "Filtros y efecto UPS


Comprobación independiente: el kernel recorre píxel por píxel (un hilo por
píxel); aquí se calcula toda la imagen de una vez con desplazamientos de arreglos (NumPy) y en
float64. Si dos formas distintas de calcular dan lo mismo, el kernel está bien.
"""
import os
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import filtros  # noqa: E402  (mismas máscaras, geometría del logo y opacidad que usa la GPU)


# ---------- Convolución: media, nitidez, laplaciano, gaussiano ----------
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


# ---------- Sobel (filtro nuevo) ----------
def sobel(plano):
    """Misma regla que sobelGPU:
    - bordes: REPLICACIÓN (mode="edge" copia el píxel más cercano). Es distinto de la
      convolución a propósito: con ceros, el borde de la foto saldría como un contorno falso.
    - Gx = [-1 0 1; -2 0 2; -1 0 1], Gy = [-1 -2 -1; 0 0 0; 1 2 1]
    - salida = sqrt(Gx² + Gy²)  -> NO lineal (no es una sola convolución)."""
    p = np.pad(plano.astype(np.float64), 1, mode="edge")
    alto, ancho = plano.shape
    v = lambda i, j: p[i:i + alto, j:j + ancho]           # noqa: E731  vecino (i-1, j-1)
    gx = (v(0, 2) + 2 * v(1, 2) + v(2, 2)) - (v(0, 0) + 2 * v(1, 0) + v(2, 0))   # derecha - izquierda
    gy = (v(2, 0) + 2 * v(2, 1) + v(2, 2)) - (v(0, 0) + 2 * v(0, 1) + v(0, 2))   # abajo - arriba
    return np.sqrt(gx * gx + gy * gy).astype(np.float32)


# ---------- Efecto UPS (filtro institucional) ----------
AZUL = np.array([18.0, 54.0, 114.0])        # #123672
AMARILLO = np.array([247.0, 191.0, 26.0])   # #F7BF1A


def efecto_ups(planos, logo_rgba, intensidad, opacidad=filtros.OPACIDAD_LOGO):
    """Misma regla que efectoUPS. Es TRANSFORMACIÓN DE COLOR + COMPOSICIÓN (no convolución).
    planos: (3, alto, ancho) float32; logo_rgba: (h, w, 4) en 0..255.
    Pasos en el mismo orden que el kernel: 1) duotono, 2) marco, 3a) placa, 3b) logo."""
    _, alto, ancho = planos.shape
    lh_, lw_ = logo_rgba.shape[:2]
    g = filtros.geometria_ups(ancho, alto, lw_, lh_)       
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
    """Aplica la referencia del filtro pedido. Igual que la GPU:
    convolución y Sobel plano por plano; el efecto UPS con los 3 canales juntos."""
    if filtro == "sobel":
        return np.stack([sobel(p) for p in planos])
    if filtro == "ups":
        return efecto_ups(planos, logo_rgba, params["intensidad"])
    k = params["k"]
    return np.stack([convolucion(p, filtros.mascara(filtro, k), k) for p in planos])