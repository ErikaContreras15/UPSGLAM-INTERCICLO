"""Servicio REST de procesamiento GPU de UPSGlam (Flask + PyCUDA)

Arranque (sin depurador ni recarga automática):
  gunicorn --workers 1 --threads 8 --timeout 300 --bind 0.0.0.0:5000 app:app
"""

import os
import queue
import re
import shutil
import sys
import threading
import time
import uuid

from flask import Flask, jsonify, render_template, request, send_from_directory
from PIL import Image, UnidentifiedImageError

import filtros
import motor_gpu
from filtros import FILTROS
from motor_gpu import MotorGPU, SinMemoriaGPU, a_visual, guardar_raw

# ---------- Configuración (variables de entorno) ----------
HILOS = int(os.environ.get("HILOS_BLOQUE", "256"))
COLA_MAX = int(os.environ.get("COLA_MAX", "4"))        # solicitudes esperando (además de la que se procesa)
MAX_MB = int(os.environ.get("MAX_MB", "20"))           # tamaño máximo del archivo subido
MAX_LADO = int(os.environ.get("MAX_LADO", "6000"))     # ancho y alto máximos en píxeles
TTL_S = int(os.environ.get("TTL_S", "900"))            # segundos que se guardan los resultados
DIR_TMP = os.environ.get("DIR_TMP", "/tmp/upsglam_gpu")
FORMATOS = {"PNG", "JPEG", "BMP", "WEBP"}              # formatos de foto que envía la app
ARCHIVOS = {"resultado.png", "resultado.f32"}
RE_ID = re.compile(r"^[0-9a-f]{32}$")
RE_EXTERNO = re.compile(r"^[A-Za-z0-9_-]{1,64}$")     # ids que envía el backend (uuid de Supabase)

Image.MAX_IMAGE_PIXELS = MAX_LADO * MAX_LADO           # protección extra de Pillow

app = Flask(__name__)
app.config["MAX_CONTENT_LENGTH"] = MAX_MB * 2**20     # Flask responde 413 si se supera
app.json.ensure_ascii = False
app.json.sort_keys = False
os.makedirs(DIR_TMP, exist_ok=True)


def log(msg):
    print(f"[{time.strftime('%H:%M:%S')}] {msg}", file=sys.stderr, flush=True)


def entorno():
    return "contenedor" if os.path.exists("/.dockerenv") else "anfitrion"


# ---------- Hilo GPU: único dueño CUDA ----------
class TrabajadorGPU(threading.Thread):
    def __init__(self):
        super().__init__(daemon=True, name="hilo-gpu")
        self.cola = queue.Queue(maxsize=COLA_MAX)
        self.listo = threading.Event()
        self.error = None
        self.info = {}
        self.ocupado = False

    def run(self):
        try:
            motor = MotorGPU(HILOS)
            t0 = time.perf_counter()
            motor.calentar()
            self.info = {"gpu": motor.gpu, "memoria_gpu_mb": round(motor.memoria_total_mb),
                         "hilos_bloque": HILOS, "init_ms": round(motor.t_init, 1),
                         "compilacion_ms": round(motor.t_comp, 1),
                         "calentamiento_ms": round((time.perf_counter() - t0) * 1000.0, 1)}
            log(f"GPU lista: {self.info}")
        except Exception as e:                       # sin GPU: diagnóstico claro, NO se usa la CPU
            self.error = f"{type(e).__name__}: {e}"
            log(f"ERROR al iniciar la GPU: {self.error}")
            self.listo.set()
            return
        self.listo.set()

        while True:                                  # atiende en orden de llegada (FIFO)
            trabajo = self.cola.get()
            self.ocupado = True
            trabajo["t_inicio_gpu"] = time.perf_counter()
            try:
                trabajo["resultado"] = motor.procesar(trabajo["planos"], trabajo["filtro"], trabajo["params"])
            except Exception as e:
                trabajo["error"] = e
            finally:
                trabajo["planos"] = None
                self.ocupado = False
                trabajo["hecho"].set()
                self.cola.task_done()


trabajador = TrabajadorGPU()
trabajador.start()


# ---------- Utilidades ----------
def error(estado_http, codigo, mensaje, sid=None, externos=None, estado="rechazado"):
    """Respuesta de error. 'rechazado': no llegó a la GPU; 'error': falló durante el procesamiento.
    En ambos casos las métricas CUDA no están disponibles (null), no se inventan."""
    log(f"{estado_http} {codigo} {sid or ''} {mensaje}")
    r = jsonify(id=sid, **(externos or {}), estado=estado, error=codigo, mensaje=mensaje, metricas=None)
    r.status_code = estado_http
    if estado_http == 503:
        r.headers["Retry-After"] = "5"
    return r


_bloqueo_limpieza = threading.Lock()


def limpiar_viejos():
    """Borra las carpetas de resultados con más de TTL_S segundos (el backend ya las copió a Storage)."""
    if not _bloqueo_limpieza.acquire(blocking=False):
        return
    try:
        ahora = time.time()
        for nombre in os.listdir(DIR_TMP):
            ruta = os.path.join(DIR_TMP, nombre)
            try:
                if ahora - os.path.getmtime(ruta) > TTL_S:
                    shutil.rmtree(ruta, ignore_errors=True)
            except OSError:
                pass
    finally:
        _bloqueo_limpieza.release()


# ---------- Rutas ----------
@app.get("/")
def inicio():
    return render_template("index.html", filtros=FILTROS, max_mb=MAX_MB, max_lado=MAX_LADO)


@app.get("/api/filtros")
def lista_filtros():
    """Catálogo de los 6 filtros con sus parámetros permitidos."""
    return jsonify(FILTROS)


@app.get("/api/salud")
def salud():
    """Estado del servicio y de la GPU."""
    trabajador.listo.wait(timeout=1)
    estado = "error" if trabajador.error else ("listo" if trabajador.listo.is_set() else "iniciando")
    return jsonify(estado=estado, error=trabajador.error, entorno=entorno(),
                   cola_esperando=trabajador.cola.qsize(), cola_max=COLA_MAX,
                   procesando=trabajador.ocupado, filtros=list(FILTROS),
                   limites={"max_mb": MAX_MB, "max_lado": MAX_LADO, "formatos": sorted(FORMATOS)},
                   **trabajador.info), (503 if trabajador.error else 200)


@app.post("/api/procesar")
def procesar():
    """multipart/form-data: imagen (archivo), filtro, k (convolución/Sobel) o intensidad (ups),
    y opcionalmente solicitud_id y usuario_id (los envía el backend para vincular las métricas).
    Respuesta 200: JSON con estado 'completado', métricas CUDA, tiempos (ms) y URL del resultado."""
    t0 = time.perf_counter()
    sid = uuid.uuid4().hex
    limpiar_viejos()

    externos = {}
    for campo in ("solicitud_id", "usuario_id"):
        valor = request.form.get(campo, "").strip()
        if valor:
            if not RE_EXTERNO.match(valor):
                return error(400, "parametro_invalido", f"'{campo}' tiene un formato no válido.", sid)
            externos[campo] = valor

    if not trabajador.listo.wait(timeout=60):
        return error(503, "gpu_iniciando", "La GPU todavía se está iniciando. Intente de nuevo.", sid, externos)
    if trabajador.error:
        return error(503, "gpu_no_disponible", "No hay GPU NVIDIA disponible para el servicio: "
                     + trabajador.error, sid, externos)

    archivo = request.files.get("imagen")
    t_rec = time.perf_counter()
    if archivo is None or not archivo.filename:
        return error(400, "falta_imagen", "Debe enviar un archivo en el campo 'imagen'.", sid, externos)

    filtro = request.form.get("filtro", "").strip().lower()
    try:
        params = filtros.validar_parametros(filtro, request.form.get("k"), request.form.get("intensidad"))
    except ValueError as e:
        return error(400, "parametro_invalido", str(e), sid, externos)

    # Validación del formato REAL (contenido, no la extensión) y decodificación
    try:
        with Image.open(archivo.stream) as img:
            formato = img.format
            if formato not in FORMATOS:
                return error(415, "formato_no_permitido",
                             f"Formato {formato} no permitido. Use: {', '.join(sorted(FORMATOS))}.", sid, externos)
            ancho, alto = img.size
            if not (1 <= ancho <= MAX_LADO and 1 <= alto <= MAX_LADO):
                return error(413, "dimensiones_excedidas",
                             f"La imagen mide {ancho}x{alto}; el máximo es {MAX_LADO}x{MAX_LADO}.", sid, externos)
            img.load()
            planos = motor_gpu.a_planos(img)
    except (UnidentifiedImageError, Image.DecompressionBombError, OSError, SyntaxError) as e:
        return error(400, "imagen_invalida", f"El archivo no es una imagen válida ({type(e).__name__}).",
                     sid, externos)
    t_dec = time.perf_counter()

    trabajo = {"planos": planos, "filtro": filtro, "params": params, "hecho": threading.Event(),
               "t_encolado": time.perf_counter()}
    try:
        trabajador.cola.put_nowait(trabajo)
    except queue.Full:
        return error(503, "cola_llena", f"El servicio está ocupado ({COLA_MAX} solicitudes en espera). "
                     "Intente de nuevo en unos segundos.", sid, externos)
    del planos
    trabajo["hecho"].wait()

    if "error" in trabajo:
        e = trabajo["error"]
        if isinstance(e, SinMemoriaGPU):
            return error(507, "sin_memoria_gpu", str(e), sid, externos, estado="error")
        return error(500, "error_procesamiento", f"Falló el procesamiento en la GPU: {type(e).__name__}: {e}",
                     sid, externos, estado="error")
    salida, info = trabajo["resultado"]
    t_fin_gpu = time.perf_counter()

    carpeta = os.path.join(DIR_TMP, sid)
    os.makedirs(carpeta)
    a_visual(salida).save(os.path.join(carpeta, "resultado.png"), compress_level=1)
    guardar_raw(os.path.join(carpeta, "resultado.f32"), salida)
    t_sal = time.perf_counter()
    del salida

    tiempos = dict(info["tiempos"])
    tiempos["procesamiento_gpu"] = tiempos.pop("procesamiento")
    tiempos.update({
        "recepcion": (t_rec - t0) * 1000.0,
        "decodificacion": (t_dec - t_rec) * 1000.0,
        "espera_cola": (trabajo["t_inicio_gpu"] - trabajo["t_encolado"]) * 1000.0,
        "salida": (t_sal - t_fin_gpu) * 1000.0,
        "servidor_total": (t_sal - t0) * 1000.0,
    })
    m = info["metricas"]
    log(f"200 {sid} {externos.get('solicitud_id', '-')} {filtro} {info['params']} {ancho}x{alto} "
        f"bloque {m['bloque']} grid {m['grid']} x{m['lanzamientos']} hilos {m['hilos_totales']} "
        f"kernel {m['tiempo_kernel_ms']:.3f} ms servidor {tiempos['servidor_total']:.1f} ms")
    return jsonify(id=sid, **externos, estado="completado", filtro=filtro, parametros=info["params"],
                   ancho=ancho, alto=alto, canales=info["canales"], formato_entrada=formato,
                   gpu=trabajador.info.get("gpu"), entorno=entorno(),
                   metricas={**m, "tiempo_kernel_ms": round(m["tiempo_kernel_ms"], 4),
                             "tiempo_gpu_ms": round(m["tiempo_gpu_ms"], 4)},
                   unidad="ms", tiempos={c: round(v, 4) for c, v in tiempos.items()},
                   archivos={"png": f"/api/resultado/{sid}/resultado.png",
                             "f32": f"/api/resultado/{sid}/resultado.f32"})


@app.get("/api/resultado/<sid>/<nombre>")
def resultado(sid, nombre):
    if not RE_ID.match(sid) or nombre not in ARCHIVOS:
        return error(404, "no_encontrado", "Resultado no encontrado.")
    carpeta = os.path.join(DIR_TMP, sid)
    if not os.path.exists(os.path.join(carpeta, nombre)):
        return error(404, "no_encontrado", "Resultado no encontrado o ya expiró.", sid)
    return send_from_directory(carpeta, nombre, as_attachment=request.args.get("descargar") == "1")


@app.errorhandler(413)
def demasiado_grande(_e):
    return error(413, "archivo_muy_grande", f"El archivo supera el límite de {MAX_MB} MB.")


@app.errorhandler(404)
def no_existe(_e):
    return error(404, "ruta_no_encontrada", "Ruta no encontrada.")


@app.errorhandler(405)
def metodo(_e):
    return error(405, "metodo_no_permitido", "Método HTTP no permitido en esta ruta.")
