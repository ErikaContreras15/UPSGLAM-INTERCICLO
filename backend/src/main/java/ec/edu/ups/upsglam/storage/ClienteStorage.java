package ec.edu.ups.upsglam.storage;

import java.time.Duration;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.core.ParameterizedTypeReference;
import org.springframework.http.MediaType;
import org.springframework.stereotype.Component;
import org.springframework.web.reactive.function.client.WebClient;
import org.springframework.web.reactive.function.client.WebClientResponseException;
import reactor.core.publisher.Mono;
import reactor.util.retry.Retry;

import ec.edu.ups.upsglam.config.UpsglamProps;

/**
 * Supabase Storage por su API REST (no bloqueante).
 * Buckets PRIVADOS: 'originales' y 'procesadas'; rutas <usuario_id>/<solicitud_id>.<ext>.
 * La app nunca recibe la clave secreta: solo URLs FIRMADAS que caducan (url-firmada-segundos).
 */
@Component
public class ClienteStorage {

    private static final Logger log = LoggerFactory.getLogger(ClienteStorage.class);

    public static final String ORIGINALES = "originales";
    public static final String PROCESADAS = "procesadas";

    private final WebClient web;
    private final UpsglamProps props;

    public ClienteStorage(@Qualifier("webClientStorage") WebClient web, UpsglamProps props) {
        this.web = web;
        this.props = props;
    }

    /**
     * Sube un archivo. Si la red falla (tiempo agotado o conexión cortada) se reintenta hasta 2 veces.
     * x-upsert=true para que un reintento no falle si el primer intento sí llegó; no se pisa nada
     * ajeno porque cada ruta lleva el id único de la solicitud (<usuario>/<solicitud>.<ext>).
     */
    public Mono<Void> subir(String bucket, String ruta, byte[] datos, MediaType tipo) {
        return web.post().uri("/object/" + bucket + "/" + ruta)
                .contentType(tipo)
                .header("x-upsert", "true")
                .bodyValue(datos)
                .retrieve()
                .toBodilessEntity()
                .then()
                .retryWhen(Retry.backoff(2, Duration.ofMillis(500))
                        .filter(e -> !(e instanceof WebClientResponseException))   // solo errores de red
                        .doBeforeRetry(r -> log.warn("Reintentando subida a Storage {}/{}: {}",
                                bucket, ruta, r.failure().toString())));
    }

    /** URL firmada de un archivo (válida por url-firmada-segundos). */
    public Mono<String> firmar(String bucket, String ruta) {
        return web.post().uri("/object/sign/" + bucket + "/" + ruta)
                .contentType(MediaType.APPLICATION_JSON)
                .bodyValue(Map.of("expiresIn", props.urlFirmadaSegundos()))
                .retrieve()
                .bodyToMono(new ParameterizedTypeReference<Map<String, Object>>() { })
                .map(r -> urlCompleta((String) r.get("signedURL")));
    }

    /** Varias URLs firmadas en UNA sola llamada (para el historial y el feed). ruta -> URL. */
    public Mono<Map<String, String>> firmarVarias(String bucket, List<String> rutas) {
        if (rutas.isEmpty()) {
            return Mono.just(Map.of());
        }
        return web.post().uri("/object/sign/" + bucket)
                .contentType(MediaType.APPLICATION_JSON)
                .bodyValue(Map.of("expiresIn", props.urlFirmadaSegundos(), "paths", rutas))
                .retrieve()
                .bodyToMono(new ParameterizedTypeReference<List<Map<String, Object>>>() { })
                .map(lista -> {
                    Map<String, String> urls = new HashMap<>();
                    for (Map<String, Object> item : lista) {
                        Object url = item.get("signedURL");
                        if (url != null) {
                            urls.put((String) item.get("path"), urlCompleta((String) url));
                        }
                    }
                    return urls;
                })
                // Si Storage falla (p. ej. 503 pasajero), el historial y el feed se muestran igual,
                // solo sin miniaturas: los datos y las métricas no dependen de las imágenes.
                .onErrorResume(e -> {
                    String detalle = e instanceof WebClientResponseException w
                            ? w.getStatusCode() + " " + w.getResponseBodyAsString()
                            : e.toString();
                    log.warn("No se pudieron firmar {} rutas del bucket '{}': {}", rutas.size(), bucket, detalle);
                    return Mono.just(Map.of());
                });
    }

    private String urlCompleta(String relativa) {
        return props.supabaseUrl() + "/storage/v1" + relativa;
    }
}
