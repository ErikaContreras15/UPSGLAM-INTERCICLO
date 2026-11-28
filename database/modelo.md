# UPSGlam · modelo relacional (Supabase PostgreSQL)

```mermaid
erDiagram
    AUTH_USERS ||--|| PERFILES : "1 a 1 (trigger al registrarse)"
    PERFILES ||--o{ SOLICITUDES_PROCESAMIENTO : "procesa"
    FILTROS ||--o{ SOLICITUDES_PROCESAMIENTO : "se aplica en"
    SOLICITUDES_PROCESAMIENTO ||--o| METRICAS_GPU : "solo si se completó"
    SOLICITUDES_PROCESAMIENTO ||--o| PUBLICACIONES : "se publica una vez"
    PERFILES ||--o{ PUBLICACIONES : "publica"
    PUBLICACIONES ||--o{ LIKES : "recibe"
    PERFILES ||--o{ LIKES : "da"
    PUBLICACIONES ||--o{ COMENTARIOS : "recibe"
    PERFILES ||--o{ COMENTARIOS : "escribe"

    AUTH_USERS { uuid id PK "Supabase Auth: correo y contraseña" }
    PERFILES { uuid id PK,FK  text username UK  text nombre  text bio  text avatar_ruta  timestamptz creado_en }
    FILTROS { text id PK  text nombre  text origen  text tipo  text kernel  jsonb parametros  text descripcion  boolean activo }
    SOLICITUDES_PROCESAMIENTO { uuid id PK  uuid usuario_id FK  text filtro_id FK  jsonb parametros  text estado  int ancho  int alto  text ruta_original  text ruta_resultado  text gpu_id  text codigo_error  timestamptz creado_en  timestamptz finalizado_en }
    METRICAS_GPU { uuid solicitud_id PK,FK  int bloque_xyz  int grid_xyz  int lanzamientos  bigint hilos_totales  float tiempo_kernel_ms  float tiempo_gpu_ms  float tiempo_backend_ms  text unidad  text gpu }
    PUBLICACIONES { uuid id PK  uuid usuario_id FK  uuid solicitud_id FK,UK  text descripcion  timestamptz creado_en  timestamptz editado_en }
    LIKES { uuid publicacion_id PK,FK  uuid usuario_id PK,FK  timestamptz creado_en }
    COMENTARIOS { uuid id PK  uuid publicacion_id FK  uuid usuario_id FK  text contenido  timestamptz creado_en }
```

## Restricciones de integridad

| Regla | Cómo se garantiza |
|---|---|
| Un perfil por usuario de Auth | `perfiles.id` = PK y FK a `auth.users`; trigger `al_crear_usuario` |
| Sin contraseñas en las tablas | La autenticación es de Supabase Auth |
| Un like por usuario y publicación | PK compuesta `(publicacion_id, usuario_id)` |
| Una imagen procesada se publica una sola vez | `publicaciones.solicitud_id` UNIQUE |
| Solo hay resultado si se completó | CHECK `resultado_solo_si_completado` |
| Métricas solo de solicitudes completadas, sin inventar | Fila opcional en `metricas_gpu` (0..1) |
| Hilos lanzados con todas las dimensiones | CHECK `hilos_totales = bloque_x·y·z × grid_x·y·z × lanzamientos` |
| Estados válidos | CHECK `estado in (pendiente, procesando, completado, rechazado, error)` |
| Borrar un usuario o una publicación limpia sus likes y comentarios | `on delete cascade` |
| No borrar una imagen procesada que está publicada | `on delete restrict` en `publicaciones.solicitud_id` |

## Permisos (RLS)

- La app (rol `authenticated`) solo **lee**: perfiles, filtros, publicaciones, likes, comentarios y el feed; su propio historial y sus métricas; y las solicitudes ajenas **solo si están publicadas**.
- La app **no puede escribir** en ninguna tabla: todas las escrituras pasan por el backend WebFlux, que valida el JWT y que el usuario sea el dueño.
- Storage: buckets privados `originales` y `procesadas`; rutas `<usuario_id>/<solicitud_id>`; el backend entrega URLs firmadas.
