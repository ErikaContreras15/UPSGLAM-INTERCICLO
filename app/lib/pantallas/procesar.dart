import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';

import '../servicios/api.dart';
import '../servicios/reintento.dart';
import '../widgets/acciones_imagen.dart';

/// Pantalla Procesar, estilo Instagram:
///   MODO CÁMARA: la cámara del celular a pantalla completa dentro de la app y, abajo, las
///     "bolitas" de los 6 filtros. Se desliza para elegir; la bolita del centro es el disparador.
///   MODO FOTO: la foto aparece YA con el filtro aplicado por la GPU (vista previa reducida por
///     /api/vista-previa: mismo kernel, no se guarda nada). Abajo, las mismas bolitas con
///     miniaturas de la foto (también de la GPU) para cambiar de filtro, el parámetro del filtro
///     y dos botones:
///       Guardar  -> procesa la foto completa en la GPU (/api/procesar: historial + métricas)
///                   y la guarda en la galería del celular
///       Publicar -> lo mismo y la publica en el feed con una descripción
/// El visor NO simula los filtros en el celular: todos los filtros se ejecutan en la GPU.
class PantallaProcesar extends StatefulWidget {
  /// true cuando la pestaña está visible: solo entonces se enciende la cámara.
  final bool activa;

  const PantallaProcesar({super.key, this.activa = true});

  @override
  State<PantallaProcesar> createState() => _PantallaProcesarState();
}

class _PantallaProcesarState extends State<PantallaProcesar> with WidgetsBindingObserver {
  static const _ladoMiniatura = 320;   // px del lado corto, para las miniaturas
  static const _ladoPrevia = 600;      // px del lado corto, para la vista previa grande (menos datos por WiFi)

  // ---- cámara ----
  List<CameraDescription> _camaras = [];
  int _camaraActual = 0;
  CameraController? _camara;
  String? _errorCamara;
  bool _disparando = false;

  // ---- filtros ----
  List<Filtro> _filtros = [];
  int _indiceFiltro = 0;
  final _paginas = PageController(viewportFraction: 0.22);
  int? _k;
  double _intensidad = 0.5;
  bool _cargandoFiltros = true;
  String? _errorFiltros;

  // ---- foto tomada ----
  File? _foto;
  Uint8List? _pngMini;
  Uint8List? _pngPrevia;
  final Map<String, Uint8List> _miniaturas = {};
  Uint8List? _vista;
  Map<String, dynamic>? _metricasVista;
  /// Vistas previas ya calculadas para ESTA foto: filtro|k|intensidad -> imagen y métricas.
  final Map<String, ({Uint8List imagen, Map<String, dynamic> metricas})> _cacheVistas = {};
  int _genFoto = 0;                     // invalida miniaturas de una foto anterior
  int _genVista = 0;                    // invalida vistas previas de un filtro o parámetro anterior
  bool _cargandoVista = false;

  // ---- guardar / publicar ----
  bool _procesando = false;
  Map<String, dynamic>? _resultado;     // resultado de /api/procesar para _claveResultado
  String? _claveResultado;
  bool _publicada = false;
  ApiException? _error;

  Filtro? get _filtro => _filtros.isEmpty ? null : _filtros[_indiceFiltro];
  String get _claveActual => '${_filtro?.id}|$_k|${_intensidad.toStringAsFixed(2)}';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _cargarFiltros();
    if (widget.activa) _encenderCamara();
  }

  @override
  void didUpdateWidget(PantallaProcesar viejo) {
    super.didUpdateWidget(viejo);
    // Se hace después del cuadro actual: aquí todavía se está construyendo la pantalla
    if (widget.activa && !viejo.activa) {
      if (_foto != null && _publicada) {
        // Ya se publicó esa foto: al volver a la pestaña se empieza de nuevo con la cámara
        WidgetsBinding.instance.addPostFrameCallback((_) => _volverACamara());
      } else if (_foto == null) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _encenderCamara());
      }
    }
    if (!widget.activa && viejo.activa) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _apagarCamara());
    }
  }

  /// La cámara se libera si la app pasa a segundo plano (otra app podría necesitarla).
  @override
  void didChangeAppLifecycleState(AppLifecycleState estado) {
    if (estado == AppLifecycleState.inactive || estado == AppLifecycleState.paused) {
      _apagarCamara();
    } else if (estado == AppLifecycleState.resumed && widget.activa && _foto == null) {
      _encenderCamara();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _camara?.dispose();
    _paginas.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------- cámara

  Future<void> _encenderCamara() async {
    if (_camara != null) return;
    try {
      if (_camaras.isEmpty) _camaras = await availableCameras();
      if (_camaras.isEmpty) {
        setState(() => _errorCamara = 'El celular no tiene cámaras disponibles.');
        return;
      }
      final ctrl = CameraController(
        _camaras[_camaraActual],
        // ~1920x1080 sube rápido; con "Reducir fotos" apagado se usa la resolución máxima
        Api.reducirFotos ? ResolutionPreset.veryHigh : ResolutionPreset.max,
        enableAudio: false,
      );
      _camara = ctrl;
      await ctrl.initialize();
      if (mounted) setState(() => _errorCamara = null);
    } on CameraException catch (e) {
      _camara = null;
      if (mounted) {
        setState(() => _errorCamara = e.code == 'CameraAccessDenied'
            ? 'Sin permiso de cámara. Actívalo en Ajustes del celular > Apps > UPSGlam > Permisos.'
            : 'No se pudo abrir la cámara: ${e.description ?? e.code}');
      }
    }
  }

  /// Primero se quita el visor de la pantalla y, al terminar ese cuadro, se libera la cámara
  /// (así el visor nunca se dibuja con una cámara ya liberada).
  Future<void> _apagarCamara() async {
    final ctrl = _camara;
    if (ctrl == null) return;
    _camara = null;
    if (mounted) {
      setState(() {});
      await WidgetsBinding.instance.endOfFrame;
    }
    await ctrl.dispose();
  }

  Future<void> _cambiarCamara() async {
    if (_camaras.length < 2) return;
    _camaraActual = (_camaraActual + 1) % _camaras.length;
    await _apagarCamara();
    await _encenderCamara();
  }

  /// Toca la bolita del centro: toma la foto y pasa al modo foto con ese filtro.
  Future<void> _disparar() async {
    final ctrl = _camara;
    if (ctrl == null || !ctrl.value.isInitialized || _disparando || _filtro == null) return;
    setState(() => _disparando = true);
    try {
      final tomada = await ctrl.takePicture();
      final bytes = await tomada.readAsBytes();
      final gen = ++_genFoto;
      _genVista++;
      setState(() {
        _foto = File(tomada.path);
        _pngMini = null;
        _pngPrevia = null;
        _miniaturas.clear();
        _vista = null;
        _metricasVista = null;
        _cacheVistas.clear();
        _resultado = null;
        _claveResultado = null;
        _publicada = false;
        _error = null;
        _fijarParametros(_filtro!);
      });
      await _apagarCamara();             // en modo foto la cámara no se usa
      final mini = await _reducir(bytes, _ladoMiniatura);
      final previa = await _reducir(bytes, _ladoPrevia);
      if (!mounted || gen != _genFoto) return;
      setState(() {
        _pngMini = mini;
        _pngPrevia = previa;
      });
      _actualizarVista();
      _generarMiniaturas(gen);
    } on CameraException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('No se pudo tomar la foto: ${e.description ?? e.code}')));
      }
    } finally {
      if (mounted) setState(() => _disparando = false);
    }
  }

  /// Vuelve a la cámara (descarta la foto actual).
  void _volverACamara() {
    _genFoto++;
    _genVista++;
    setState(() {
      _foto = null;
      _vista = null;
      _metricasVista = null;
      _cacheVistas.clear();
      _miniaturas.clear();          // las bolitas vuelven a mostrar solo el nombre del filtro
      _pngMini = null;
      _pngPrevia = null;
      _resultado = null;
      _claveResultado = null;
      _publicada = false;
      _cargandoVista = false;
      _error = null;
    });
    _encenderCamara();
  }

  // ---------------------------------------------------------------- filtros y vistas previas

  Future<void> _cargarFiltros() async {
    setState(() {
      _cargandoFiltros = true;
      _errorFiltros = null;
    });
    try {
      final lista = await conReintento(Api.filtros);
      if (!mounted) return;
      setState(() {
        _filtros = lista;
        _indiceFiltro = 0;
        if (lista.isNotEmpty) _fijarParametros(lista.first);
      });
    } catch (e) {
      if (mounted) setState(() => _errorFiltros = e.toString());
    } finally {
      if (mounted) setState(() => _cargandoFiltros = false);
    }
  }

  void _fijarParametros(Filtro f) {
    _k = f.usaK ? f.kPorDefecto : null;
    if (f.usaIntensidad) _intensidad = f.intensidadPorDefecto;
  }

  void _elegirFiltro(int i) {
    if (i == _indiceFiltro) return;
    setState(() {
      _indiceFiltro = i;
      _fijarParametros(_filtros[i]);
      _error = null;
      _vista = null;            // mientras llega la nueva vista se ve la original, no el filtro anterior
      _metricasVista = null;
    });
    if (_foto != null) _actualizarVista();
  }

  /// Reduce la foto con el decodificador del propio Flutter y la entrega como PNG.
  static Future<Uint8List> _reducir(Uint8List bytes, int ladoCorto) async {
    final original = await ui.instantiateImageCodec(bytes);
    final img = (await original.getNextFrame()).image;
    final ancho = img.width, alto = img.height;
    img.dispose();
    final escala = ladoCorto / (ancho < alto ? ancho : alto);
    final codec = await ui.instantiateImageCodec(bytes,
        targetWidth: escala < 1 ? (ancho * escala).round() : null);
    final reducida = (await codec.getNextFrame()).image;
    final datos = await reducida.toByteData(format: ui.ImageByteFormat.png);
    reducida.dispose();
    return datos!.buffer.asUint8List();
  }

  /// Una miniatura por filtro, UNA A LA VEZ: así nunca se llena la cola de la GPU (máx. 4 en espera).
  Future<void> _generarMiniaturas(int gen) async {
    for (final f in _filtros) {
      if (!mounted || gen != _genFoto || _pngMini == null) return;
      try {
        final r = await Api.vistaPrevia(_pngMini!, f,
            k: f.usaK ? f.kPorDefecto : null, intensidad: f.usaIntensidad ? f.intensidadPorDefecto : null);
        if (mounted && gen == _genFoto) setState(() => _miniaturas[f.id] = r['imagen'] as Uint8List);
      } catch (_) {
        // sin miniatura: la bolita muestra el ícono del filtro
      }
    }
  }

  /// Vista previa grande del filtro elegido con los parámetros actuales (GPU).
  Future<void> _actualizarVista() async {
    final f = _filtro;
    if (f == null || _pngPrevia == null) return;
    final gen = ++_genVista;
    final clave = '${f.id}|$_k|${_intensidad.toStringAsFixed(2)}';
    final guardada = _cacheVistas[clave];
    if (guardada != null) {              // ya se calculó: se muestra al instante, sin ir a la GPU
      setState(() {
        _vista = guardada.imagen;
        _metricasVista = guardada.metricas;
        _cargandoVista = false;
      });
      return;
    }
    setState(() => _cargandoVista = true);
    try {
      final r = await Api.vistaPrevia(_pngPrevia!, f, k: _k, intensidad: _intensidad);
      if (!mounted || gen != _genVista) return;
      final imagen = r['imagen'] as Uint8List;
      final metricas = Map<String, dynamic>.from((r['metricas'] ?? {}) as Map);
      _cacheVistas[clave] = (imagen: imagen, metricas: metricas);
      setState(() {
        _vista = imagen;
        _metricasVista = metricas;
      });
    } on ApiException catch (e) {
      if (mounted && gen == _genVista) {
        setState(() {
          _error = e;
          _vista = null;
          _metricasVista = null;
        });
      }
    } catch (e) {
      if (mounted && gen == _genVista) {
        setState(() {
          _error = ApiException(0, 'error', e.toString());
          _vista = null;
          _metricasVista = null;
        });
      }
    } finally {
      if (mounted && gen == _genVista) setState(() => _cargandoVista = false);
    }
  }

  // ---------------------------------------------------------------- guardar y publicar

  /// Procesa la foto COMPLETA en la GPU (/api/procesar) si aún no se hizo con este filtro y
  /// estos parámetros. Queda en el historial con sus métricas. Devuelve null si falló.
  Future<Map<String, dynamic>?> _asegurarProcesado() async {
    if (_resultado != null && _claveResultado == _claveActual) return _resultado;
    try {
      final r = await Api.procesar(_foto!, _filtro!, k: _k, intensidad: _intensidad);
      setState(() {
        _resultado = r;
        _claveResultado = _claveActual;
        _publicada = false;
      });
      cambiosHistorial.value++;
      return r;
    } on ApiException catch (e) {
      setState(() => _error = e);
      cambiosHistorial.value++;          // los fallos también quedan en el historial
    } catch (e) {
      setState(() => _error = ApiException(0, 'error', e.toString()));
    }
    return null;
  }

  void _aviso(String texto) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(texto)));

  Future<void> _guardar() async {
    // Prevención de envíos duplicados: los botones quedan deshabilitados mientras se procesa
    if (_procesando || _foto == null || _filtro == null) return;
    setState(() {
      _procesando = true;
      _error = null;
    });
    try {
      final r = await _asegurarProcesado();
      if (r == null || !mounted) return;
      final error = await guardarEnGaleria(r['url_resultado'] as String, '${r['solicitud_id']}');
      if (mounted) _aviso(error ?? 'Guardada en tu historial y en la galería');
    } finally {
      if (mounted) setState(() => _procesando = false);
    }
  }

  Future<void> _publicar() async {
    if (_procesando || _foto == null || _filtro == null) return;
    final descripcion = await pedirTexto(context,
        titulo: 'Publicar en el feed', pista: 'Escribe una descripción (opcional)', maximo: 500);
    if (descripcion == null || !mounted) return;   // canceló
    setState(() {
      _procesando = true;
      _error = null;
    });
    try {
      final r = await _asegurarProcesado();
      if (r == null || !mounted) return;
      await Api.publicar('${r['solicitud_id']}', descripcion);
      setState(() => _publicada = true);
      cambiosFeed.value++;
      cambiosHistorial.value++;
      if (mounted) _aviso('Publicada en el feed');
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e);
    } catch (e) {
      if (mounted) setState(() => _error = ApiException(0, 'error', e.toString()));
    } finally {
      if (mounted) setState(() => _procesando = false);
    }
  }

  // ---------------------------------------------------------------- interfaz

  @override
  Widget build(BuildContext context) {
    if (_cargandoFiltros && _filtros.isEmpty) return const Center(child: CircularProgressIndicator());
    if (_errorFiltros != null && _filtros.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: _Aviso(
            texto: 'No se pudieron cargar los filtros: $_errorFiltros',
            accion: TextButton(onPressed: _cargarFiltros, child: const Text('Reintentar')),
          ),
        ),
      );
    }
    return _foto == null ? _modoCamara(context) : _modoFoto(context);
  }

  /// Visor a pantalla completa + bolitas de filtros (la del centro dispara).
  Widget _modoCamara(BuildContext context) {
    final ctrl = _camara;
    final lista = ctrl != null && ctrl.value.isInitialized;
    return Container(
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (lista)
            ClipRect(
              child: FittedBox(
                fit: BoxFit.cover,
                child: SizedBox(
                  width: 1,
                  height: ctrl.value.aspectRatio,      // el visor de Android viene en horizontal
                  child: CameraPreview(ctrl),
                ),
              ),
            )
          else
            Center(
              child: _errorCamara != null
                  ? SingleChildScrollView(
                      padding: const EdgeInsets.all(24),
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        Text(_errorCamara!, style: const TextStyle(color: Colors.white), textAlign: TextAlign.center),
                        const SizedBox(height: 12),
                        FilledButton(onPressed: _encenderCamara, child: const Text('Reintentar')),
                      ]),
                    )
                  : const CircularProgressIndicator(),
            ),
          if (_camaras.length > 1)
            Positioned(
              right: 16,
              top: 16,
              child: IconButton.filledTonal(
                tooltip: 'Cambiar de cámara',
                onPressed: _disparando ? null : _cambiarCamara,
                icon: const Icon(Icons.cameraswitch),
              ),
            ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 16,
            child: Column(
              children: [
                Text(
                  _filtro?.nombre ?? '',
                  style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w600,
                      shadows: [Shadow(blurRadius: 4)]),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  height: 92,
                  child: PageView.builder(
                    controller: _paginas,
                    itemCount: _filtros.length,
                    onPageChanged: (i) => setState(() {
                      _indiceFiltro = i;
                      _fijarParametros(_filtros[i]);
                    }),
                    itemBuilder: (context, i) {
                      final centro = i == _indiceFiltro;
                      return Center(
                        child: _Bolita(
                          filtro: _filtros[i],
                          tamano: centro ? 80 : 58,
                          disparador: centro,
                          ocupado: centro && _disparando,
                          onTap: () => centro
                              ? _disparar()
                              : _paginas.animateToPage(i,
                                  duration: const Duration(milliseconds: 250), curve: Curves.easeOut),
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 4),
                const Text('Desliza para elegir el filtro · toca el círculo para tomar la foto',
                    style: TextStyle(color: Colors.white70, fontSize: 12, shadows: [Shadow(blurRadius: 4)])),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Foto con el filtro de la GPU + bolitas con miniaturas + parámetro + Guardar / Publicar.
  Widget _modoFoto(BuildContext context) {
    final f = _filtro!;
    final ocupado = _procesando;
    final resultadoActual = _resultado != null && _claveResultado == _claveActual ? _resultado : null;
    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        AspectRatio(
          aspectRatio: 3 / 4,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Container(
                color: Colors.black,
                child: _vista != null
                    ? Image.memory(_vista!, fit: BoxFit.contain, gaplessPlayback: true)
                    : Image.file(_foto!, fit: BoxFit.contain),
              ),
              if (_cargandoVista)
                const Align(alignment: Alignment.topCenter, child: LinearProgressIndicator()),
              Positioned(
                left: 12,
                top: 12,
                child: IconButton.filledTonal(
                  tooltip: 'Volver a la cámara',
                  onPressed: ocupado ? null : _volverACamara,
                  icon: const Icon(Icons.close),
                ),
              ),
              Positioned(
                right: 12,
                top: 12,
                child: Chip(visualDensity: VisualDensity.compact, label: Text(f.nombre)),
              ),
              if (_metricasVista != null)
                Positioned(              // abajo, para no tapar el logo UPS (centrado arriba)
                  left: 12,
                  bottom: 12,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(8)),
                    child: Text(
                      'Vista previa GPU · kernel ${fmtMs(_metricasVista!['tiempo_kernel_ms'])} · '
                      '${fmtMiles(_metricasVista!['hilos_totales'])} hilos',
                      style: const TextStyle(color: Colors.white, fontSize: 12),
                    ),
                  ),
                ),
            ],
          ),
        ),

        // Bolitas con miniaturas de la foto en cada filtro (GPU)
        SizedBox(
          height: 104,
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            itemCount: _filtros.length,
            itemBuilder: (context, i) => Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Column(
                children: [
                  _Bolita(
                    filtro: _filtros[i],
                    tamano: 62,
                    seleccionada: i == _indiceFiltro,
                    miniatura: _miniaturas[_filtros[i].id],
                    ocupado: _pngMini != null && !_miniaturas.containsKey(_filtros[i].id),
                    onTap: ocupado ? null : () => _elegirFiltro(i),
                  ),
                  const SizedBox(height: 4),
                  Text(_filtros[i].nombre,
                      style: TextStyle(
                          fontSize: 12, fontWeight: i == _indiceFiltro ? FontWeight.w700 : FontWeight.w400)),
                ],
              ),
            ),
          ),
        ),

        // Descripción del filtro elegido
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(f.descripcion, style: Theme.of(context).textTheme.bodySmall),
              // Sin controles de tamaño ni intensidad: cada filtro usa sus valores por defecto.
            ],
          ),
        ),

        // Guardar y Publicar
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: ocupado ? null : _guardar,
                  icon: const Icon(Icons.download),
                  label: const Text('Guardar'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton.icon(
                  onPressed: ocupado || (_publicada && resultadoActual != null) ? null : _publicar,
                  icon: Icon(_publicada && resultadoActual != null ? Icons.check : Icons.send),
                  label: Text(_publicada && resultadoActual != null ? 'Publicada' : 'Publicar'),
                ),
              ),
            ],
          ),
        ),
        if (ocupado)
          const Padding(
            padding: EdgeInsets.all(16),
            child: Column(children: [
              LinearProgressIndicator(),
              SizedBox(height: 4),
              Text('Procesando la foto completa en la GPU y guardando el resultado…', textAlign: TextAlign.center),
            ]),
          ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: _Aviso(
                texto: '${_error!.mensaje}\n(${_error!.codigo}'
                    '${_error!.estadoHttp > 0 ? ', HTTP ${_error!.estadoHttp}' : ''})'),
          ),
        if (resultadoActual != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: _Resultado(datos: resultadoActual, acciones: false),
          ),
      ],
    );
  }
}

/// Bolita de filtro: miniatura de la GPU (o ícono), borde blanco si es el disparador.
class _Bolita extends StatelessWidget {
  final Filtro filtro;
  final double tamano;
  final bool disparador;
  final bool seleccionada;
  final bool ocupado;
  final Uint8List? miniatura;
  final VoidCallback? onTap;

  const _Bolita({
    required this.filtro,
    required this.tamano,
    this.disparador = false,
    this.seleccionada = false,
    this.ocupado = false,
    this.miniatura,
    this.onTap,
  });

  static IconData icono(String id) => switch (id) {
        'media' => Icons.blur_on,
        'nitidez' => Icons.center_focus_strong,
        'laplaciano' => Icons.gesture,
        'remolino' => Icons.cyclone,
        'cartoon' => Icons.brush,
        'ups' => Icons.school,
        _ => Icons.auto_awesome,
      };

  @override
  Widget build(BuildContext context) {
    final colores = Theme.of(context).colorScheme;
    final borde = disparador ? Colors.white : (seleccionada ? colores.primary : Colors.white54);
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        width: tamano,
        height: tamano,
        padding: EdgeInsets.all(disparador ? 5 : 3),
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: borde, width: disparador || seleccionada ? 4 : 2),
        ),
        child: ClipOval(
          child: miniatura != null
              ? Image.memory(miniatura!, fit: BoxFit.cover, gaplessPlayback: true)
              : Container(
                  color: disparador ? Colors.white24 : colores.surfaceContainerHighest,
                  child: Center(
                    child: ocupado
                        ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                        : Icon(icono(filtro.id), color: disparador ? Colors.white : null),
                  ),
                ),
        ),
      ),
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
  final bool acciones;

  const _Resultado({required this.datos, this.acciones = true});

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
                // Estado siempre visible (lo pide la rúbrica); métricas GPU en "Detalles"
                Row(
                  children: [
                    const Icon(Icons.check_circle, color: Colors.green, size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text('Completado · ${datos['filtro']} ${fmtParametros(datos['parametros'])}',
                          style: Theme.of(context).textTheme.titleSmall),
                    ),
                  ],
                ),
                Theme(
                  data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                  child: ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    childrenPadding: const EdgeInsets.only(bottom: 8),
                    leading: const Icon(Icons.memory),
                    title: const Text('Detalles del procesamiento en GPU'),
                    children: [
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
                const SizedBox(height: 4),
                if (acciones && datos['solicitud_id'] != null)
                  AccionesImagen(
                    key: ValueKey(datos['solicitud_id']),
                    solicitudId: '${datos['solicitud_id']}',
                    urlResultado: datos['url_resultado'] as String?,
                  ),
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
