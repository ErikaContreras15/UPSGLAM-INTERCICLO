#!/usr/bin/env bash
# Ejecuta una prueba de k6, mide el entorno y analiza los resultados.
#
# Uso (desde la raíz del proyecto, con docker compose levantado). ORDEN recomendado:
#   bash backend/pruebas/carga/ejecutar_carga.sh calentamiento   # se guarda aparte, no se analiza junto
#   bash backend/pruebas/carga/ejecutar_carga.sh carga 1         # escenario principal, repetición 1
#   bash backend/pruebas/carga/ejecutar_carga.sh carga 2         # repetición 2 (consistencia)
#   bash backend/pruebas/carga/ejecutar_carga.sh estres          # estrés y, enseguida, recuperación
set -euo pipefail          # se detiene ante cualquier error o variable sin definir

RAIZ="$(cd "$(dirname "$0")/../../.." && pwd)"
DIR="$RAIZ/backend/pruebas/carga"
# Las credenciales de los usuarios de prueba A y B vienen del .env

set -a; source "$RAIZ/.env"; set +a                # k6 y el análisis leen estas variables del entorno
export BACKEND="${BACKEND:-http://localhost:8080}"

PRUEBA="${1:?Indique la prueba: calentamiento, carga o estres}"
REP="${2:-1}"                                      # número de repetición
IMAGEN="$DIR/carga_800x600.jpg"

# ---------- Escenario representativo FIJO ( imagen, resolución, filtro y parámetros fijos) ----------
if [ ! -f "$IMAGEN" ]; then
  echo "Creando la imagen del escenario (800x600) a partir de backend/pruebas/PRUEBACASA.jpeg..."
  (cd "$RAIZ" && docker compose exec -T gpu-service python -c "
import sys
from PIL import Image, ImageOps
im = ImageOps.exif_transpose(Image.open(sys.stdin.buffer)).convert('RGB').resize((800, 600), Image.LANCZOS)
im.save(sys.stdout.buffer, 'JPEG', quality=90)" < backend/pruebas/PRUEBACASA.jpeg > "$IMAGEN")
fi
mkdir -p "$DIR/resultados"
cd "$DIR"

# ---------- Entorno de la prueba ----------
# Hardware, ubicación del generador de carga, condiciones de red, usuarios
# simultáneos... y mantener las condiciones equivalentes entre ejecuciones".
# Se guarda en <id>_entorno.txt para comprobar que todas las ejecuciones se hicieron en el mismo entorno.
entorno() {
  {
    echo "Fecha: $(date '+%Y-%m-%d %H:%M:%S %Z')"
    echo "Prueba: $1 · repetición $REP"
    echo "Escenario: carga_800x600.jpg (800x600 JPEG, $(stat -c %s "$IMAGEN") bytes) · Efecto UPS · intensidad 0.6"
    echo "Generador de carga: k6 en el MISMO equipo que el servidor (backend y GPU en Docker); usuarios A y B"
    echo "Equipo: $(hostname) · $(grep -m1 'model name' /proc/cpuinfo | cut -d: -f2 | xargs) · $(nproc) hilos de CPU"
    echo "RAM: $(free -h | awk '/Mem:/ {print $2}') · SO: $(. /etc/os-release && echo "$PRETTY_NAME") · kernel $(uname -r)"
    echo "GPU: $(nvidia-smi --query-gpu=name,driver_version,memory.total --format=csv,noheader 2>/dev/null || echo 'no disponible')"
    echo "Docker: $(docker --version 2>/dev/null) · k6: $(k6 version 2>/dev/null | head -1)"
    echo "Red: $(ip route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev") print "interfaz " $(i+1)}') · WiFi: $(iwgetid -r 2>/dev/null || echo '-')"
    # Condición de red: tiempo de conexión HTTPS a Supabase (la nube es parte del flujo medido)
    echo "Latencia a Supabase (5 pings HTTPS, s): $(for i in 1 2 3 4 5; do curl -s -o /dev/null -w '%{time_connect} ' "$SUPABASE_URL/auth/v1/health"; done)"
    echo "Servicio GPU antes: $(curl -s "$BACKEND/api/salud")"      # la cola debe empezar vacía
  } > "resultados/${ID}_entorno.txt"
  cat "resultados/${ID}_entorno.txt"
}

# ---------- Monitor en segundo plano (cada 2 s) ----------
# Estrés: "distinguir límites de la aplicación, de Supabase y del equipo generador de carga".
#   * cola_esperando / gpu_procesando -> si la cola del servicio GPU se llena, el límite es la GPU;
#   * uso_gpu_pct / memoria_gpu_mb    -> qué tanto se usa la GPU durante la carga;
#   * carga_cpu_1min                  -> si la laptop (que también genera la carga) se satura.
# Si nada de esto se satura y aun así el tiempo sube, el límite está fuera: red o Supabase.
monitor() {
  echo "hora,cola_esperando,gpu_procesando,uso_gpu_pct,memoria_gpu_mb,carga_cpu_1min" > "resultados/${ID}_monitor.csv"
  while true; do
    s=$(curl -s -m 2 "$BACKEND/api/salud" | python3 -c "import sys,json
try:
    g=json.load(sys.stdin)['servicio_gpu']; print(f\"{g.get('cola_esperando','')},{g.get('procesando','')}\")
except Exception: print(',')" 2>/dev/null)
    g=$(nvidia-smi --query-gpu=utilization.gpu,memory.used --format=csv,noheader,nounits 2>/dev/null | tr -d ' ')
    echo "$(date +%H:%M:%S),$s,${g:-,},$(cut -d' ' -f1 /proc/loadavg)" >> "resultados/${ID}_monitor.csv"
    sleep 2
  done
}

# ---------- Una ejecución completa: entorno -> monitor -> k6 -> análisis ----------
correr() {   # correr <prueba>
  ID="${1}_r${REP}_$(date +%Y%m%d_%H%M%S)"     # nombre único por ejecución
  echo; echo "================ $1 (repetición $REP) · $ID ================"
  entorno "$1"
  monitor & MON=$!                                 # el monitor corre en paralelo mientras dura k6
  # k6 ejecuta el plan (carga.js)
  #   --out json  -> TODAS las muestras crudas (cada solicitud con su solicitud_id)
  #   SALIDA      -> resumen de k6 por escenario (handleSummary en carga.js)
  # Si el estrés llega a su condición de finalización (menos del 50 % de éxito), k6 sale con
  # código 99: no es un fallo del script, por eso se continúa con el análisis.
  k6 run --quiet -e PRUEBA="$1" -e IMAGEN="$IMAGEN" -e SALIDA="resultados/$ID" \
    --out json="resultados/$ID.json" carga.js \
    || echo "(k6 terminó con código $? : si es 99, se alcanzó la condición de finalización del estrés)"
  kill "$MON" 2>/dev/null || true
  # Estado del servicio GPU al terminar: la cola debe volver a 0 (no quedan trabajos colgados)
  echo "Servicio GPU después: $(curl -s "$BACKEND/api/salud")" | tee -a "resultados/${ID}_entorno.txt"
  echo "== Análisis =="
  # Mediana, p95, procesamientos por segundo, errores y rechazos por escenario, CSV por solicitud
  # y verificación automática de la correspondencia solicitud-usuario-resultado contra la BD
  python3 analizar_carga.py "resultados/$ID.json"
}

# ---------- Estrés seguido de recuperación ----------
# Recuperación: "reducir la carga después del estrés y enviar nuevas solicitudes válidas,
# comparando con el escenario inicial". La recuperación usa 2 usuarios, igual que nivel_1 de la
# prueba de carga, y analizar_carga.py la compara automáticamente con ese nivel.
if [ "$PRUEBA" = "estres" ]; then
  correr estres
  echo; echo "Pausa de 20 s antes de la recuperación..."; sleep 20
  correr recuperacion        # mismas condiciones que nivel_1 de la prueba de carga
else
  correr "$PRUEBA"
fi
echo; echo "Resultados en backend/pruebas/carga/resultados/"