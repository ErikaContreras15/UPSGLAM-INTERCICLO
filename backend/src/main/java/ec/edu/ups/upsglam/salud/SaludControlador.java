package ec.edu.ups.upsglam.salud;

import java.util.LinkedHashMap;
import java.util.Map;

import org.springframework.r2dbc.core.DatabaseClient;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RestController;
import reactor.core.publisher.Mono;

import ec.edu.ups.upsglam.gpu.ClienteGpu;

/**
 * GET /api/salud — comprueba en paralelo la base de datos y el servicio GPU.
 * Sirve para verificar la integración en Docker Compose (backend -> gpu-service por nombre).
 */
@RestController
public class SaludControlador {

    private final DatabaseClient db;
    private final ClienteGpu gpu;

    public SaludControlador(DatabaseClient db, ClienteGpu gpu) {
        this.db = db;
        this.gpu = gpu;
    }

    @GetMapping("/api/salud")
    public Mono<Map<String, Object>> salud() {
        Mono<Object> baseDatos = db.sql("select count(*) from filtros where activo").map(f -> f.get(0, Long.class)).one()
                .<Object>map(n -> Map.of("estado", "ok", "filtros", n))
                .onErrorResume(e -> Mono.just(Map.of("estado", "error", "error", e.getMessage())));
        return Mono.zip(baseDatos, gpu.salud()).map(t -> {
            Map<String, Object> r = new LinkedHashMap<>();
            r.put("backend", "ok");
            r.put("base_datos", t.getT1());
            r.put("servicio_gpu", t.getT2());
            return r;
        });
    }
}
