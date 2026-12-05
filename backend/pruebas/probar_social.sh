#!/usr/bin/env bash
# =====================================================================================
# Prueba de la parte social con DOS usuarios (A y B):
#   publicar, feed, likes, comentarios, reacciones con contexto y PERMISOS
#   (B no puede tocar lo de A).

#   * "Acceso y funciones sociales": permisos sobre publicaciones e imágenes, likes y
#     comentarios entre dos sesiones.
#   * "Entradas inválidas": datos vacíos, textos muy largos, ids mal formados.
#   * La función novedosa: reacciones con contexto y la lista "Quiero probar".
# Cada caso compara el código HTTP obtenido con el esperado y escribe PASÓ o FALLÓ.

# =====================================================================================
set -uo pipefail          # SIN -e: un caso que falla no detiene la prueba, solo se cuenta como FALLO

# ---------- Configuración ----------
RAIZ="$(cd "$(dirname "$0")/../.." && pwd)"
set -a; source "$RAIZ/.env"; set +a
BACKEND="${BACKEND:-http://localhost:8080}"
FOTO="${1:?Indique la ruta de una imagen}"
SALIDA="$RAIZ/backend/pruebas/resultados_social.txt"  
: > "$SALIDA"                                          

OK=0; MAL=0                                            # contadores de casos que pasaron y fallaron
json() { python3 -c "import sys, json; d = json.load(sys.stdin); print($1)"; }

# Inicia sesión en Supabase Auth y devuelve el token JWT (igual que la app)
login() {
  curl -s "$SUPABASE_URL/auth/v1/token?grant_type=password" \
    -H "apikey: $SUPABASE_PUBLISHABLE_KEY" -H "Content-Type: application/json" \
    -d "{\"email\":\"$1\",\"password\":\"$2\"}" | json "d.get('access_token', '')"
}

# llamar <esperado> <descripción> <token> <método> <ruta> [json]
# Hace la petición, guarda el cuerpo de la respuesta en $CUERPO y anota PASÓ/FALLÓ
# según el código HTTP. Si falla, muestra el inicio de la respuesta para ver el motivo.
llamar() {
  local esperado=$1 desc=$2 token=$3 metodo=$4 ruta=$5 datos=${6:-}
  local args=(-s -o /tmp/cuerpo.json -w "%{http_code}" -X "$metodo" "$BACKEND$ruta")
  [ -n "$token" ] && args+=(-H "Authorization: Bearer $token")          # sin token = petición anónima
  [ -n "$datos" ] && args+=(-H "Content-Type: application/json" -d "$datos")
  local codigo; codigo=$(curl "${args[@]}")
  CUERPO=$(cat /tmp/cuerpo.json 2>/dev/null)
  if [ "$codigo" = "$esperado" ]; then r="PASÓ"; OK=$((OK+1)); else r="FALLÓ"; MAL=$((MAL+1)); fi
  printf "%-6s %-58s esperado %s, obtenido %s\n" "$r" "$desc" "$esperado" "$codigo" | tee -a "$SALIDA"
  [ "$r" = "FALLÓ" ] && echo "       respuesta: ${CUERPO:0:300}" | tee -a "$SALIDA"
}

# ---------- Preparación: dos sesiones y una imagen procesada por A ----------
echo "== Inicio de sesión de A y B =="                 # no se imprimen los correos (evidencia sin datos personales)
A=$(login "$USUARIO_PRUEBA" "$CLAVE_PRUEBA")
B=$(login "$USUARIO_PRUEBA_2" "$CLAVE_PRUEBA_2")
[ -z "$A" ] && { echo "No se obtuvo token de A"; exit 1; }
[ -z "$B" ] && { echo "No se obtuvo token de B (¿creaste el usuario B?)"; exit 1; }
echo "tokens recibidos"

echo "== A procesa una imagen (media 3) =="
# Solo se puede publicar algo que ya se procesó en la GPU: primero A procesa una foto
SOL=$(curl -s "$BACKEND/api/procesar" -H "Authorization: Bearer $A" \
  -F "imagen=@$FOTO" -F "filtro=media" -F "k=3" | json "d.get('solicitud_id', '')")
[ -z "$SOL" ] && { echo "No se pudo procesar la imagen"; exit 1; }
echo "solicitud $SOL"
echo

# ---------- Publicaciones ----------
echo "== Publicaciones ==" | tee -a "$SALIDA"
llamar 401 "Feed sin token"                                   ""  GET  "/api/feed"
llamar 403 "B intenta publicar la imagen de A"               "$B" POST "/api/publicaciones" "{\"solicitud_id\":\"$SOL\"}"
llamar 400 "A publica sin solicitud_id"                      "$A" POST "/api/publicaciones" "{}"
llamar 400 "A publica con descripción de 501 caracteres"     "$A" POST "/api/publicaciones" \
  "{\"solicitud_id\":\"$SOL\",\"descripcion\":\"$(printf 'x%.0s' $(seq 501))\"}"     # límite: 500
llamar 201 "A publica su imagen"                             "$A" POST "/api/publicaciones" \
  "{\"solicitud_id\":\"$SOL\",\"descripcion\":\"Prueba del feed con media 3\"}"
PUB=$(echo "$CUERPO" | json "d['id']")                       # id de la publicación creada
llamar 409 "A publica la misma imagen otra vez"              "$A" POST "/api/publicaciones" "{\"solicitud_id\":\"$SOL\"}"
llamar 200 "B ve el feed"                                    "$B" GET  "/api/feed?limite=5"
# Comprueba que B ve la publicación de A, que NO es suya y que la imagen llega como URL firmada
echo "$CUERPO" | python3 -c "
import sys, json
p = next(x for x in json.load(sys.stdin) if x['id'] == '$PUB')
print('       en el feed:', p['filtro_nombre'], '| es_mia =', p['es_mia'],
      '| url firmada =', bool(p['url_imagen']))" | tee -a "$SALIDA"
llamar 200 "Perfil de A (feed filtrado por usuario)"         "$B" GET  "/api/feed?usuario=$(echo "$CUERPO" | json "next(x['usuario_id'] for x in d if x['id']=='$PUB')")"
llamar 400 "Id de publicación que no es UUID"                "$B" GET  "/api/publicaciones/abc"
llamar 404 "Publicación que no existe"                       "$B" GET  "/api/publicaciones/00000000-0000-0000-0000-000000000000"

# ---------- Likes (idempotentes: dar like dos veces no lo duplica) ----------
echo "== Likes ==" | tee -a "$SALIDA"
llamar 200 "B da like"                                       "$B" POST   "/api/publicaciones/$PUB/like"
llamar 200 "B da like otra vez (no se duplica)"              "$B" POST   "/api/publicaciones/$PUB/like"
echo "       total_likes = $(echo "$CUERPO" | json "d['total_likes']") (debe ser 1)" | tee -a "$SALIDA"
llamar 200 "B quita su like"                                 "$B" DELETE "/api/publicaciones/$PUB/like"
echo "       total_likes = $(echo "$CUERPO" | json "d['total_likes']") (debe ser 0)" | tee -a "$SALIDA"
llamar 200 "B vuelve a dar like"                             "$B" POST   "/api/publicaciones/$PUB/like"

# ---------- Reacciones con contexto (función novedosa) ----------
echo "== Reacciones con contexto ==" | tee -a "$SALIDA"
llamar 400 "B reacciona con un tipo que no existe"           "$B" PUT "/api/publicaciones/$PUB/reaccion" '{"tipo":"me_encanta"}'
llamar 200 "B reacciona 📍 Quiero ir"                        "$B" PUT "/api/publicaciones/$PUB/reaccion" '{"tipo":"quiero_ir"}'
echo "       mi_reaccion = $(echo "$CUERPO" | json "d['mi_reaccion']") · conteos = $(echo "$CUERPO" | json "d['reacciones']")" | tee -a "$SALIDA"
llamar 200 "Lista 'Quiero probar' de B"                      "$B" GET "/api/mis-reacciones?tipo=quiero_ir"
echo "       la publicación está en la lista = $(echo "$CUERPO" | json "any(x['id']=='$PUB' for x in d)")" | tee -a "$SALIDA"
llamar 200 "B cambia a ❓ ¿Dónde es? (crea un comentario)"   "$B" PUT "/api/publicaciones/$PUB/reaccion" '{"tipo":"donde_es"}'
echo "       total_comentarios = $(echo "$CUERPO" | json "d['total_comentarios']") (debe ser 1)" | tee -a "$SALIDA"
llamar 200 "B quita su reacción"                             "$B" DELETE "/api/publicaciones/$PUB/reaccion"
echo "       mi_reaccion = $(echo "$CUERPO" | json "d['mi_reaccion']") (debe ser None)" | tee -a "$SALIDA"

# ---------- Comentarios ----------
echo "== Comentarios ==" | tee -a "$SALIDA"
llamar 400 "B comenta vacío"                                 "$B" POST "/api/publicaciones/$PUB/comentarios" '{"contenido":"   "}'
llamar 201 "B comenta"                                       "$B" POST "/api/publicaciones/$PUB/comentarios" '{"contenido":"¡Qué buen filtro!"}'
COM_B=$(echo "$CUERPO" | json "d['id']")
llamar 201 "A responde"                                      "$A" POST "/api/publicaciones/$PUB/comentarios" '{"contenido":"Gracias, es la media 3x3"}'
COM_A=$(echo "$CUERPO" | json "d['id']")
llamar 200 "Lista de comentarios"                            "$B" GET  "/api/publicaciones/$PUB/comentarios"
echo "       comentarios = $(echo "$CUERPO" | json "len(d)") (pregunta automática + 2)" | tee -a "$SALIDA"
llamar 403 "B intenta borrar el comentario de A"             "$B" DELETE "/api/comentarios/$COM_A"
llamar 204 "A (dueño de la publicación) borra el de B"       "$A" DELETE "/api/comentarios/$COM_B"

# ---------- Permisos: solo el autor modifica o borra su publicación ----------
echo "== Permisos sobre la publicación ==" | tee -a "$SALIDA"
llamar 403 "B intenta editar la publicación de A"            "$B" PATCH  "/api/publicaciones/$PUB" '{"descripcion":"hackeado"}'
llamar 403 "B intenta borrar la publicación de A"            "$B" DELETE "/api/publicaciones/$PUB"
llamar 200 "A edita su descripción"                          "$A" PATCH  "/api/publicaciones/$PUB" '{"descripcion":"Media 3x3 en GPU"}'
echo "       editado_en = $(echo "$CUERPO" | json "d['editado_en']")" | tee -a "$SALIDA"

echo
echo "RESUMEN: $OK pasaron, $MAL fallaron · publicación de prueba $PUB (queda en el feed)" | tee -a "$SALIDA"
echo "Resultados guardados en backend/pruebas/resultados_social.txt"