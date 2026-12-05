# UPSGlam · servicio de procesamiento GPU (PyCUDA)

Servicio REST en Python que aplica 6 filtros con kernels CUDA propios. Lo consume el backend
Spring WebFlux; la página `/` es solo para pruebas manuales.

## Filtros

| Filtro | Origen | Tipo | Kernel | Parámetros | Bordes |
|---|---|---|---|---|---|
| media | prácticas | convolución | convolucionGPU (P02, sin cambios) | k = 3, 9, 21 | ceros |
| nitidez | prácticas | convolución | convolucionGPU | k = 3 | ceros |
| laplaciano | prácticas | convolución | convolucionGPU | k = 3 | ceros |
| gaussiano | nuevo | convolución (máscara binomial 5×5) | convolucionGPU | k = 5 | ceros |
| sobel | nuevo | gradiente: dos máscaras + magnitud (no lineal) | sobelGPU | k = 3 | replicación |
| ups | nuevo | transformación de color + composición | efectoUPS | intensidad 0–1 (0,6) | no usa vecinos |

Efecto UPS: duotono azul UPS (#123672) → amarillo UPS (#F7BF1A) según la luminancia, mezclado
con el original según la intensidad; marco azul y logo UPS (RGBA, en la GPU desde el arranque)
escalado con muestreo bilineal y mezclado con su alfa en la esquina inferior derecha.

Distribución: un hilo por píxel, `block = (256,1,1)`, `grid = (ceil(N/256),1,1)`; convolución y
Sobel se lanzan una vez por canal (3), el efecto UPS una vez (cada hilo hace R, G y B).

## API

| Método | Ruta | Uso |
|---|---|---|
| GET | `/api/salud` | Estado de la GPU, cola y límites |
| GET | `/api/filtros` | Catálogo de filtros y parámetros |
| POST | `/api/procesar` | multipart: `imagen`, `filtro`, `k` o `intensidad`, opcional `solicitud_id`, `usuario_id` |
| GET | `/api/resultado/<id>/resultado.png` | Imagen procesada (también `resultado.f32`) |

Respuesta 200: `estado: "completado"`, `metricas` (bloque, grid, lanzamientos, hilos_totales,
tiempo_kernel_ms, tiempo_gpu_ms), `tiempos` (ms) y `archivos`. En errores previos al kernel:
`estado: "rechazado"` y `metricas: null`. Códigos: 400, 413, 415, 503 (cola_llena,
gpu_no_disponible), 507, 500.

## Probar

```bash
# En el anfitrión (venv con PyCUDA)
source ~/venvs/cuda/bin/activate
cd gpu-service
mkdir -p resultados
python3 pruebas/probar_filtros.py | tee resultados/pruebas_filtros.txt
gunicorn --workers 1 --threads 8 --timeout 300 --bind 0.0.0.0:5000 app:app

# En Docker
docker build -t upsglam-gpu ./gpu-service
docker run --rm --gpus all -p 5000:5000 upsglam-gpu
docker run --rm --gpus all upsglam-gpu python3 pruebas/probar_filtros.py
```

Variables: `HILOS_BLOQUE` (256), `COLA_MAX` (4), `MAX_MB` (20), `MAX_LADO` (6000), `TTL_S` (900).
