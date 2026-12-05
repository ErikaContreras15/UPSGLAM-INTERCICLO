#!/usr/bin/env bash
# =====================================================================================
# Pruebas de validación 
# =====================================================================================
set -uo pipefail          # sin -e: un caso fallido se cuenta como FALLÓ y la prueba sigue

RAIZ="$(cd "$(dirname "$0")/../.." && pwd)"
set -a; source "$RAIZ/.env"; set +a
BACKEND="${BACKEND:-http://localhost:8080}"
FOTO="${1:?Indique la ruta de una imagen (JPEG o PNG)}"
SALIDA="$RAIZ/backend/pruebas/resultados_validacion.txt"
TMP="$(mktemp -d)"                                  # imágenes de prueba generadas (se borran al final)
trap 'rm -rf "$TMP"' EXIT
: > "$SALIDA"

OK=0; MAL=0
json() { python3 -c "import sys, json; d = json.load(sys.stdin); print($1)"; }
anotar() {                                           # anotar PASÓ|FALLÓ "texto"
  if [ "$1" = "PASÓ" ]; then OK=$((OK+1)); else MAL=$((MAL+1)); fi
  printf "%-6s %s\n" "$1" "$2" | tee -a "$SALIDA"
}
login() {
  curl -s "$SUPABASE_URL/auth/v1/token?grant_type=password" \
    -H "apikey: $SUPABASE_PUBLISHABLE_KEY" -H "Content-Type: application/json" \
    -d "{\"email\":\"$1\",\"password\":\"$2\"}" | json "d.get('access_token', '')"
}

# procesar <token> <archivo> <filtro> [campo=valor] -> deja el cuerpo en $CUERPO y el código en $CODIGO
procesar() {
  local token=$1 archivo=$2 filtro=$3 extra=${4:-}
  local args=(-s -o "$TMP/cuerpo.json" -w "%{http_code}" "$BACKEND/api/procesar"
              -H "Authorization: Bearer $token" -F "imagen=@$archivo" -F "filtro=$filtro")
  [ -n "$extra" ] && args+=(-F "$extra")
  CODIGO=$(curl "${args[@]}")
  CUERPO=$(cat "$TMP/cuerpo.json" 2>/dev/null)
}

# caso <esperado> <descripción> <token> <archivo> <filtro> [extra]
caso() {
  local esperado=$1 desc=$2; shift 2
  procesar "$@"
  local codigo_error; codigo_error=$(echo "$CUERPO" | json "d.get('error') or d.get('estado')" 2>/dev/null || echo "?")
  if [ "$CODIGO" = "$esperado" ]; then r="PASÓ"; else r="FALLÓ"; fi
  anotar "$r" "$(printf '%-52s esperado %s, obtenido %s (%s)' "$desc" "$esperado" "$CODIGO" "$codigo_error")"
  [ "$r" = "FALLÓ" ] && echo "       respuesta: ${CUERPO:0:300}" | tee -a "$SALIDA"
}

# ---------- Imágenes de prueba (BMP generado con Python, sin librerías externas) ----------
# bmp <archivo> <ancho> <alto> <r> <g> <b> : imagen de un solo color, 24 bits
bmp() {
  python3 - "$@" <<'PY'
import struct, sys
ruta, w, h, r, g, b = sys.argv[1], *map(int, sys.argv[2:])
fila = bytes([b, g, r]) * w
fila += b"\0" * ((4 - len(fila) % 4) % 4)            # cada fila BMP se rellena a múltiplo de 4 bytes
datos = fila * h
cab = struct.pack("<2sIHHI", b"BM", 54 + len(datos), 0, 0, 54)
info = struct.pack("<IiiHHIIiiII", 40, w, h, 1, 24, 0, len(datos), 2835, 2835, 0, 0)
open(ruta, "wb").write(cab + info + datos)
PY
}
bmp "$TMP/b_640x480.bmp" 640 480 30 120 200          # imagen de B: 640x480, distinta a la de A
bmp "$TMP/gigante_6001x8.bmp" 6001 8 200 50 50       # supera el máximo de 6000 px de ancho
echo "esto no es una imagen" > "$TMP/texto.jpg"      # extensión .jpg pero contenido de texto
printf 'BM' > "$TMP/danada.bmp"; head -c 4000 /dev/urandom >> "$TMP/danada.bmp"   # cabecera BMP + basura
{ printf 'BM'; head -c $((21*1024*1024)) /dev/zero; } > "$TMP/grande_21mb.bmp"     # 21 MB

# ---------- Sesiones ----------
echo "== Inicio de sesión de A y B ==" | tee -a "$SALIDA"
A=$(login "$USUARIO_PRUEBA" "$CLAVE_PRUEBA")
B=$(login "$USUARIO_PRUEBA_2" "$CLAVE_PRUEBA_2")
[ -z "$A" ] || [ -z "$B" ] && { echo "No se obtuvieron los tokens de A y B"; exit 1; }
echo "tokens recibidos" | tee -a "$SALIDA"

# =====================================================================================
echo -e "\n== 1. Entradas inválidas ==" | tee -a "$SALIDA"
caso 415 "Archivo de texto con extensión .jpg"         "$A" "$TMP/texto.jpg"          media
caso 400 "Imagen dañada (cabecera BMP + datos basura)" "$A" "$TMP/danada.bmp"          media
caso 413 "Imagen de 6001x8 px (máximo 6000)"           "$A" "$TMP/gigante_6001x8.bmp"  media
caso 413 "Archivo de 21 MB (máximo 20 MB)"             "$A" "$TMP/grande_21mb.bmp"     media
caso 400 "Filtro desconocido 'sepia'"                  "$A" "$FOTO"                    sepia
caso 400 "Media con k=5 (permitidos 3, 9, 21)"         "$A" "$FOTO"                    media "k=5"
caso 400 "Efecto UPS con intensidad 2 (rango 0 a 1)"   "$A" "$FOTO"                    ups   "intensidad=2"
SALUD=$(curl -s "$BACKEND/api/salud" | json "d['servicio_gpu']['estado']")
[ "$SALUD" = "listo" ] && r="PASÓ" || r="FALLÓ"
anotar "$r" "El servicio GPU sigue disponible después de los errores (estado: $SALUD)"

# =====================================================================================
echo -e "\n== 2. Aislamiento: A y B procesan imágenes distintas AL MISMO TIEMPO ==" | tee -a "$SALIDA"
# Dimensiones de la foto de A (para comprobar que A recibe SU imagen)
DIM_A=$(python3 - "$FOTO" <<'PY'
import struct, sys
d = open(sys.argv[1], "rb").read()
if d[:8] == b"\x89PNG\r\n\x1a\n":
    print(*struct.unpack(">II", d[16:24]))
else:                                                 # JPEG: busca el marcador SOF
    i = 2
    while i < len(d):
        m, n = d[i + 1], struct.unpack(">H", d[i + 2:i + 4])[0]
        if m in (0xC0, 0xC1, 0xC2):
            h, w = struct.unpack(">HH", d[i + 5:i + 9]); print(w, h); break
        i += 2 + n
PY
)
echo "       foto de A: ${DIM_A/ /x} · imagen de B: 640x480 · 3 solicitudes de cada uno en paralelo" | tee -a "$SALIDA"
for i in 1 2 3; do                                   # 6 solicitudes simultáneas (3 de A y 3 de B)
  curl -s "$BACKEND/api/procesar" -H "Authorization: Bearer $A" -F "imagen=@$FOTO"            -F "filtro=cartoon" > "$TMP/a$i.json" &
  curl -s "$BACKEND/api/procesar" -H "Authorization: Bearer $B" -F "imagen=@$TMP/b_640x480.bmp" -F "filtro=remolino" > "$TMP/b$i.json" &
done
wait                                                 # espera a que terminen las 6
HIST_A=$(curl -s "$BACKEND/api/historial?limite=20" -H "Authorization: Bearer $A")
HIST_B=$(curl -s "$BACKEND/api/historial?limite=20" -H "Authorization: Bearer $B")
echo "$HIST_A" > "$TMP/hist_a.json"; echo "$HIST_B" > "$TMP/hist_b.json"
for quien in a b; do
  for i in 1 2 3; do
    linea=$(python3 - "$TMP/$quien$i.json" "$TMP/hist_a.json" "$TMP/hist_b.json" "$quien" "$DIM_A" <<'PY'
import json, sys
r = json.load(open(sys.argv[1]))
ha = {x["solicitud_id"] for x in json.load(open(sys.argv[2]))}
hb = {x["solicitud_id"] for x in json.load(open(sys.argv[3]))}
quien, dim_a = sys.argv[4], sys.argv[5].split()
sid = r.get("solicitud_id")
esperado = (int(dim_a[0]), int(dim_a[1])) if quien == "a" else (640, 480)
dim = (r.get("ancho"), r.get("alto"))
propio, ajeno = (ha, hb) if quien == "a" else (hb, ha)
ok = r.get("estado") == "completado" and dim == esperado and sid in propio and sid not in ajeno
print(("PASÓ" if ok else "FALLÓ") + f"|{quien.upper()}: {r.get('filtro')} {dim[0]}x{dim[1]} "
      f"(esperado {esperado[0]}x{esperado[1]}) · en su historial={sid in propio} · en el del otro={sid in ajeno} "
      f"· espera en cola {r.get('tiempos', {}).get('espera_cola', '-')} ms")
PY
)
    anotar "${linea%%|*}" "${linea#*|}"
  done
done

# =====================================================================================
echo -e "\n== 3. Recuperación: una solicitud fallida y después una válida ==" | tee -a "$SALIDA"
procesar "$A" "$TMP/gigante_6001x8.bmp" media
SOL_MAL=$(echo "$CUERPO" | json "d.get('solicitud_id', '')" 2>/dev/null)
[ "$CODIGO" = "413" ] && r="PASÓ" || r="FALLÓ"
anotar "$r" "Solicitud que falla (6001x8): HTTP $CODIGO"
procesar "$A" "$FOTO" ups "intensidad=0.6"
SOL_OK=$(echo "$CUERPO" | json "d.get('solicitud_id', '')" 2>/dev/null)
[ "$CODIGO" = "200" ] && r="PASÓ" || r="FALLÓ"
anotar "$r" "Solicitud válida inmediatamente después: HTTP $CODIGO"
linea=$(curl -s "$BACKEND/api/historial?limite=10" -H "Authorization: Bearer $A" | python3 -c "
import json, sys
h = {x['solicitud_id']: x for x in json.load(sys.stdin)}
mal, ok = h.get('$SOL_MAL', {}), h.get('$SOL_OK', {})
bien = (mal.get('estado') != 'completado' and mal.get('tiempo_kernel_ms') is None
        and ok.get('estado') == 'completado' and ok.get('tiempo_kernel_ms') is not None)
print(('PASÓ' if bien else 'FALLÓ') + '|Historial: fallida = ' + str(mal.get('estado')) + ' / ' + str(mal.get('codigo_error'))
      + ' (kernel ' + str(mal.get('tiempo_kernel_ms')) + ') · válida = ' + str(ok.get('estado'))
      + ' (kernel ' + str(ok.get('tiempo_kernel_ms')) + ' ms)')")
anotar "${linea%%|*}" "${linea#*|}"

echo | tee -a "$SALIDA"
echo "RESUMEN: $OK pasaron, $MAL fallaron" | tee -a "$SALIDA"
echo "Resultados guardados en backend/pruebas/resultados_validacion.txt"
