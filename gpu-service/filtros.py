"""Catálogo de los 6 filtros de UPSGlam, máscaras y parámetros permitidos.

Filtros:
  media, nitidez, laplaciano  -> kernel convolucionGPU
  gaussiano  -> MISMO kernel convolucionGPU con una máscara (binomial 5x5)
  sobel      -> kernel propio sobelGPU (dos máscaras + magnitud, no lineal)
  ups        -> kernel propio efectoUPS (transformación de color + composición del logo)

"""

import numpy as np

# Catálogo público (lo devuelve GET /api/filtros y lo puede copiar el backend a la tabla 'filtros')
FILTROS = {
    "media": {
        "nombre": "Media", "origen": "practicas", "tipo": "convolucion", "kernel": "convolucionGPU",
        "parametros": {"k": {"valores": [3, 9, 21], "defecto": 9}},
        "bordes": "extensión con ceros",
        "descripcion": "Promedio de la vecindad k x k (coeficientes 1/k²). Suaviza y reduce ruido.",
    },
    "nitidez": {
        "nombre": "Nitidez", "origen": "practicas", "tipo": "convolucion", "kernel": "convolucionGPU",
        "parametros": {"k": {"valores": [3], "defecto": 3}},
        "bordes": "extensión con ceros",
        "descripcion": "Máscara [0 -1 0; -1 5 -1; 0 -1 0]. Realza bordes y detalles.",
    },
    "laplaciano": {
        "nombre": "Laplaciano", "origen": "practicas", "tipo": "convolucion", "kernel": "convolucionGPU",
        "parametros": {"k": {"valores": [3], "defecto": 3}},
        "bordes": "extensión con ceros",
        "descripcion": "Máscara [0 1 0; 1 -4 1; 0 1 0]. Segunda derivada: deja los contornos.",
    },
    "gaussiano": {
        "nombre": "Gaussiano", "origen": "nuevo", "tipo": "convolucion", "kernel": "convolucionGPU",
        "parametros": {"k": {"valores": [5], "defecto": 5}},
        "bordes": "extensión con ceros",
        "descripcion": "Máscara binomial 5x5 = [1 4 6 4 1]ᵀ[1 4 6 4 1]/256. Suavizado que da "
                       "más peso al centro que la media; conserva mejor los bordes.",
    },
    "sobel": {
        "nombre": "Sobel", "origen": "nuevo", "tipo": "gradiente (dos convoluciones + magnitud)",
        "kernel": "sobelGPU",
        "parametros": {"k": {"valores": [3], "defecto": 3}},
        "bordes": "replicación del píxel más cercano",
        "descripcion": "Gx=[-1 0 1; -2 0 2; -1 0 1], Gy=[-1 -2 -1; 0 0 0; 1 2 1]; salida "
                       "sqrt(Gx²+Gy²). Resalta los bordes en cualquier dirección.",
    },
    "ups": {
        "nombre": "Efecto UPS", "origen": "nuevo",
        "tipo": "transformación de color + composición", "kernel": "efectoUPS",
        "parametros": {"intensidad": {"minimo": 0.0, "maximo": 1.0, "defecto": 0.6}},
        "bordes": "no usa vecinos; marco azul UPS de ~1,2 % del lado menor",
        "descripcion": "Duotono azul UPS (#123672) – amarillo UPS (#F7BF1A) según la luminancia, "
                       "mezclado con el original según la intensidad; marco azul y logotipo UPS "
                       "compuesto con su canal alfa en la esquina inferior derecha.",
    },
}

OPACIDAD_LOGO = 0.95


def mascara(filtro, k):
    """Máscara float32 aplanada (k*k) para los filtros que usan convolucionGPU."""
    if filtro == "media":
        return np.full(k * k, 1.0 / (k * k), dtype=np.float32)
    if filtro == "nitidez":
        return np.array([0, -1, 0, -1, 5, -1, 0, -1, 0], dtype=np.float32)
    if filtro == "laplaciano":
        return np.array([0, 1, 0, 1, -4, 1, 0, 1, 0], dtype=np.float32)
    if filtro == "gaussiano":
        g = np.array([1, 4, 6, 4, 1], dtype=np.float32)
        return (np.outer(g, g) / 256.0).astype(np.float32).ravel()
    raise ValueError(f"El filtro '{filtro}' no usa máscara de convolución")


def validar_parametros(filtro, k=None, intensidad=None):
    """Devuelve los parámetros normalizados o lanza ValueError con un mensaje claro.
    k e intensidad pueden llegar como texto (formulario) o como número."""
    if filtro not in FILTROS:
        raise ValueError(f"Filtro desconocido: '{filtro}'. Permitidos: {', '.join(FILTROS)}")
    reglas = FILTROS[filtro]["parametros"]
    if "k" in reglas:
        if k in (None, ""):
            k = reglas["k"]["defecto"]
        try:
            k = int(k)
        except (TypeError, ValueError):
            raise ValueError("El tamaño de máscara 'k' debe ser un número entero.")
        if k not in reglas["k"]["valores"]:
            raise ValueError(f"Tamaño de máscara {k} no permitido para '{filtro}'. "
                             f"Permitidos: {reglas['k']['valores']}")
        return {"k": k}
    r = reglas["intensidad"]
    if intensidad in (None, ""):
        intensidad = r["defecto"]
    try:
        intensidad = float(intensidad)
    except (TypeError, ValueError):
        raise ValueError("La 'intensidad' debe ser un número entre 0 y 1.")
    if not (r["minimo"] <= intensidad <= r["maximo"]):
        raise ValueError(f"La 'intensidad' debe estar entre {r['minimo']} y {r['maximo']}.")
    return {"intensidad": intensidad}


def geometria_ups(ancho, alto, logo_w, logo_h):
    """Tamaño y posición del marco, la placa y el logo (cálculo de enteros en la CPU).
    El logo ocupa ~28 % del ancho, sin pasar del 25 % del alto. En imágenes muy pequeñas
    (logo de menos de 16 px de ancho) solo se aplican el duotono y el marco (lw = 0)."""
    lado = min(ancho, alto)
    marco = max(1, round(0.012 * lado))
    margen = marco + max(2, round(0.03 * lado))
    lw = round(0.28 * ancho)
    lh = round(lw * logo_h / logo_w)
    if lh > round(0.25 * alto):
        lh = round(0.25 * alto)
        lw = round(lh * logo_w / logo_h)
    pad = max(2, round(0.10 * lh))
    lx0 = ancho - margen - pad - lw
    ly0 = alto - margen - pad - lh
    if lw < 16 or lh < 4 or lx0 - pad < marco or ly0 - pad < marco:
        lw = lh = lx0 = ly0 = 0
    return {"marco": marco, "pad": pad, "lx0": lx0, "ly0": ly0, "lw": lw, "lh": lh}
