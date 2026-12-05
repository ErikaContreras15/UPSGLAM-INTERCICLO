"""Filtros de UPSGlam, parámetros, máscaras y constantes.


3 filtros de las PRÁCTICAS (mismo kernel y mismos coeficientes):
  media      -> convolucionGPU   máscara k x k de 1/k²            (k = 3, 9 o 21)
  nitidez    -> convolucionGPU   [0 -1 0; -1 5 -1; 0 -1 0]
  laplaciano -> convolucionGPU   [0 1 0; 1 -4 1; 0 1 0]
3 filtros NUEVOS, cada uno con kernel propio:
  remolino   -> remolinoGPU      transformación geométrica con muestreo bilineal
  cartoon    -> cartoonGPU       bordes (Sobel de luminancia) + colores planos + líneas de tinta
  ups        -> efectoUPS        duotono institucional + composición del logo (identidad UPS)

"""
import math

import numpy as np

# ---------------------------------------------------------------------------------------
# Catálogo de filtros. Para cada uno: tipo de operación, kernel CUDA que lo ejecuta,
# parámetros permitidos, tratamiento de bordes y descripción (lo que pide documentar la rúbrica).
# Lo devuelve GET /api/filtros; el backend tiene la misma lista en la tabla 'filtros'.
# ---------------------------------------------------------------------------------------
FILTROS = {
    # ----- Filtros de las prácticas: los tres usan el MISMO kernel de convolución -----
    "media": {
        "nombre": "Media", "origen": "practicas", "tipo": "convolución", "kernel": "convolucionGPU",
        "parametros": {"k": {"valores": [3, 9, 21], "defecto": 9}},       # tamaños de máscara permitidos
        "bordes": "extensión con ceros (igual que las prácticas)",       # fuera de la imagen se cuenta 0
        "descripcion": "Máscara k x k con todos los coeficientes 1/k². Promedia los vecinos: suaviza la imagen.",
    },
    "nitidez": {
        "nombre": "Nitidez", "origen": "practicas", "tipo": "convolución", "kernel": "convolucionGPU",
        "parametros": {"k": {"valores": [3], "defecto": 3}},              # solo existe en 3x3
        "bordes": "extensión con ceros (igual que las prácticas)",
        "descripcion": "Máscara [0 -1 0; -1 5 -1; 0 -1 0]. Refuerza el píxel central frente a sus vecinos: resalta detalles.",
    },
    "laplaciano": {
        "nombre": "Laplaciano", "origen": "practicas", "tipo": "convolución", "kernel": "convolucionGPU",
        "parametros": {"k": {"valores": [3], "defecto": 3}},
        "bordes": "extensión con ceros (igual que las prácticas)",
        "descripcion": "Máscara [0 1 0; 1 -4 1; 0 1 0]. Segunda derivada: deja los contornos.",
    },

    # ----- Filtros nuevos: cada uno con su propio kernel -----
    "remolino": {
        "nombre": "Remolino", "origen": "nuevo", "tipo": "transformación geométrica",
        "kernel": "remolinoGPU",
        "parametros": {"intensidad": {"minimo": 0.0, "maximo": 1.0, "defecto": 0.5}},
        "bordes": "recorte al borde más cercano",                        # el punto de origen no sale de la imagen
        "descripcion": "Gira la imagen alrededor del centro: mucho en el centro y nada en el borde "
                       "del círculo. Intensidad 1 = 1,5 vueltas. Muestreo bilineal.",
    },
    "cartoon": {
        "nombre": "Cartoon", "origen": "nuevo", "tipo": "convolución (Sobel) + cuantización de color",
        "kernel": "cartoonGPU",
        "parametros": {"intensidad": {"minimo": 0.0, "maximo": 1.0, "defecto": 0.5}},
        "bordes": "replicación del píxel más cercano",                   # Sobel en el borde usa el píxel vecino válido
        "descripcion": "Efecto caricatura: colores planos (5 niveles por canal) y líneas de tinta "
                       "donde hay bordes (Sobel sobre la luminancia). Más intensidad = más líneas.",
    },
    "ups": {                                                            # efecto institucional 
        "nombre": "Efecto UPS", "origen": "nuevo",
        "tipo": "transformación de color + composición", "kernel": "efectoUPS",
        "parametros": {"intensidad": {"minimo": 0.0, "maximo": 1.0, "defecto": 0.6}},
        "bordes": "no usa vecinos; marco azul UPS de ~1,2 % del lado menor",
        "descripcion": "Duotono azul UPS (#123672) – amarillo UPS (#F7BF1A) según la luminancia, "
                       "mezclado con el original según la intensidad; marco azul y logotipo UPS "
                       "compuesto con su canal alfa, centrado en la parte superior.",
    },
}

# ---------------------------------------------------------------------------------------
# Constantes de los filtros nuevos (una sola fuente: las usan el motor GPU y la referencia NumPy)
# ---------------------------------------------------------------------------------------
OPACIDAD_LOGO = 0.95                         # opacidad del logotipo en el efecto UPS
NIVELES_CARTOON = 5                          # valores por canal en el efecto cartoon (colores "planos")
VUELTAS_REMOLINO = 1.5                       # intensidad 1 = 1,5 vueltas en el centro


def umbral_cartoon(intensidad):
    """Umbral del borde Sobel a partir del cual se dibuja tinta.
    Intensidad 0 -> umbral 220 (pocas líneas); intensidad 1 -> umbral 60 (muchas líneas)."""
    return 220.0 - 160.0 * intensidad


def remolino_geometria(ancho, alto, intensidad):
    """Ángulo máximo (radianes) y radio (píxeles) del remolino: el círculo inscrito en la imagen.
    Ejemplo: intensidad 0.5 -> 0.75 vueltas = 0.75 * 2π radianes en el centro."""
    return intensidad * VUELTAS_REMOLINO * 2.0 * math.pi, 0.5 * min(ancho, alto)


def mascara(filtro, k):
    """Máscara float32 aplanada (k*k valores en una fila), con los MISMOS coeficientes de las prácticas.
    Se copia a la GPU y el kernel convolucionGPU la recorre fila por fila."""
    if filtro == "media":
        return np.full(k * k, 1.0 / (k * k), dtype=np.float32)       # todos iguales: promedio
    if filtro == "nitidez":
        return np.array([0, -1, 0, -1, 5, -1, 0, -1, 0], dtype=np.float32)
    if filtro == "laplaciano":
        return np.array([0, 1, 0, 1, -4, 1, 0, 1, 0], dtype=np.float32)
    raise ValueError(f"'{filtro}' no usa máscara de convolución")


def validar_parametros(filtro, k=None, intensidad=None):
    """Devuelve los parámetros normalizados o lanza ValueError con un mensaje claro
    (app.py lo convierte en una respuesta 400 'parametro_invalido').
    k e intensidad pueden llegar como texto (formulario) o como número.
    Si no se envía el parámetro, se usa el valor por defecto del catálogo."""
    if filtro not in FILTROS:
        raise ValueError(f"Filtro desconocido: '{filtro}'. Permitidos: {', '.join(FILTROS)}")
    reglas = FILTROS[filtro]["parametros"]

    # Filtros de convolución: el parámetro es k (tamaño de la máscara)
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

    # Filtros nuevos: el parámetro es la intensidad (0 a 1)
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
    """Tamaño y posición del marco, la placa y el logo (cálculo de enteros en la CPU, una sola vez;
    luego el kernel efectoUPS solo compara cada píxel contra estos rectángulos).
    El logo va centrado en la parte superior y ocupa ~28 % del ancho, sin pasar del 25 % del alto.
    En imágenes muy pequeñas (logo de menos de 16 px de ancho) solo se aplican el duotono y el marco (lw = 0)."""
    lado = min(ancho, alto)
    marco = max(1, round(0.012 * lado))            # grosor del marco azul: ~1,2 % del lado menor
    margen = marco + max(2, round(0.03 * lado))    # separación entre el marco y la placa del logo
    lw = round(0.28 * ancho)                       # ancho del logo: 28 % del ancho de la foto
    lh = round(lw * logo_h / logo_w)               # alto proporcional (no se deforma)
    if lh > round(0.25 * alto):                    # en fotos muy anchas, se limita por el alto
        lh = round(0.25 * alto)
        lw = round(lh * logo_w / logo_h)
    pad = max(2, round(0.10 * lh))                 # borde blanco de la placa alrededor del logo
    lx0 = (ancho - lw) // 2                        # centrado arriba: se ve aunque el feed recorte la foto
    ly0 = margen + pad                             # esquina superior izquierda del logo
    if lw < 16 or lh < 4 or lx0 - pad < marco or ly0 - pad < marco:
        lw = lh = lx0 = ly0 = 0                    # imagen muy pequeña: sin logo
    return {"marco": marco, "pad": pad, "lx0": lx0, "ly0": ly0, "lw": lw, "lh": lh}