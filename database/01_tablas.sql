-- =====================================================================================
-- UPSGlam  Modelo relacional (Supabase PostgreSQL)
-- =====================================================================================

-- ---------- Perfiles: 1 a 1 con auth.users ----------
create table public.perfiles (
    id          uuid primary key references auth.users (id) on delete cascade,
    username    text not null unique
                check (username ~ '^[a-zA-Z0-9_.]{3,30}$'),
    nombre      text check (char_length(nombre) <= 60),
    bio         text check (char_length(bio) <= 200),
    avatar_ruta text,                                    -- ruta en Storage 
    creado_en   timestamptz not null default now()
);

-- ---------- Catálogo de filtros (los 6 del servicio GPU) ----------
create table public.filtros (
    id          text primary key,                        -- 'media', 'sobel', 'ups', ...
    nombre      text not null,
    origen      text not null check (origen in ('practicas', 'nuevo')),
    tipo        text not null,                           -- convolución, gradiente, transformación...
    kernel      text not null,                           -- convolucionGPU, sobelGPU, efectoUPS
    parametros  jsonb not null,                          -- valores permitidos y por defecto
    descripcion text not null,
    activo      boolean not null default true
);

-- ---------- Historial de procesamiento: una fila por solicitud a la GPU ----------

create table public.solicitudes_procesamiento (
    id              uuid primary key default gen_random_uuid(),
    usuario_id      uuid not null references public.perfiles (id) on delete cascade,
    filtro_id       text not null references public.filtros (id),
    parametros      jsonb not null default '{}'::jsonb,  -- {"k": 9} o {"intensidad": 0.6}
    estado          text not null default 'pendiente'
                    check (estado in ('pendiente', 'procesando', 'completado', 'rechazado', 'error')),
    ancho           integer check (ancho > 0),
    alto            integer check (alto > 0),
    ruta_original   text,                                -- Storage: originales/<usuario>/<id>.<ext>
    ruta_resultado  text,                                -- Storage: procesadas/<usuario>/<id>.png
    gpu_id          text,                                -- id que devuelve el servicio GPU (correlación con su registro)
    codigo_error    text,                                -- p. ej. cola_llena, parametro_invalido
    mensaje_error   text,
    creado_en       timestamptz not null default now(),
    finalizado_en   timestamptz,
    -- Un resultado solo existe si el procesamiento se completó
    constraint resultado_solo_si_completado
        check (estado = 'completado' or ruta_resultado is null)
);

-- ---------- Métricas GPU: 1 a 1 con la solicitud, SOLO si se completó ----------
create table public.metricas_gpu (
    solicitud_id        uuid primary key references public.solicitudes_procesamiento (id) on delete cascade,
    bloque_x            integer not null check (bloque_x > 0),
    bloque_y            integer not null check (bloque_y > 0),
    bloque_z            integer not null check (bloque_z > 0),
    grid_x              integer not null check (grid_x > 0),
    grid_y              integer not null check (grid_y > 0),
    grid_z              integer not null check (grid_z > 0),
    lanzamientos        integer not null check (lanzamientos > 0),
    hilos_totales       bigint  not null,
    tiempo_kernel_ms    double precision not null check (tiempo_kernel_ms >= 0),  -- eventos CUDA
    tiempo_gpu_ms       double precision not null,       -- h2d + kernel + d2h (eventos CUDA)
    tiempo_h2d_ms       double precision,
    tiempo_d2h_ms       double precision,
    tiempo_cola_ms      double precision,                -- espera en la cola del servicio GPU
    tiempo_servicio_ms  double precision,                -- total dentro del servicio GPU
    tiempo_backend_ms   double precision,                -- total medido por WebFlux (incluye Storage)
    unidad              text not null default 'ms',
    gpu                 text,                            -- nombre de la GPU que procesó
    creado_en           timestamptz not null default now(),
    -- hilos lanzados = bloque x grid x lanzamientos (con todas las dimensiones)
    constraint hilos_coherentes check (
        hilos_totales = bloque_x::bigint * bloque_y * bloque_z * grid_x * grid_y * grid_z * lanzamientos)
);

-- ---------- Publicaciones: siempre a partir de una imagen procesada ----------
create table public.publicaciones (
    id            uuid primary key default gen_random_uuid(),
    usuario_id    uuid not null references public.perfiles (id) on delete cascade,
    solicitud_id  uuid not null unique                   -- una imagen procesada se publica una vez
                  references public.solicitudes_procesamiento (id) on delete restrict,
    descripcion   text check (char_length(descripcion) <= 500),
    creado_en     timestamptz not null default now(),
    editado_en    timestamptz
);

-- ---------- Likes: un usuario da like una sola vez por publicación ----------
create table public.likes (
    publicacion_id uuid not null references public.publicaciones (id) on delete cascade,
    usuario_id     uuid not null references public.perfiles (id) on delete cascade,
    creado_en      timestamptz not null default now(),
    primary key (publicacion_id, usuario_id)
);

-- ---------- Comentarios ----------
create table public.comentarios (
    id             uuid primary key default gen_random_uuid(),
    publicacion_id uuid not null references public.publicaciones (id) on delete cascade,
    usuario_id     uuid not null references public.perfiles (id) on delete cascade,
    contenido      text not null check (char_length(trim(contenido)) between 1 and 500),
    creado_en      timestamptz not null default now()
);

-- ---------- Índices para las consultas más frecuentes ----------
create index idx_publicaciones_feed     on public.publicaciones (creado_en desc);
create index idx_publicaciones_usuario  on public.publicaciones (usuario_id, creado_en desc);
create index idx_comentarios_pub        on public.comentarios (publicacion_id, creado_en);
create index idx_solicitudes_usuario    on public.solicitudes_procesamiento (usuario_id, creado_en desc);
create index idx_likes_usuario          on public.likes (usuario_id);

-- ---------- Perfil automático al registrarse en Supabase Auth ----------
create or replace function public.crear_perfil_nuevo_usuario()
returns trigger
language plpgsql
security definer set search_path = public
as $$
declare
    base text;
begin
    base := coalesce(nullif(new.raw_user_meta_data ->> 'username', ''), split_part(new.email, '@', 1));
    base := left(regexp_replace(base, '[^a-zA-Z0-9_.]', '_', 'g'), 23);
    if char_length(base) < 3 then
        base := 'user_' || base;
    end if;
    if exists (select 1 from public.perfiles where username = base) then
        base := base || '_' || left(replace(new.id::text, '-', ''), 6);
    end if;
    insert into public.perfiles (id, username, nombre)
    values (new.id, base, nullif(new.raw_user_meta_data ->> 'nombre', ''));
    return new;
end;
$$;

create trigger al_crear_usuario
    after insert on auth.users
    for each row execute function public.crear_perfil_nuevo_usuario();

-- ---------- Vista del feed: publicación + autor + filtro + contadores ----------
-- security_invoker: la vista respeta los permisos (RLS) de quien consulta.
create view public.feed with (security_invoker = true) as
select p.id,
       p.usuario_id,
       pf.username,
       pf.avatar_ruta,
       p.descripcion,
       p.creado_en,
       p.editado_en,
       s.id            as solicitud_id,
       s.filtro_id,
       f.nombre        as filtro_nombre,
       s.parametros,
       s.ruta_resultado,
       s.ancho,
       s.alto,
       (select count(*) from public.likes l where l.publicacion_id = p.id)       as total_likes,
       (select count(*) from public.comentarios c where c.publicacion_id = p.id) as total_comentarios
from public.publicaciones p
join public.perfiles pf                   on pf.id = p.usuario_id
join public.solicitudes_procesamiento s   on s.id  = p.solicitud_id
join public.filtros f                     on f.id  = s.filtro_id;

-- ---------- Datos iniciales: los 6 filtros (mismo catálogo que gpu-service/filtros.py) ----------
insert into public.filtros (id, nombre, origen, tipo, kernel, parametros, descripcion) values
('media', 'Media', 'practicas', 'convolución', 'convolucionGPU',
 '{"k": {"valores": [3, 9, 21], "defecto": 9}}',
 'Promedio de la vecindad k x k (coeficientes 1/k²). Suaviza y reduce ruido. Bordes con ceros.'),
('nitidez', 'Nitidez', 'practicas', 'convolución', 'convolucionGPU',
 '{"k": {"valores": [3], "defecto": 3}}',
 'Máscara [0 -1 0; -1 5 -1; 0 -1 0]. Realza bordes y detalles. Bordes con ceros.'),
('laplaciano', 'Laplaciano', 'practicas', 'convolución', 'convolucionGPU',
 '{"k": {"valores": [3], "defecto": 3}}',
 'Máscara [0 1 0; 1 -4 1; 0 1 0]. Segunda derivada: deja los contornos. Bordes con ceros.'),
('gaussiano', 'Gaussiano', 'nuevo', 'convolución', 'convolucionGPU',
 '{"k": {"valores": [5], "defecto": 5}}',
 'Máscara binomial 5x5 = [1 4 6 4 1]ᵀ[1 4 6 4 1]/256. Suavizado con más peso al centro. Bordes con ceros.'),
('sobel', 'Sobel', 'nuevo', 'gradiente (dos convoluciones + magnitud)', 'sobelGPU',
 '{"k": {"valores": [3], "defecto": 3}}',
 'Gx y Gy de Sobel; salida sqrt(Gx²+Gy²). Resalta bordes en cualquier dirección. Bordes replicados.'),
('ups', 'Efecto UPS', 'nuevo', 'transformación de color + composición', 'efectoUPS',
 '{"intensidad": {"minimo": 0.0, "maximo": 1.0, "defecto": 0.6}}',
 'Duotono azul UPS (#123672) a amarillo UPS (#F7BF1A) según la luminancia, marco azul y logotipo UPS compuesto con su canal alfa.');
