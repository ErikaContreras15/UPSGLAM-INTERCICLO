package ec.edu.ups.upsglam.social;

import java.time.OffsetDateTime;
import java.util.Map;
import java.util.UUID;

import org.springframework.r2dbc.core.DatabaseClient;
import org.springframework.stereotype.Repository;
import reactor.core.publisher.Flux;
import reactor.core.publisher.Mono;

/**
 * Consultas REACTIVAS (R2DBC) de la parte social: publicaciones, likes y comentarios.
 *
 * RÚBRICA (integración / permisos): el backend escribe con el usuario dueño de la base, así que
 * las reglas de "solo el autor puede..." se aplican AQUÍ, en el WHERE de cada UPDATE/DELETE
 * (where id = :id and usuario_id = :usuario). El usuario_id siempre viene del JWT.
 */
@Repository
public class SocialRepositorio {

    private final DatabaseClient db;

    /** Columnas de una publicación tal como las ve el usuario :yo (feed, detalle y lista "Quiero probar"). */
    // Los espacios al inicio y al final evitan que se pegue con "select" y "from" al concatenar.
    private static final String COLUMNAS = " " + """
            f.id, f.usuario_id, f.username, f.descripcion, f.creado_en, f.editado_en,
            f.solicitud_id, f.filtro_id, f.filtro_nombre, f.parametros::text as parametros,
            f.ruta_resultado, f.ancho, f.alto, f.total_likes, f.total_comentarios,
            exists (select 1 from likes l where l.publicacion_id = f.id and l.usuario_id = :yo) as yo_di_like,
            (f.usuario_id = :yo) as es_mia,
            coalesce((select json_object_agg(t.tipo, t.n)::text
                        from (select r.tipo, count(*) as n from reacciones r
                               where r.publicacion_id = f.id group by r.tipo) t), '{}') as reacciones,
            (select r.tipo from reacciones r where r.publicacion_id = f.id and r.usuario_id = :yo) as mi_reaccion""" + " ";

    public SocialRepositorio(DatabaseClient db) {
        this.db = db;
    }

    // ---------------------------------------------------------------- publicaciones

    /** Estado de una solicitud y su dueño, para validar antes de publicarla. */
    public Mono<Map<String, Object>> solicitud(UUID solicitudId) {
        return db.sql("""
                select s.usuario_id, s.estado,
                       exists (select 1 from publicaciones p where p.solicitud_id = s.id) as publicada
                  from solicitudes_procesamiento s
                 where s.id = :id""")
                .bind("id", solicitudId)
                .fetch().one();
    }

    public Mono<UUID> crearPublicacion(UUID usuarioId, UUID solicitudId, String descripcion) {
        DatabaseClient.GenericExecuteSpec sql = db.sql("""
                insert into publicaciones (usuario_id, solicitud_id, descripcion)
                values (:usuario, :solicitud, :descripcion)
                returning id""")
                .bind("usuario", usuarioId)
                .bind("solicitud", solicitudId);
        sql = descripcion == null ? sql.bindNull("descripcion", String.class) : sql.bind("descripcion", descripcion);
        return sql.map(fila -> fila.get("id", UUID.class)).one();
    }

    /**
     * Feed ordenado del más nuevo al más viejo, paginado por fecha ("antes de").
     * Si autor != null, solo las publicaciones de ese usuario (perfil).
     * yo_di_like y es_mia se calculan para el usuario que consulta.
     */
    public Flux<Map<String, Object>> feed(UUID yo, UUID autor, OffsetDateTime antes, int limite) {
        StringBuilder sql = new StringBuilder("""
                select """ + COLUMNAS + """
                  from feed f
                 where true""");
        if (autor != null) sql.append(" and f.usuario_id = :autor");
        if (antes != null) sql.append(" and f.creado_en < :antes");
        sql.append(" order by f.creado_en desc limit :limite");

        DatabaseClient.GenericExecuteSpec q = db.sql(sql.toString()).bind("yo", yo).bind("limite", limite);
        if (autor != null) q = q.bind("autor", autor);
        if (antes != null) q = q.bind("antes", antes);
        return q.fetch().all();
    }

    /** Una sola publicación (misma forma que un elemento del feed). */
    public Mono<Map<String, Object>> publicacion(UUID yo, UUID id) {
        return db.sql("""
                select """ + COLUMNAS + """
                  from feed f
                 where f.id = :id""")
                .bind("yo", yo).bind("id", id)
                .fetch().one();
    }

    /** Dueño de una publicación (vacío si no existe). */
    public Mono<UUID> autorPublicacion(UUID id) {
        return db.sql("select usuario_id from publicaciones where id = :id")
                .bind("id", id)
                .map(fila -> fila.get("usuario_id", UUID.class))
                .one();
    }

    /** Solo el autor puede editar: devuelve cuántas filas cambió (0 = no es suya o no existe). */
    public Mono<Long> editarPublicacion(UUID usuarioId, UUID id, String descripcion) {
        DatabaseClient.GenericExecuteSpec sql = db.sql("""
                update publicaciones set descripcion = :descripcion, editado_en = now()
                 where id = :id and usuario_id = :usuario""")
                .bind("id", id).bind("usuario", usuarioId);
        sql = descripcion == null ? sql.bindNull("descripcion", String.class) : sql.bind("descripcion", descripcion);
        return sql.fetch().rowsUpdated();
    }

    /** Solo el autor puede borrar. Likes y comentarios se borran en cascada (ON DELETE CASCADE). */
    public Mono<Long> borrarPublicacion(UUID usuarioId, UUID id) {
        return db.sql("delete from publicaciones where id = :id and usuario_id = :usuario")
                .bind("id", id).bind("usuario", usuarioId)
                .fetch().rowsUpdated();
    }

    // ---------------------------------------------------------------- likes

    /** Idempotente: dar like dos veces no duplica (clave primaria compuesta + ON CONFLICT). */
    public Mono<Void> darLike(UUID usuarioId, UUID publicacionId) {
        return db.sql("""
                insert into likes (publicacion_id, usuario_id) values (:pub, :usuario)
                on conflict (publicacion_id, usuario_id) do nothing""")
                .bind("pub", publicacionId).bind("usuario", usuarioId)
                .then();
    }

    public Mono<Void> quitarLike(UUID usuarioId, UUID publicacionId) {
        return db.sql("delete from likes where publicacion_id = :pub and usuario_id = :usuario")
                .bind("pub", publicacionId).bind("usuario", usuarioId)
                .then();
    }

    public Mono<Long> totalLikes(UUID publicacionId) {
        return db.sql("select count(*) as n from likes where publicacion_id = :pub")
                .bind("pub", publicacionId)
                .map(fila -> fila.get("n", Long.class))
                .one();
    }

    // ---------------------------------------------------------------- reacciones con contexto

    /** Pone o cambia la reacción del usuario (una por publicación: ON CONFLICT actualiza el tipo). */
    public Mono<Void> reaccionar(UUID usuarioId, UUID publicacionId, String tipo) {
        return db.sql("""
                insert into reacciones (publicacion_id, usuario_id, tipo) values (:pub, :usuario, :tipo)
                on conflict (publicacion_id, usuario_id) do update set tipo = excluded.tipo, creado_en = now()""")
                .bind("pub", publicacionId).bind("usuario", usuarioId).bind("tipo", tipo)
                .then();
    }

    /** Reacción actual del usuario en la publicación (vacío si no tiene). */
    public Mono<String> miReaccion(UUID usuarioId, UUID publicacionId) {
        return db.sql("select tipo from reacciones where publicacion_id = :pub and usuario_id = :usuario")
                .bind("pub", publicacionId).bind("usuario", usuarioId)
                .map(fila -> fila.get("tipo", String.class))
                .one();
    }

    public Mono<Void> quitarReaccion(UUID usuarioId, UUID publicacionId) {
        return db.sql("delete from reacciones where publicacion_id = :pub and usuario_id = :usuario")
                .bind("pub", publicacionId).bind("usuario", usuarioId)
                .then();
    }

    /** Publicaciones a las que el usuario reaccionó con 'tipo' (su lista "Quiero probar"). */
    public Flux<Map<String, Object>> misReacciones(UUID yo, String tipo, int limite) {
        return db.sql("select " + COLUMNAS + """

                  from feed f
                  join reacciones mr on mr.publicacion_id = f.id and mr.usuario_id = :yo and mr.tipo = :tipo
                 order by mr.creado_en desc
                 limit :limite""")
                .bind("yo", yo).bind("tipo", tipo).bind("limite", limite)
                .fetch().all();
    }

    // ---------------------------------------------------------------- comentarios

    public Flux<Map<String, Object>> comentarios(UUID yo, UUID publicacionId, int limite) {
        return db.sql("""
                select c.id, c.publicacion_id, c.usuario_id, pf.username, c.contenido, c.creado_en,
                       (c.usuario_id = :yo) as es_mio
                  from comentarios c
                  join perfiles pf on pf.id = c.usuario_id
                 where c.publicacion_id = :pub
                 order by c.creado_en asc
                 limit :limite""")
                .bind("yo", yo).bind("pub", publicacionId).bind("limite", limite)
                .fetch().all();
    }

    public Mono<Map<String, Object>> comentar(UUID usuarioId, UUID publicacionId, String contenido) {
        return db.sql("""
                with nuevo as (
                    insert into comentarios (publicacion_id, usuario_id, contenido)
                    values (:pub, :usuario, :contenido)
                    returning id, publicacion_id, usuario_id, contenido, creado_en)
                select n.*, pf.username, true as es_mio
                  from nuevo n join perfiles pf on pf.id = n.usuario_id""")
                .bind("pub", publicacionId).bind("usuario", usuarioId).bind("contenido", contenido)
                .fetch().one();
    }

    /**
     * Borra un comentario si quien lo pide es su autor O el dueño de la publicación
     * (el dueño puede moderar su propia publicación). 0 filas = sin permiso o no existe.
     */
    public Mono<Long> borrarComentario(UUID usuarioId, UUID comentarioId) {
        return db.sql("""
                delete from comentarios c
                 using publicaciones p
                 where c.id = :id and p.id = c.publicacion_id
                   and (c.usuario_id = :usuario or p.usuario_id = :usuario)""")
                .bind("id", comentarioId).bind("usuario", usuarioId)
                .fetch().rowsUpdated();
    }

    public Mono<Boolean> existeComentario(UUID comentarioId) {
        return db.sql("select count(*) as n from comentarios where id = :id")
                .bind("id", comentarioId)
                .map(fila -> fila.get("n", Long.class) > 0)
                .one();
    }
}
