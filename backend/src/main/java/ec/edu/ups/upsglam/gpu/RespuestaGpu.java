package ec.edu.ups.upsglam.gpu;

import java.util.List;
import java.util.Map;

/**
 * JSON que devuelve el servicio GPU (POST /api/procesar). Los nombres llegan en snake_case
 * (solicitud_id, hilos_totales...) y Jackson los asigna por la estrategia SNAKE_CASE.
 * En un error: estado = 'rechazado' | 'error', con 'error' y 'mensaje', y metricas = null.
 */
public record RespuestaGpu(
        String id,
        String solicitudId,
        String usuarioId,
        String estado,
        String error,
        String mensaje,
        String filtro,
        Map<String, Object> parametros,
        Integer ancho,
        Integer alto,
        Integer canales,
        String gpu,
        Metricas metricas,
        Map<String, Double> tiempos,
        Map<String, String> archivos) {

    /** Métricas CUDA de un procesamiento completado. */
    public record Metricas(
            List<Integer> bloque,
            List<Integer> grid,
            int lanzamientos,
            long hilosPorLanzamiento,
            long hilosTotales,
            long hilosSobrantesPorLanzamiento,
            double tiempoKernelMs,
            double tiempoGpuMs) {
    }

    public boolean completado() {
        return "completado".equals(estado) && metricas != null && archivos != null;
    }

    public double tiempo(String nombre) {
        return tiempos != null && tiempos.get(nombre) != null ? tiempos.get(nombre) : Double.NaN;
    }
}
