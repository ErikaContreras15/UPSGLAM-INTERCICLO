""" Los 6 filtros de UPSGlam en la GPU con PyCUDA-Procesamiento paralelo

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

# Filtros que usan el kernel de convolución
CONVOLUCION = {"media", "nitidez", "laplaciano", "gaussiano"}


# ---------- Errores propios: app.py los convierte en respuestas HTTP claras ----------
class GPUNoDisponible(RuntimeError):
    """No hay GPU NVIDIA visible."""


class SinMemoriaGPU(RuntimeError):
    """La imagen no cabe en la memoria de la GPU. app.py responde 507 sin_memoria_gpu."""

 
# ---------- Imágenes: planos float32 (canales, alto, ancho) ----------
def a_planos(img):
    """Imagen Pillow -> float32 contiguo (3, alto, ancho). Todo se procesa en RGB.
    Pillow solo LEE y convierte (lo permite la guía); el filtro lo hace la GPU."""
    arr = np.asarray(img.convert("RGB"), dtype=np.float32)      # (alto, ancho, 3)
    return np.ascontiguousarray(arr.transpose(2, 0, 1))         # contiguo: lo exige memcpy


def a_visual(planos):
    """Redondeo + recorte a [0, 255] (igual que las prácticas) -> imagen Pillow RGB.
    Solo para mostrar: los negativos del laplaciano o los >255 de nitidez/Sobel se recortan aquí."""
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
            # Límite del dispositivo: hilos por bloque permitidos (1024 en GPUs actuales)
            dev = self.ctx.get_device()
            max_hilos = dev.get_attribute(drv.device_attribute.MAX_THREADS_PER_BLOCK)
            if not 1 <= hilos <= max_hilos:
                raise ValueError(f"hilos por bloque fuera de rango (1..{max_hilos})")
            self.hilos = hilos
            self.gpu = dev.name()
            self.memoria_total_mb = drv.mem_get_info()[1] / 2**20

            # 2) Compilación de los 3 kernels con nvcc (una sola vez, ~0,2 s cada uno)
            from pycuda.compiler import SourceModule
            t0 = time.perf_counter()
            self.k_conv = SourceModule(_leer_kernel("convolucion.cu"), options=["-O2"],
                                       cache_dir=False).get_function("convolucionGPU")
            self.k_sobel = SourceModule(_leer_kernel("sobel.cu"), options=["-O2"],
                                        cache_dir=False).get_function("sobelGPU")
            self.k_ups = SourceModule(_leer_kernel("efecto_ups.cu"), options=["-O2"],
                                      cache_dir=False).get_function("efectoUPS")
            self.t_comp = (time.perf_counter() - t0) * 1000.0

            # 3) Logo UPS en la GPU (Pillow solo lo LEE; el escalado y la mezcla son del kernel)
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
        if filtro == "ups" and canales != 3:
            raise ValueError("El efecto UPS necesita una imagen RGB (3 canales)")
        lanzamientos = 1 if filtro == "ups" else canales
        t1 = time.perf_counter()

        # 2. Reserva en la GPU (d_ = memoria del device). Tamaño distinto en cada foto,Memoria por solicitud ≈ 2 x 4 B x 3 x N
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

        # 3-5. Copias y kernels, medidos con eventos CUDA (el lanzamiento es ASÍNCRONO)
        try:
            e0, e1, e2, e3 = drv.Event(), drv.Event(), drv.Event(), drv.Event()
            e0.record()
            drv.memcpy_htod(d_in, h_in)                       # planos CPU -> GPU (una sola copia)
            if d_m is not None:
                drv.memcpy_htod(d_m, mascara)                 # máscara CPU -> GPU
            e1.record()
            # BLOQUE y GRID: hilos solo en X (1D)
            bloque, grid = (self.hilos, 1, 1), (bloques, 1)
            bytes_plano = N * 4                               # float32 = 4 bytes
            if filtro in CONVOLUCION:                         # kernel uno por plano
                for c in range(canales):
                    off = c * bytes_plano                     # salto al inicio del plano c
                    self.k_conv(np.uintp(int(d_in) + off), np.uintp(int(d_out) + off),
                                np.int32(ancho), np.int32(alto), d_m, np.int32(params["k"]),
                                block=bloque, grid=grid)
            elif filtro == "sobel":                           # kernel propio, uno por plano
                for c in range(canales):
                    off = c * bytes_plano
                    self.k_sobel(np.uintp(int(d_in) + off), np.uintp(int(d_out) + off),
                                 np.int32(ancho), np.int32(alto), block=bloque, grid=grid)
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

        # MÉTRICAS por procesamiento (backend guarda en base de datos)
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
        self.procesar(z, "media", {"k": 3})
        self.procesar(z, "sobel", {"k": 3})
        self.procesar(z, "ups", {"intensidad": 0.6})

    def cerrar(self):
        """Libera el logo y el contexto CUDA (al apagar o si falló la creación del motor)."""
        if getattr(self, "d_logo", None) is not None:
            self.d_logo.free()
            self.d_logo = None
        if getattr(self, "ctx", None) is not None:
            self.ctx.pop()
            self.ctx.detach()
            self.ctx = None