import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../servicios/api.dart';

/// Cargar imagen -> elegir filtro y parámetros -> procesar en GPU -> ver original, resultado y métricas.
class PantallaProcesar extends StatefulWidget {
  const PantallaProcesar({super.key});

  @override
  State<PantallaProcesar> createState() => _PantallaProcesarState();
}

class _PantallaProcesarState extends State<PantallaProcesar> {
  File? _imagen;
  List<Filtro> _filtros = [];
  Filtro? _filtro;
  int? _k;
  double _intensidad = 0.6;
  bool _cargandoFiltros = true;
  bool _procesando = false;
  String? _errorFiltros;
  ApiException? _error;
  Map<String, dynamic>? _resultado;

  @override
  void initState() {
    super.initState();
    _cargarFiltros();
  }

  Future<void> _cargarFiltros() async {
    setState(() {
      _cargandoFiltros = true;
      _errorFiltros = null;
    });
    try {
      final lista = await Api.filtros();
      setState(() {
        _filtros = lista;
        if (lista.isNotEmpty) _elegir(lista.first);
      });
    } catch (e) {
      setState(() => _errorFiltros = e.toString());
    } finally {
      if (mounted) setState(() => _cargandoFiltros = false);
    }
  }

  void _elegir(Filtro f) {
    _filtro = f;
    _k = f.usaK ? f.kPorDefecto : null;
    if (f.usaIntensidad) _intensidad = f.intensidadPorDefecto;
  }

  Future<void> _seleccionar(ImageSource origen) async {
    final reducir = Api.reducirFotos;
    final foto = await ImagePicker().pickImage(
      source: origen,
      maxWidth: reducir ? 2048 : null,
      maxHeight: reducir ? 2048 : null,
      imageQuality: reducir ? 92 : null,
    );
    if (foto == null) return;
    setState(() {
      _imagen = File(foto.path);
      _resultado = null;
      _error = null;
    });
  }

  Future<void> _procesar() async {
    // Prevención de envíos duplicados: el botón queda deshabilitado mientras se procesa
    if (_procesando || _imagen == null || _filtro == null) return;
    setState(() {
      _procesando = true;
      _error = null;
      _resultado = null;
    });
    try {
      final r = await Api.procesar(_imagen!, _filtro!, k: _k, intensidad: _intensidad);
      setState(() => _resultado = r);
      cambiosHistorial.value++;
    } on ApiException catch (e) {
      setState(() => _error = e);
      cambiosHistorial.value++;          // los fallos también quedan en el historial
    } catch (e) {
      setState(() => _error = ApiException(0, 'error', e.toString()));
    } finally {
      if (mounted) setState(() => _procesando = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colores = Theme.of(context).colorScheme;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        // 1. Imagen
        Card(
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              AspectRatio(
                aspectRatio: 4 / 3,
                child: _imagen == null
                    ? Container(
                        color: colores.surfaceContainerHighest,
                        child: const Center(child: Icon(Icons.add_photo_alternate, size: 64)),
                      )
                    : Image.file(_imagen!, fit: BoxFit.cover),
              ),
              Padding(
                padding: const EdgeInsets.all(8),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    TextButton.icon(
                      onPressed: _procesando ? null : () => _seleccionar(ImageSource.gallery),
                      icon: const Icon(Icons.photo_library),
                      label: const Text('Galería'),
                    ),
                    TextButton.icon(
                      onPressed: _procesando ? null : () => _seleccionar(ImageSource.camera),
                      icon: const Icon(Icons.photo_camera),
                      label: const Text('Cámara'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),

        // 2. Filtro y parámetros
        Text('Filtro', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        if (_cargandoFiltros) const LinearProgressIndicator(),
        if (_errorFiltros != null)
          _Aviso(
            texto: 'No se pudieron cargar los filtros: $_errorFiltros',
            accion: TextButton(onPressed: _cargarFiltros, child: const Text('Reintentar')),
          ),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final f in _filtros)
              ChoiceChip(
                label: Text(f.nombre),
                avatar: f.id == 'ups' ? const Icon(Icons.school, size: 18) : null,
                selected: _filtro?.id == f.id,
                onSelected: _procesando ? null : (_) => setState(() => _elegir(f)),
              ),
          ],
        ),
        if (_filtro != null) ...[
          const SizedBox(height: 8),
          Text(_filtro!.descripcion, style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 8),
          if (_filtro!.usaK && _filtro!.valoresK.length > 1)
            Row(
              children: [
                const Text('Máscara: '),
                const SizedBox(width: 8),
                DropdownButton<int>(
                  value: _k,
                  items: [
                    for (final k in _filtro!.valoresK) DropdownMenuItem(value: k, child: Text('$k×$k')),
                  ],
                  onChanged: _procesando ? null : (v) => setState(() => _k = v),
                ),
              ],
            ),
          if (_filtro!.usaK && _filtro!.valoresK.length == 1)
            Text('Máscara: ${_filtro!.valoresK.first}×${_filtro!.valoresK.first}'),
          if (_filtro!.usaIntensidad)
            Row(
              children: [
                Text('Intensidad ${_intensidad.toStringAsFixed(2)}'),
                Expanded(
                  child: Slider(
                    value: _intensidad,
                    min: _filtro!.intensidadMin,
                    max: _filtro!.intensidadMax,
                    divisions: 20,
                    onChanged: _procesando ? null : (v) => setState(() => _intensidad = v),
                  ),
                ),
              ],
            ),
        ],
        const SizedBox(height: 12),

        // 3. Procesar
        FilledButton.icon(
          onPressed: (_procesando || _imagen == null || _filtro == null) ? null : _procesar,
          icon: const Icon(Icons.memory),
          label: Text(_procesando ? 'Procesando…' : 'Procesar en GPU'),
        ),
        if (_procesando) ...[
          const SizedBox(height: 8),
          const LinearProgressIndicator(),
          const SizedBox(height: 4),
          const Text('Subiendo la imagen, procesando en la GPU y guardando el resultado…',
              textAlign: TextAlign.center),
        ],

        // 4. Error o resultado
        if (_error != null)
          _Aviso(texto: '${_error!.mensaje}\n(${_error!.codigo}${_error!.estadoHttp > 0 ? ', HTTP ${_error!.estadoHttp}' : ''})'),
        if (_resultado != null) _Resultado(datos: _resultado!),
      ],
    );
  }
}

class _Aviso extends StatelessWidget {
  final String texto;
  final Widget? accion;

  const _Aviso({required this.texto, this.accion});

  @override
  Widget build(BuildContext context) {
    final colores = Theme.of(context).colorScheme;
    return Card(
      color: colores.errorContainer,
      margin: const EdgeInsets.symmetric(vertical: 12),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            Icon(Icons.error_outline, color: colores.onErrorContainer),
            const SizedBox(width: 12),
            Expanded(child: Text(texto, style: TextStyle(color: colores.onErrorContainer))),
            if (accion != null) accion!,
          ],
        ),
      ),
    );
  }
}

/// Original y resultado lado a lado, y las métricas GPU de la solicitud.
class _Resultado extends StatelessWidget {
  final Map<String, dynamic> datos;

  const _Resultado({required this.datos});

  @override
  Widget build(BuildContext context) {
    final m = Map<String, dynamic>.from((datos['metricas'] ?? {}) as Map);
    final t = Map<String, dynamic>.from((datos['tiempos'] ?? {}) as Map);
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 12),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: _Imagen(url: datos['url_original'] as String?, titulo: 'Original')),
              Expanded(child: _Imagen(url: datos['url_resultado'] as String?, titulo: 'Resultado')),
            ],
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Completado en la GPU', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 8),
                _fila('Filtro', '${datos['filtro']} ${fmtParametros(datos['parametros'])}'),
                _fila('Imagen', '${datos['ancho']} × ${datos['alto']} px'),
                _fila('Bloque', '${(m['bloque'] as List?)?.join(' × ') ?? '—'}'),
                _fila('Grid', '${(m['grid'] as List?)?.join(' × ') ?? '—'}'),
                _fila('Lanzamientos', '${m['lanzamientos'] ?? '—'}'),
                _fila('Hilos lanzados', fmtMiles(m['hilos_totales'])),
                _fila('Kernel (eventos CUDA)', fmtMs(m['tiempo_kernel_ms'])),
                _fila('GPU: copias + kernel', fmtMs(m['tiempo_gpu_ms'])),
                _fila('Servicio GPU total', fmtMs(t['servidor_total'])),
                _fila('Backend total', fmtMs(t['backend_total'])),
                _fila('GPU', '${datos['gpu'] ?? '—'}'),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _fila(String etiqueta, String valor) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          children: [
            Expanded(child: Text(etiqueta)),
            Text(valor, style: const TextStyle(fontWeight: FontWeight.w600)),
          ],
        ),
      );
}

class _Imagen extends StatelessWidget {
  final String? url;
  final String titulo;

  const _Imagen({required this.url, required this.titulo});

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        AspectRatio(
          aspectRatio: 1,
          child: url == null
              ? const Center(child: Icon(Icons.image_not_supported))
              : Image.network(
                  url!,
                  fit: BoxFit.cover,
                  loadingBuilder: (c, child, progreso) =>
                      progreso == null ? child : const Center(child: CircularProgressIndicator()),
                  errorBuilder: (c, e, s) => const Center(child: Icon(Icons.broken_image)),
                ),
        ),
        Padding(padding: const EdgeInsets.all(4), child: Text(titulo)),
      ],
    );
  }
}
