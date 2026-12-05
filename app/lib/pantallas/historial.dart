import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../servicios/api.dart';
import '../servicios/reintento.dart';
import '../widgets/acciones_imagen.dart';
import '../widgets/marca.dart';
import 'feed.dart';

/// Historial de imágenes procesadas del usuario: filtro, resultado, estado y métricas GPU.
class PantallaHistorial extends StatefulWidget {
  const PantallaHistorial({super.key});

  @override
  State<PantallaHistorial> createState() => _PantallaHistorialState();
}

class _PantallaHistorialState extends State<PantallaHistorial> {
  late Future<List<Map<String, dynamic>>> _datos;

  @override
  void initState() {
    super.initState();
    _datos = conReintento(Api.historial);
    cambiosHistorial.addListener(_recargar);       // se recarga tras cada procesamiento
  }

  @override
  void dispose() {
    cambiosHistorial.removeListener(_recargar);
    super.dispose();
  }

  void _recargar() {
    // Llaves {}: con '=>' el callback devolvería el Future y setState lo rechaza
    if (mounted) setState(() { _datos = conReintento(Api.historial); });
  }

  String get _miUsuario {
    final u = Supabase.instance.client.auth.currentUser;
    final nombre = u?.userMetadata?['username'] as String?;
    return (nombre != null && nombre.isNotEmpty) ? nombre : (u?.email ?? '').split('@').first;
  }

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      onRefresh: () async {
        _recargar();
        await _datos.catchError((_) => <Map<String, dynamic>>[]);
      },
      child: FutureBuilder<List<Map<String, dynamic>>>(
        future: _datos,
        builder: (context, s) {
          if (s.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (s.hasError) {
            return ListView(children: [
              Padding(padding: const EdgeInsets.all(24), child: Text('No se pudo cargar el historial: ${s.error}')),
              Center(child: TextButton(onPressed: _recargar, child: const Text('Reintentar'))),
            ]);
          }
          final lista = s.data!;
          final publicadas = lista.where((e) => e['publicada'] == true).length;
          final filtros = lista.map((e) => e['filtro_nombre']).toSet().length;
          final correo = Supabase.instance.client.auth.currentUser?.email ?? '';
          final perfil = PerfilVisual.de(_miUsuario, correo);
          // Destacadas: la foto más reciente de cada filtro usado (como las historias destacadas)
          final destacadas = <String, String>{};
          for (final e in lista) {
            final url = e['url_resultado'] as String?;
            if (e['estado'] == 'completado' && url != null) destacadas.putIfAbsent('${e['filtro_nombre']}', () => url);
          }
          return CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              // Encabezado del perfil estilo Instagram (contadores reales; botones solo visuales)
              SliverToBoxAdapter(child: _Encabezado(
                usuario: _miUsuario,
                perfil: perfil,
                publicadas: publicadas,
                procesadas: lista.length,
                filtros: filtros,
                destacadas: destacadas,
              )),
              if (lista.isEmpty)
                const SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.all(32),
                    child: Text('Aún no has procesado imágenes.',
                        textAlign: TextAlign.center, style: TextStyle(color: Tema.textoSuave)),
                  ),
                )
              else
                // Cuadrícula de 3 columnas, como el perfil de Instagram
                SliverGrid(
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 3, mainAxisSpacing: 2, crossAxisSpacing: 2),
                  delegate: SliverChildBuilderDelegate(
                    (context, i) => _Item(datos: lista[i]),
                    childCount: lista.length,
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

void _soloVisual(BuildContext context) => ScaffoldMessenger.of(context)
    .showSnackBar(const SnackBar(content: Text('Opción solo visual'), duration: Duration(seconds: 1)));

class _Encabezado extends StatelessWidget {
  final String usuario;
  final PerfilVisual perfil;
  final int publicadas, procesadas, filtros;
  final Map<String, String> destacadas;

  const _Encabezado({
    required this.usuario,
    required this.perfil,
    required this.publicadas,
    required this.procesadas,
    required this.filtros,
    required this.destacadas,
  });

  @override
  Widget build(BuildContext context) {
    final boton = FilledButton.styleFrom(
      backgroundColor: Tema.borde,
      foregroundColor: Colors.white,
      minimumSize: const Size(0, 38),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Avatar, nombre y contadores
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Row(
            children: [
              AvatarAnillo(nombre: usuario, radio: 40, icono: perfil.icono),
              const SizedBox(width: 20),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(perfil.nombre, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 8),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        _Contador(valor: publicadas, texto: 'publicaciones'),
                        _Contador(valor: procesadas, texto: 'procesadas'),
                        _Contador(valor: filtros, texto: 'filtros'),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        // Biografía
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: Row(children: [
            Text(perfil.icono != null ? '💻 ' : '✨ '),
            Flexible(child: Text(perfil.bio)),
          ]),
        ),
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 2, 16, 0),
          child: Text('UPS · Computación Paralela', style: TextStyle(color: Tema.textoSuave, fontSize: 13)),
        ),
        // Botones (solo visuales)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
          child: Row(children: [
            Expanded(
                child: FilledButton(
                    style: boton, onPressed: () => _soloVisual(context), child: const Text('Editar perfil'))),
            const SizedBox(width: 6),
            Expanded(
                child: FilledButton(
                    style: boton,
                    onPressed: () => Navigator.push(
                        context, MaterialPageRoute(builder: (_) => const PantallaQuieroProbar())),
                    child: const Text('📍 Quiero probar'))),
            const SizedBox(width: 6),
            FilledButton(
                style: boton, onPressed: () => _soloVisual(context), child: const Icon(Icons.person_add_outlined, size: 20)),
          ]),
        ),
        // Historias destacadas: una por filtro usado
        SizedBox(
          height: 112,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(12, 14, 12, 0),
            children: [
              _Destacada(etiqueta: 'Nuevo', alTocar: () => _soloVisual(context)),
              for (final e in destacadas.entries) _Destacada(etiqueta: e.key, url: e.value),
            ],
          ),
        ),
        // Pestañas (solo la cuadrícula es real)
        const SizedBox(height: 6),
        const Divider(height: 1),
        Row(
          children: [
            Expanded(
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 10),
                decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: Colors.white, width: 1.5))),
                child: const Icon(Icons.grid_on),
              ),
            ),
            for (final icono in const [Icons.slow_motion_video, Icons.repeat, Icons.assignment_ind_outlined])
              Expanded(
                child: InkWell(
                  onTap: () => _soloVisual(context),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Icon(icono, color: Tema.textoSuave),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 2),
      ],
    );
  }
}

class _Destacada extends StatelessWidget {
  final String etiqueta;
  final String? url;
  final VoidCallback? alTocar;

  const _Destacada({required this.etiqueta, this.url, this.alTocar});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: alTocar,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Column(children: [
          Container(
            width: 66,
            height: 66,
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: Tema.borde, width: 1.5)),
            child: ClipOval(
              child: url == null
                  ? const ColoredBox(color: Tema.fondo, child: Icon(Icons.add, size: 30))
                  : Image.network(url!, fit: BoxFit.cover,
                      errorBuilder: (c, e, s) => const ColoredBox(color: Tema.superficie)),
            ),
          ),
          const SizedBox(height: 4),
          SizedBox(
            width: 70,
            child: Text(etiqueta,
                textAlign: TextAlign.center, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12)),
          ),
        ]),
      ),
    );
  }
}

class _Contador extends StatelessWidget {
  final int valor;
  final String texto;

  const _Contador({required this.valor, required this.texto});

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('$valor', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
      Text(texto, style: const TextStyle(fontSize: 13)),
    ]);
  }
}

class _Item extends StatelessWidget {
  final Map<String, dynamic> datos;

  const _Item({required this.datos});

  @override
  Widget build(BuildContext context) {
    final estado = datos['estado'] as String? ?? '';
    final completado = estado == 'completado';
    final url = (datos['url_resultado'] ?? datos['url_original']) as String?;
    return GestureDetector(
      onTap: () => _detalle(context, url),
      child: Stack(
        fit: StackFit.expand,
        children: [
          ColoredBox(
            color: Tema.superficie,
            child: url == null
                ? const Icon(Icons.image_not_supported, color: Tema.textoSuave)
                : Image.network(url, fit: BoxFit.cover,
                    errorBuilder: (c, e, s) => const Icon(Icons.broken_image, color: Tema.textoSuave)),
          ),
          if (!completado)          // en proceso (reloj) o fallida (rojo), con su estado
            Container(
              color: Colors.black87,
              alignment: Alignment.center,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                estado == 'procesando'
                    ? const Icon(Icons.hourglass_top, color: Tema.amarillo)
                    : const Icon(Icons.error_outline, color: Colors.redAccent),
                Text(estado, style: const TextStyle(fontSize: 11, color: Colors.white)),
              ]),
            ),
          if (datos['publicada'] == true)
            const Positioned(
              top: 6,
              right: 6,
              child: Icon(Icons.public, size: 18, color: Colors.white,
                  shadows: [Shadow(blurRadius: 4, color: Colors.black)]),
            ),
        ],
      ),
    );
  }

  void _detalle(BuildContext context, String? url) {
    showDialog<void>(
      context: context,
      builder: (_) => AlertDialog(
        title: Text('${datos['filtro_nombre']} ${fmtParametros(datos['parametros'])}'),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (url != null) Image.network(url, errorBuilder: (c, e, s) => const Icon(Icons.broken_image)),
              const SizedBox(height: 8),
              Text('Estado: ${datos['estado']}'),
              if (datos['codigo_error'] != null) Text('Error: ${datos['codigo_error']} — ${datos['mensaje_error']}'),
              if (datos['bloque_x'] != null) ...[
                Text('Bloque: ${datos['bloque_x']} × ${datos['bloque_y']} × ${datos['bloque_z']}'),
                Text('Grid: ${datos['grid_x']} × ${datos['grid_y']} × ${datos['grid_z']}'),
                Text('Lanzamientos: ${datos['lanzamientos']}'),
                Text('Hilos lanzados: ${fmtMiles(datos['hilos_totales'])}'),
                Text('Kernel: ${fmtMs(datos['tiempo_kernel_ms'])}'),
                Text('GPU total: ${fmtMs(datos['tiempo_gpu_ms'])}'),
                Text('Backend total: ${fmtMs(datos['tiempo_backend_ms'])}'),
                Text('GPU: ${datos['gpu']}'),
              ],
              Text('Fecha: ${datos['creado_en']}'),
              if (datos['estado'] == 'completado') ...[
                const SizedBox(height: 12),
                AccionesImagen(
                  solicitudId: '${datos['solicitud_id']}',
                  urlResultado: datos['url_resultado'] as String?,
                  publicada: datos['publicada'] == true,
                ),
              ],
            ],
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cerrar'))],
      ),
    );
  }
}
