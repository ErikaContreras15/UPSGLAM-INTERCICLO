// =====================================================================================
// UPSGlam · pruebas automatizadas de CARGA, ESTRÉS y RECUPERACIÓN con k6.
// =====================================================================================
import http from 'k6/http';
import crypto from 'k6/crypto';
import { check } from 'k6';
import { Trend, Counter, Rate } from 'k6/metrics';

const BACKEND = __ENV.BACKEND || 'http://localhost:8080';
const PRUEBA = __ENV.PRUEBA || 'carga';
const IMAGEN = open(__ENV.IMAGEN, 'b');           // se lee UNA vez al inicio (contexto de inicialización)
const FILTRO = 'ups';
const INTENSIDAD = '0.6';
const ANCHO = parseInt(__ENV.ANCHO || '800', 10);
const ALTO = parseInt(__ENV.ALTO || '600', 10);

// ---------- Métricas propias (además de las http_req_* de k6) ----------
const flujoCompleto = new Trend('flujo_completo_ms', true);   // procesar + descargar resultado
const procesarMs = new Trend('procesar_ms', true);            // solo POST /api/procesar (exitosos)
const descargaMs = new Trend('descarga_ms', true);            // solo descarga del resultado (exitosos)
const kernelMs = new Trend('gpu_kernel_ms', true);            // eventos CUDA (lo reporta el servicio GPU)
const gpuTotalMs = new Trend('gpu_total_ms', true);           // copias + kernel (eventos CUDA)
const colaMs = new Trend('gpu_espera_cola_ms', true);         // espera en la cola FIFO del servicio GPU
const servidorGpuMs = new Trend('gpu_servidor_ms', true);     // todo el servicio GPU
const backendMs = new Trend('backend_total_ms', true);        // todo el backend (incluye Storage y BD)
const intentos = new Counter('procesamientos_intentados');
const completados = new Counter('procesamientos_completados');
const rechazados = new Counter('procesamientos_rechazados');
const fallidos = new Counter('procesamientos_fallidos');
const exito = new Rate('procesamiento_exitoso');
const igualValidado = new Rate('igual_a_resultado_validado'); // mismo PNG que el resultado de referencia

// ---------- Escenarios ----------
const ESCENARIOS = {
  calentamiento: {
    calentamiento: { executor: 'shared-iterations', vus: 1, iterations: 3, maxDuration: '2m' },
  },
  carga: {
    nivel_1: { executor: 'constant-vus', vus: 2, duration: '45s', gracefulStop: '15s' },
    nivel_2: { executor: 'constant-vus', vus: 5, duration: '45s', gracefulStop: '15s', startTime: '65s' },
    nivel_3: { executor: 'constant-vus', vus: 10, duration: '45s', gracefulStop: '15s', startTime: '130s' },
  },
  estres: {
    estres: {
      executor: 'ramping-vus', startVUs: 0, gracefulRampDown: '15s',
      stages: [
        { duration: '30s', target: 8 },
        { duration: '45s', target: 16 },
        { duration: '45s', target: 24 },
        { duration: '30s', target: 24 },
      ],
    },
  },
  recuperacion: {
    recuperacion: { executor: 'constant-vus', vus: 2, duration: '45s', gracefulStop: '15s' },
  },
};

// Umbrales: con etiqueta de escenario para que el resumen muestre cada nivel por separado.
function umbrales(nombres) {
  const t = {};
  for (const n of nombres) {
    for (const m of ['flujo_completo_ms', 'procesar_ms', 'descarga_ms', 'gpu_kernel_ms', 'gpu_espera_cola_ms',
                     'backend_total_ms']) t[`${m}{scenario:${n}}`] = ['max>=0'];
    for (const m of ['procesamientos_intentados', 'procesamientos_completados', 'procesamientos_rechazados',
                     'procesamientos_fallidos']) t[`${m}{scenario:${n}}`] = ['count>=0'];
    t[`procesamiento_exitoso{scenario:${n}}`] = ['rate>=0'];
    t[`igual_a_resultado_validado{scenario:${n}}`] = ['rate>=0'];
    t[`http_req_duration{scenario:${n},paso:procesar}`] = ['max>=0'];
    t[`http_req_duration{scenario:${n},paso:descarga}`] = ['max>=0'];
  }
  // Condición de finalización b) del estrés: si fallan más de la mitad de los flujos, se detiene
  if (nombres.includes('estres')) {
    t['procesamiento_exitoso{scenario:estres}'] = [{ threshold: 'rate>=0.5', abortOnFail: true, delayAbortEval: '30s' }];
  }
  return t;
}

export const options = {
  scenarios: ESCENARIOS[PRUEBA],
  thresholds: umbrales(Object.keys(ESCENARIOS[PRUEBA])),
  summaryTrendStats: ['count', 'avg', 'min', 'med', 'p(90)', 'p(95)', 'max'],
  // Sin la etiqueta 'url': las URLs firmadas de Storage no quedan en los archivos de resultados
  systemTags: ['status', 'method', 'name', 'group', 'check', 'error', 'error_code', 'scenario', 'expected_response'],
  setupTimeout: '120s',
};

// ---------- Inicio: dos usuarios reales (A y B) y el RESULTADO VALIDADO de referencia ----------
function login(email, clave) {
  const r = http.post(`${__ENV.SUPABASE_URL}/auth/v1/token?grant_type=password`,
    JSON.stringify({ email, password: clave }),
    { headers: { apikey: __ENV.SUPABASE_PUBLISHABLE_KEY, 'Content-Type': 'application/json' }, tags: { paso: 'login', name: 'POST supabase/auth/token' } });
  if (r.status !== 200) throw new Error(`No se pudo iniciar sesión (HTTP ${r.status})`);
  return r.json('access_token');
}

function procesarImagen(token) {
  return http.post(`${BACKEND}/api/procesar`, {
    imagen: http.file(IMAGEN, 'carga.jpg', 'image/jpeg'),
    filtro: FILTRO,
    intensidad: INTENSIDAD,
  }, { headers: { Authorization: `Bearer ${token}` }, timeout: '180s', tags: { paso: 'procesar', name: 'POST /api/procesar' } });
}

function esPng(bytes) {
  return bytes.length > 8 && bytes[0] === 0x89 && bytes[1] === 0x50 && bytes[2] === 0x4e && bytes[3] === 0x47;
}

export function setup() {
  const salud = http.get(`${BACKEND}/api/salud`, { tags: { paso: 'salud', name: 'GET /api/salud' } });
  if (salud.status !== 200) throw new Error(`El backend no está listo (HTTP ${salud.status})`);
  const tokens = [login(__ENV.USUARIO_PRUEBA, __ENV.CLAVE_PRUEBA),
                  login(__ENV.USUARIO_PRUEBA_2, __ENV.CLAVE_PRUEBA_2)];
  // Resultado de REFERENCIA, sin carga: un solo procesamiento del mismo escenario. Se valida
  // (completado, mismas dimensiones, PNG) y se guarda su huella SHA-256; bajo carga, cada
  // resultado se compara con ella (el kernel es determinista: misma entrada -> mismos bytes).
  const r = procesarImagen(tokens[0]);
  if (r.status !== 200 || r.json('estado') !== 'completado') throw new Error(`Referencia falló (HTTP ${r.status})`);
  if (r.json('ancho') !== ANCHO || r.json('alto') !== ALTO) throw new Error('Referencia con dimensiones incorrectas');
  const d = http.get(r.json('url_resultado'), { responseType: 'binary', tags: { paso: 'descarga', name: 'GET resultado (URL firmada de Storage)' } });
  const bytes = new Uint8Array(d.body);
  if (d.status !== 200 || !esPng(bytes)) throw new Error('La referencia no es un PNG válido');
  return { tokens, huella: crypto.sha256(d.body, 'hex'), referencia: r.json('solicitud_id') };
}

// ---------- Lo que hace cada usuario virtual en cada iteración ----------
export default function (datos) {
  const usuario = __VU % 2 === 0 ? 'A' : 'B';                    // la mitad de los VUs es A y la otra B
  const token = datos.tokens[usuario === 'A' ? 0 : 1];
  intentos.add(1, { usuario });
  const t0 = Date.now();

  // 1. Procesar (igual que el botón Guardar/Publicar de la app)
  const r = procesarImagen(token);
  let cuerpo = null;
  try { cuerpo = r.json(); } catch (_) { /* respuesta no JSON */ }

  if (r.status !== 200 || !cuerpo || cuerpo.estado !== 'completado') {
    const codigo = (cuerpo && cuerpo.error) || `http_${r.status}`;
    if (r.status === 503) rechazados.add(1, { codigo, usuario }); else fallidos.add(1, { codigo, usuario });
    exito.add(false, { usuario });
    return;
  }

  // 2. Descargar el resultado final (URL firmada de Supabase Storage)
  const d = http.get(cuerpo.url_resultado, { responseType: 'binary', timeout: '120s', tags: { paso: 'descarga', name: 'GET resultado (URL firmada de Storage)' } });
  const total = Date.now() - t0;
  const bytes = d.body ? new Uint8Array(d.body) : new Uint8Array(0);
  const mismaHuella = d.status === 200 && bytes.length > 0 && crypto.sha256(d.body, 'hex') === datos.huella;

  // Correspondencia solicitud-resultado y comparación con el resultado validado
  const correcto = check(null, {
    'resultado completado': () => cuerpo.estado === 'completado',
    'mismo filtro y dimensiones': () => cuerpo.filtro === FILTRO && cuerpo.ancho === ANCHO && cuerpo.alto === ALTO,
    'descarga 200': () => d.status === 200,
    'la descarga es un PNG': () => esPng(bytes),
    'igual al resultado validado': () => mismaHuella,
  });
  igualValidado.add(mismaHuella, { usuario });

  // La etiqueta solicitud_id permite cruzar cada muestra con el historial y las métricas GPU de la BD
  const etiquetas = { usuario, solicitud_id: cuerpo.solicitud_id };
  exito.add(correcto, { usuario });
  if (!correcto) { fallidos.add(1, { codigo: 'resultado_incorrecto', usuario }); return; }

  completados.add(1, { usuario });
  flujoCompleto.add(total, etiquetas);
  procesarMs.add(r.timings.duration, etiquetas);
  descargaMs.add(d.timings.duration, etiquetas);
  const m = cuerpo.metricas || {};
  const t = cuerpo.tiempos || {};
  const agregar = (metrica, v) => { if (typeof v === 'number') metrica.add(v, etiquetas); };
  agregar(kernelMs, m.tiempo_kernel_ms);
  agregar(gpuTotalMs, m.tiempo_gpu_ms);
  agregar(colaMs, t.espera_cola);
  agregar(servidorGpuMs, t.servidor_total);
  agregar(backendMs, t.backend_total);
}

// ---------- Resumen: JSON completo de k6 + tabla corta por escenario ----------
export function handleSummary(data) {
  const ms = (v) => (v === undefined || v === null ? '-' : v.toFixed(1));
  const val = (n) => (data.metrics[n] ? data.metrics[n].values : {});
  const filas = [];
  for (const esc of Object.keys(ESCENARIOS[PRUEBA])) {
    const f = val(`flujo_completo_ms{scenario:${esc}}`);
    const n = (m) => val(`${m}{scenario:${esc}}`).count || 0;
    const intent = n('procesamientos_intentados');
    const ok = n('procesamientos_completados');
    const rech = n('procesamientos_rechazados');
    const fal = n('procesamientos_fallidos');
    filas.push(`${esc.padEnd(13)} intentos ${intent} · ok ${ok} · rechazos ${rech} · errores ${fal}`
      + ` · incompletas ${intent - ok - rech - fal}`
      + ` · flujo mediana ${ms(f.med)} ms p95 ${ms(f['p(95)'])} ms`
      + ` · kernel mediana ${ms(val(`gpu_kernel_ms{scenario:${esc}}`).med)} ms`
      + ` · igual al validado ${((val(`igual_a_resultado_validado{scenario:${esc}}`).rate || 0) * 100).toFixed(0)} %`);
  }
  const texto = `\n== UPSGlam · prueba "${PRUEBA}" · ${new Date().toISOString()} ==\n`
    + `Escenario: ${ANCHO}x${ALTO} JPEG · filtro ${FILTRO} · intensidad ${INTENSIDAD}\n`
    + `Resultado validado de referencia: solicitud ${data.setup_data ? data.setup_data.referencia : '-'}\n`
    + filas.join('\n') + '\n'
    + '(Tabla completa con mediana, p95 y proc/s: la imprime analizar_carga.py)\n';
  const base = __ENV.SALIDA || `resultados/${PRUEBA}`;
  const limpio = Object.assign({}, data, {
    setup_data: data.setup_data ? { referencia: data.setup_data.referencia, huella: data.setup_data.huella } : null,
  });
  return {
    stdout: texto,
    [`${base}_resumen.json`]: JSON.stringify(limpio, null, 2),
    [`${base}_resumen.txt`]: texto,
  };
}
