import 'package:flutter/material.dart';

import '../servicios/api.dart';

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
    _datos = Api.historial();
    cambiosHistorial.addListener(_recargar);       // se recarga tras cada procesamiento
  }

  @override
  void dispose() {
    cambiosHistorial.removeListener(_recargar);
    super.dispose();
  }

  void _recargar() {
    if (mounted) setState(() => _datos = Api.historial());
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
          if (lista.isEmpty) {
            return ListView(children: const [
              Padding(padding: EdgeInsets.all(24), child: Text('Aún no has procesado imágenes.')),
            ]);
          }
          return ListView.separated(
            itemCount: lista.length,
            separatorBuilder: (_, __) => const Divider(height: 1),
            itemBuilder: (context, i) => _Item(datos: lista[i]),
          );
        },
      ),
    );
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
    final detalle = completado
        ? '${datos['ancho']}×${datos['alto']} · kernel ${fmtMs(datos['tiempo_kernel_ms'])} · '
            '${fmtMiles(datos['hilos_totales'])} hilos'
        : '${datos['codigo_error'] ?? ''} ${datos['mensaje_error'] ?? ''}';
    return ListTile(
      leading: ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: SizedBox(
          width: 56,
          height: 56,
          child: url == null
              ? const Icon(Icons.image_not_supported)
              : Image.network(url, fit: BoxFit.cover,
                  errorBuilder: (c, e, s) => const Icon(Icons.broken_image)),
        ),
      ),
      title: Text('${datos['filtro_nombre']} ${fmtParametros(datos['parametros'])}'),
      subtitle: Text(detalle, maxLines: 2, overflow: TextOverflow.ellipsis),
      trailing: Chip(
        label: Text(estado),
        backgroundColor: completado ? Colors.green.shade100 : Colors.red.shade100,
      ),
      onTap: () => _detalle(context, url),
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
            ],
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cerrar'))],
      ),
    );
  }
}
