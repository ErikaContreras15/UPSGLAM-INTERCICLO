package ec.edu.ups.upsglam.gpu;

import java.util.UUID;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.http.MediaType;
import org.springframework.http.client.MultipartBodyBuilder;
import org.springframework.stereotype.Component;
import org.springframework.web.reactive.function.BodyInserters;
import org.springframework.web.reactive.function.client.WebClient;
import reactor.core.publisher.Mono;

/**
 * Comunicación con el servicio GPU (PyCUDA) por HTTP, sin bloquear hilos.
 * Mientras la GPU procesa, el hilo de WebFlux queda libre para atender otras solicitudes;
 * la respuesta llega después como un evento (Mono).
 */
@Component
public class ClienteGpu {

    private static final Logger log = LoggerFactory.getLogger(ClienteGpu.class);
    private final WebClient web;

    public ClienteGpu(@Qualifier("webClientGpu") WebClient web) {
        this.web = web;
    }

    /** Resultado: código HTTP del servicio GPU + su JSON (también en los errores). */
    public record ResultadoGpu(int estadoHttp, RespuestaGpu cuerpo) {
    }

    /**
     * Envía la imagen y los parámetros. 'solicitud_id' y 'usuario_id' viajan al servicio GPU
     * para que su registro (log) quede vinculado con la solicitud y el usuario.
     */
    public Mono<ResultadoGpu> procesar(byte[] imagen, String nombreArchivo, MediaType tipo, String filtro,
                                       String k, String intensidad, UUID solicitudId, UUID usuarioId) {
        MultipartBodyBuilder partes = new MultipartBodyBuilder();
        String nombre = (nombreArchivo == null || nombreArchivo.isBlank()) ? "imagen" : nombreArchivo;
        partes.part("imagen", imagen).filename(nombre).contentType(tipo);
        partes.part("filtro", filtro);
        if (k != null) {
            partes.part("k", k);
        }
        if (intensidad != null) {
            partes.part("intensidad", intensidad);
        }
        partes.part("solicitud_id", solicitudId.toString());
        partes.part("usuario_id", usuarioId.toString());

        return web.post().uri("/api/procesar")
                .contentType(MediaType.MULTIPART_FORM_DATA)
                .body(BodyInserters.fromMultipartData(partes.build()))
                .exchangeToMono(r -> r.bodyToMono(RespuestaGpu.class)
                        .defaultIfEmpty(errorLocal("respuesta_vacia", "El servicio GPU respondió sin contenido."))
                        .map(cuerpo -> new ResultadoGpu(r.statusCode().value(), cuerpo)))
                // Servicio GPU apagado, red caída o tiempo de espera agotado: error claro (503)
                .onErrorResume(e -> {
                    log.warn("Servicio GPU no disponible: {}", e.toString());
                    return Mono.just(new ResultadoGpu(503, errorLocal("gpu_service_no_disponible",
                            "No se pudo contactar al servicio GPU: " + e.getClass().getSimpleName())));
                });
    }

    /** Descarga el PNG procesado (ruta relativa que devolvió el servicio GPU). */
    public Mono<byte[]> descargar(String ruta) {
        return web.get().uri(ruta).retrieve().bodyToMono(byte[].class);
    }

    /** Estado del servicio GPU para /api/salud. */
    public Mono<Object> salud() {
        return web.get().uri("/api/salud")
                .exchangeToMono(r -> r.bodyToMono(Object.class))
                .onErrorResume(e -> Mono.just(java.util.Map.of("estado", "no_disponible", "error", e.toString())));
    }

    private static RespuestaGpu errorLocal(String codigo, String mensaje) {
        return new RespuestaGpu(null, null, null, "error", codigo, mensaje,
                null, null, null, null, null, null, null, null, null);
    }
}
