# UPSGlam — servicio de procesamiento GPU (Flask + PyCUDA)
#
# Imagen base: CUDA 13.2 'devel' (trae nvcc: PyCUDA lo usa para instalarse y para compilar
# los kernels al arrancar). Debe ser <= la versión de CUDA que soporta el driver del anfitrión
# (nvidia-smi: driver 595.99.02 -> CUDA 13.2).
# El DRIVER no va en la imagen: lo pone el anfitrión y lo expone el NVIDIA Container Toolkit
# (en Docker Compose, con deploy.resources.reservations.devices).
#
# Construir solo este servicio:  docker build -t upsglam-gpu ./gpu-service
FROM nvidia/cuda:13.2.0-devel-ubuntu24.04

ENV DEBIAN_FRONTEND=noninteractive \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    PATH=/opt/venv/bin:$PATH

RUN apt-get update && \
    apt-get install -y --no-install-recommends python3 python3-venv python3-dev build-essential curl && \
    rm -rf /var/lib/apt/lists/*

RUN python3 -m venv /opt/venv

WORKDIR /app
# Primero solo las dependencias: si cambia el código, esta capa se reutiliza
COPY requirements.txt .
RUN pip install -r requirements.txt

# Código, kernels, logo y página de prueba
COPY kernels/ kernels/
COPY assets/ assets/
COPY templates/ templates/
COPY filtros.py motor_gpu.py app.py ./
COPY pruebas/ pruebas/

EXPOSE 5000

# Comprobación de salud para Docker Compose (el backend espera a que la GPU esté lista)
HEALTHCHECK --interval=15s --timeout=5s --start-period=60s --retries=3 \
  CMD curl -fs http://localhost:5000/api/salud || exit 1

# Servidor de producción: sin depurador ni recarga automática.
# 1 worker = 1 proceso = 1 contexto CUDA; 8 hilos HTTP que esperan en la cola del hilo GPU.
# --keep-alive 65: las conexiones ociosas duran más que en el backend (20 s); así el backend nunca
# reutiliza una conexión que gunicorn ya cerró (por defecto gunicorn las cierra a los 2 s).
CMD ["gunicorn", "--workers", "1", "--threads", "8", "--timeout", "300", "--keep-alive", "65", "--bind", "0.0.0.0:5000", "app:app"]
