"""Análisis ejecución de k6 (UPSGlam)

Lee el archivo de puntos que genera  k6 run --out json=...  (una línea JSON por muestra).

Calcula, por escenario (nivel_1, nivel_2, nivel_3, estres, recuperacion)
Además consulta el historial de A y B (GET /api/historial) y comprueba que cada solicitud
procesada esté en el historial de SU usuario, no en el del otro, y que el kernel registrado en
la base de datos coincida con el que recibió k6 (métricas GPU por solicitud correlacionadas).

"""
import csv
import json
import os
import statistics
import sys
import urllib.request
from collections import defaultdict
from datetime import datetime


def percentil(valores, p):
    """Percentil con interpolación lineal (igual criterio para todos los escenarios)."""
    # Registra mediana y PERCENTIL 95 del tiempo de respuesta del procesamiento completo
    # p95 = el tiempo por debajo del cual quedan el 95 % de las solicitudes (muestra los casos lentos
    # que la mediana esconde)
    v = sorted(valores)
    if not v:
        return None
    if len(v) == 1:
        return v[0]
    pos = (len(v) - 1) * p / 100.0
    i = int(pos)
    return v[i] + (v[min(i + 1, len(v) - 1)] - v[i]) * (pos - i)


def fmt(x, dec=1):
    return "-" if x is None else f"{x:.{dec}f}"


def leer_puntos(ruta):
    """Agrupa las muestras de k6 por escenario y por solicitud."""
    # Cada línea del JSON de k6 es una muestra: métrica, valor, hora y etiquetas
    # (scenario = nivel de carga, usuario = A o B, solicitud_id = id en la base de datos).
    por_escenario = defaultdict(lambda: defaultdict(list))   # escenario -> métrica -> [(tiempo, valor, tags)]
    for linea in open(ruta, encoding="utf-8"):
        try:
            p = json.loads(linea)
        except json.JSONDecodeError:
            continue
        if p.get("type") != "Point":
            continue
        d = p["data"]
        tags = d.get("tags") or {}
        esc = tags.get("scenario")
        if not esc or esc == "default":          # se descarta lo que no es de un escenario (p. ej. el setup)
            continue
        t = datetime.fromisoformat(d["time"].replace("Z", "+00:00")).timestamp()
        por_escenario[esc][p["metric"]].append((t, d["value"], tags))
    return por_escenario


def resumen(por_escenario):
    filas, muestras = [], []
    for esc, m in por_escenario.items():
        # Identifica qué estadísticas corresponden a procesamientos exitosos
        # flujo_completo_ms solo existe para los procesamientos EXITOSOS y verificados (carga.js),
        # así que los tiempos nunca se mezclan con errores ni rechazos.
        flujo = [v for _, v, _ in m["flujo_completo_ms"]]
        tiempos = [t for t, _, _ in m["flujo_completo_ms"]]
        ok = len(flujo)
        # Cómo se contabilizan errores y rechazos y registrar ejecuciones incompletas
        rech = int(sum(v for _, v, _ in m["procesamientos_rechazados"]))   # HTTP 503: cola llena
        fal = int(sum(v for _, v, _ in m["procesamientos_fallidos"]))      # otros errores o resultado incorrecto
        intent = int(sum(v for _, v, _ in m["procesamientos_intentados"]))
        incompletas = max(0, intent - ok - rech - fal)        # cortadas al terminar el escenario
        total = ok + rech + fal
        # Ventana medida: desde el INICIO de la primera solicitud hasta el fin de la última
        # (k6 marca cada muestra al terminar; se resta su duración para obtener el inicio)
        # Indicar el número de solicitudes y la duración de la ventana medida
        inicios = [t - v / 1000.0 for t, v, _ in m["flujo_completo_ms"]]
        inicios += [t for t, _, _ in m["procesamientos_intentados"]]
        inicio = min(inicios, default=None)
        ventana = (max(tiempos) - inicio) if (tiempos and inicio is not None) else None
        # Si se usan varias llamadas HTTP por tarea, reportar por separado las métricas
        # HTTP y las del procesamiento completo" -> procesar y descarga van aparte del flujo.
        procesar = [v for _, v, _ in m["procesar_ms"]]
        descarga = [v for _, v, _ in m["descarga_ms"]]
        # Contrastar los resultados bajo carga con un resultado previamente validado
        validado = [v for _, v, _ in m["igual_a_resultado_validado"]]
        # Métricas GPU por solicitud (eventos CUDA) para explicar de dónde viene la demora:
        # kernel (cálculo), cola (esperas) y backend (resto del sistema: Storage y BD).
        kernel = [v for _, v, _ in m["gpu_kernel_ms"]]
        cola = [v for _, v, _ in m["gpu_espera_cola_ms"]]
        backend = [v for _, v, _ in m["backend_total_ms"]]
        codigos = defaultdict(int)               # qué errores hubo (p. ej. cola_llena, error_interno)
        for metrica in ("procesamientos_rechazados", "procesamientos_fallidos"):
            for _, v, tg in m[metrica]:
                codigos[tg.get("codigo", "?")] += int(v)
        filas.append({
            "escenario": esc, "intentos": intent, "solicitudes": total, "completados": ok, "rechazados": rech,
            "fallidos": fal, "incompletas": incompletas,
            "error_pct": 100.0 * (rech + fal) / total if total else 0.0,
            "flujo_mediana_ms": statistics.median(flujo) if flujo else None,
            "flujo_p95_ms": percentil(flujo, 95),
            "flujo_max_ms": max(flujo) if flujo else None,
            # Rúbrica: "procesamientos EXITOSOS por segundo" (no cuenta errores ni consultas)
            "proc_por_s": ok / ventana if ventana else None, "ventana_s": ventana,
            "http_procesar_mediana_ms": statistics.median(procesar) if procesar else None,
            "http_procesar_p95_ms": percentil(procesar, 95),
            "http_descarga_mediana_ms": statistics.median(descarga) if descarga else None,
            "http_descarga_p95_ms": percentil(descarga, 95),
            "igual_validado_pct": 100.0 * sum(validado) / len(validado) if validado else None,
            "kernel_mediana_ms": statistics.median(kernel) if kernel else None,
            "cola_p95_ms": percentil(cola, 95),
            "backend_mediana_ms": statistics.median(backend) if backend else None,
            "codigos_error": dict(codigos),
        })
        # Una fila por solicitud completada (para el CSV y la correlación con la BD)
        # Correlacionar las métricas GPU por solicitud con los resultados de la prueba
        # mediante su identificador" -> se agrupa todo por solicitud_id.
        por_sol = defaultdict(dict)
        for metrica in ("flujo_completo_ms", "procesar_ms", "descarga_ms", "gpu_kernel_ms", "gpu_total_ms",
                        "gpu_espera_cola_ms", "gpu_servidor_ms", "backend_total_ms"):
            for t, v, tg in m[metrica]:
                sid = tg.get("solicitud_id")
                if sid:
                    por_sol[sid].update({"escenario": esc, "usuario": tg.get("usuario"), "solicitud_id": sid,
                                         metrica: v})
                    por_sol[sid].setdefault("hora", datetime.fromtimestamp(t).strftime("%H:%M:%S"))
        muestras.extend(por_sol.values())
    orden = ["calentamiento", "nivel_1", "nivel_2", "nivel_3", "estres", "recuperacion"]
    filas.sort(key=lambda f: orden.index(f["escenario"]) if f["escenario"] in orden else 99)
    return filas, muestras


def api(ruta, token=None, datos=None, base=None):
    """Llamada HTTP mínima (solo biblioteca estándar): login en Supabase o consulta al backend."""
    req = urllib.request.Request(base + ruta, data=json.dumps(datos).encode() if datos else None)
    req.add_header("Content-Type", "application/json")
    if token:
        req.add_header("Authorization", f"Bearer {token}")
    if datos and "auth/v1" in ruta:
        req.add_header("apikey", os.environ["SUPABASE_PUBLISHABLE_KEY"])
    with urllib.request.urlopen(req, timeout=60) as r:
        return json.loads(r.read())


def verificar_correspondencia(muestras):
    """Cada solicitud debe estar en el historial de SU usuario (no en el del otro) y su kernel
    en la BD debe coincidir con el que recibió k6. El historial devuelve como máximo las 100
    más recientes por usuario: se verifican las solicitudes que caen en esa ventana."""
    # Verificar automáticamente la correspondencia entre solicitud, usuario y resultado
    # y "conservar en el historial las métricas GPU por solicitud
    sb, backend = os.environ["SUPABASE_URL"], os.environ.get("BACKEND", "http://localhost:8080")
    hist = {}
    for u, (correo, clave) in {"A": ("USUARIO_PRUEBA", "CLAVE_PRUEBA"),
                               "B": ("USUARIO_PRUEBA_2", "CLAVE_PRUEBA_2")}.items():
        # Se inicia sesión como cada usuario y se lee SU historial (lo que ve en la app)
        tok = api("/auth/v1/token?grant_type=password", datos={"email": os.environ[correo],
                  "password": os.environ[clave]}, base=sb)["access_token"]
        hist[u] = {h["solicitud_id"]: h for h in api("/api/historial?limite=100", token=tok, base=backend)}
    revisadas = correctas = 0
    for s in muestras:
        u, otro = s["usuario"], ("B" if s["usuario"] == "A" else "A")
        h = hist[u].get(s["solicitud_id"])
        if h is None:                      # fuera de la ventana de las 100 más recientes
            continue
        revisadas += 1
        # Correcta si: está completada en la BD, el kernel guardado es el mismo que recibió k6
        # y NO aparece en el historial del otro usuario (aislamiento bajo carga).
        kernel_ok = abs((h.get("tiempo_kernel_ms") or -1) - s.get("gpu_kernel_ms", -2)) < 1e-3
        if h.get("estado") == "completado" and kernel_ok and s["solicitud_id"] not in hist[otro]:
            correctas += 1
    return revisadas, correctas


def main():
    ruta = sys.argv[1]
    base = ruta[:-5] if ruta.endswith(".json") else ruta
    filas, muestras = resumen(leer_puntos(ruta))

    # Resultados exportados en CSV o JSON" (además del JSON crudo de k6)
    # <id>_muestras.csv: una fila por solicitud, para gráficas y correlación con la BD
    with open(base + "_muestras.csv", "w", newline="", encoding="utf-8") as f:
        campos = ["hora", "escenario", "usuario", "solicitud_id", "flujo_completo_ms", "procesar_ms", "descarga_ms",
                  "backend_total_ms", "gpu_servidor_ms", "gpu_espera_cola_ms", "gpu_total_ms", "gpu_kernel_ms"]
        w = csv.DictWriter(f, fieldnames=campos, extrasaction="ignore")
        w.writeheader()
        w.writerows(sorted(muestras, key=lambda s: s.get("hora", "")))
    # <id>_escenarios.csv: una fila por escenario con todas las estadísticas
    with open(base + "_escenarios.csv", "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=list(filas[0].keys()) if filas else ["escenario"])
        w.writeheader()
        w.writerows(filas)

    # Tabla que se imprime y se guarda en <id>_analisis.txt (evidencia para el informe)
    lineas = [f"Análisis de {os.path.basename(ruta)}",
              "Estadísticas de tiempo: SOLO flujos completos correctos (procesar + descargar). "
              "rech = 503 (cola llena); err = otros errores o resultado incorrecto; inc = cortadas al final.",
              f"{'escenario':<13} {'total':>5} {'ok':>4} {'rech':>4} {'err':>4} {'inc':>3} {'%err':>5} "
              f"{'mediana':>8} {'p95':>8} {'proc/s':>6} {'kernel':>7} {'cola p95':>8} {'backend':>8}  (ms)"]
    for r in filas:
        lineas.append(f"{r['escenario']:<13} {r['solicitudes']:>5} {r['completados']:>4} {r['rechazados']:>4} "
                      f"{r['fallidos']:>4} {r['incompletas']:>3} {r['error_pct']:>5.1f} {fmt(r['flujo_mediana_ms'], 0):>8} "
                      f"{fmt(r['flujo_p95_ms'], 0):>8} {fmt(r['proc_por_s'], 2):>6} "
                      f"{fmt(r['kernel_mediana_ms'], 3):>7} {fmt(r['cola_p95_ms'], 1):>8} "
                      f"{fmt(r['backend_mediana_ms'], 0):>8}"
                      + (f"   errores: {r['codigos_error']}" if r["codigos_error"] else ""))
    lineas.append("Métricas HTTP por separado (mediana / p95, ms) e igualdad con el resultado validado:")
    for r in filas:
        lineas.append(f"  {r['escenario']:<13} POST /api/procesar {fmt(r['http_procesar_mediana_ms'], 0)} / "
                      f"{fmt(r['http_procesar_p95_ms'], 0)} · descarga del resultado {fmt(r['http_descarga_mediana_ms'], 0)} / "
                      f"{fmt(r['http_descarga_p95_ms'], 0)} · ventana {fmt(r['ventana_s'], 0)} s · "
                      f"igual al validado {fmt(r['igual_validado_pct'], 0)} %")
    # Recuperación: se compara con el nivel_1 de la última prueba de carga (mismos 2 VUs)
    # Reducir la carga después del estrés... comparando con el escenario inicial
    for r in filas:
        if r["escenario"] != "recuperacion":
            continue
        carpeta = os.path.dirname(os.path.abspath(ruta))
        base_carga = sorted(f for f in os.listdir(carpeta) if f.startswith("carga_") and f.endswith("_escenarios.csv"))
        if base_carga:
            with open(os.path.join(carpeta, base_carga[-1]), encoding="utf-8") as f:
                n1 = next((x for x in csv.DictReader(f) if x["escenario"] == "nivel_1"), None)
            if n1:
                lineas.append(f"Recuperación vs nivel_1 ({base_carga[-1]}): mediana {fmt(r['flujo_mediana_ms'], 0)} vs "
                              f"{fmt(float(n1['flujo_mediana_ms']), 0)} ms · p95 {fmt(r['flujo_p95_ms'], 0)} vs "
                              f"{fmt(float(n1['flujo_p95_ms']), 0)} ms · %err {r['error_pct']:.1f} vs "
                              f"{float(n1['error_pct']):.1f}")
    try:
        rev, ok = verificar_correspondencia(muestras)
        lineas.append(f"Correspondencia solicitud-usuario-resultado y kernel en la BD: {ok}/{rev} correctas "
                      f"(solicitudes dentro de las 100 más recientes de cada usuario)")
    except Exception as e:  # noqa: BLE001 - el análisis no debe perderse por un fallo de red
        lineas.append(f"No se pudo verificar la correspondencia con la BD: {type(e).__name__}: {e}")
    lineas.append(f"Archivos: {os.path.basename(base)}_escenarios.csv y {os.path.basename(base)}_muestras.csv")
    texto = "\n".join(lineas)
    print(texto)
    with open(base + "_analisis.txt", "w", encoding="utf-8") as f:
        f.write(texto + "\n")


if __name__ == "__main__":
    main()