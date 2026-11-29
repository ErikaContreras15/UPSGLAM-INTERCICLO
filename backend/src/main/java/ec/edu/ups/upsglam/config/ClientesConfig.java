package ec.edu.ups.upsglam.config;

import java.time.Duration;

import io.netty.channel.ChannelOption;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.http.client.reactive.ReactorClientHttpConnector;
import org.springframework.web.reactive.function.client.WebClient;
import reactor.netty.http.client.HttpClient;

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
        HttpClient http = HttpClient.create()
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
        WebClient.Builder b = builder.clone()
                .baseUrl(props.supabaseUrl() + "/storage/v1")
                .defaultHeader("apikey", clave);
        if (clave != null && clave.startsWith("eyJ")) {
            b = b.defaultHeader("Authorization", "Bearer " + clave);
        }
        return b.build();
    }
}
