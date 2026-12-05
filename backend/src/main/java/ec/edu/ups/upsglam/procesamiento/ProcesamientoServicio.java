package ec.edu.ups.upsglam.procesamiento;

import java.util.ArrayList;
import java.util.Base64;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.UUID;

import com.fasterxml.jackson.databind.ObjectMapper;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.http.MediaType;
import org.springframework.http.ResponseEntity;
import org.springframework.stereotype.Service;
import reactor.core.publisher.Mono;

import ec.edu.ups.upsglam.comun.ManejadorErrores;
import ec.edu.ups.upsglam.gpu.ClienteGpu;
import ec.edu.ups.upsglam.gpu.RespuestaGpu;
import ec.edu.ups.upsglam.storage.ClienteStorage;

/**
 * Flujo completo de un procesamiento (todo reactivo, sin bloquear hilos):
 *  1. valida filtro y formato real de la imagen
 *  2. crea la solicitud en PostgreSQL           (estado 'procesando')
 *  3. sube la original a Storage                 originales/<usuario>/<solicitud>.<ext>
 *  4. llama al servicio GPU por la red de Compose (http://gpu-service:5000)
 *  5a. completado: descarga el PNG, lo sube      procesadas/<usuario>/<solicitud>.png
 *      marca 'completado', guarda métricas GPU y devuelve URLs firmadas
 *  5b. rechazado / error: lo registra con su código, SIN métricas, y devuelve el error
 * Así se mantiene la correspondencia usuario -> solicitud -> original -> parámetros -> resultado.
 */
@Service
public class ProcesamientoServicio {

    private static final Logger log = LoggerFactory.getLogger(ProcesamientoServicio.class);

    private final SolicitudRepositorio repo;
    private final ClienteGpu gpu;
    private final ClienteStorage storage;
    private final ObjectMapper json;

    public ProcesamientoServicio(SolicitudRepositorio repo, ClienteGpu gpu, ClienteStorage storage, ObjectMapper json) {
        this.repo = repo;
        this.gpu = gpu;
        this.storage = storage;
        this.json = json;
    }

    public Mono<ResponseEntity<Map<String, Object>>> procesar(UUID usuarioId, byte[] imagen, String nombreArchivo,
                                                              String filtro, String k, String intensidad) {
        long t0 = System.nanoTime();

        // 1. Validaciones previas (formato REAL por los primeros bytes, no por la extensión)
        if (imagen.length == 0) {
            return Mono.just(ManejadorErrores.respuesta(400, "falta_imagen", "La imagen está vacía."));
        }
        Formato formato = Formato.detectar(imagen);
        if (formato == null) {
            return Mono.just(ManejadorErrores.respuesta(415, "formato_no_permitido",
                    "Formato no permitido. Use JPEG, PNG, WEBP o BMP."));
        }
        if (filtro == null || filtro.isBlank()) {
            return Mono.just(ManejadorErrores.respuesta(400, "parametro_invalido", "Falta el campo 'filtro'."));
        }
        String filtroId = filtro.trim().toLowerCase();

        UUID solicitudId = UUID.randomUUID();
        String rutaOriginal = usuarioId + "/" + solicitudId + "." + formato.extension;
        String rutaResultado = usuarioId + "/" + solicitudId + ".png";
        String parametrosJson = parametrosJson(k, intensidad);

        return repo.filtroActivo(filtroId).flatMap(existe -> {
            if (!existe) {
                return Mono.just(ManejadorErrores.respuesta(400, "parametro_invalido",
                        "Filtro desconocido: '" + filtroId + "'."));
            }
            // 2-3. Solicitud registrada y original en Storage
            return repo.crear(solicitudId, usuarioId, filtroId, parametrosJson, rutaOriginal)
                    .then(storage.subir(ClienteStorage.ORIGINALES, rutaOriginal, imagen, formato.tipo))
                    // 4. Servicio GPU
                    .then(gpu.procesar(imagen, nombreArchivo, formato.tipo, filtroId, k, intensidad,
                            solicitudId, usuarioId))
                    .flatMap(res -> res.cuerpo().completado() && res.estadoHttp() == 200
                            ? completado(solicitudId, rutaOriginal, rutaResultado, res.cuerpo(), t0)
                            : fallido(solicitudId, res))
                    // Cualquier otro fallo (Storage, base de datos): se registra como error
                    .onErrorResume(e -> {
                        log.error("Solicitud {} falló", solicitudId, e);
                        return repo.fallar(solicitudId, "error", "error_interno", e.getMessage())
                                .onErrorResume(e2 -> Mono.empty())
                                .thenReturn(conSolicitud(ManejadorErrores.respuesta(502, "error_interno",
                                        "No se pudo completar el procesamiento: " + e.getClass().getSimpleName()),
                                        solicitudId));
                    });
        });
    }

    /** Tamaño máximo de una vista previa: la app envía la foto reducida (miniatura ~320 px, previa ~1080 px). */
    static final int MAX_BYTES_VISTA_PREVIA = 6 * 1024 * 1024;

    /**
     * VISTA PREVIA (pantalla de cámara tipo Instagram): la imagen reducida pasa por el MISMO
     * servicio GPU y el MISMO kernel, pero NO se guarda nada (ni solicitud, ni Storage, ni métricas
     * en la base). Devuelve el PNG en base64 junto con las métricas CUDA, para que la app muestre
     * las miniaturas de los 6 filtros. Lo que el usuario decide guardar pasa luego por procesar().
     */
    public Mono<ResponseEntity<Map<String, Object>>> vistaPrevia(UUID usuarioId, byte[] imagen, String nombreArchivo,
                                                                 String filtro, String k, String intensidad) {
        long t0 = System.nanoTime();
        if (imagen.length == 0) {
            return Mono.just(ManejadorErrores.respuesta(400, "falta_imagen", "La imagen está vacía."));
        }
        if (imagen.length > MAX_BYTES_VISTA_PREVIA) {
            return Mono.just(ManejadorErrores.respuesta(413, "archivo_muy_grande",
                    "La vista previa admite hasta 6 MB; la app debe enviar la foto reducida."));
        }
        Formato formato = Formato.detectar(imagen);
        if (formato == null) {
            return Mono.just(ManejadorErrores.respuesta(415, "formato_no_permitido",
                    "Formato no permitido. Use JPEG, PNG, WEBP o BMP."));
        }
        if (filtro == null || filtro.isBlank()) {
            return Mono.just(ManejadorErrores.respuesta(400, "parametro_invalido", "Falta el campo 'filtro'."));
        }
        String filtroId = filtro.trim().toLowerCase();
        UUID idVista = UUID.randomUUID();      // solo para el registro (log) del servicio GPU

        return repo.filtroActivo(filtroId).flatMap(existe -> {
            if (!existe) {
                return Mono.just(ManejadorErrores.respuesta(400, "parametro_invalido",
                        "Filtro desconocido: '" + filtroId + "'."));
            }
            return gpu.procesar(imagen, nombreArchivo, formato.tipo, filtroId, k, intensidad, idVista, usuarioId)
                    .flatMap(res -> {
                        RespuestaGpu r = res.cuerpo();
                        if (!(r.completado() && res.estadoHttp() == 200)) {
                            int http = res.estadoHttp() >= 400 ? res.estadoHttp() : 502;
                            return Mono.just(ManejadorErrores.respuesta(http, r.error(), r.mensaje()));
                        }
                        return gpu.descargar(r.archivos().get("png")).map(png -> {
                            Map<String, Object> tiempos = new LinkedHashMap<String, Object>();
                            if (r.tiempos() != null) tiempos.putAll(r.tiempos());
                            tiempos.put("backend_total", (System.nanoTime() - t0) / 1e6);
                            Map<String, Object> cuerpo = new LinkedHashMap<>();
                            cuerpo.put("vista_previa", true);
                            cuerpo.put("estado", "completado");
                            cuerpo.put("filtro", r.filtro());
                            cuerpo.put("parametros", r.parametros());
                            cuerpo.put("ancho", r.ancho());
                            cuerpo.put("alto", r.alto());
                            cuerpo.put("metricas", r.metricas());
                            cuerpo.put("unidad", "ms");
                            cuerpo.put("tiempos", tiempos);
                            cuerpo.put("imagen_png_base64", Base64.getEncoder().encodeToString(png));
                            return ResponseEntity.ok(cuerpo);
                        });
                    });
        });
    }

    /** 5a. Resultado a Storage, estado 'completado', métricas y URLs firmadas. */
    private Mono<ResponseEntity<Map<String, Object>>> completado(UUID solicitudId, String rutaOriginal,
                                                                 String rutaResultado, RespuestaGpu r, long t0) {
        return gpu.descargar(r.archivos().get("png"))
                .flatMap(png -> storage.subir(ClienteStorage.PROCESADAS, rutaResultado, png, MediaType.IMAGE_PNG))
                .then(repo.completar(solicitudId, r, rutaResultado))
                .then(Mono.defer(() -> repo.guardarMetricas(solicitudId, r, (System.nanoTime() - t0) / 1e6)))
                .then(Mono.zip(storage.firmar(ClienteStorage.ORIGINALES, rutaOriginal),
                        storage.firmar(ClienteStorage.PROCESADAS, rutaResultado)))
                .map(urls -> {
                    double backendMs = (System.nanoTime() - t0) / 1e6;
                    Map<String, Object> tiempos = new LinkedHashMap<String, Object>();
                    if (r.tiempos() != null) tiempos.putAll(r.tiempos());
                    tiempos.put("backend_total", backendMs);
                    Map<String, Object> cuerpo = new LinkedHashMap<>();
                    cuerpo.put("solicitud_id", solicitudId);
                    cuerpo.put("estado", "completado");
                    cuerpo.put("filtro", r.filtro());
                    cuerpo.put("parametros", r.parametros());
                    cuerpo.put("ancho", r.ancho());
                    cuerpo.put("alto", r.alto());
                    cuerpo.put("gpu", r.gpu());
                    cuerpo.put("gpu_id", r.id());
                    cuerpo.put("metricas", r.metricas());
                    cuerpo.put("unidad", "ms");
                    cuerpo.put("tiempos", tiempos);
                    cuerpo.put("url_original", urls.getT1());
                    cuerpo.put("url_resultado", urls.getT2());
                    log.info("completado {} {} {}x{} kernel {} ms backend {} ms", solicitudId, r.filtro(),
                            r.ancho(), r.alto(), r.metricas().tiempoKernelMs(), Math.round(backendMs));
                    return ResponseEntity.ok(cuerpo);
                });
    }

    /** 5b. El servicio GPU rechazó o falló: se registra el error y se devuelve tal cual. */
    private Mono<ResponseEntity<Map<String, Object>>> fallido(UUID solicitudId, ClienteGpu.ResultadoGpu res) {
        RespuestaGpu c = res.cuerpo();
        int http = res.estadoHttp() >= 400 ? res.estadoHttp() : 502;
        log.info("solicitud {} {} {} {}", solicitudId, c.estado(), c.error(), c.mensaje());
        return repo.fallar(solicitudId, c.estado(), c.error(), c.mensaje())
                .thenReturn(conSolicitud(ManejadorErrores.respuesta(http, c.error(), c.mensaje()), solicitudId));
    }

    /** Historial del usuario con URLs firmadas (2 llamadas a Storage en total, no una por imagen). */
    public Mono<List<Map<String, Object>>> historial(UUID usuarioId, int limite) {
        return repo.historial(usuarioId, limite).collectList().flatMap(filas -> {
            List<String> originales = new ArrayList<>();
            List<String> procesadas = new ArrayList<>();
            for (Map<String, Object> f : filas) {
                if (f.get("ruta_original") != null) originales.add((String) f.get("ruta_original"));
                if (f.get("ruta_resultado") != null) procesadas.add((String) f.get("ruta_resultado"));
            }
            return Mono.zip(storage.firmarVarias(ClienteStorage.ORIGINALES, originales),
                            storage.firmarVarias(ClienteStorage.PROCESADAS, procesadas))
                    .map(urls -> {
                        List<Map<String, Object>> salida = new ArrayList<>();
                        for (Map<String, Object> f : filas) {
                            Map<String, Object> item = new LinkedHashMap<>(f);
                            item.put("parametros", leerJson((String) f.get("parametros")));
                            item.put("url_original", urls.getT1().get((String) f.get("ruta_original")));
                            item.put("url_resultado", urls.getT2().get((String) f.get("ruta_resultado")));
                            item.remove("ruta_original");
                            item.remove("ruta_resultado");
                            salida.add(item);
                        }
                        return salida;
                    });
        });
    }

    // ---------- utilidades ----------
    private static ResponseEntity<Map<String, Object>> conSolicitud(ResponseEntity<Map<String, Object>> r, UUID id) {
        Map<String, Object> cuerpo = new LinkedHashMap<>();
        cuerpo.put("solicitud_id", id);
        cuerpo.putAll(r.getBody());
        cuerpo.put("metricas", null);              // métricas no disponibles: no se inventan
        return ResponseEntity.status(r.getStatusCode()).body(cuerpo);
    }

    private String parametrosJson(String k, String intensidad) {
        Map<String, Object> p = new LinkedHashMap<>();
        if (k != null) p.put("k", numero(k));
        if (intensidad != null) p.put("intensidad", numero(intensidad));
        try {
            return json.writeValueAsString(p);
        } catch (Exception e) {
            return "{}";
        }
    }

    private static Object numero(String texto) {
        try {
            return texto.contains(".") ? Double.parseDouble(texto) : Integer.parseInt(texto);
        } catch (NumberFormatException e) {
            return texto;                           // se guarda tal cual; el servicio GPU lo rechazará
        }
    }

    private Object leerJson(String texto) {
        try {
            return texto == null ? null : json.readValue(texto, Object.class);
        } catch (Exception e) {
            return texto;
        }
    }

    /** Formato real de la imagen por su firma de bytes ("magic numbers"). */
    enum Formato {
        JPEG("jpg", MediaType.IMAGE_JPEG), PNG("png", MediaType.IMAGE_PNG),
        WEBP("webp", MediaType.parseMediaType("image/webp")), BMP("bmp", MediaType.parseMediaType("image/bmp"));

        final String extension;
        final MediaType tipo;

        Formato(String extension, MediaType tipo) {
            this.extension = extension;
            this.tipo = tipo;
        }

        static Formato detectar(byte[] b) {
            if (b.length >= 3 && (b[0] & 0xFF) == 0xFF && (b[1] & 0xFF) == 0xD8 && (b[2] & 0xFF) == 0xFF) return JPEG;
            if (b.length >= 8 && (b[0] & 0xFF) == 0x89 && b[1] == 'P' && b[2] == 'N' && b[3] == 'G') return PNG;
            if (b.length >= 12 && b[0] == 'R' && b[1] == 'I' && b[2] == 'F' && b[3] == 'F'
                    && b[8] == 'W' && b[9] == 'E' && b[10] == 'B' && b[11] == 'P') return WEBP;
            if (b.length >= 2 && b[0] == 'B' && b[1] == 'M') return BMP;
            return null;
        }
    }
}
