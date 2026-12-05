package ec.edu.ups.upsglam.social;

import java.time.OffsetDateTime;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.UUID;

import com.fasterxml.jackson.databind.ObjectMapper;
import org.springframework.stereotype.Service;
import reactor.core.publisher.Mono;

import ec.edu.ups.upsglam.comun.ApiException;
import ec.edu.ups.upsglam.storage.ClienteStorage;

/**
 * Reglas de la parte social. Cada error es explícito (código HTTP + código + mensaje):
 *   400 dato inválido · 403 no es tuyo · 404 no existe · 409 ya publicada / no completada
 * Las imágenes nunca se exponen por ruta: se devuelven URLs firmadas que caducan.
 */
@Service
public class SocialServicio {

    static final int MAX_DESCRIPCION = 500;
    static final int MAX_COMENTARIO = 500;
    /** Reacciones con contexto permitidas (las mismas del CHECK de la tabla). */
    static final String DONDE_ES = "donde_es";
    static final String PREGUNTA_DONDE_ES = "❓ ¿Dónde es?";
    static final Set<String> REACCIONES = Set.of("quiero_ir", "me_inspira", "donde_es", "buen_vibe");

    private final SocialRepositorio repo;
    private final ClienteStorage storage;
    private final ObjectMapper json;

    public SocialServicio(SocialRepositorio repo, ClienteStorage storage, ObjectMapper json) {
        this.repo = repo;
        this.storage = storage;
        this.json = json;
    }

    // ---------------------------------------------------------------- publicaciones

    /** Publica una imagen procesada: debe ser del usuario, estar completada y no estar publicada. */
    public Mono<Map<String, Object>> publicar(UUID yo, UUID solicitudId, String descripcion) {
        String desc = limpiar(descripcion, MAX_DESCRIPCION, "descripcion", false);
        return repo.solicitud(solicitudId)
                .switchIfEmpty(Mono.error(new ApiException(404, "solicitud_no_encontrada",
                        "No existe la solicitud " + solicitudId + ".")))
                .flatMap(s -> {
                    if (!yo.equals(s.get("usuario_id"))) {
                        return Mono.error(new ApiException(403, "no_es_tuya",
                                "Solo puedes publicar imágenes que procesaste tú."));
                    }
                    if (!"completado".equals(s.get("estado"))) {
                        return Mono.error(new ApiException(409, "solicitud_no_completada",
                                "Solo se publican procesamientos completados (estado actual: " + s.get("estado") + ")."));
                    }
                    if (Boolean.TRUE.equals(s.get("publicada"))) {
                        return Mono.error(new ApiException(409, "ya_publicada",
                                "Esta imagen ya está publicada."));
                    }
                    return repo.crearPublicacion(yo, solicitudId, desc);
                })
                .flatMap(id -> publicacion(yo, id));
    }

    public Mono<List<Map<String, Object>>> feed(UUID yo, UUID autor, OffsetDateTime antes, int limite) {
        return repo.feed(yo, autor, antes, limite).collectList().flatMap(this::conUrls);
    }

    public Mono<Map<String, Object>> publicacion(UUID yo, UUID id) {
        return repo.publicacion(yo, id)
                .switchIfEmpty(Mono.error(noExistePublicacion(id)))
                .flatMap(f -> conUrls(List.of(f)))
                .map(lista -> lista.get(0));
    }

    public Mono<Map<String, Object>> editar(UUID yo, UUID id, String descripcion) {
        String desc = limpiar(descripcion, MAX_DESCRIPCION, "descripcion", false);
        return repo.editarPublicacion(yo, id, desc)
                .flatMap(n -> n > 0 ? publicacion(yo, id) : motivoSinPermiso(id));
    }

    public Mono<Void> borrar(UUID yo, UUID id) {
        return repo.borrarPublicacion(yo, id)
                .flatMap(n -> n > 0 ? Mono.<Void>empty() : motivoSinPermiso(id).then());
    }

    // ---------------------------------------------------------------- likes

    public Mono<Map<String, Object>> like(UUID yo, UUID publicacionId, boolean dar) {
        return repo.autorPublicacion(publicacionId)
                .switchIfEmpty(Mono.error(noExistePublicacion(publicacionId)))
                .flatMap(autor -> dar ? repo.darLike(yo, publicacionId) : repo.quitarLike(yo, publicacionId))
                .then(repo.totalLikes(publicacionId))
                .map(total -> {
                    Map<String, Object> r = new LinkedHashMap<>();
                    r.put("publicacion_id", publicacionId);
                    r.put("yo_di_like", dar);
                    r.put("total_likes", total);
                    return r;
                });
    }

    // ---------------------------------------------------------------- reacciones con contexto

    /** tipo == null quita la reacción. Devuelve la publicación con los conteos actualizados. */
    public Mono<Map<String, Object>> reaccionar(UUID yo, UUID publicacionId, String tipo) {
        if (tipo != null && !REACCIONES.contains(tipo)) {
            return Mono.error(new ApiException(400, "reaccion_invalida",
                    "Reacción no válida. Use una de: " + String.join(", ", REACCIONES) + "."));
        }
        return repo.autorPublicacion(publicacionId)
                .switchIfEmpty(Mono.error(noExistePublicacion(publicacionId)))
                .flatMap(a -> repo.miReaccion(yo, publicacionId).defaultIfEmpty(""))
                .flatMap(previa -> {
                    Mono<Void> cambio = tipo == null ? repo.quitarReaccion(yo, publicacionId)
                                                     : repo.reaccionar(yo, publicacionId, tipo);
                    // ❓ ¿Dónde es? abre la conversación: se publica como comentario para que el autor
                    // responda ahí (llega en tiempo real). Solo la primera vez, no al repetir la misma reacción.
                    if (DONDE_ES.equals(tipo) && !DONDE_ES.equals(previa)) {
                        cambio = cambio.then(repo.comentar(yo, publicacionId, PREGUNTA_DONDE_ES).then());
                    }
                    return cambio;
                })
                .then(publicacion(yo, publicacionId));
    }

    public Mono<List<Map<String, Object>>> misReacciones(UUID yo, String tipo, int limite) {
        if (!REACCIONES.contains(tipo)) {
            return Mono.error(new ApiException(400, "reaccion_invalida",
                    "Reacción no válida. Use una de: " + String.join(", ", REACCIONES) + "."));
        }
        return repo.misReacciones(yo, tipo, limite).collectList().flatMap(this::conUrls);
    }

    // ---------------------------------------------------------------- comentarios

    public Mono<List<Map<String, Object>>> comentarios(UUID yo, UUID publicacionId, int limite) {
        return repo.autorPublicacion(publicacionId)
                .switchIfEmpty(Mono.error(noExistePublicacion(publicacionId)))
                .flatMap(a -> repo.comentarios(yo, publicacionId, limite).collectList());
    }

    public Mono<Map<String, Object>> comentar(UUID yo, UUID publicacionId, String contenido) {
        String texto = limpiar(contenido, MAX_COMENTARIO, "contenido", true);
        return repo.autorPublicacion(publicacionId)
                .switchIfEmpty(Mono.error(noExistePublicacion(publicacionId)))
                .flatMap(a -> repo.comentar(yo, publicacionId, texto));
    }

    public Mono<Void> borrarComentario(UUID yo, UUID comentarioId) {
        return repo.borrarComentario(yo, comentarioId).flatMap(n -> {
            if (n > 0) return Mono.<Void>empty();
            return repo.existeComentario(comentarioId).flatMap(existe -> Mono.<Void>error(existe
                    ? new ApiException(403, "sin_permiso",
                            "Solo el autor del comentario o el dueño de la publicación pueden borrarlo.")
                    : new ApiException(404, "comentario_no_encontrado", "No existe el comentario " + comentarioId + ".")));
        });
    }

    // ---------------------------------------------------------------- utilidades

    /** Añade la URL firmada de la imagen procesada y convierte 'parametros' de texto a JSON. */
    private Mono<List<Map<String, Object>>> conUrls(List<Map<String, Object>> filas) {
        List<String> rutas = new ArrayList<>();
        for (Map<String, Object> f : filas) {
            if (f.get("ruta_resultado") != null) rutas.add((String) f.get("ruta_resultado"));
        }
        return storage.firmarVarias(ClienteStorage.PROCESADAS, rutas).map(urls -> {
            List<Map<String, Object>> salida = new ArrayList<>();
            for (Map<String, Object> f : filas) {
                Map<String, Object> item = new LinkedHashMap<>(f);
                item.put("parametros", leerJson((String) f.get("parametros")));
                item.put("reacciones", leerJson((String) f.get("reacciones")));
                item.put("url_imagen", urls.get((String) f.get("ruta_resultado")));
                item.remove("ruta_resultado");
                salida.add(item);
            }
            return salida;
        });
    }

    /** Si una edición o borrado no tocó filas: 404 si no existe, 403 si es de otro usuario. */
    private <T> Mono<T> motivoSinPermiso(UUID publicacionId) {
        return repo.autorPublicacion(publicacionId)
                .flatMap(autor -> Mono.<T>error(new ApiException(403, "sin_permiso",
                        "Solo el autor puede modificar o borrar esta publicación.")))
                .switchIfEmpty(Mono.error(noExistePublicacion(publicacionId)));
    }

    private static ApiException noExistePublicacion(UUID id) {
        return new ApiException(404, "publicacion_no_encontrada", "No existe la publicación " + id + ".");
    }

    /** Recorta espacios y valida longitud. Obligatorio = no puede quedar vacío. */
    private static String limpiar(String texto, int maximo, String campo, boolean obligatorio) {
        String t = texto == null ? "" : texto.strip();
        if (t.isEmpty()) {
            if (obligatorio) throw new ApiException(400, "campo_vacio", "El campo '" + campo + "' no puede estar vacío.");
            return null;
        }
        if (t.codePointCount(0, t.length()) > maximo) {
            throw new ApiException(400, "texto_muy_largo",
                    "El campo '" + campo + "' admite como máximo " + maximo + " caracteres.");
        }
        return t;
    }

    private Object leerJson(String texto) {
        try {
            return texto == null ? null : json.readValue(texto, Object.class);
        } catch (Exception e) {
            return texto;
        }
    }
}
