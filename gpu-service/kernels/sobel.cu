
// Un hilo por píxel de salida
// Cada hilo aplica DOS máscaras 3x3 sobre la misma vecindad y combina los resultados
// Se lanza una vez por plano de color (R, G, B), como la convolución.

__global__ void sobelGPU(const float* in, float* out, int ancho, int alto) {
    int id = blockIdx.x * blockDim.x + threadIdx.x;   // índice global
    int N  = ancho * alto;
    if (id >= N) return;                              // hilos sobrantes del último bloque

    int fila = id / ancho;
    int col  = id % ancho;

    const float GX[9] = {-1.0f, 0.0f, 1.0f,  -2.0f, 0.0f, 2.0f,  -1.0f, 0.0f, 1.0f};
    const float GY[9] = {-1.0f, -2.0f, -1.0f,  0.0f, 0.0f, 0.0f,  1.0f, 2.0f, 1.0f};

    float gx = 0.0f, gy = 0.0f;
    for (int i = -1; i <= 1; ++i) {
        int y = min(max(fila + i, 0), alto - 1);      // replicación del borde
        for (int j = -1; j <= 1; ++j) {
            int x = min(max(col + j, 0), ancho - 1);
            float v = in[y * ancho + x];
            int m = (i + 1) * 3 + (j + 1);
            gx += v * GX[m];
            gy += v * GY[m];
        }
    }
    out[id] = sqrtf(gx * gx + gy * gy);
}
