"""Filtros de UPSGlam en la GPU con PyCUDA.
"""
import os
import time

import numpy as np
from PIL import Image

import filtros
from filtros import FILTROS

AQUI = os.path.dirname(os.path.abspath(__file__))
DIR_KERNELS = os.path.join(AQUI, "kernels")
RUTA_LOGO = os.environ.get("LOGO_UPS", os.path.join(AQUI, "assets", "logo_ups.png"))


CONVOLUCION = {"media", "nitidez", "laplaciano"}


# ---------- Errores propios: app.py los convierte en respuestas HTTP claras ----------
class GPUNoDisponible(RuntimeError):
    """No hay GPU NVIDIA visible (driver, --gpus all / deploy.devices, NVIDIA Container Toolkit).
    app.py responde 503 gpu_no_disponible. Guía: "la falta de GPU deberá generar un diagnóstico
    claro; no sustituir silenciosamente PyCUDA por CPU"."""


class SinMemoriaGPU(RuntimeError):
    """La imagen no cabe en la memoria de la GPU. app.py responde 507 sin_memoria_gpu."""


# ---------- Imágenes: planos float32 (canales, alto, ancho) ----------
# Pillow entrega la foto como (alto, ancho, 3): los colores de cada píxel juntos.
# La GPU la necesita en PLANOS (3, alto, ancho): todo el rojo, luego todo el verde, luego el azul.
# Así cada plano es un bloque continuo de N floats y el kernel lo recorre con 'id'.
def a_planos(img):
    """Imagen Pillow -> float32 contiguo (3, alto, ancho). Todo se procesa en RGB.
    Pillow solo LEE y convierte (lo permite la guía); el filtro lo hace la GPU."""
    arr = np.asarray(img.convert("RGB"), dtype=np.float32)      # (alto, ancho, 3)
    return np.ascontiguousarray(arr.transpose(2, 0, 1))         # contiguo: lo exige memcpy


def a_visual(planos):
    """Redondeo + recorte a [0, 255] (igual que las prácticas) -> imagen Pillow RGB.
    Solo para mostrar: los negativos del laplaciano o los >255 de nitidez se recortan aquí."""
    vis = np.clip(np.rint(planos), 0, 255).astype(np.uint8)
    return Image.fromarray(vis.transpose(1, 2, 0), mode="RGB")


def guardar_raw(ruta, planos):
    """float32 crudo, plano por plano (R, luego G, luego B), SIN recortar.
    Guía: "comparar valores antes del recorte para visualización" -> se valida con este archivo."""
    np.ascontiguousarray(planos, dtype=np.float32).tofile(ruta)


def _leer_kernel(nombre):
    with open(os.path.join(DIR_KERNELS, nombre), encoding="utf-8") as f:
        return f.read()


class MotorGPU:
    def __init__(self, hilos=256):
        # 1) Contexto CUDA (una sola vez). Sin GPU: error claro, NUNCA se usa la CPU.
        #    Crearlo cuesta ~0,2–2,7 s: por eso se crea al arrancar y no por solicitud.
        t0 = time.perf_counter()
        try:
            import pycuda.driver as drv
            drv.init()
            self.ctx = drv.Device(0).make_context()
        except Exception as e:
            raise GPUNoDisponible(
                f"No se pudo iniciar CUDA ({e}). Revise el driver NVIDIA, el NVIDIA Container "
                "Toolkit y que el contenedor tenga acceso a la GPU.") from e
        self.drv = drv
        self.t_init = (time.perf_counter() - t0) * 1000.0
        self.d_logo = None
        try:
            # Límite del dispositivo: hilos por bloque permitidos (1024 en GPUs actuales).
            # 256 es múltiplo de 32 (tamaño de un warp), el mismo valor de las prácticas.
            dev = self.ctx.get_device()
            max_hilos = dev.get_attribute(drv.device_attribute.MAX_THREADS_PER_BLOCK)
            if not 1 <= hilos <= max_hilos:
                raise ValueError(f"hilos por bloque fuera de rango (1..{max_hilos})")
            self.hilos = hilos
            self.gpu = dev.name()
            self.memoria_total_mb = drv.mem_get_info()[1] / 2**20

            # 2) Compilación de los 4 archivos .cu con nvcc (una sola vez, ~0,2 s cada uno).
            #    SourceModule = compilación en tiempo de ejecución; cache_dir=False para que
            #    compile de verdad y el tiempo medido sea real.
            from pycuda.compiler import SourceModule

            def modulo(archivo):
                return SourceModule(_leer_kernel(archivo), options=["-O2"], cache_dir=False)

            t0 = time.perf_counter()
            self.k_conv = modulo("convolucion.cu").get_function("convolucionGPU")
            self.k_remolino = modulo("remolino.cu").get_function("remolinoGPU")
            self.k_cartoon = modulo("cartoon.cu").get_function("cartoonGPU")
            self.k_ups = modulo("efecto_ups.cu").get_function("efectoUPS")
            self.t_comp = (time.perf_counter() - t0) * 1000.0

            # 3) Logo UPS en la GPU (Pillow solo lo LEE; el escalado y la mezcla son del kernel).
            #    Guía: "las bibliotecas podrán utilizarse para cargar el recurso gráfico".
            #    Se sube UNA vez (RGBA en planos, ~3,9 MB) y se reutiliza en todas las solicitudes.
            with Image.open(RUTA_LOGO) as logo:
                rgba = np.asarray(logo.convert("RGBA"), dtype=np.float32)   # (h, w, 4)
            self.logo_h, self.logo_w = rgba.shape[:2]
            planos_logo = np.ascontiguousarray(rgba.transpose(2, 0, 1))     # (4, h, w)
            self.d_logo = drv.mem_alloc(planos_logo.nbytes)
            drv.memcpy_htod(self.d_logo, planos_logo)
        except Exception:
            self.cerrar()            # si algo falla a medias, se libera lo que ya se creó
            raise

    # ---------- Procesamiento de una imagen ----------
    def procesar(self, img, filtro, params):
        """img: imagen Pillow o arreglo (3, alto, ancho). params: salida de filtros.validar_parametros.
        Devuelve (salida float32 (3, alto, ancho), info con métricas CUDA y tiempos en ms)."""
        drv = self.drv
        t0 = time.perf_counter()

        # 1. Preparación en la CPU
        planos = img if isinstance(img, np.ndarray) else a_planos(img)
        planos = np.ascontiguousarray(planos, dtype=np.float32)
        canales, alto, ancho = planos.shape
        N = ancho * alto                                   # píxeles por plano = hilos útiles por lanzamiento
        bloques = (N + self.hilos - 1) // self.hilos       # división hacia arriba: ceil(N / hilos)
        h_in = planos.ravel()                              # h_ = memoria del host (CPU)
        h_out = np.empty_like(h_in)
        mascara = filtros.mascara(filtro, params["k"]) if filtro in CONVOLUCION else None
        geo = filtros.geometria_ups(ancho, alto, self.logo_w, self.logo_h) if filtro == "ups" else None
        if filtro not in CONVOLUCION and canales != 3:
            raise ValueError(f"El filtro '{filtro}' necesita una imagen RGB (3 canales)")
        lanzamientos = canales if filtro in CONVOLUCION else 1
        t1 = time.perf_counter()

        # 2. Reserva en la GPU (d_ = memoria del device). Tamaño distinto en cada foto,
        #    por eso se reserva y libera por solicitud. Memoria por solicitud ≈ 2 x 4 B x 3 x N.
        reservas = []
        try:
            tamanos = [h_in.nbytes, h_out.nbytes] + ([mascara.nbytes] if mascara is not None else [])
            for nbytes in tamanos:
                reservas.append(drv.mem_alloc(nbytes))
        except drv.MemoryError as e:
            for d in reservas:                             # liberar lo que alcanzó a reservarse
                d.free()
            raise SinMemoriaGPU(f"La imagen {ancho}x{alto}x{canales} no cabe en la memoria de la GPU") from e
        d_in, d_out = reservas[0], reservas[1]
        d_m = reservas[2] if mascara is not None else None
        t2 = time.perf_counter()

        # 3-5. Copias y kernels, medidos con eventos CUDA (el lanzamiento es ASÍNCRONO:
        #      por eso se mide con eventos en la GPU y no con un reloj de la CPU)
        try:
            e0, e1, e2, e3 = drv.Event(), drv.Event(), drv.Event(), drv.Event()
            e0.record()
            drv.memcpy_htod(d_in, h_in)                       # planos CPU -> GPU (una sola copia)
            if d_m is not None:
                drv.memcpy_htod(d_m, mascara)                 # máscara CPU -> GPU
            e1.record()
            # BLOQUE y GRID: hilos solo en X (1D), igual que en las prácticas
            bloque, grid = (self.hilos, 1, 1), (bloques, 1)
            bytes_plano = N * 4                               # float32 = 4 bytes
            ptr = lambda d, c: np.uintp(int(d) + c * bytes_plano)   # noqa: E731  inicio del plano c
            if filtro in CONVOLUCION:                         # kernel de la P02, uno por plano
                for c in range(canales):
                    self.k_conv(ptr(d_in, c), ptr(d_out, c), np.int32(ancho), np.int32(alto),
                                d_m, np.int32(params["k"]), block=bloque, grid=grid)
            elif filtro == "remolino":                        # un lanzamiento, 3 canales
                angulo, radio = filtros.remolino_geometria(ancho, alto, params["intensidad"])
                self.k_remolino(d_in, d_out, np.int32(ancho), np.int32(alto),
                                np.float64(angulo), np.float64(radio), block=bloque, grid=grid)
            elif filtro == "cartoon":                         # un lanzamiento, 3 canales
                self.k_cartoon(d_in, d_out, np.int32(ancho), np.int32(alto),
                               np.int32(filtros.NIVELES_CARTOON),
                               np.float32(filtros.umbral_cartoon(params["intensidad"])),
                               block=bloque, grid=grid)
            else:                                             # efecto UPS: un lanzamiento, 3 canales
                self.k_ups(d_in, d_out, np.int32(ancho), np.int32(alto),
                           self.d_logo, np.int32(self.logo_w), np.int32(self.logo_h),
                           np.int32(geo["lx0"]), np.int32(geo["ly0"]),
                           np.int32(geo["lw"]), np.int32(geo["lh"]),
                           np.int32(geo["pad"]), np.int32(geo["marco"]),
                           np.float32(params["intensidad"]), np.float32(filtros.OPACIDAD_LOGO),
                           block=bloque, grid=grid)
            e2.record()
            drv.memcpy_dtoh(h_out, d_out)                     # planos GPU -> CPU (una sola copia)
            e3.record()
            e3.synchronize()                                  # esperar a que la GPU termine antes de leer tiempos
            t = {"h2d": e0.time_till(e1), "kernel": e1.time_till(e2),
                 "d2h": e2.time_till(e3), "total_gpu": e0.time_till(e3)}
        finally:
            t3 = time.perf_counter()
            for d in reservas:                                # 6. Liberación SIEMPRE, aunque haya error
                d.free()
        t4 = time.perf_counter()

        # Tiempos en la CPU (time.perf_counter, reloj monotónico), todos en ms
        t.update({"preparacion": (t1 - t0) * 1000.0, "reserva": (t2 - t1) * 1000.0,
                  "liberacion": (t4 - t3) * 1000.0, "procesamiento": (t4 - t0) * 1000.0})

        # MÉTRICAS que pide la guía por procesamiento (el backend las guarda en la base de datos):
        # dimensiones de bloque y grid, hilos lanzados con TODAS las dimensiones y tiempo GPU con unidades.
        # El 'estado' lo agrega app.py (completado / rechazado / error).
        metricas = {
            "bloque": [self.hilos, 1, 1],
            "grid": [bloques, 1, 1],
            "lanzamientos": lanzamientos,
            "hilos_por_lanzamiento": self.hilos * bloques,
            "hilos_totales": self.hilos * bloques * lanzamientos,
            "hilos_sobrantes_por_lanzamiento": self.hilos * bloques - N,   # los descarta 'if (id >= N)'
            "tiempo_kernel_ms": t["kernel"],
            "tiempo_gpu_ms": t["total_gpu"],                               # h2d + kernel + d2h
        }
        info = {"ancho": ancho, "alto": alto, "canales": canales, "params": params,
                "metricas": metricas, "tiempos": t}
        if geo is not None:
            info["geometria_ups"] = geo
        return h_out.reshape(canales, alto, ancho), info

    def calentar(self):
        """Una ejecución pequeña por kernel al arrancar, para que la primera solicitud real
        no pague el arranque en frío (la GPU sale del reposo, primeras reservas)."""
        z = np.zeros((3, 64, 64), dtype=np.float32)
        for f, p in [("media", {"k": 3}), ("remolino", {"intensidad": 0.5}),
                     ("cartoon", {"intensidad": 0.5}), ("ups", {"intensidad": 0.6})]:
            self.procesar(z, f, p)

    def cerrar(self):
        """Libera el logo y el contexto CUDA (al apagar o si falló la creación del motor)."""
        if getattr(self, "d_logo", None) is not None:
            self.d_logo.free()
            self.d_logo = None
        if getattr(self, "ctx", None) is not None:
            self.ctx.pop()
            self.ctx.detach()
            self.ctx = None
