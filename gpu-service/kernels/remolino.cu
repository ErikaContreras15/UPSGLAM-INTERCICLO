// =====================================================================================
// Efecto REMOLINO: transformación GEOMÉTRICA
// =====================================================================================

__global__ void remolinoGPU(const float* in,      // imagen original (3 planos: R, G, B)
                            float* out,           // imagen resultado (mismo formato)
                            int ancho, int alto,
                            double angulo_max,    // giro máximo en radianes (en el centro)
                            double radio) {       // radio del remolino en píxeles

    // ---------- 1. ¿Qué píxel le toca a este hilo? ----------
    int id = blockIdx.x * blockDim.x + threadIdx.x;   // índice global del hilo = índice del píxel
    int N  = ancho * alto;                            // píxeles por canal
    if (id >= N) return;                              // el último bloque puede tener hilos sobrantes

    int fila = id / ancho;                            // coordenada y del píxel
    int col  = id % ancho;                            // coordenada x del píxel

    // ---------- 2. Posición del píxel respecto al centro de la imagen ----------
    double cx = (ancho - 1) * 0.5, cy = (alto - 1) * 0.5;   // centro exacto
    double dx = col - cx, dy = fila - cy;                     // vector centro → píxel
    double d  = sqrt(dx * dx + dy * dy);                      // distancia al centro

    // ---------- 3. Mapeo inverso: ¿de dónde viene este píxel? ----------
    double sx = col, sy = fila;                       // fuera del radio: viene de sí mismo (sin cambio)
    if (d < radio) {
        double t = 1.0 - d / radio;                   // t = 1 en el centro, 0 en el borde del círculo
        double a = angulo_max * t * t;                // ángulo de giro: grande al centro, suave al borde (t²)
        double c = cos(a), s = sin(a);
        sx = cx + c * dx - s * dy;                    // rotación del vector (dx, dy) un ángulo 'a'
        sy = cy + s * dx + c * dy;                    // alrededor del centro → punto de origen
    }

    // ---------- 4. Tratamiento de bordes ----------
    // Si el punto de origen cae fuera de la imagen, se recorta al borde más cercano
    // (así nunca se lee memoria fuera del arreglo).
    sx = fmin(fmax(sx, 0.0), ancho - 1.0);
    sy = fmin(fmax(sy, 0.0), alto - 1.0);

    // ---------- 5. Interpolación BILINEAL ----------
    // El punto de origen casi nunca es un píxel exacto 
    // Se mezclan los 4 píxeles vecinos, cada uno con un peso según qué tan cerca está.
  
    int x0 = (int)sx, y0 = (int)sy;                   // vecino superior izquierdo
    int x1 = min(x0 + 1, ancho - 1);                  // vecino de la derecha (sin salirse)
    int y1 = min(y0 + 1, alto - 1);                   // vecino de abajo (sin salirse)
    float fx = (float)(sx - x0), fy = (float)(sy - y0);   // parte decimal = qué tanto se acerca al otro vecino

    float w00 = (1.0f - fx) * (1.0f - fy);            // peso del vecino superior izquierdo
    float w01 = fx * (1.0f - fy);                     // peso del superior derecho
    float w10 = (1.0f - fx) * fy;                     // peso del inferior izquierdo
    float w11 = fx * fy;                              // peso del inferior derecho
                                                      // (los 4 pesos siempre suman 1)

    // ---------- 6. Escribir R, G y B ----------
    // La geometría y los pesos se calcularon UNA vez y se reutilizan en los 3 canales:
    // por eso basta un solo lanzamiento del kernel.
    for (int c = 0; c < 3; ++c) {
        const float* P = in + c * N;                  // inicio del plano del canal c
        out[c * N + id] = w00 * P[y0 * ancho + x0] + w01 * P[y0 * ancho + x1]
                        + w10 * P[y1 * ancho + x0] + w11 * P[y1 * ancho + x1];
    }
}