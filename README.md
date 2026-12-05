# UPSGlam: red social de fotografías con filtros procesados en GPU

[![CUDA](https://img.shields.io/badge/GPU-NVIDIA%20CUDA%2013.2%20%7C%20PyCUDA-76B900.svg?logo=nvidia)](https://developer.nvidia.com/cuda-zone)
[![Flask](https://img.shields.io/badge/Servicio%20GPU-Flask%20%7C%20Gunicorn-000000.svg?logo=flask)](https://flask.palletsprojects.com/)
[![Spring](https://img.shields.io/badge/Backend-Java%2021%20%7C%20Spring%20WebFlux-6DB33F.svg?logo=spring)](https://docs.spring.io/spring-framework/reference/web/webflux.html)
[![Flutter](https://img.shields.io/badge/App-Flutter%20%7C%20Android-02569B.svg?logo=flutter)](https://flutter.dev/)
[![Docker](https://img.shields.io/badge/Despliegue-Docker%20Compose-2496ED.svg?logo=docker)](https://www.docker.com/)
[![Supabase](https://img.shields.io/badge/Datos-Supabase%20Auth%20%7C%20PostgreSQL%20%7C%20Storage-3ECF8E.svg?logo=supabase)](https://supabase.com/)
[![k6](https://img.shields.io/badge/Pruebas%20de%20carga-k6-7D64FF.svg?logo=k6)](https://grafana.com/docs/k6/)

> **Proyecto interciclo de Computación Paralela (UPS Cuenca).** Una app móvil tipo Instagram: el usuario toma una foto, elige uno de **6 filtros ejecutados con kernels CUDA propios (PyCUDA)**, ve el resultado, lo guarda o lo publica en un feed social con likes, comentarios y reacciones en tiempo real. Cada procesamiento guarda sus **métricas GPU** (bloque, grid, hilos y tiempo de kernel medido con eventos CUDA).

---

## Resumen

El procesamiento se reparte entre tres componentes propios y uno externo:

* **Servicio GPU (Python, Flask + PyCUDA):** recibe la imagen, la valida y la procesa con **kernels CUDA propios**, un hilo por píxel. Mide cada etapa con eventos CUDA. Si no hay GPU, **no** usa la CPU: responde con un diagnóstico claro.
* **Backend (Java 21, Spring WebFlux):** es **el único punto de entrada de la app**. Valida el token de Supabase y orquesta el flujo completo: Storage → GPU → Storage → PostgreSQL. También expone el feed, los likes, los comentarios y las reacciones, con sus permisos.
* **App móvil (Flutter, Android):** cámara con filtros en "bolitas", vista previa en GPU, feed, perfil e historial con métricas, en tema oscuro con colores UPS.
* **Supabase (externo):** Auth (registro e inicio de sesión), PostgreSQL (modelo relacional con RLS), Storage (buckets privados con URLs firmadas) y Realtime (likes, comentarios y reacciones en vivo).

---

## Tabla de contenidos

1. [Objetivos](#1-objetivos)
2. [Arquitectura general](#2-arquitectura-general)
3. [Stack tecnológico y versiones](#3-stack-tecnológico-y-versiones)
4. [Estructura del repositorio](#4-estructura-del-repositorio)
5. [Procesamiento en GPU](#5-procesamiento-en-gpu)
6. [Flujo de una solicitud](#6-flujo-de-una-solicitud)
7. [APIs](#7-apis)
8. [Base de datos y almacenamiento](#8-base-de-datos-y-almacenamiento)
9. [Seguridad](#9-seguridad)
10. [Función novedosa: reacciones con contexto](#10-función-novedosa-reacciones-con-contexto)
11. [Requisitos previos](#11-requisitos-previos)
12. [Configuración](#12-configuración)
13. [Ejecución](#13-ejecución)
14. [App móvil (Flutter)](#14-app-móvil-flutter)
15. [Pruebas](#15-pruebas)
16. [Solución de problemas](#16-solución-de-problemas)
17. [Limitaciones y trabajo futuro](#17-limitaciones-y-trabajo-futuro)
18. [Referencias](#18-referencias)

---

## 1. Objetivos

### Objetivo general

Construir una plataforma distribuida donde los filtros de imagen se ejecutan **en paralelo en una GPU NVIDIA con kernels propios (PyCUDA)**, integrada con un backend reactivo, una app móvil y servicios en la nube. Además, se valida su funcionamiento y su comportamiento bajo carga.

### Objetivos específicos

- Implementar **6 filtros** con kernels CUDA propios: los **3 de las prácticas** (media, nitidez y laplaciano) y **3 nuevos** (remolino, cartoon y el **Efecto UPS** institucional).
- Exponer el procesamiento como un **servicio REST** con validación de entradas, cola controlada y métricas por solicitud.
- Orquestar el flujo **autenticación → Storage → GPU → Storage → PostgreSQL** desde Spring WebFlux, sin bloquear.
- Ofrecer funciones sociales (feed, likes, comentarios y reacciones) con **permisos** y **tiempo real**.
- Validar el sistema con **pruebas funcionales** y con **pruebas automatizadas de carga, estrés y recuperación (k6)**.

---

## 2. Arquitectura general

### 2.1 Vista de componentes

```mermaid
flowchart TB
    subgraph Movil["App móvil (Flutter · Android)"]
        UI[Cámara + filtros · Feed · Perfil · Ajustes]
    end

    subgraph Supabase["Supabase (nube, Oregón)"]
        AUTH[(Auth · JWT)]
        PG[(PostgreSQL · RLS)]
        STG[(Storage · originales / procesadas)]
        RT[(Realtime)]
    end

    subgraph Docker["Docker Compose (laptop con GPU)"]
        BE[Backend Spring WebFlux :8080]
        GPU[Servicio GPU Flask + PyCUDA :5000]
    end

    UI -->|correo y contraseña| AUTH
    UI -->|REST + Bearer JWT| BE
    UI -.->|solo lectura en vivo| RT
    BE -->|valida JWT con JWKS| AUTH
    BE -->|R2DBC · session pooler| PG
    BE -->|clave secreta · URLs firmadas| STG
    BE -->|multipart · red interna gpu-service:5000| GPU
    GPU -->|kernels CUDA| VRAM[RTX 5080 Laptop GPU]
```

### 2.2 Principios de diseño

| Principio | Cómo se aplica en UPSGlam |
|---|---|
| **Un solo punto de entrada** | La app solo habla con el backend, que es el único que escribe en la BD y en Storage. |
| **Procesamiento heterogéneo** | La CPU recibe, valida y codifica; la GPU ejecuta el filtro (un hilo por píxel). |
| **Sin bloqueo** | WebFlux + WebClient + R2DBC: un hilo no se queda esperando a la GPU ni a Supabase. |
| **Concurrencia controlada** | El servicio GPU tiene un único hilo dueño del contexto CUDA, una cola FIFO de 4 y responde **503** si se llena. |
| **Sin GPU, no hay respaldo en CPU** | El servicio responde 503 con un diagnóstico; nunca procesa en la CPU sin avisar. |
| **Métricas reales** | Los tiempos se miden con eventos CUDA. Si una solicitud falla, sus métricas quedan en `null` y no se inventan. |

### 2.3 Servicios y puertos

| Servicio | Puerto | Descripción |
|---|---|---|
| `backend` | 8080 | API que usa la app (Spring WebFlux). |
| `gpu-service` | 5000 | Servicio PyCUDA. El backend lo llama por la red interna de Compose (`http://gpu-service:5000`, **no** `localhost`). |
| Supabase | 443 | Auth, PostgreSQL, Storage y Realtime (HTTPS). |

---

## 3. Stack tecnológico y versiones

Entorno donde se desarrolló y probó:

| Capa | Tecnología | Versión |
|---|---|---|
| Hardware | Laptop ASUS ROG Strix · Intel Core Ultra 9 275HX · 30 GB RAM | — |
| GPU | **NVIDIA GeForce RTX 5080 Laptop GPU** (16 GB) | driver 595.112.07 |
| Sistema | Ubuntu 24.04.4 LTS | kernel 7.0 |
| Contenedores | Docker + Docker Compose · NVIDIA Container Toolkit | Docker 29.10.0 |
| Servicio GPU | Imagen `nvidia/cuda:13.2.0-devel-ubuntu24.04` · Python 3.12 | CUDA 13.2 |
| | PyCUDA · NumPy · Pillow · Flask · Gunicorn | 2026.1 · 2.5.4 · 13.0.0 · 3.1.3 · 27.0.1 |
| Backend | Java (Eclipse Temurin) · Spring Boot (WebFlux, R2DBC, OAuth2 Resource Server) | 21 · 3.5.16 |
| App | Flutter (Dart ^3.6) · `supabase_flutter`, `http`, `camera`, `gal`, `shared_preferences` | Android 16 (Honor BRP-NX3) |
| Nube | Supabase: Auth, PostgreSQL, Storage, Realtime | plan gratuito |
| Pruebas de carga | k6 (paquete oficial de Grafana) | 2.4.0 |

---

## 4. Estructura del repositorio

```
UPSGLAM-INTERCICLO/
├── README.md                  # Este documento
├── .env.example               # Plantilla de variables (SIN credenciales reales)
├── docker-compose.yml         # backend + gpu-service (con acceso a la GPU)
│
├── gpu-service/               # Servicio de procesamiento GPU (Python)
│   ├── Dockerfile             # CUDA 13.2 devel + PyCUDA + gunicorn
│   ├── app.py                 # API REST: validación, cola FIFO, métricas
│   ├── motor_gpu.py           # PyCUDA: compila y lanza los kernels, eventos CUDA
│   ├── filtros.py             # Ficha técnica de los 6 filtros: parámetros, máscaras, bordes
│   ├── kernels/               # convolucion.cu · remolino.cu · cartoon.cu · efecto_ups.cu
│   ├── assets/                # logo UPS (canal alfa) para el Efecto UPS
│   └── pruebas/               # probar_filtros.py (GPU vs NumPy) · referencias.py
│
├── backend/                   # Spring WebFlux (Java 21)
│   ├── Dockerfile             # compilación en dos etapas (Maven -> JRE)
│   ├── src/main/java/ec/edu/ups/upsglam/
│   │   ├── config/            # seguridad JWT, WebClient (GPU y Storage)
│   │   ├── procesamiento/     # /api/procesar, /api/vista-previa, /api/historial
│   │   ├── social/            # feed, publicaciones, likes, comentarios, reacciones
│   │   ├── storage/           # cliente de Supabase Storage (URLs firmadas)
│   │   ├── gpu/               # cliente del servicio GPU
│   │   ├── filtros/  salud/  comun/
│   └── pruebas/               # pruebas funcionales y de carga (ver sección 15)
│
├── database/                  # Scripts SQL de Supabase (ejecutar en orden)
│   ├── 01_tablas.sql          # tablas, restricciones, vista feed, trigger de perfiles
│   ├── 02_seguridad.sql       # RLS y tiempo real
│   ├── 03_storage.sql         # buckets privados y sus permisos
│   ├── 04_filtros_nuevos.sql  # catálogo final de los 6 filtros
│   ├── 05_reacciones.sql      # reacciones con contexto (función novedosa)
│   └── modelo.md              # diagrama entidad-relación y reglas de integridad
│
└── app/                       # App Flutter
    ├── lib/
    │   ├── main.dart  config.dart
    │   ├── pantallas/         # login, inicio, procesar (cámara), feed, comentarios, historial (perfil), ajustes
    │   ├── servicios/         # api.dart (llamadas al backend), reintento.dart
    │   └── widgets/           # marca.dart (tema UPS), acciones_imagen.dart
    └── tool/configurar_android.py   # permisos de Android (internet, cámara, galería)
```

---

## 5. Procesamiento en GPU

### 5.1 Modelo de paralelismo

Cada **píxel de salida** se calcula en **un hilo CUDA**. El índice global del hilo se convierte en (fila, columna). La imagen viaja a la GPU en **planos float32** (primero todo R, luego G y luego B).

```mermaid
flowchart LR
    subgraph Host["CPU (anfitrión)"]
        IMG[Validar y decodificar · EXIF] --> PLA[Planos float32 R,G,B]
        PLA --> H2D[Copia CPU → GPU]
        D2H[Copia GPU → CPU] --> PNG[PNG + .f32]
    end
    subgraph Device["GPU"]
        K[Kernel: 1 hilo por píxel]
        EV[Eventos CUDA: h2d · kernel · d2h]
    end
    H2D --> K --> D2H
    K -.-> EV
```

| Parámetro | Valor | Significado |
|---|---|---|
| Bloque | `(256, 1, 1)` | 256 hilos por bloque (configurable con `HILOS_BLOQUE`). |
| Grid | `(⌈ancho×alto / 256⌉, 1, 1)` | Bloques necesarios para cubrir todos los píxeles. |
| Lanzamientos | 3 (convolución) o 1 (filtros nuevos) | La convolución procesa un canal por lanzamiento; los filtros nuevos hacen R, G y B en un solo lanzamiento. |
| Hilos sobrantes | Se descartan con `if (id >= N) return;` | El último bloque puede tener hilos de más. |
| Memoria | Se reserva por solicitud y se libera en `finally` | Si la imagen no cabe, se devuelve **507** `sin_memoria_gpu`. |

### 5.2 Los 6 filtros

| Filtro | Origen | Tipo de operación | Kernel | Parámetros | Bordes |
|---|---|---|---|---|---|
| **Media** | Prácticas | Convolución, máscara k×k de 1/k² | `convolucionGPU` | k = 3, **9**, 21 | Extensión con ceros |
| **Nitidez** | Prácticas | Convolución `[0 -1 0; -1 5 -1; 0 -1 0]` | `convolucionGPU` | k = 3 | Extensión con ceros |
| **Laplaciano** | Prácticas | Convolución `[0 1 0; 1 -4 1; 0 1 0]` | `convolucionGPU` | k = 3 | Extensión con ceros |
| **Remolino** | Nuevo | **Transformación geométrica**: rotación según la distancia al centro, mapeo inverso e interpolación bilineal | `remolinoGPU` | intensidad 0–1 (hasta 1,5 vueltas) | Recorte al borde |
| **Cartoon** | Nuevo | **Composición**: bordes Sobel de luminancia + cuantización a 5 niveles + líneas de tinta | `cartoonGPU` | intensidad 0–1 (más líneas) | Replicación del píxel |
| **Efecto UPS** | Nuevo | **Transformación de color + composición**: duotono azul UPS (#123672) – amarillo UPS (#F7BF1A), marco azul y logo UPS con canal alfa, centrado arriba | `efectoUPS` | intensidad 0–1 | No usa vecinos |

Las variaciones de tamaño (k) o de intensidad son **parámetros** de un filtro, no filtros distintos. La ficha completa está en [`gpu-service/filtros.py`](gpu-service/filtros.py).

### 5.3 Concurrencia del servicio GPU

- **Gunicorn** usa 1 proceso con 8 hilos HTTP: recibe y valida varias imágenes a la vez.
- **Un solo hilo** es dueño del contexto CUDA. Procesa los trabajos **en orden de llegada (cola FIFO)**.
- La cola admite **4 en espera**. Si está llena, responde **503 `cola_llena`** con `Retry-After: 5`: es un rechazo controlado.
- El paralelismo está **dentro de cada kernel** (millones de hilos CUDA por imagen), no en ejecutar kernels simultáneos.

---

## 6. Flujo de una solicitud

### 6.1 Procesar y publicar

```mermaid
sequenceDiagram
    actor U as Usuario
    participant A as App Flutter
    participant SA as Supabase Auth
    participant B as Backend WebFlux
    participant ST as Supabase Storage
    participant G as Servicio GPU
    participant DB as PostgreSQL

    U->>A: Toma la foto y elige el filtro
    A->>SA: Inicio de sesión (una vez)
    SA-->>A: access_token (JWT)
    A->>B: POST /api/procesar (multipart) + Bearer JWT
    B->>B: Valida JWT, formato real y tamaño
    B->>DB: Crea la solicitud (estado: procesando)
    B->>ST: Sube la original (originales/<usuario>/<id>)
    B->>G: POST /api/procesar (imagen + filtro)
    G->>G: Kernel CUDA + eventos CUDA
    G-->>B: Métricas + ruta del resultado
    B->>ST: Sube el resultado (procesadas/<usuario>/<id>.png)
    B->>DB: Estado completado + metricas_gpu
    B-->>A: Resultado + métricas + URLs firmadas
    U->>A: Publicar
    A->>B: POST /api/publicaciones
    B->>DB: Inserta la publicación
    DB-->>A: Realtime: likes, comentarios y reacciones en vivo
```

Si algo falla, la solicitud queda como **`rechazado`** o **`error`**, con su código y su mensaje y **sin métricas**. La base de datos impide guardar una imagen procesada si el estado no es `completado`.

### 6.2 Vista previa (bolitas de filtros)

Al tocar un filtro, la app envía una copia reducida de la foto (600 px) a **`POST /api/vista-previa`**. El backend la procesa en la **misma GPU** y devuelve el PNG en Base64 con sus métricas, **sin guardar nada** en Storage ni en la BD. La app recuerda cada vista previa por filtro, así que volver a uno ya visto es instantáneo.

---

## 7. APIs

### 7.1 Backend (puerto 8080): la API que usa la app

Todas las rutas, excepto `/api/salud`, requieren `Authorization: Bearer <access_token de Supabase>`.

| Método | Ruta | Descripción |
|---|---|---|
| `GET` | `/api/salud` | Estado del backend, de la BD (número de filtros activos) y del servicio GPU. |
| `GET` | `/api/yo` | Usuario según el token. |
| `GET` | `/api/filtros` | Catálogo de filtros activos y sus parámetros. |
| `POST` | `/api/procesar` | Procesa una imagen (multipart: `imagen`, `filtro`, `k` o `intensidad`). Guarda la original, el resultado y las métricas. |
| `POST` | `/api/vista-previa` | Igual, pero **no guarda nada** (máx. 6 MB). |
| `GET` | `/api/historial?limite=` | Solicitudes del usuario con estado y métricas GPU. |
| `GET` | `/api/feed?limite&antes&usuario` | Feed paginado (o el perfil de un usuario). |
| `POST` | `/api/publicaciones` | Publica una solicitud completada propia (`409` si ya está publicada). |
| `GET` / `PATCH` / `DELETE` | `/api/publicaciones/{id}` | Ver, editar o borrar (editar y borrar: solo el autor → `403`). |
| `POST` / `DELETE` | `/api/publicaciones/{id}/like` | Dar o quitar like (idempotente). |
| `PUT` / `DELETE` | `/api/publicaciones/{id}/reaccion` | Reacción con contexto (ver sección 10). |
| `GET` | `/api/mis-reacciones?tipo=quiero_ir` | Lista personal "Quiero probar". |
| `GET` / `POST` | `/api/publicaciones/{id}/comentarios` | Listar o comentar. |
| `DELETE` | `/api/comentarios/{id}` | Borrar (el autor del comentario o el dueño de la publicación). |

**Errores** (siempre en JSON, con `error` y `mensaje`):

| Código | Cuándo |
|---|---|
| `400` | Parámetro inválido, imagen dañada o datos vacíos. |
| `401` | Sin token o con un token vencido. |
| `403` | Sin permiso (por ejemplo, editar lo de otro usuario). |
| `404` | No existe. |
| `409` | Publicación duplicada. |
| `413` | Más de 20 MB o más de 6000 px de lado. |
| `415` | Formato no permitido (se revisa el contenido, no la extensión). |
| `503` | Cola llena o GPU no disponible. |

### 7.2 Servicio GPU (puerto 5000): solo para el backend

| Método | Ruta | Descripción |
|---|---|---|
| `GET` | `/api/salud` | GPU, memoria, estado de la cola, tiempos de arranque y compilación. |
| `GET` | `/api/filtros` | Ficha técnica de los 6 filtros. |
| `POST` | `/api/procesar` | `imagen`, `filtro`, `k`/`intensidad`, `solicitud_id`, `usuario_id`. Devuelve las métricas y la ruta del resultado. |
| `GET` | `/api/resultado/{id}/{archivo}` | Descarga `resultado.png` o `resultado.f32` (temporal, 15 min). |
| `GET` | `/` | Página web de prueba manual. |

Ejemplo de las métricas que devuelve (foto de 1600×1200, Efecto UPS):

```json
"metricas": {
  "bloque": [256, 1, 1], "grid": [7500, 1, 1], "lanzamientos": 1,
  "hilos_totales": 1920000, "hilos_sobrantes_por_lanzamiento": 0,
  "tiempo_kernel_ms": 0.1913, "tiempo_gpu_ms": 3.1913
},
"tiempos": { "h2d": 1.44, "kernel": 0.19, "d2h": 1.56, "espera_cola": 0.21,
             "servidor_total": 149.0, "backend_total": 5841.2 }
```

---

## 8. Base de datos y almacenamiento

### 8.1 Modelo relacional

```mermaid
erDiagram
    PERFILES ||--o{ SOLICITUDES_PROCESAMIENTO : procesa
    FILTROS ||--o{ SOLICITUDES_PROCESAMIENTO : "se aplica en"
    SOLICITUDES_PROCESAMIENTO ||--o| METRICAS_GPU : "solo si se completó"
    SOLICITUDES_PROCESAMIENTO ||--o| PUBLICACIONES : "se publica una vez"
    PERFILES ||--o{ PUBLICACIONES : publica
    PUBLICACIONES ||--o{ LIKES : recibe
    PUBLICACIONES ||--o{ COMENTARIOS : recibe
    PUBLICACIONES ||--o{ REACCIONES : recibe
    PERFILES ||--o{ LIKES : da
    PERFILES ||--o{ COMENTARIOS : escribe
    PERFILES ||--o{ REACCIONES : deja

    PERFILES { uuid id PK "= auth.users.id" text username UK }
    FILTROS { text id PK text tipo text kernel jsonb parametros boolean activo }
    SOLICITUDES_PROCESAMIENTO { uuid id PK uuid usuario_id FK text filtro_id FK text estado text ruta_original text ruta_resultado text codigo_error }
    METRICAS_GPU { uuid solicitud_id PK bigint hilos_totales float tiempo_kernel_ms float tiempo_gpu_ms float tiempo_backend_ms }
    PUBLICACIONES { uuid id PK uuid solicitud_id UK text descripcion }
    LIKES { uuid publicacion_id PK uuid usuario_id PK }
    COMENTARIOS { uuid id PK text contenido }
    REACCIONES { uuid publicacion_id PK uuid usuario_id PK text tipo }
```

Reglas importantes, garantizadas en la base de datos:
- **Un like por usuario y publicación** (clave primaria compuesta).
- **Una imagen se publica una sola vez** (`solicitud_id` único).
- **No hay resultado sin estado `completado`**.
- **Hilos coherentes:** `hilos_totales` = bloque × grid × lanzamientos.

El detalle está en [`database/modelo.md`](database/modelo.md).

### 8.2 Supabase Storage

| Bucket | Visibilidad | Ruta | Quién escribe |
|---|---|---|---|
| `originales` | **Privado** | `<usuario>/<solicitud>.<ext>` | Solo el backend |
| `procesadas` | **Privado** | `<usuario>/<solicitud>.png` | Solo el backend |

- La app ve las imágenes mediante **URLs firmadas que caducan en 1 hora**, generadas por el backend.
- Una imagen **publicada** se firma para cualquier usuario del feed. Una **no publicada** solo la ve su dueño, en su historial.
- Como solo el backend escribe y cada ruta lleva el id único de la solicitud, **ningún usuario puede sobrescribir ni borrar imágenes ajenas**.

### 8.3 Archivos temporales y resultados fallidos

| Caso | Tratamiento |
|---|---|
| Resultado en el servicio GPU | Se guarda en `/tmp/upsglam_gpu/<id>/` dentro del contenedor y se borra a los **15 min** (`TTL_S = 900`), después de que el backend lo copió a Storage. |
| Vista previa | No guarda nada. |
| Solicitud fallida | Queda en el historial como `rechazado` o `error`, con código y mensaje, **sin métricas** y **sin imagen procesada**. La original se conserva para revisar el caso. |
| Fallo de red con Supabase | Hasta 2 reintentos y un límite de 60 s por respuesta; si aun así falla, error claro (la solicitud no se queda colgada). |

---

## 9. Seguridad

- **Supabase Auth** (correo y contraseña). La app envía el `access_token` al backend en `Authorization: Bearer`.
- El backend valida el JWT con las **claves públicas (JWKS)** de Supabase. **El usuario siempre sale del token** (`sub`), nunca de un dato que envíe la app.
- La **clave secreta** de Supabase (`sb_secret_...`) **solo existe en el backend**, dentro de `.env`. La app usa la clave **publicable**.
- **RLS**: el contenido social lo leen los usuarios autenticados; el historial lo lee solo su dueño. Las escrituras las hace únicamente el backend.
- `.env` **nunca** se sube al repositorio (está en `.gitignore`). Se entrega `.env.example` sin credenciales.

---

## 10. Función novedosa: reacciones con contexto

Además del ❤️, que se mantiene, cada usuario puede dejar **una reacción con propósito** en cada publicación:

| Reacción | Qué hace |
|---|---|
| 📍 **Quiero ir** | Se guarda **automáticamente** en su lista personal **"Quiero probar"** (botón en el perfil). |
| ✨ **Me inspira** | Le hace saber al autor que su foto inspiró a alguien. |
| ❓ **¿Dónde es?** | Crea **automáticamente un comentario** con la pregunta, y el autor la responde ahí mismo, en tiempo real. |
| 😎 **Buen vibe** | Un "me gusta" con más significado. |

**Por qué es diferente de Instagram:** en Instagram "guardar" es privado y manual, y en el feed solo existe el ❤️. Aquí la reacción es **pública** (el autor ve "3 quieren ir") y, al mismo tiempo, **útil para quien reacciona**: guarda la publicación o abre una conversación con el autor, todo en un solo toque.

Implementación: tabla `reacciones` (clave primaria `publicacion_id + usuario_id`, `tipo` con CHECK) en [`database/05_reacciones.sql`](database/05_reacciones.sql), endpoints `PUT`/`DELETE /reaccion` y `GET /api/mis-reacciones`, y suscripción en vivo en el feed.

---

## 11. Requisitos previos

| Requisito | Para qué |
|---|---|
| **GPU NVIDIA** con driver compatible con CUDA 13.2 (`nvidia-smi`) | Ejecutar los kernels. |
| **Docker** + **Docker Compose** | Levantar el backend y el servicio GPU. |
| **NVIDIA Container Toolkit** | Dar acceso a la GPU dentro del contenedor. |
| **Cuenta de Supabase** | Auth, PostgreSQL, Storage y Realtime. |
| **Flutter SDK** + Android SDK (`adb`) | Compilar e instalar la app. |
| Celular Android con **depuración USB**, en la **misma red WiFi** que la laptop | Probar la app. |
| **k6** (paquete oficial) y `python3` | Pruebas de carga (opcional). |

---

## 12. Configuración

### 12.1 Supabase

1. Crea un proyecto en [Supabase](https://supabase.com).
2. En **SQL Editor**, ejecuta **en orden**: `database/01_tablas.sql` → `02_seguridad.sql` → `03_storage.sql` → `04_filtros_nuevos.sql` → `05_reacciones.sql`. Al final de `04` deben quedar **6 filtros activos**.
3. En **Authentication**, habilita el registro con correo.
4. Copia estos datos:
   - la **URL** del proyecto;
   - la **Secret key** y la **Publishable key** (Project Settings → API Keys);
   - los datos del **Session pooler** (botón Connect, puerto 5432).

### 12.2 Variables de entorno

```bash
cp .env.example .env
# editar .env con los valores reales (NUNCA subirlo a GitHub)
```

| Variable | Valor |
|---|---|
| `SUPABASE_URL` | `https://<proyecto>.supabase.co` |
| `SUPABASE_SECRET_KEY` | `sb_secret_...` (solo el backend) |
| `DB_URL` | `r2dbc:postgresql://aws-1-<región>.pooler.supabase.com:5432/postgres?sslMode=require` |
| `DB_USER` / `DB_PASSWORD` | `postgres.<proyecto>` / la contraseña de la BD |
| `HILOS_BLOQUE` / `COLA_MAX` | `256` / `4` |
| `SUPABASE_PUBLISHABLE_KEY`, `USUARIO_PRUEBA(_2)`, `CLAVE_PRUEBA(_2)` | Solo para los scripts de prueba |

### 12.3 App

- En `app/lib/config.dart` van `supabaseUrl` y `supabasePublishableKey` (la **publicable**, nunca la secreta).
- La **URL del backend** se cambia **desde la app**: ⚙️ Ajustes → URL de la API → `http://<IP de la laptop>:8080` → *Guardar y probar*.
- Para saber la IP de la laptop: `hostname -I`.

---

## 13. Ejecución

### 13.1 Backend y servicio GPU

```bash
docker compose up --build -d
docker compose ps                 # gpu-service debe quedar "healthy"
curl http://localhost:8080/api/salud
```

El backend espera a que el servicio GPU esté **healthy**: compila los 4 kernels al arrancar y hace un calentamiento.

```mermaid
flowchart LR
    A[docker compose up] --> B[gpu-service: compila kernels + calentamiento]
    B -->|healthy| C[backend :8080]
    C --> D[app en el celular]
```

### 13.2 App en el celular

```bash
cd app
flutter pub get
python3 tool/configurar_android.py     # permisos de Android (una vez)
flutter devices                        # el celular debe aparecer
flutter run -d <id-del-celular>
```

### 13.3 APK de entrega

```bash
cd app
flutter build apk --release
# resultado: app/build/app/outputs/flutter-apk/app-release.apk
```

Al instalar la APK, configura la URL de la API en ⚙️ Ajustes.

### 13.4 Registros útiles

```bash
docker compose logs -f backend
docker compose logs -f gpu-service     # cada solicitud: filtro, bloque, grid, hilos y kernel en ms

# Últimas solicitudes procesadas con éxito
docker compose logs gpu-service | grep " 200 " | tail -5

# Contrastar las métricas del historial con el log (por ejemplo, Laplaciano a 1080x1920)
docker compose logs gpu-service | grep "laplaciano" | grep "1080x1920" | tail -3
```

En el log, la resolución indica qué se procesó: **320×568** son las miniaturas de los filtros, **600×1066** la vista previa y **1080×1920** la publicación final.

### 13.5 App en la compu (Linux)

Sirve para probar el **tiempo real** con dos usuarios a la vez (celular + compu). La cámara no funciona en Linux, pero el feed, los likes, los comentarios y las reacciones sí.

```bash
# una sola vez
sudo apt install clang cmake ninja-build g++ pkg-config libgtk-3-dev
cd app
flutter create --platforms=linux .     # crea la carpeta linux/ sin tocar lib/

# cada vez
flutter run -d linux
```

### 13.6 Comandos útiles

**Docker y servidor**

```bash
nvidia-smi                                         # la GPU y el driver
hostname -I                                        # IP de la laptop para ⚙️ Ajustes
docker compose ps
docker compose restart backend
docker compose up --build -d --force-recreate      # reconstruir tras cambiar código
docker compose down
```

**Celular (adb)**

```bash
sudo adb kill-server && sudo adb start-server      # si el celular sale "no permissions"
adb devices                                        # el celular debe salir como "device"
flutter build apk --release
cp build/app/outputs/flutter-apk/app-release.apk ../entrega/UPSGlam.apk
adb install -r ../entrega/UPSGlam.apk              # instalar o actualizar la APK
adb shell pm list packages | grep -i upsglam       # nombre del paquete
adb shell monkey -p <paquete> 1                    # abrir la app desde la compu
```

**Calidad del código de la app**

```bash
cd app
flutter analyze
flutter clean && flutter pub get                   # si la compilación queda en mal estado
```

---

## 14. App móvil (Flutter)

| Pantalla | Archivo | Función |
|---|---|---|
| Login y registro | `login.dart` | Correo y contraseña (Supabase Auth). |
| Inicio | `inicio.dart` | Barra inferior de íconos: 🏠 Feed · ➕ Procesar · 👤 Perfil · ⚙️ Ajustes. |
| **Procesar** | `procesar.dart` | Cámara a pantalla completa con **filtros en "bolitas"**; la central es el disparador. Muestra la vista previa en GPU, **Guardar** (galería) y **Publicar**, y una tarjeta con Original y Resultado, el estado y **"Detalles del procesamiento en GPU"** (bloque, grid, hilos y tiempos). |
| Feed | `feed.dart` | Fotos completas, ❤️ y doble toque, 💬, reacciones con contexto y tiempo real. |
| Comentarios | `comentarios.dart` | Lista en vivo; borrar según permisos. |
| Perfil | `historial.dart` | Encabezado tipo Instagram, contadores reales, destacadas por filtro, cuadrícula de 3 columnas y **📍 Quiero probar**. Al tocar una foto se ven sus métricas GPU. |
| Ajustes | `ajustes.dart` | URL de la API, prueba de conexión y cerrar sesión. |

Tema oscuro con los colores UPS (amarillo #F7BF1A y azul).

---

## 15. Pruebas

### 15.1 Validación funcional

| Prueba | Script | Resultado |
|---|---|---|
| Filtros y efecto UPS (GPU vs NumPy, matriz 5×5, bordes) | `gpu-service/pruebas/probar_filtros.py` | **TODO OK (23)**, error máx. 5,4e-3 |
| Flujo completo, sin token, filtro inválido, historial | `backend/pruebas/probar_backend.sh` | 7/7 |
| Permisos, likes, comentarios y reacciones (usuarios A y B) | `backend/pruebas/probar_social.sh` | **28/28** |
| Entradas inválidas, aislamiento y recuperación | `backend/pruebas/probar_validacion.sh` | **17/17** |

```bash
docker compose exec gpu-service python pruebas/probar_filtros.py
bash backend/pruebas/probar_backend.sh  <foto.jpg> ups 0.6
bash backend/pruebas/probar_social.sh   <foto.jpg>
bash backend/pruebas/probar_validacion.sh <foto.jpg>
```

### 15.2 Carga, estrés y recuperación (k6)

El plan completo está en [`backend/pruebas/carga/README.md`](backend/pruebas/carga/README.md): alcance, escenario justificado, condiciones de finalización y cómo se cuenta cada estadística.

```bash
bash backend/pruebas/carga/ejecutar_carga.sh calentamiento
bash backend/pruebas/carga/ejecutar_carga.sh carga 1
bash backend/pruebas/carga/ejecutar_carga.sh carga 2
bash backend/pruebas/carga/ejecutar_carga.sh estres      # incluye la recuperación
```

Escenario: imagen de 800×600, Efecto UPS 0.6, usuarios autenticados A y B, flujo completo (procesar + descargar el resultado).

| Prueba | Usuarios | Solicitudes | Errores | Mediana | p95 | Procesamientos/s |
|---|---|---|---|---|---|---|
| Carga r1 / r2 | 2 | 14 / 13 | 0 | 6,1 / 7,3 s | 9,3 / 10,9 s | 0,30 / 0,26 |
| | 5 | 39 / 37 | 0 | 6,1 / 6,0 s | 8,4 / 11,7 s | 0,76 / 0,68 |
| | 10 | 76 / 77 | 0 | 5,8 / 5,7 s | 10,3 / 8,9 s | 1,36 / 1,52 |
| Estrés | 0 → 24 | 392 | 0 | 5,5 s | 8,4 s | 2,54 (pico 4,3) |
| Recuperación | 2 | 16 | 0 | 5,5 s | 8,6 s | 0,33 |

**Conclusiones:**
- El kernel tarda **0,15–0,18 ms** y todo el servicio GPU unos **35 ms**, es decir, **menos del 1 % del flujo**.
- La espera en la cola de la GPU nunca pasó de 4 ms, y el monitor registró **cola = 0** y **uso de GPU ≤ 1 %**.
- El tiempo lo dominan la **subida a Supabase Storage y la base de datos** (unos 3,3 s) y la **descarga del resultado** (unos 2,3 s).
- El **100 %** de los resultados bajo carga fueron **idénticos byte a byte** al resultado validado, y cada solicitud quedó en el historial de su usuario (verificado contra la BD).
- **Hallazgo:** la prueba de carga encontró **1 error de 126** (`PrematureCloseException`). Se debía a que el backend reutilizaba una conexión keep-alive que gunicorn ya había cerrado (gunicorn las cierra a los 2 s por defecto). Se corrigió (backend 20 s < gunicorn 65 s) y quedaron **0 errores en 664** procesamientos posteriores.

Los resultados (JSON/CSV) y las gráficas están en `backend/pruebas/carga/resultados/` y `backend/pruebas/carga/graficas/`.

---

## 16. Solución de problemas

| Síntoma | Causa probable | Solución |
|---|---|---|
| `gpu-service` no queda `healthy` | Falta el NVIDIA Container Toolkit, o el driver no soporta CUDA 13.2 | `nvidia-smi`; `docker compose logs gpu-service` |
| `Device ... has no permissions` en `flutter devices` | Linux sin permiso sobre el USB del celular | Celular en "Transferir archivos" + aceptar "Permitir depuración USB"; o regla udev / `sudo adb kill-server && sudo adb start-server` |
| La app no carga el feed | La IP de la laptop cambió (cambio de red WiFi) | `hostname -I` y actualizar la URL en ⚙️ Ajustes; usar una sola red |
| "Sesión expirada" (401) | El token venció | Cerrar sesión y volver a entrar |
| Publicar se queda cargando mucho tiempo | Conexión muerta con Supabase después de un cambio de red | Ya hay timeouts y reintentos; si persiste: `docker compose restart backend` |
| Error 502 ocasional del backend al servicio GPU | Conexión keep-alive reutilizada después de que gunicorn la cerró | Corregido: el backend descarta las conexiones ociosas a los 20 s y gunicorn las mantiene 65 s |
| Error al compilar la app por permisos de `logo_ups.png` | El archivo quedó de solo lectura | `chmod u+w app/assets/logo_ups.png` y `flutter clean` |
| `No Linux desktop project configured` | Falta el soporte de escritorio | Ver 13.5: instalar las herramientas y `flutter create --platforms=linux .` |
| Al descomprimir se crean carpetas duplicadas | Se descomprimió desde el explorador de archivos | Usar `unzip -o` desde la **raíz** del proyecto |

---

## 17. Limitaciones y trabajo futuro

**Limitaciones del entorno:**
- El generador de carga (k6) corre en la **misma laptop** que el servidor.
- La red es **WiFi doméstica**: la latencia a Supabase varió entre 30 y 155 ms.
- El **plan gratuito de Supabase** (1 GB) limitó las pruebas a 24 usuarios y a imágenes de 800×600.
- Las pruebas de carga usaron **un filtro y una resolución**. Los 6 filtros se validan en las pruebas funcionales.

**Mejoras propuestas:**
- [ ] Resultado en **JPEG/WebP** en lugar de PNG: 3–5 veces menos datos hacia y desde Storage, que son el 95 % del tiempo.
- [ ] Subir la original a Storage **en paralelo** con el procesamiento GPU.
- [ ] Supabase en una **región más cercana** (hoy está en Oregón, EE. UU.).
- [ ] Notificaciones push para las respuestas a "¿Dónde es?".

---

## 18. Referencias

- [Documentación de PyCUDA](https://documen.tician.de/pycuda/)
- [NVIDIA CUDA C Programming Guide](https://docs.nvidia.com/cuda/cuda-c-programming-guide/): modelo de grid, bloques e hilos
- [Spring WebFlux](https://docs.spring.io/spring-framework/reference/web/webflux.html) · [Spring Data R2DBC](https://spring.io/projects/spring-data-r2dbc)
- [Supabase Docs](https://supabase.com/docs): Auth, Storage, Realtime y RLS
- [Flutter](https://docs.flutter.dev/) · [Grafana k6](https://grafana.com/docs/k6/)
- [NVIDIA Container Toolkit](https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/)

---

## Autoría

 **Universidad Politécnica Salesiana (UPS), sede Cuenca**.
Computación Paralela 

Ing. Gabriel León 

**Integrantes:** Erika Contreras - Jorge Pizarro

---

**UPSGlam**: *filtros en la GPU, visibles y medibles.*
