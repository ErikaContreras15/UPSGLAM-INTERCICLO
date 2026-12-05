// Efecto CARTOON 
//
// Un hilo por píxel, UN lanzamiento (cada hilo escribe R, G y B). Tres pasos por hilo:
// La cuantización se calcula en double para que coincida exactamente con la referencia NumPy.
// Bordes de la imagen: replicación del píxel más cercano.


__global__ void cartoonGPU(const float* in, float* out, int ancho, int alto,
                           int niveles, float umbral) {
    int id = blockIdx.x * blockDim.x + threadIdx.x;   // índice global
    int N  = ancho * alto;
    if (id >= N) return;                              // hilos sobrantes del último bloque

    int fila = id / ancho;
    int col  = id % ancho;
    const float* R = in;
    const float* G = in + N;
    const float* B = in + 2 * N;

    // 1) Sobel sobre la luminancia
    const float GX[9] = {-1.0f, 0.0f, 1.0f,  -2.0f, 0.0f, 2.0f,  -1.0f, 0.0f, 1.0f};
    const float GY[9] = {-1.0f, -2.0f, -1.0f,  0.0f, 0.0f, 0.0f,  1.0f, 2.0f, 1.0f};
    float gx = 0.0f, gy = 0.0f;
    for (int i = -1; i <= 1; ++i) {
        int y = min(max(fila + i, 0), alto - 1);      // replicación del borde
        for (int j = -1; j <= 1; ++j) {
            int x = min(max(col + j, 0), ancho - 1);
            int q = y * ancho + x;
            float lum = 0.299f * R[q] + 0.587f * G[q] + 0.114f * B[q];
            int m = (i + 1) * 3 + (j + 1);
            gx += lum * GX[m];
            gy += lum * GY[m];
        }
    }
    float borde = sqrtf(gx * gx + gy * gy);

    // 3) Peso de la línea de tinta (0 = sin línea, 1 = línea completa)
    float t = fminf(fmaxf((borde - umbral) / 50.0f, 0.0f), 1.0f);
    float oscuro = 1.0f - 0.85f * t;

    // 2) Colores planos (cuantización por canal) y aplicación de la línea
    double paso = 255.0 / (niveles - 1);
    for (int c = 0; c < 3; ++c) {
        double v = floor((double)in[c * N + id] / paso + 0.5) * paso;
        out[c * N + id] = (float)v * oscuro;
    }
}
