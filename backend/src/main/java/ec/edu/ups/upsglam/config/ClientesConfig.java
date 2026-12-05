package ec.edu.ups.upsglam.config;

import java.time.Duration;

import io.netty.channel.ChannelOption;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.http.client.reactive.ReactorClientHttpConnector;
import org.springframework.web.reactive.function.client.WebClient;
import reactor.netty.http.client.HttpClient;
import reactor.netty.resources.ConnectionProvider;

/**
 * Clientes HTTP NO bloqueantes (WebClient sobre Reactor Netty).
 * Se construyen a partir del WebClient.Builder de Spring Boot para heredar la configuración
 * de JSON (snake_case) y el tamaño máximo en memoria (spring.codec.max-in-memory-size).
 */
@Configuration
public class ClientesConfig {

    /** Cliente del servicio GPU: http://gpu-service:5000 dentro de la red de Docker Compose. */
    @Bean
    public WebClient webClientGpu(WebClient.Builder builder, UpsglamProps props) {
        // Conexiones reutilizables (keep-alive) hacia gunicorn. Si el backend reutiliza una conexión
        // que gunicorn ya cerró por estar ociosa, la solicitud falla ("connection observed an error").
        // Se observó en la prueba de carga: 1 de 126 solicitudes. Regla: el backend descarta sus
        // conexiones ociosas ANTES que el servidor (20 s aquí < 65 s de --keep-alive en gunicorn).
        ConnectionProvider pool = ConnectionProvider.builder("servicio-gpu")
                .maxConnections(50)
                .maxIdleTime(Duration.ofSeconds(20))
                .maxLifeTime(Duration.ofMinutes(5))
                .evictInBackground(Duration.ofSeconds(10))
                .build();
        HttpClient http = HttpClient.create(pool)
                .option(ChannelOption.CONNECT_TIMEOUT_MILLIS, 5_000)
                .responseTimeout(Duration.ofSeconds(props.gpuTimeoutSegundos()));
        return builder.clone()
                .baseUrl(props.gpuUrl())
                .clientConnector(new ReactorClientHttpConnector(http))
                .build();
    }

    /**
     * Cliente de Supabase Storage con la clave SECRETA (solo vive en el servidor, nunca en la app).
     * Claves nuevas (sb_secret_...): van en la cabecera 'apikey'.
     * Clave legada service_role (JWT, empieza con 'eyJ'): además va como 'Authorization: Bearer'.
     */
    @Bean
    public WebClient webClientStorage(WebClient.Builder builder, UpsglamProps props) {
        String clave = props.supabaseSecretKey();
        // Conexiones a Supabase (internet): si el WiFi de la laptop cambia o se corta, una conexión
        // guardada en el pool puede quedar "muerta" y la subida esperaría para siempre. Por eso:
        //  * las conexiones ociosas se descartan a los 20 s y ninguna vive más de 5 min;
        //  * cada respuesta tiene un límite de 60 s (si no llega, falla con error claro, no se cuelga).
        ConnectionProvider pool = ConnectionProvider.builder("supabase-storage")
                .maxConnections(50)
                .maxIdleTime(Duration.ofSeconds(20))
                .maxLifeTime(Duration.ofMinutes(5))
                .evictInBackground(Duration.ofSeconds(30))
                .build();
        HttpClient http = HttpClient.create(pool)
                .option(ChannelOption.CONNECT_TIMEOUT_MILLIS, 10_000)
                .responseTimeout(Duration.ofSeconds(60));
        WebClient.Builder b = builder.clone()
                .baseUrl(props.supabaseUrl() + "/storage/v1")
                .clientConnector(new ReactorClientHttpConnector(http))
                .defaultHeader("apikey", clave);
        if (clave != null && clave.startsWith("eyJ")) {
            b = b.defaultHeader("Authorization", "Bearer " + clave);
        }
        return b.build();
    }
}
