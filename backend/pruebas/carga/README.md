# Pruebas de carga, estrés y recuperación (k6)

Plan ejecutable de las pruebas automatizadas de UPSGlam. Herramienta: **k6** (paquete oficial de Grafana).

## Alcance medido

Cada usuario virtual (VU) usa **la misma API que la app móvil**, autenticado con un token de **Supabase Auth** (usuarios reales A y B):

1. `POST /api/procesar`. Pasa por el backend WebFlux, sube la original a Storage, la procesa en el servicio GPU (PyCUDA), sube el resultado a Storage y guarda el estado y las métricas en PostgreSQL.
2. `GET url_resultado`. Descarga la imagen final desde Supabase Storage con una URL firmada.

El **flujo completo** es la suma de 1 y 2: va desde el envío de la imagen hasta tener el resultado final. La respuesta de `/api/procesar` llega cuando el procesamiento ya terminó; no es una tarea "aceptada".

No incluye la interfaz de la app ni la red del celular. **El generador de carga (k6) corre en el mismo equipo que el servidor**, y eso se declara como limitación.

## Escenario representativo (fijo en todas las ejecuciones)

| Parámetro | Valor | Justificación |
|---|---|---|
| Imagen | `carga_800x600.jpg`, 800×600 JPEG, creada a partir de `PRUEBACASA.jpeg` | Una foto real de celular. Se reduce a 800×600 porque cada solicitud guarda la original y el resultado en el plan gratuito de Supabase (1 GB de almacenamiento). |
| Filtro | Efecto UPS, intensidad 0.6 | Es el efecto institucional obligatorio y combina transformación de color con composición. |
| Usuarios | A y B, alternados por VU | Hay solicitudes simultáneas de dos usuarios distintos. |

Los 6 filtros se verifican aparte, en las pruebas funcionales (`gpu-service/pruebas/probar_filtros.py`).

## Pruebas

| Prueba | Procedimiento | Comando |
|---|---|---|
| Calentamiento | 1 VU, 3 iteraciones. Se guarda **aparte** y no se mezcla con las mediciones. | `ejecutar_carga.sh calentamiento` |
| Carga | 3 niveles crecientes: **2, 5 y 10 VUs**, 45 s cada uno, con 20 s entre niveles. Se **repite** (r1 y r2) para comprobar la consistencia. | `ejecutar_carga.sh carga 1` y `ejecutar_carga.sh carga 2` |
| Estrés | Rampa 0 → 8 → 16 → 24 VUs. Termina al cumplirse **una** de las condiciones definidas antes de la prueba (ver abajo). | `ejecutar_carga.sh estres` |
| Recuperación | Empieza 20 s después del estrés (lo hace el mismo comando): **2 VUs durante 45 s**, igual que `nivel_1`, y se compara automáticamente con el `nivel_1` de la última prueba de carga. | (incluida en `estres`) |

**Condiciones de finalización del estrés:**
- **a)** se llega a **24 VUs**, el límite documentado del entorno por las cuotas del plan gratuito de Supabase;
- **b)** menos del **50 %** de flujos correctos; k6 detiene la prueba después de 30 s de evaluación.

No se busca provocar una caída.

## Cómo se cuenta

- **Tiempos** (mediana y p95 de `flujo_completo_ms`, `procesar_ms` y `descarga_ms`): se calculan **solo con procesamientos exitosos y verificados**.
- **Procesamientos por segundo:** completados divididos por la ventana medida (desde el inicio de la primera solicitud del escenario hasta el fin de la última).
- **Rechazos:** respuestas **503** (cola del servicio GPU llena).
- **Errores:** cualquier otro código HTTP, o un resultado que no pasa la verificación.
- **Incompletas:** solicitudes cortadas al terminar el escenario. Se informan y **nunca** se cuentan como completadas.
- **Métricas HTTP por separado:** `POST /api/procesar` y la descarga del resultado. Las consultas no se cuentan como imágenes procesadas.

## Verificaciones automáticas

- En cada iteración: estado `completado`, el mismo filtro, las dimensiones de la imagen enviada (800×600), una descarga 200 y que el archivo sea un PNG.
- **Contraste con un resultado previamente validado:** antes de la carga, `setup()` procesa el escenario sin carga, lo valida y guarda su huella SHA-256. Bajo carga, **cada** resultado debe ser idéntico byte por byte (el kernel es determinista).
- **Correspondencia solicitud–usuario–resultado:** `analizar_carga.py` consulta el historial de A y de B y comprueba que cada solicitud esté **solo** en el historial de su usuario y que el `tiempo_kernel_ms` guardado en la BD coincida con el que recibió k6.
- **Métricas GPU por solicitud:** cada muestra lleva la etiqueta `solicitud_id`. `<id>_muestras.csv` reúne, por solicitud, el flujo completo, el backend, el servicio GPU, la espera en cola, el tiempo GPU y el kernel (medidos con **eventos CUDA**).

## Entorno y monitoreo

- `<id>_entorno.txt`: fecha, CPU, RAM, GPU y driver, SO, versiones de Docker y k6, interfaz y red WiFi, latencia a Supabase y estado del servicio GPU antes y después.
- `<id>_monitor.csv`: cada 2 s registra la **cola del servicio GPU**, el uso y la memoria de la GPU y la **carga de la CPU** del equipo. Sirve para distinguir si el límite está en la GPU, en el equipo generador o fuera (Supabase o la red).

## Antes de ejecutar

1. Tener `docker compose` arriba (`healthy`) y el `.env` con `USUARIO_PRUEBA`/`CLAVE_PRUEBA` y `USUARIO_PRUEBA_2`/`CLAVE_PRUEBA_2`.
2. Usar una sola red WiFi y no hacer otras tareas pesadas en la laptop.
3. Revisar en **Supabase → Storage** el espacio usado.
