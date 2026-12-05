"""Validación de los 6 filtros en la GPU (sin HTTP, directo al motor)
"""
import os
import sys

import numpy as np
from PIL import Image

RAIZ = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, RAIZ)
sys.path.insert(0, os.path.join(RAIZ, "pruebas"))
import filtros            # noqa: E402
import motor_gpu          # noqa: E402
import referencias as R   # noqa: E402

TOL = 1e-2
fallos = 0


def revisar(nombre, ok, detalle=""):
    global fallos
    fallos += 0 if ok else 1
    print(f"  {'OK   ' if ok else 'FALLA'} {nombre} {detalle}")


def metricas(info):
    m = info["metricas"]
    return (f"bloque {tuple(m['bloque'])} grid {tuple(m['grid'])} x{m['lanzamientos']} lanz. "
            f"= {m['hilos_totales']} hilos ({m['hilos_sobrantes_por_lanzamiento']} sobrantes/lanz.) "
            f"kernel {m['tiempo_kernel_ms']:.3f} ms")


def tres(plano):
    return np.ascontiguousarray(np.stack([plano, plano, plano]).astype(np.float32))


with Image.open(motor_gpu.RUTA_LOGO) as lg:
    LOGO = np.asarray(lg.convert("RGBA"), dtype=np.float32)

# ---------- 1. Resultados conocidos (4 hilos por bloque) ----------
print("== 1. Entradas pequeñas de resultado conocido (4 hilos/bloque) ==")
motor = motor_gpu.MotorGPU(hilos=4)
print(f"GPU: {motor.gpu} | contexto {motor.t_init:.1f} ms | compilación 4 archivos .cu {motor.t_comp:.1f} ms")
try:
    m5 = np.array([[35, 40, 41, 45, 50], [40, 40, 42, 46, 52], [42, 46, 50, 55, 55],
                   [48, 52, 56, 58, 60], [56, 60, 65, 70, 75]], dtype=np.float32)
    out, info = motor.procesar(tres(m5), "laplaciano", {"k": 3})
    ok = all(abs(out[c, f, k] - e) < 1e-4 for c in range(3) for (f, k), e in
             [((0, 0), -60.0), ((1, 1), 8.0), ((2, 2), -1.0)])
    revisar("laplaciano 5x5 de las prácticas (-60, 8, -1) en R, G y B", ok, "| " + metricas(info))

    img = np.random.default_rng(0).uniform(0, 255, (3, 13, 17)).astype(np.float32)
    out, info = motor.procesar(img, "remolino", {"intensidad": 0.0})
    revisar("remolino intensidad 0: la imagen queda igual", np.allclose(out, img, atol=TOL),
            "| " + metricas(info))

    escalon = np.zeros((3, 5, 5), dtype=np.float32)
    escalon[:, :, 2:] = 255.0
    out, info = motor.procesar(escalon, "cartoon", {"intensidad": 0.5})
    fila = out[0, 2]
    # columnas 0 y 4: zonas planas sin línea (0 y 255); columna 2: borde -> línea de tinta (255·0,15)
    ok = abs(fila[0]) < 1e-3 and abs(fila[4] - 255.0) < 1e-3 and abs(fila[2] - 255.0 * 0.15) < 1e-2
    revisar("cartoon escalón 0|255: zonas planas intactas y línea oscura en el borde", ok,
            f"fila 2 = {np.round(fila, 2).tolist()} | " + metricas(info))
    out, _ = motor.procesar(np.full((3, 8, 8), 100.0, dtype=np.float32), "cartoon", {"intensidad": 1.0})
    revisar("cartoon imagen constante: sin líneas, color cuantizado a 127.5",
            np.allclose(out, 127.5, atol=1e-3), f"valor {out[0, 4, 4]:.2f}")

    for valor, color, nombre in [(0.0, R.AZUL, "negro -> azul UPS"), (255.0, R.AMARILLO, "blanco -> amarillo UPS")]:
        img = np.full((3, 20, 20), valor, dtype=np.float32)
        out, info = motor.procesar(img, "ups", {"intensidad": 1.0})
        centro, borde = out[:, 10, 10], out[:, 0, 0]
        ok = np.allclose(centro, color, atol=TOL) and np.allclose(borde, R.AZUL, atol=TOL)
        revisar(f"UPS intensidad 1, {nombre}; marco azul", ok,
                f"centro {np.round(centro).tolist()} borde {np.round(borde).tolist()}")
    img = np.random.default_rng(0).uniform(0, 255, (3, 20, 20)).astype(np.float32)
    out, _ = motor.procesar(img, "ups", {"intensidad": 0.0})
    g = filtros.geometria_ups(20, 20, motor.logo_w, motor.logo_h)
    interior = slice(g["marco"], 20 - g["marco"])
    revisar("UPS intensidad 0: el interior queda igual al original", np.allclose(
        out[:, interior, interior], img[:, interior, interior], atol=TOL))

    # ---------- 2a. Los 6 filtros frente a NumPy, 37x23, 4 hilos/bloque ----------
    print("== 2a. Seis filtros frente a la referencia NumPy, 37x23 (4 hilos/bloque) ==")
    img = np.random.default_rng(1).uniform(0, 255, (3, 23, 37)).astype(np.float32)
    casos = [("media", {"k": 3}), ("media", {"k": 9}), ("media", {"k": 21}), ("nitidez", {"k": 3}),
             ("laplaciano", {"k": 3}), ("remolino", {"intensidad": 0.5}), ("remolino", {"intensidad": 1.0}),
             ("cartoon", {"intensidad": 0.5}), ("cartoon", {"intensidad": 1.0}),
             ("ups", {"intensidad": 0.6})]
    for f, p in casos:
        out, info = motor.procesar(img, f, p)
        err = float(np.abs(out - R.aplicar(img, f, p, LOGO)).max())
        revisar(f"{f:10s} {p}", err <= TOL, f"error máx {err:.2e} | " + metricas(info))
finally:
    motor.cerrar()

# ---------- 2b. 1003x997 con 256 hilos/bloque (con logo) ----------
print("== 2b. Seis filtros frente a la referencia NumPy, 1003x997 (256 hilos/bloque) ==")
motor = motor_gpu.MotorGPU(hilos=256)
try:
    img = np.random.default_rng(2).uniform(0, 255, (3, 997, 1003)).astype(np.float32)
    for f, p in [("media", {"k": 9}), ("nitidez", {"k": 3}), ("laplaciano", {"k": 3}),
                 ("remolino", {"intensidad": 0.5}), ("cartoon", {"intensidad": 0.5}), ("ups", {"intensidad": 0.6})]:
        out, info = motor.procesar(img, f, p)
        err = float(np.abs(out - R.aplicar(img, f, p, LOGO)).max())
        extra = f" | logo {info['geometria_ups']}" if f == "ups" else ""
        revisar(f"{f:10s} {p}", err <= TOL, f"error máx {err:.2e} | " + metricas(info) + extra)
finally:
    motor.cerrar()

print(f"\nResumen: {'TODO OK' if fallos == 0 else f'{fallos} prueba(s) fallaron'}")
sys.exit(1 if fallos else 0)
