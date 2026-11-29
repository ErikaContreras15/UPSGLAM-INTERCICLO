package ec.edu.ups.upsglam;

import org.springframework.boot.SpringApplication;
import org.springframework.boot.autoconfigure.SpringBootApplication;
import org.springframework.boot.context.properties.ConfigurationPropertiesScan;

/**
 * UPSGlam · backend integrador reactivo.
 * Coordina la app móvil, Supabase (Auth, PostgreSQL, Storage) y el servicio GPU (PyCUDA).
 */
@SpringBootApplication
@ConfigurationPropertiesScan
public class UpsglamApplication {
    public static void main(String[] args) {
        SpringApplication.run(UpsglamApplication.class, args);
    }
}
