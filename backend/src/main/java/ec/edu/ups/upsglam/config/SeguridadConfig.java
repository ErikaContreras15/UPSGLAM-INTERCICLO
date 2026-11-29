package ec.edu.ups.upsglam.config;

import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.security.config.Customizer;
import org.springframework.security.config.annotation.web.reactive.EnableWebFluxSecurity;
import org.springframework.security.config.web.server.ServerHttpSecurity;
import org.springframework.security.web.server.SecurityWebFilterChain;

/**
 * Seguridad: la app inicia sesión con Supabase Auth y envía el token (JWT) en cada solicitud:
 *     Authorization: Bearer <access_token>
 * El backend verifica la FIRMA del token con las claves públicas del proyecto (JWKS) y la
 * audiencia 'authenticated' (ver application.yml). El id del usuario es el 'sub' del token.
 * Solo /api/salud, /api/filtros y /actuator/health son públicas; todo lo demás exige token.
 */
@Configuration
@EnableWebFluxSecurity
public class SeguridadConfig {

    @Bean
    public SecurityWebFilterChain cadenaSeguridad(ServerHttpSecurity http) {
        return http
                .csrf(ServerHttpSecurity.CsrfSpec::disable)            // API sin cookies: CSRF no aplica
                .httpBasic(ServerHttpSecurity.HttpBasicSpec::disable)
                .formLogin(ServerHttpSecurity.FormLoginSpec::disable)
                .authorizeExchange(reglas -> reglas
                        .pathMatchers("/api/salud", "/api/filtros", "/actuator/health").permitAll()
                        .anyExchange().authenticated())
                .oauth2ResourceServer(rs -> rs.jwt(Customizer.withDefaults()))
                .build();
    }
}
