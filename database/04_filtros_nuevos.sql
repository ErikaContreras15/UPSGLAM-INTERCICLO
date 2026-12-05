-- Filtros de UPSGlam.
--
--   3 de las prácticas (kernel convolucionGPU sin cambios): media, nitidez, laplaciano
--   3 nuevos con kernel propio: remolino, cartoon y ups (efecto institucional)
--

-- 1) Filtros de las prácticas (filas creadas en 01_tablas.sql)
update public.filtros
   set activo = true
 where id in ('media', 'nitidez', 'laplaciano');

-- 2) Filtros nuevos
insert into public.filtros (id, nombre, origen, tipo, kernel, parametros, descripcion) values
('remolino', 'Remolino', 'nuevo', 'transformación geométrica', 'remolinoGPU',
 '{"intensidad": {"minimo": 0.0, "maximo": 1.0, "defecto": 0.5}}',
 'Gira la imagen alrededor del centro: mucho en el centro y nada en el borde del círculo. Intensidad 1 = 1,5 vueltas. Muestreo bilineal.'),
('cartoon', 'Cartoon', 'nuevo', 'convolución (Sobel) + cuantización de color', 'cartoonGPU',
 '{"intensidad": {"minimo": 0.0, "maximo": 1.0, "defecto": 0.5}}',
 'Efecto caricatura: colores planos (5 niveles por canal) y líneas de tinta donde hay bordes (Sobel sobre la luminancia). Más intensidad = más líneas.')
on conflict (id) do update
   set nombre = excluded.nombre, origen = excluded.origen, tipo = excluded.tipo,
       kernel = excluded.kernel, parametros = excluded.parametros,
       descripcion = excluded.descripcion, activo = true;

-- 3) Efecto UPS (fila creada en 01_tablas.sql)
update public.filtros set activo = true where id = 'ups';

-- 4) Cualquier otro filtro sale del catálogo: se borra si nunca se usó; si alguna solicitud
--    del historial lo usó, solo se desactiva (borrarlo rompería la clave foránea filtro_id)
delete from public.filtros f
 where f.id not in ('media', 'nitidez', 'laplaciano', 'remolino', 'cartoon', 'ups')
   and not exists (select 1 from public.solicitudes_procesamiento s where s.filtro_id = f.id);
update public.filtros
   set activo = false
 where id not in ('media', 'nitidez', 'laplaciano', 'remolino', 'cartoon', 'ups');

-- 5) Comprobación: 6 filas activas (cartoon, laplaciano, media, nitidez, remolino, ups)
select id, nombre, origen, kernel, activo from public.filtros order by activo desc, origen desc, id;