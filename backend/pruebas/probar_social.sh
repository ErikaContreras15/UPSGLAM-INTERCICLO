#!/usr/bin/env bash
# probar_social.sh — prueba de la parte social con DOS usuarios (A y B):
# publicar, feed, likes, comentarios y PERMISOS (B no puede tocar lo de A).
#
# Requiere en .env (además de lo de probar_backend.sh):
#   USUARIO_PRUEBA / CLAVE_PRUEBA       -> usuario A
#   USUARIO_PRUEBA_2 / CLAVE_PRUEBA_2   -> usuario B (créalo desde la app con "Regístrate")
#
# Uso (desde la raíz del proyecto, con docker compose levantado):
#   bash backend/pruebas/probar_social.sh ruta/a/foto.jpg
set -uo pipefail

RAIZ="$(cd "$(dirname "$0")/../.." && pwd)"
set -a; source "$RAIZ/.env"; set +a
BACKEND="${BACKEND:-http://localhost:8080}"
FOTO="${1:?Indique la ruta de una imagen}"
SALIDA="$RAIZ/backend/pruebas/resultados_social.txt"
: > "$SALIDA"

OK=0; MAL=0
json() { python3 -c "import sys, json; d = json.load(sys.stdin); print($1)"; }

login() {
  curl -s "$SUPABASE_URL/auth/v1/token?grant_type=password" \
    -H "apikey: $SUPABASE_PUBLISHABLE_KEY" -H "Content-Type: application/json" \
    -d "{\"email\":\"$1\",\"password\":\"$2\"}" | json "d.get('access_token', '')"
}

# llamar <esperado> <descripción> <token> <método> <ruta> [json]
# Guarda el cuerpo en $CUERPO y anota PASÓ/FALLÓ según el código HTTP.
llamar() {
  local esperado=$1 desc=$2 token=$3 metodo=$4 ruta=$5 datos=${6:-}
  local args=(-s -o /tmp/cuerpo.json -w "%{http_code}" -X "$metodo" "$BACKEND$ruta")
  [ -n "$token" ] && args+=(-H "Authorization: Bearer $token")
  [ -n "$datos" ] && args+=(-H "Content-Type: application/json" -d "$datos")
  local codigo; codigo=$(curl "${args[@]}")
  CUERPO=$(cat /tmp/cuerpo.json 2>/dev/null)
  if [ "$codigo" = "$esperado" ]; then r="PASÓ"; OK=$((OK+1)); else r="FALLÓ"; MAL=$((MAL+1)); fi
  printf "%-6s %-58s esperado %s, obtenido %s\n" "$r" "$desc" "$esperado" "$codigo" | tee -a "$SALIDA"
  [ "$r" = "FALLÓ" ] && echo "       respuesta: ${CUERPO:0:300}" | tee -a "$SALIDA"
}

echo "== Inicio de sesión de A ($USUARIO_PRUEBA) y B ($USUARIO_PRUEBA_2) =="
A=$(login "$USUARIO_PRUEBA" "$CLAVE_PRUEBA")
B=$(login "$USUARIO_PRUEBA_2" "$CLAVE_PRUEBA_2")
[ -z "$A" ] && { echo "No se obtuvo token de A"; exit 1; }
[ -z "$B" ] && { echo "No se obtuvo token de B (¿creaste el usuario B?)"; exit 1; }
echo "tokens recibidos"

echo "== A procesa una imagen (media 3) =="
SOL=$(curl -s "$BACKEND/api/procesar" -H "Authorization: Bearer $A" \
  -F "imagen=@$FOTO" -F "filtro=media" -F "k=3" | json "d.get('solicitud_id', '')")
[ -z "$SOL" ] && { echo "No se pudo procesar la imagen"; exit 1; }
echo "solicitud $SOL"
echo

echo "== Publicaciones ==" | tee -a "$SALIDA"
llamar 401 "Feed sin token"                                   ""  GET  "/api/feed"
llamar 403 "B intenta publicar la imagen de A"               "$B" POST "/api/publicaciones" "{\"solicitud_id\":\"$SOL\"}"
llamar 400 "A publica sin solicitud_id"                      "$A" POST "/api/publicaciones" "{}"
llamar 400 "A publica con descripción de 501 caracteres"     "$A" POST "/api/publicaciones" \
  "{\"solicitud_id\":\"$SOL\",\"descripcion\":\"$(printf 'x%.0s' $(seq 501))\"}"
llamar 201 "A publica su imagen"                             "$A" POST "/api/publicaciones" \
  "{\"solicitud_id\":\"$SOL\",\"descripcion\":\"Prueba del feed con media 3\"}"
PUB=$(echo "$CUERPO" | json "d['id']")
llamar 409 "A publica la misma imagen otra vez"              "$A" POST "/api/publicaciones" "{\"solicitud_id\":\"$SOL\"}"
llamar 200 "B ve el feed"                                    "$B" GET  "/api/feed?limite=5"
echo "$CUERPO" | python3 -c "
import sys, json
p = next(x for x in json.load(sys.stdin) if x['id'] == '$PUB')
print('       en el feed:', p['username'], '|', p['filtro_nombre'], '| es_mia =', p['es_mia'],
      '| url firmada =', bool(p['url_imagen']))" | tee -a "$SALIDA"
llamar 200 "Perfil de A (feed filtrado por usuario)"         "$B" GET  "/api/feed?usuario=$(echo "$CUERPO" | json "next(x['usuario_id'] for x in d if x['id']=='$PUB')")"
llamar 400 "Id de publicación que no es UUID"                "$B" GET  "/api/publicaciones/abc"
llamar 404 "Publicación que no existe"                       "$B" GET  "/api/publicaciones/00000000-0000-0000-0000-000000000000"

echo "== Likes ==" | tee -a "$SALIDA"
llamar 200 "B da like"                                       "$B" POST   "/api/publicaciones/$PUB/like"
llamar 200 "B da like otra vez (no se duplica)"              "$B" POST   "/api/publicaciones/$PUB/like"
echo "       total_likes = $(echo "$CUERPO" | json "d['total_likes']") (debe ser 1)" | tee -a "$SALIDA"
llamar 200 "B quita su like"                                 "$B" DELETE "/api/publicaciones/$PUB/like"
echo "       total_likes = $(echo "$CUERPO" | json "d['total_likes']") (debe ser 0)" | tee -a "$SALIDA"
llamar 200 "B vuelve a dar like"                             "$B" POST   "/api/publicaciones/$PUB/like"

echo "== Comentarios ==" | tee -a "$SALIDA"
llamar 400 "B comenta vacío"                                 "$B" POST "/api/publicaciones/$PUB/comentarios" '{"contenido":"   "}'
llamar 201 "B comenta"                                       "$B" POST "/api/publicaciones/$PUB/comentarios" '{"contenido":"¡Qué buen filtro!"}'
COM_B=$(echo "$CUERPO" | json "d['id']")
llamar 201 "A responde"                                      "$A" POST "/api/publicaciones/$PUB/comentarios" '{"contenido":"Gracias, es la media 3x3"}'
COM_A=$(echo "$CUERPO" | json "d['id']")
llamar 200 "Lista de comentarios"                            "$B" GET  "/api/publicaciones/$PUB/comentarios"
echo "       comentarios = $(echo "$CUERPO" | json "len(d)")" | tee -a "$SALIDA"
llamar 403 "B intenta borrar el comentario de A"             "$B" DELETE "/api/comentarios/$COM_A"
llamar 204 "A (dueño de la publicación) borra el de B"       "$A" DELETE "/api/comentarios/$COM_B"

echo "== Permisos sobre la publicación ==" | tee -a "$SALIDA"
llamar 403 "B intenta editar la publicación de A"            "$B" PATCH  "/api/publicaciones/$PUB" '{"descripcion":"hackeado"}'
llamar 403 "B intenta borrar la publicación de A"            "$B" DELETE "/api/publicaciones/$PUB"
llamar 200 "A edita su descripción"                          "$A" PATCH  "/api/publicaciones/$PUB" '{"descripcion":"Media 3x3 en GPU"}'
echo "       editado_en = $(echo "$CUERPO" | json "d['editado_en']")" | tee -a "$SALIDA"

echo
echo "RESUMEN: $OK pasaron, $MAL fallaron · publicación de prueba $PUB (queda en el feed)" | tee -a "$SALIDA"
echo "Resultados guardados en backend/pruebas/resultados_social.txt"
