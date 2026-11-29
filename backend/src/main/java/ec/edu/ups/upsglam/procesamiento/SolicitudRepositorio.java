package ec.edu.ups.upsglam.procesamiento;

import java.util.Map;
import java.util.UUID;

import io.r2dbc.postgresql.codec.Json;
import org.springframework.r2dbc.core.DatabaseClient;
import org.springframework.stereotype.Repository;
import reactor.core.publisher.Flux;
import reactor.core.publisher.Mono;

import ec.edu.ups.upsglam.gpu.RespuestaGpu;

/**
 * Acceso REACTIVO a PostgreSQL (R2DBC): cada consulta devuelve un Mono/Flux y no bloquea el hilo.
 * El backend se conecta como dueño de la base de datos, así que él mismo controla que cada
 * usuario solo modifique lo suyo (el usuario_id SIEMPRE sale del JWT, nunca del cliente).
 */
@Repository
public class SolicitudRepositorio {

    private final DatabaseClient db;

    public SolicitudRepositorio(DatabaseClient db) {
        this.db = db;
    }

    public Mono<Boolean> filtroActivo(String filtro) {
        return db.sql("select count(*) from filtros where id = :id and activo")
                .bind("id", filtro)
                .map(fila -> fila.get(0, Long.class))
                .one()
                .map(n -> n > 0);
    }

    /** Nueva solicitud en estado 'procesando'. */
    public Mono<Void> crear(UUID id, UUID usuarioId, String filtro, String parametrosJson, String rutaOriginal) {
        return db.sql("""
                insert into solicitudes_procesamiento (id, usuario_id, filtro_id, parametros, estado, ruta_original)
                values (:id, :usuario, :filtro, :parametros, 'procesando', :ruta)""")
                .bind("id", id)
                .bind("usuario", usuarioId)
                .bind("filtro", filtro)
                .bind("parametros", Json.of(parametrosJson))
                .bind("ruta", rutaOriginal)
                .then();
    }

    /** Solicitud completada: resultado en Storage y datos que devolvió la GPU. */
    public Mono<Void> completar(UUID id, RespuestaGpu r, String rutaResultado) {
        return db.sql("""
                update solicitudes_procesamiento
                   set estado = 'completado', ancho = :ancho, alto = :alto, gpu_id = :gpu_id,
                       ruta_resultado = :ruta, finalizado_en = now()
                 where id = :id""")
                .bind("ancho", r.ancho())
                .bind("alto", r.alto())
                .bind("gpu_id", r.id())
                .bind("ruta", rutaResultado)
                .bind("id", id)
                .then();
    }

    /** Solicitud fallida: se registra el error SIN presentarla como exitosa (sin métricas). */
    public Mono<Void> fallar(UUID id, String estado, String codigo, String mensaje) {
        String est = "rechazado".equals(estado) ? "rechazado" : "error";
        return db.sql("""
                update solicitudes_procesamiento
                   set estado = :estado, codigo_error = :codigo, mensaje_error = :mensaje, finalizado_en = now()
                 where id = :id""")
                .bind("estado", est)
                .bind("codigo", codigo == null ? "desconocido" : codigo)
                .bind("mensaje", mensaje == null ? "" : mensaje)
                .bind("id", id)
                .then();
    }

    /** Métricas GPU por solicitud (solo de procesamientos completados). */
    public Mono<Void> guardarMetricas(UUID id, RespuestaGpu r, double tiempoBackendMs) {
        RespuestaGpu.Metricas m = r.metricas();
        DatabaseClient.GenericExecuteSpec sql = db.sql("""
                insert into metricas_gpu (solicitud_id, bloque_x, bloque_y, bloque_z, grid_x, grid_y, grid_z,
                    lanzamientos, hilos_totales, tiempo_kernel_ms, tiempo_gpu_ms, tiempo_h2d_ms, tiempo_d2h_ms,
                    tiempo_cola_ms, tiempo_servicio_ms, tiempo_backend_ms, unidad, gpu)
                values (:id, :bx, :by, :bz, :gx, :gy, :gz, :lanz, :hilos, :kernel, :gpu_ms, :h2d, :d2h,
                    :cola, :servicio, :backend, 'ms', :gpu)""")
                .bind("id", id)
                .bind("bx", m.bloque().get(0)).bind("by", m.bloque().get(1)).bind("bz", m.bloque().get(2))
                .bind("gx", m.grid().get(0)).bind("gy", m.grid().get(1)).bind("gz", m.grid().get(2))
                .bind("lanz", m.lanzamientos())
                .bind("hilos", m.hilosTotales())
                .bind("kernel", m.tiempoKernelMs())
                .bind("gpu_ms", m.tiempoGpuMs())
                .bind("backend", tiempoBackendMs);
        sql = opcional(sql, "h2d", r.tiempo("h2d"));
        sql = opcional(sql, "d2h", r.tiempo("d2h"));
        sql = opcional(sql, "cola", r.tiempo("espera_cola"));
        sql = opcional(sql, "servicio", r.tiempo("servidor_total"));
        sql = r.gpu() == null ? sql.bindNull("gpu", String.class) : sql.bind("gpu", r.gpu());
        return sql.then();
    }

    /** Historial del usuario (solo sus solicitudes), con sus métricas si existen. */
    public Flux<Map<String, Object>> historial(UUID usuarioId, int limite) {
        return db.sql("""
                select s.id as solicitud_id, s.filtro_id, f.nombre as filtro_nombre, s.parametros::text as parametros,
                       s.estado, s.ancho, s.alto, s.ruta_original, s.ruta_resultado, s.codigo_error, s.mensaje_error,
                       s.creado_en, s.finalizado_en,
                       m.bloque_x, m.bloque_y, m.bloque_z, m.grid_x, m.grid_y, m.grid_z, m.lanzamientos,
                       m.hilos_totales, m.tiempo_kernel_ms, m.tiempo_gpu_ms, m.tiempo_backend_ms, m.gpu,
                       exists (select 1 from publicaciones p where p.solicitud_id = s.id) as publicada
                  from solicitudes_procesamiento s
                  join filtros f on f.id = s.filtro_id
                  left join metricas_gpu m on m.solicitud_id = s.id
                 where s.usuario_id = :usuario
                 order by s.creado_en desc
                 limit :limite""")
                .bind("usuario", usuarioId)
                .bind("limite", limite)
                .fetch()
                .all();
    }

    private static DatabaseClient.GenericExecuteSpec opcional(DatabaseClient.GenericExecuteSpec sql,
                                                               String nombre, double valor) {
        return Double.isNaN(valor) ? sql.bindNull(nombre, Double.class) : sql.bind(nombre, valor);
    }
}
