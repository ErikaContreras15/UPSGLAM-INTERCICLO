package ec.edu.ups.upsglam.procesamiento;

import java.util.List;
import java.util.Map;
import java.util.UUID;

import org.springframework.core.io.buffer.DataBufferUtils;
import org.springframework.http.MediaType;
import org.springframework.http.ResponseEntity;
import org.springframework.http.codec.multipart.FilePart;
import org.springframework.http.codec.multipart.FormFieldPart;
import org.springframework.http.codec.multipart.Part;
import org.springframework.security.core.annotation.AuthenticationPrincipal;
import org.springframework.security.oauth2.jwt.Jwt;
import org.springframework.util.MultiValueMap;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;
import org.springframework.web.server.ServerWebExchange;
import reactor.core.publisher.Mono;

import ec.edu.ups.upsglam.comun.ManejadorErrores;

/**
 * Endpoints de procesamiento GPU (requieren el JWT de Supabase).
 *   POST /api/procesar   multipart: imagen, filtro, k | intensidad
 *   GET  /api/historial  solicitudes del usuario autenticado, con métricas y URLs firmadas
 * El id del usuario SIEMPRE sale del token ('sub'), nunca de un campo que envía la app.
 */
@RestController
public class ProcesamientoControlador {

    private final ProcesamientoServicio servicio;

    public ProcesamientoControlador(ProcesamientoServicio servicio) {
        this.servicio = servicio;
    }

    @PostMapping(path = "/api/procesar", consumes = MediaType.MULTIPART_FORM_DATA_VALUE)
    public Mono<ResponseEntity<Map<String, Object>>> procesar(@AuthenticationPrincipal Jwt jwt,
                                                              ServerWebExchange intercambio) {
        return leerYEnviar(jwt, intercambio, false);
    }

    /** Vista previa para la cámara: mismo kernel en la GPU, sin guardar nada (ver ProcesamientoServicio). */
    @PostMapping(path = "/api/vista-previa", consumes = MediaType.MULTIPART_FORM_DATA_VALUE)
    public Mono<ResponseEntity<Map<String, Object>>> vistaPrevia(@AuthenticationPrincipal Jwt jwt,
                                                                 ServerWebExchange intercambio) {
        return leerYEnviar(jwt, intercambio, true);
    }

    private Mono<ResponseEntity<Map<String, Object>>> leerYEnviar(Jwt jwt, ServerWebExchange intercambio,
                                                                 boolean soloVista) {
        UUID usuarioId = UUID.fromString(jwt.getSubject());
        return intercambio.getMultipartData().flatMap(partes -> {
            if (!(partes.getFirst("imagen") instanceof FilePart archivo)) {
                return Mono.just(ManejadorErrores.respuesta(400, "falta_imagen",
                        "Debe enviar un archivo en el campo 'imagen'."));
            }
            String filtro = texto(partes, "filtro");
            String k = texto(partes, "k");
            String intensidad = texto(partes, "intensidad");
            // Une los fragmentos del archivo en un solo arreglo de bytes (sin bloquear)
            return DataBufferUtils.join(archivo.content())
                    .map(buffer -> {
                        byte[] bytes = new byte[buffer.readableByteCount()];
                        buffer.read(bytes);
                        DataBufferUtils.release(buffer);
                        return bytes;
                    })
                    .flatMap(bytes -> soloVista
                            ? servicio.vistaPrevia(usuarioId, bytes, archivo.filename(), filtro, k, intensidad)
                            : servicio.procesar(usuarioId, bytes, archivo.filename(), filtro, k, intensidad));
        });
    }

    @GetMapping("/api/historial")
    public Mono<List<Map<String, Object>>> historial(@AuthenticationPrincipal Jwt jwt,
                                                     @RequestParam(defaultValue = "30") int limite) {
        int n = Math.max(1, Math.min(limite, 100));
        return servicio.historial(UUID.fromString(jwt.getSubject()), n);
    }

    /** Usuario autenticado según el token (para comprobar el inicio de sesión desde la app). */
    @GetMapping("/api/yo")
    public Map<String, Object> yo(@AuthenticationPrincipal Jwt jwt) {
        return Map.of("usuario_id", jwt.getSubject(),
                "email", String.valueOf(jwt.getClaims().getOrDefault("email", "")),
                "expira", String.valueOf(jwt.getExpiresAt()));
    }

    private static String texto(MultiValueMap<String, Part> partes, String nombre) {
        Part p = partes.getFirst(nombre);
        if (p instanceof FormFieldPart campo) {
            String v = campo.value().trim();
            return v.isEmpty() ? null : v;
        }
        return null;
    }
}
