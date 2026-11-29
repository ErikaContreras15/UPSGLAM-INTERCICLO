package ec.edu.ups.upsglam.config;

import org.springframework.boot.context.properties.ConfigurationProperties;

/** Propiedades 'upsglam.*' de application.yml (vienen de variables de entorno). */
@ConfigurationProperties(prefix = "upsglam")
public record UpsglamProps(
        String supabaseUrl,
        String supabaseSecretKey,
        String gpuUrl,
        int gpuTimeoutSegundos,
        int urlFirmadaSegundos) {
}
