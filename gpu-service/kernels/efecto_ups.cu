
// Un hilo por píxel; cada hilo procesa los 3 canales del píxel (entrada en planos R, G, B).
// Se aplican tres pasos, en este orden:
//   1) Duotono UPS: la luminancia del píxel se lleva a un degradado azul
//      -> amarilloy se mezcla con el color original según 'intensidad' (0..1).
//   2) Marco: los píxeles a menos de 'marco' del borde se pintan de azul UPS.
//   3) Logo: placa blanca semitransparente y logo UPS (RGBA, ya en la GPU) en la esquina
//      inferior derecha. El logo se escala con muestreo bilineal y se mezcla con su canal
//      alfa (premultiplicado, para que los bordes transparentes no se vean oscuros).

#define AZUL_R 18.0f      // azul 
#define AZUL_G 54.0f
#define AZUL_B 114.0f
#define AMAR_R 247.0f     // amarillo 
#define AMAR_G 191.0f
#define AMAR_B 26.0f

__global__ void efectoUPS(const float* in, float* out, int ancho, int alto,
                          const float* logo, int logo_w, int logo_h,   // logo en planos (R,G,B,A), 0..255
                          int lx0, int ly0, int lw, int lh,            // región del logo en la imagen
                          int pad, int marco, float intensidad, float opacidad) {
    int id = blockIdx.x * blockDim.x + threadIdx.x;   // índice global
    int N  = ancho * alto;
    if (id >= N) return;                              // hilos sobrantes del último bloque

    int y = id / ancho;
    int x = id % ancho;
    float r = in[id], g = in[N + id], b = in[2 * N + id];

    // 1) Duotono UPS
    float lum = 0.299f * r + 0.587f * g + 0.114f * b;
    float t = fminf(fmaxf(lum / 255.0f, 0.0f), 1.0f);
    r = (1.0f - intensidad) * r + intensidad * (AZUL_R + (AMAR_R - AZUL_R) * t);
    g = (1.0f - intensidad) * g + intensidad * (AZUL_G + (AMAR_G - AZUL_G) * t);
    b = (1.0f - intensidad) * b + intensidad * (AZUL_B + (AMAR_B - AZUL_B) * t);

    // 2) Marco azul UPS
    if (x < marco || x >= ancho - marco || y < marco || y >= alto - marco) {
        r = AZUL_R; g = AZUL_G; b = AZUL_B;
    }

    // 3a) Placa blanca semitransparente detrás del logo (para que el logo se lea)
    if (lw > 0 && x >= lx0 - pad && x < lx0 + lw + pad && y >= ly0 - pad && y < ly0 + lh + pad) {
        const float ap = 0.85f;
        r = (1.0f - ap) * r + ap * 255.0f;
        g = (1.0f - ap) * g + ap * 255.0f;
        b = (1.0f - ap) * b + ap * 255.0f;
    }

    // 3b) Logo: muestreo bilineal + mezcla alfa premultiplicada
    if (lw > 0 && x >= lx0 && x < lx0 + lw && y >= ly0 && y < ly0 + lh) {
        float u = (x - lx0 + 0.5f) * (float)logo_w / (float)lw - 0.5f;   // coordenada en el logo
        float v = (y - ly0 + 0.5f) * (float)logo_h / (float)lh - 0.5f;
        u = fminf(fmaxf(u, 0.0f), (float)(logo_w - 1));
        v = fminf(fmaxf(v, 0.0f), (float)(logo_h - 1));
        int u0 = (int)u, v0 = (int)v;
        int u1 = min(u0 + 1, logo_w - 1), v1 = min(v0 + 1, logo_h - 1);
        float fu = u - u0, fv = v - v0;
        float w00 = (1.0f - fu) * (1.0f - fv), w10 = fu * (1.0f - fv);
        float w01 = (1.0f - fu) * fv,          w11 = fu * fv;
        int LN = logo_w * logo_h;
        int i00 = v0 * logo_w + u0, i10 = v0 * logo_w + u1;
        int i01 = v1 * logo_w + u0, i11 = v1 * logo_w + u1;
        const float* A = logo + 3 * LN;
        float a00 = A[i00] / 255.0f, a10 = A[i10] / 255.0f, a01 = A[i01] / 255.0f, a11 = A[i11] / 255.0f;

        float alfa = opacidad * (w00 * a00 + w10 * a10 + w01 * a01 + w11 * a11);
        float pr = opacidad * (w00 * a00 * logo[i00] + w10 * a10 * logo[i10]
                             + w01 * a01 * logo[i01] + w11 * a11 * logo[i11]);
        float pg = opacidad * (w00 * a00 * logo[LN + i00] + w10 * a10 * logo[LN + i10]
                             + w01 * a01 * logo[LN + i01] + w11 * a11 * logo[LN + i11]);
        float pb = opacidad * (w00 * a00 * logo[2 * LN + i00] + w10 * a10 * logo[2 * LN + i10]
                             + w01 * a01 * logo[2 * LN + i01] + w11 * a11 * logo[2 * LN + i11]);
        r = pr + (1.0f - alfa) * r;
        g = pg + (1.0f - alfa) * g;
        b = pb + (1.0f - alfa) * b;
    }

    out[id] = r;
    out[N + id] = g;
    out[2 * N + id] = b;
}
