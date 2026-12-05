#!/usr/bin/env bash
# =====================================================================================
# Prueba de INTEGRACIÓN del backend, de punta a punta:
#   Supabase Auth (token) -> backend WebFlux -> servicio GPU (PyCUDA) -> Supabase Storage y BD
# =====================================================================================
set -euo pipefail          # se detiene ante cualquier error o variable sin definir

# ---------- Configuración ----------
RAIZ="$(cd "$(dirname "$0")/../.." && pwd)"       # carpeta raíz del proyecto
set -a; source "$RAIZ/.env"; set +a                # carga las variables del .env
BACKEND="${BACKEND:-http://localhost:8080}"        # se puede cambiar: BACKEND=http://192.168.1.6:8080
FOTO="${1:?Indique la ruta de una imagen}"         # 1er argumento obligatorio
FILTRO="${2:-ups}"                                 # 2º argumento: filtro (por defecto ups)
VALOR="${3:-}"                                     # 3º argumento: k o intensidad (opcional)

# Lee un campo de un JSON que llega por la entrada estándar (usa Python)
json() { python3 -c "import sys, json; d = json.load(sys.stdin); print($1)"; }

echo "== 1. Salud (base de datos y servicio GPU) =="
curl -s "$BACKEND/api/salud"; echo

echo "== 2. Inicio de sesión en Supabase Auth ($USUARIO_PRUEBA) =="
# Igual que la app: correo y contraseña -> Supabase devuelve un token JWT (access_token)
TOKEN=$(curl -s "$SUPABASE_URL/auth/v1/token?grant_type=password" \
  -H "apikey: $SUPABASE_PUBLISHABLE_KEY" -H "Content-Type: application/json" \
  -d "{\"email\":\"$USUARIO_PRUEBA\",\"password\":\"$CLAVE_PRUEBA\"}" | json "d.get('access_token', '')")
if [ -z "$TOKEN" ]; then echo "No se obtuvo token: revise USUARIO_PRUEBA, CLAVE_PRUEBA y la clave publicable"; exit 1; fi
echo "token recibido (${#TOKEN} caracteres)"       # no se imprime el token, solo su longitud

echo "== 3. Usuario según el token =="
# El backend valida el JWT y responde quién es el usuario (sale del token, no de la app)
curl -s "$BACKEND/api/yo" -H "Authorization: Bearer $TOKEN"; echo

echo "== 4. Sin token (debe responder 401) =="
curl -s -o /dev/null -w "HTTP %{http_code}\n" "$BACKEND/api/historial"

echo "== 5. Procesar $FOTO con $FILTRO $VALOR =="
# Los filtros de convolución usan k (tamaño de máscara); los nuevos usan intensidad (0 a 1)
CAMPO=()
if [ -n "$VALOR" ]; then
  case "$FILTRO" in
    ups|remolino|cartoon) CAMPO=(-F "intensidad=$VALOR") ;;
    *)                    CAMPO=(-F "k=$VALOR") ;;
  esac
fi
# Envío multipart como la app; al final muestra el código HTTP y el tiempo total visto por el cliente
curl -s -w "\nHTTP %{http_code} · cliente %{time_total} s\n" "$BACKEND/api/procesar" \
  -H "Authorization: Bearer $TOKEN" -F "imagen=@$FOTO" -F "filtro=$FILTRO" "${CAMPO[@]}"

echo "== 6. Filtro desconocido (debe responder 400) =="
curl -s -w "\nHTTP %{http_code}\n" "$BACKEND/api/procesar" \
  -H "Authorization: Bearer $TOKEN" -F "imagen=@$FOTO" -F "filtro=sepia"

echo "== 7. Historial del usuario (últimas 3) =="
# La solicitud del paso 5 debe aparecer aquí con estado, filtro, bloque, grid, hilos y tiempos
curl -s "$BACKEND/api/historial?limite=3" -H "Authorization: Bearer $TOKEN" | python3 -m json.tool | head -60