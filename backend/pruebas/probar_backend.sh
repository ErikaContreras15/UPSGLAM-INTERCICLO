#!/usr/bin/env bash
# probar_backend.sh — prueba de integración del backend: Supabase Auth -> backend -> GPU -> Storage.
#
# Uso (desde la raíz del proyecto, con el backend levantado):
#   bash backend/pruebas/probar_backend.sh ruta/a/foto.jpg [filtro] [k|intensidad]
# Ejemplos:
#   bash backend/pruebas/probar_backend.sh foto.jpg ups 0.6
#   bash backend/pruebas/probar_backend.sh foto.jpg media 9
set -euo pipefail

RAIZ="$(cd "$(dirname "$0")/../.." && pwd)"
set -a; source "$RAIZ/.env"; set +a
BACKEND="${BACKEND:-http://localhost:8080}"
FOTO="${1:?Indique la ruta de una imagen}"
FILTRO="${2:-ups}"
VALOR="${3:-}"

json() { python3 -c "import sys, json; d = json.load(sys.stdin); print($1)"; }

echo "== 1. Salud (base de datos y servicio GPU) =="
curl -s "$BACKEND/api/salud"; echo

echo "== 2. Inicio de sesión en Supabase Auth ($USUARIO_PRUEBA) =="
TOKEN=$(curl -s "$SUPABASE_URL/auth/v1/token?grant_type=password" \
  -H "apikey: $SUPABASE_PUBLISHABLE_KEY" -H "Content-Type: application/json" \
  -d "{\"email\":\"$USUARIO_PRUEBA\",\"password\":\"$CLAVE_PRUEBA\"}" | json "d.get('access_token', '')")
if [ -z "$TOKEN" ]; then echo "No se obtuvo token: revise USUARIO_PRUEBA, CLAVE_PRUEBA y la clave publicable"; exit 1; fi
echo "token recibido (${#TOKEN} caracteres)"

echo "== 3. Usuario según el token =="
curl -s "$BACKEND/api/yo" -H "Authorization: Bearer $TOKEN"; echo

echo "== 4. Sin token (debe responder 401) =="
curl -s -o /dev/null -w "HTTP %{http_code}\n" "$BACKEND/api/historial"

echo "== 5. Procesar $FOTO con $FILTRO $VALOR =="
CAMPO=()
if [ "$FILTRO" = "ups" ] && [ -n "$VALOR" ]; then CAMPO=(-F "intensidad=$VALOR");
elif [ -n "$VALOR" ]; then CAMPO=(-F "k=$VALOR"); fi
curl -s -w "\nHTTP %{http_code} · cliente %{time_total} s\n" "$BACKEND/api/procesar" \
  -H "Authorization: Bearer $TOKEN" -F "imagen=@$FOTO" -F "filtro=$FILTRO" "${CAMPO[@]}"

echo "== 6. Filtro desconocido (debe responder 400) =="
curl -s -w "\nHTTP %{http_code}\n" "$BACKEND/api/procesar" \
  -H "Authorization: Bearer $TOKEN" -F "imagen=@$FOTO" -F "filtro=sepia"

echo "== 7. Historial del usuario (últimas 3) =="
curl -s "$BACKEND/api/historial?limite=3" -H "Authorization: Bearer $TOKEN" | python3 -m json.tool | head -60
