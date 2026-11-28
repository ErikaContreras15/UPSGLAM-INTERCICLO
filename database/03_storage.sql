
-- =====================================================================================
-- UPSGlam Buckets de Supabase Storage y sus permisos
--
-- Dos buckets PRIVADOS:
--   originales/<usuario_id>/<solicitud_id>.<ext>   foto que sube el usuario
--   procesadas/<usuario_id>/<solicitud_id>.png     resultado de la GPU
-- Guía: "Configurar permisos coherentes con las publicaciones compartidas y los recursos
-- privados de cada usuario. Evitar que un usuario sobrescriba o elimine imágenes ajenas"
-- =====================================================================================

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types) values
    ('originales', 'originales', false, 20971520,                 -- 20 MB (mismo límite del servicio GPU)
     array['image/jpeg', 'image/png', 'image/webp', 'image/bmp']),
    ('procesadas', 'procesadas', false, 104857600,                -- 100 MB (PNG sin pérdida)
     array['image/png'])
on conflict (id) do nothing;

-- Lectura directa SOLO de la carpeta propia (la primera carpeta de la ruta es el id del usuario).
-- No hay políticas de insert/update/delete: las escrituras solo las hace el backend.
create policy "leer originales propias" on storage.objects
    for select to authenticated
    using (bucket_id = 'originales' and (storage.foldername(name))[1] = (select auth.uid())::text);

create policy "leer procesadas propias" on storage.objects
    for select to authenticated
    using (bucket_id = 'procesadas' and (storage.foldername(name))[1] = (select auth.uid())::text);
