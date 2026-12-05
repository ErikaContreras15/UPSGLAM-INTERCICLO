package ec.edu.ups.upsglam.social;

import java.time.OffsetDateTime;
import java.util.List;
import java.util.Map;
import java.util.UUID;

import org.springframework.format.annotation.DateTimeFormat;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.security.core.annotation.AuthenticationPrincipal;
import org.springframework.security.oauth2.jwt.Jwt;
import org.springframework.web.bind.annotation.DeleteMapping;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PatchMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.PutMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;
import reactor.core.publisher.Mono;

import ec.edu.ups.upsglam.comun.ApiException;

/**
 * Endpoints sociales (todos requieren el JWT de Supabase):
 *
 *   GET    /api/feed?limite=20&antes=<fecha>&usuario=<id>   feed general o perfil de un usuario
 *   POST   /api/publicaciones          {solicitud_id, descripcion}   publicar una imagen procesada
 *   GET    /api/publicaciones/{id}
 *   PATCH  /api/publicaciones/{id}     {descripcion}   solo el autor
 *   DELETE /api/publicaciones/{id}                     solo el autor
 *   POST   /api/publicaciones/{id}/like                dar like (idempotente)
 *   DELETE /api/publicaciones/{id}/like                quitar like
 *   PUT    /api/publicaciones/{id}/reaccion  {tipo}   reacción con contexto (una por usuario)
 *   DELETE /api/publicaciones/{id}/reaccion           quitar la reacción
 *   GET    /api/mis-reacciones?tipo=quiero_ir         lista "Quiero probar" del usuario
 *   GET    /api/publicaciones/{id}/comentarios
 *   POST   /api/publicaciones/{id}/comentarios  {contenido}
 *   DELETE /api/comentarios/{id}                       autor del comentario o dueño de la publicación
 *
 * Los likes y comentarios también llegan EN TIEMPO REAL a la app por Supabase Realtime
 * (tablas likes y comentarios en la publicación supabase_realtime, ver 02_seguridad.sql);
 * este backend sigue siendo el único que escribe.
 */
@RestController
public class SocialControlador {

    /** Cuerpos JSON (Jackson está en snake_case: solicitudId <- "solicitud_id"). */
    public record NuevaPublicacion(UUID solicitudId, String descripcion) { }
    public record Edicion(String descripcion) { }
    public record NuevoComentario(String contenido) { }
    public record Reaccion(String tipo) { }

    private final SocialServicio servicio;

    public SocialControlador(SocialServicio servicio) {
        this.servicio = servicio;
    }

    @GetMapping("/api/feed")
    public Mono<List<Map<String, Object>>> feed(@AuthenticationPrincipal Jwt jwt,
                                               @RequestParam(defaultValue = "20") int limite,
                                               @RequestParam(required = false)
                                               @DateTimeFormat(iso = DateTimeFormat.ISO.DATE_TIME) OffsetDateTime antes,
                                               @RequestParam(required = false) UUID usuario) {
        return servicio.feed(yo(jwt), usuario, antes, Math.max(1, Math.min(limite, 50)));
    }

    @PostMapping("/api/publicaciones")
    public Mono<ResponseEntity<Map<String, Object>>> publicar(@AuthenticationPrincipal Jwt jwt,
                                                              @RequestBody NuevaPublicacion cuerpo) {
        if (cuerpo == null || cuerpo.solicitudId() == null) {
            throw new ApiException(400, "falta_solicitud", "Debe enviar 'solicitud_id'.");
        }
        return servicio.publicar(yo(jwt), cuerpo.solicitudId(), cuerpo.descripcion())
                .map(p -> ResponseEntity.status(HttpStatus.CREATED).body(p));
    }

    @GetMapping("/api/publicaciones/{id}")
    public Mono<Map<String, Object>> publicacion(@AuthenticationPrincipal Jwt jwt, @PathVariable UUID id) {
        return servicio.publicacion(yo(jwt), id);
    }

    @PatchMapping("/api/publicaciones/{id}")
    public Mono<Map<String, Object>> editar(@AuthenticationPrincipal Jwt jwt, @PathVariable UUID id,
                                           @RequestBody Edicion cuerpo) {
        return servicio.editar(yo(jwt), id, cuerpo == null ? null : cuerpo.descripcion());
    }

    @DeleteMapping("/api/publicaciones/{id}")
    public Mono<ResponseEntity<Void>> borrar(@AuthenticationPrincipal Jwt jwt, @PathVariable UUID id) {
        return servicio.borrar(yo(jwt), id).thenReturn(ResponseEntity.noContent().build());
    }

    @PostMapping("/api/publicaciones/{id}/like")
    public Mono<Map<String, Object>> darLike(@AuthenticationPrincipal Jwt jwt, @PathVariable UUID id) {
        return servicio.like(yo(jwt), id, true);
    }

    @DeleteMapping("/api/publicaciones/{id}/like")
    public Mono<Map<String, Object>> quitarLike(@AuthenticationPrincipal Jwt jwt, @PathVariable UUID id) {
        return servicio.like(yo(jwt), id, false);
    }

    @PutMapping("/api/publicaciones/{id}/reaccion")
    public Mono<Map<String, Object>> reaccionar(@AuthenticationPrincipal Jwt jwt, @PathVariable UUID id,
                                               @RequestBody Reaccion cuerpo) {
        if (cuerpo == null || cuerpo.tipo() == null) {
            throw new ApiException(400, "falta_tipo", "Debe enviar 'tipo'.");
        }
        return servicio.reaccionar(yo(jwt), id, cuerpo.tipo());
    }

    @DeleteMapping("/api/publicaciones/{id}/reaccion")
    public Mono<Map<String, Object>> quitarReaccion(@AuthenticationPrincipal Jwt jwt, @PathVariable UUID id) {
        return servicio.reaccionar(yo(jwt), id, null);
    }

    @GetMapping("/api/mis-reacciones")
    public Mono<List<Map<String, Object>>> misReacciones(@AuthenticationPrincipal Jwt jwt,
                                                         @RequestParam(defaultValue = "quiero_ir") String tipo,
                                                         @RequestParam(defaultValue = "50") int limite) {
        return servicio.misReacciones(yo(jwt), tipo, Math.max(1, Math.min(limite, 100)));
    }

    @GetMapping("/api/publicaciones/{id}/comentarios")
    public Mono<List<Map<String, Object>>> comentarios(@AuthenticationPrincipal Jwt jwt, @PathVariable UUID id,
                                                       @RequestParam(defaultValue = "100") int limite) {
        return servicio.comentarios(yo(jwt), id, Math.max(1, Math.min(limite, 200)));
    }

    @PostMapping("/api/publicaciones/{id}/comentarios")
    public Mono<ResponseEntity<Map<String, Object>>> comentar(@AuthenticationPrincipal Jwt jwt,
                                                              @PathVariable UUID id,
                                                              @RequestBody NuevoComentario cuerpo) {
        return servicio.comentar(yo(jwt), id, cuerpo == null ? null : cuerpo.contenido())
                .map(c -> ResponseEntity.status(HttpStatus.CREATED).body(c));
    }

    @DeleteMapping("/api/comentarios/{id}")
    public Mono<ResponseEntity<Void>> borrarComentario(@AuthenticationPrincipal Jwt jwt, @PathVariable UUID id) {
        return servicio.borrarComentario(yo(jwt), id).thenReturn(ResponseEntity.noContent().build());
    }

    /** El usuario SIEMPRE sale del token ('sub'), nunca de un campo enviado por la app. */
    private static UUID yo(Jwt jwt) {
        return UUID.fromString(jwt.getSubject());
    }
}
