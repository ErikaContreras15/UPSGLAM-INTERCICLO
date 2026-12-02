package ec.edu.ups.upsglam.comun;

import java.util.LinkedHashMap;
import java.util.Map;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.core.io.buffer.DataBufferLimitException;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.ExceptionHandler;
import org.springframework.web.bind.annotation.RestControllerAdvice;
import org.springframework.web.server.ServerWebInputException;

/** Convierte las excepciones en respuestas JSON claras: {estado, error, mensaje}. */
@RestControllerAdvice
public class ManejadorErrores {

    private static final Logger log = LoggerFactory.getLogger(ManejadorErrores.class);

    public static ResponseEntity<Map<String, Object>> respuesta(int estadoHttp, String codigo, String mensaje) {
        Map<String, Object> cuerpo = new LinkedHashMap<>();
        cuerpo.put("estado", estadoHttp >= 500 ? "error" : "rechazado");
        cuerpo.put("error", codigo);
        cuerpo.put("mensaje", mensaje);
        return ResponseEntity.status(estadoHttp).body(cuerpo);
    }

    @ExceptionHandler(ApiException.class)
    public ResponseEntity<Map<String, Object>> controlado(ApiException e) {
        return respuesta(e.estadoHttp(), e.codigo(), e.getMessage());
    }

    @ExceptionHandler(DataBufferLimitException.class)
    public ResponseEntity<Map<String, Object>> muyGrande(DataBufferLimitException e) {
        return respuesta(413, "archivo_muy_grande", "El archivo supera el límite de 20 MB.");
    }

    /** Id que no es UUID, fecha mal escrita, JSON roto o cuerpo faltante: es culpa de la entrada (400). */
    @ExceptionHandler(ServerWebInputException.class)
    public ResponseEntity<Map<String, Object>> entradaInvalida(ServerWebInputException e) {
        return respuesta(400, "entrada_invalida", "Petición inválida: " + e.getReason());
    }

    @ExceptionHandler(Exception.class)
    public ResponseEntity<Map<String, Object>> inesperado(Exception e) {
        log.error("Error inesperado", e);
        return respuesta(500, "error_interno", "Error interno del servidor: " + e.getClass().getSimpleName());
    }
}
