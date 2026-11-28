-- =====================================================================================
-- UPSGlam /Permisos (RLS) y tiempo real
--
--   * El BACKEND WebFlux se conecta con el usuario de la base de datos (R2DBC) y hace TODAS
--     las escrituras. Antes de cada cambio valida el JWT de Supabase y comprueba que el
--     usuario sea el dueño 
--   * Permisos de lectura al rol 'authenticated'.
--   * RLS (Row Level Security) 
-- =====================================================================================


-- RLS activado en todas las tablas (el proyecto también lo activa por defecto)
alter table public.perfiles                  enable row level security;
alter table public.filtros                   enable row level security;
alter table public.solicitudes_procesamiento enable row level security;
alter table public.metricas_gpu              enable row level security;
alter table public.publicaciones             enable row level security;
alter table public.likes                     enable row level security;
alter table public.comentarios               enable row level security;

-- ---------- Lectura para usuarios autenticados (contenido social compartido) ----------
grant usage on schema public to authenticated;
grant select on public.perfiles, public.filtros, public.publicaciones,
                public.likes, public.comentarios, public.feed to authenticated;

create policy "perfiles visibles"      on public.perfiles      for select to authenticated using (true);
create policy "filtros visibles"       on public.filtros       for select to authenticated using (true);
create policy "publicaciones visibles" on public.publicaciones for select to authenticated using (true);
create policy "likes visibles"         on public.likes         for select to authenticated using (true);
create policy "comentarios visibles"   on public.comentarios   for select to authenticated using (true);

-- ---------- Historial y métricas: cada usuario ve SOLO lo suyo ----------
grant select on public.solicitudes_procesamiento, public.metricas_gpu to authenticated;

create policy "historial propio" on public.solicitudes_procesamiento
    for select to authenticated
    using (usuario_id = (select auth.uid()));

create policy "metricas propias" on public.metricas_gpu
    for select to authenticated
    using (exists (select 1 from public.solicitudes_procesamiento s
                   where s.id = metricas_gpu.solicitud_id
                     and s.usuario_id = (select auth.uid())));

-- El feed necesita leer la solicitud de una publicación ajena (filtro, ruta del resultado).
-- Solo se expone si la solicitud está PUBLICADA; las no publicadas siguen siendo privadas.
create policy "solicitudes publicadas visibles" on public.solicitudes_procesamiento
    for select to authenticated
    using (exists (select 1 from public.publicaciones p where p.solicitud_id = solicitudes_procesamiento.id));

-- Sin políticas de insert/update/delete para 'authenticated' ni 'anon':
-- desde la app NO se puede escribir directamente; todo pasa por el backend.

-- ---------- Tiempo real: likes y comentarios ----------
-- La app se suscribe a estos cambios; 'replica identity full' hace que al borrar un like
-- o un comentario el evento incluya la fila completa (para saber de qué publicación era).
alter table public.likes       replica identity full;
alter table public.comentarios replica identity full;
alter publication supabase_realtime add table public.likes, public.comentarios;
