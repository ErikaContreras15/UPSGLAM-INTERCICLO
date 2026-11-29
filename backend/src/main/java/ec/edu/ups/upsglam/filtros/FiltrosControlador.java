package ec.edu.ups.upsglam.filtros;

import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

import com.fasterxml.jackson.databind.ObjectMapper;
import org.springframework.r2dbc.core.DatabaseClient;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RestController;
import reactor.core.publisher.Mono;

/** GET /api/filtros — catálogo de los 6 filtros desde PostgreSQL (público: la app lo muestra). */
@RestController
public class FiltrosControlador {

    private final DatabaseClient db;
    private final ObjectMapper json;

    public FiltrosControlador(DatabaseClient db, ObjectMapper json) {
        this.db = db;
        this.json = json;
    }

    @GetMapping("/api/filtros")
    public Mono<List<Map<String, Object>>> filtros() {
        return db.sql("""
                select id, nombre, origen, tipo, kernel, parametros::text as parametros, descripcion
                  from filtros where activo order by origen desc, id""")
                .fetch().all()
                .map(fila -> {
                    Map<String, Object> f = new LinkedHashMap<>(fila);
                    try {
                        f.put("parametros", json.readValue((String) fila.get("parametros"), Object.class));
                    } catch (Exception e) {
                        // se deja el texto tal cual
                    }
                    return f;
                })
                .collectList();
    }
}
