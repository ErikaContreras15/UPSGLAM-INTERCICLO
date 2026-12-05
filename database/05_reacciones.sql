-- =====================================================================================
-- Reacciones con contexto (función novedosa)
--
-- Además del ❤️, cada usuario puede dejar UNA reacción con propósito
-- en cada publicación:
--   quiero_ir   📍 Quiero ir / probar   -> se guarda sola en su lista "Quiero probar"
--   me_inspira  ✨ Me inspira
--   donde_es    ❓ ¿Dónde es?
--   buen_vibe   😎 Buen vibe
-- Igual que los likes: el backend escribe y la app solo LEE en tiempo real.
-- =====================================================================================

create table if not exists public.reacciones (
    publicacion_id uuid not null references public.publicaciones (id) on delete cascade,
    usuario_id     uuid not null references public.perfiles (id) on delete cascade,
    tipo           text not null check (tipo in ('quiero_ir', 'me_inspira', 'donde_es', 'buen_vibe')),
    creado_en      timestamptz not null default now(),
    primary key (publicacion_id, usuario_id)          -- una reacción por usuario y publicación
);

-- La lista "Quiero probar" busca por usuario y tipo, de la más nueva a la más vieja
create index if not exists idx_reacciones_usuario on public.reacciones (usuario_id, tipo, creado_en desc);

-- ---------- Seguridad: los usuarios autenticados solo leen ----------
alter table public.reacciones enable row level security;
grant select on public.reacciones to authenticated;
drop policy if exists "reacciones visibles" on public.reacciones;
create policy "reacciones visibles" on public.reacciones for select to authenticated using (true);

-- ---------- Tiempo real ----------
alter table public.reacciones replica identity full;
do $$
begin
    if not exists (select 1 from pg_publication_tables
                    where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'reacciones') then
        alter publication supabase_realtime add table public.reacciones;
    end if;
end $$;

-- Comprobación: debe mostrar la tabla vacía con sus columnas
select * from public.reacciones limit 5;
