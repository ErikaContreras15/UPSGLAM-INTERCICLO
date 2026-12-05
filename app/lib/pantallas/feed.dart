import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../servicios/api.dart';
import '../servicios/reintento.dart';
import '../widgets/acciones_imagen.dart';
import '../widgets/marca.dart';
import 'comentarios.dart';

/// Pestaña Feed: publicaciones de todos los usuarios, de la más nueva a la más vieja.
class PantallaFeed extends StatelessWidget {
  const PantallaFeed({super.key});

  @override
  Widget build(BuildContext context) => const ListaFeed();
}

/// Perfil de un usuario: el mismo feed filtrado por autor.
class PantallaPerfil extends StatelessWidget {
  final String usuarioId;
  final String username;

  const PantallaPerfil({super.key, required this.usuarioId, required this.username});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(username)),
      body: ListaFeed(autor: usuarioId),
    );
  }
}

/// Lista paginada de publicaciones con likes y comentarios EN TIEMPO REAL.
///
/// Tiempo real: la app se suscribe con Supabase Realtime a los cambios de las tablas
/// 'likes' y 'comentarios'. Cuando llega un cambio de una publicación visible, se pide
/// esa publicación al backend para mostrar los contadores actualizados.
/// Las escrituras siguen pasando por el backend (la app nunca escribe directo en la base).
class ListaFeed extends StatefulWidget {
  final String? autor;

  const ListaFeed({super.key, this.autor});

  @override
  State<ListaFeed> createState() => _ListaFeedState();
}

class _ListaFeedState extends State<ListaFeed> {
  static const _porPagina = 10;

  final _items = <Map<String, dynamic>>[];
  final _scroll = ScrollController();
  final _pendientes = <String>{};
  Timer? _espera;
  RealtimeChannel? _canal;
  bool _cargando = false;
  bool _hayMas = true;
  bool _listo = false; // ya terminó la primera carga
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _cargar(reiniciar: true));
    _scroll.addListener(() {
      if (_scroll.position.pixels > _scroll.position.maxScrollExtent - 600) _cargar();
    });
    cambiosFeed.addListener(_alCambiar);
    _suscribir();
  }

  @override
  void dispose() {
    cambiosFeed.removeListener(_alCambiar);
    _espera?.cancel();
    if (_canal != null) Supabase.instance.client.removeChannel(_canal!);
    _scroll.dispose();
    super.dispose();
  }

  void _alCambiar() => _cargar(reiniciar: true);

  void _suscribir() {
    final cliente = Supabase.instance.client;
    _canal = cliente
        .channel('feed-${widget.autor ?? 'todos'}-${DateTime.now().millisecondsSinceEpoch}')
        .onPostgresChanges(
            event: PostgresChangeEvent.all, schema: 'public', table: 'likes', callback: _alCambioRemoto)
        .onPostgresChanges(
            event: PostgresChangeEvent.all, schema: 'public', table: 'comentarios', callback: _alCambioRemoto)
        .onPostgresChanges(
            event: PostgresChangeEvent.all, schema: 'public', table: 'reacciones', callback: _alCambioRemoto)
        .subscribe();
  }

  /// Junta los cambios que llegan seguidos (300 ms) y refresca solo las publicaciones afectadas.
  void _alCambioRemoto(PostgresChangePayload p) {
    final id = (p.newRecord['publicacion_id'] ?? p.oldRecord['publicacion_id'])?.toString();
    if (id == null) {
      // Un comentario borrado solo trae su id: se refrescan todas las visibles.
      _pendientes.addAll(_items.map((e) => e['id'] as String));
    } else if (_items.any((e) => e['id'] == id)) {
      _pendientes.add(id);
    }
    _espera?.cancel();
    _espera = Timer(const Duration(milliseconds: 300), _refrescarPendientes);
  }

  Future<void> _refrescarPendientes() async {
    final ids = _pendientes.toList();
    _pendientes.clear();
    for (final id in ids) {
      try {
        final nueva = await Api.publicacion(id);
        final i = _items.indexWhere((e) => e['id'] == id);
        if (i >= 0 && mounted) setState(() => _items[i] = conMismaImagen(_items[i], nueva));
      } on ApiException catch (e) {
        if (e.estadoHttp == 404 && mounted) setState(() => _items.removeWhere((x) => x['id'] == id));
      } catch (_) {/* se reintentará con el siguiente cambio o al recargar */}
    }
  }

  Future<void> _cargar({bool reiniciar = false}) async {
    if (_cargando || (!reiniciar && !_hayMas)) return;
    setState(() {
      _cargando = true;
      if (reiniciar) _error = null;
    });
    try {
      final antes = reiniciar || _items.isEmpty ? null : _items.last['creado_en'] as String?;
      final pagina = await conReintento(() => Api.feed(autor: widget.autor, antes: antes, limite: _porPagina));
      if (!mounted) return;
      setState(() {
        if (reiniciar) _items.clear();
        _items.addAll(pagina);
        _hayMas = pagina.length == _porPagina;
      });
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) {
        setState(() {
          _cargando = false;
          _listo = true;
        });
      }
    }
  }

  void _reemplazar(Map<String, dynamic> pub) {
    final i = _items.indexWhere((e) => e['id'] == pub['id']);
    if (i >= 0) setState(() => _items[i] = conMismaImagen(_items[i], pub));
  }

  void _quitar(String id) => setState(() => _items.removeWhere((e) => e['id'] == id));

  @override
  Widget build(BuildContext context) {
    if (_items.isEmpty && (_cargando || !_listo)) return const Center(child: CircularProgressIndicator());
    return RefreshIndicator(
      onRefresh: () => _cargar(reiniciar: true),
      child: ListView.builder(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        itemCount: _items.length + 1,
        itemBuilder: (context, i) {
          if (i < _items.length) {
            return TarjetaPublicacion(
              datos: _items[i],
              enPerfil: widget.autor != null,
              alCambiar: _reemplazar,
              alBorrar: _quitar,
            );
          }
          // Pie de la lista: error, cargando, vacío o fin.
          if (_error != null) {
            return Padding(
              padding: const EdgeInsets.all(24),
              child: Column(children: [
                Text('No se pudo cargar el feed: $_error', textAlign: TextAlign.center),
                TextButton(onPressed: () => _cargar(reiniciar: _items.isEmpty), child: const Text('Reintentar')),
              ]),
            );
          }
          if (_cargando) {
            return const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()));
          }
          return Padding(
            padding: const EdgeInsets.all(24),
            child: Center(
              child: Text(_items.isEmpty
                  ? 'Todavía no hay publicaciones. Procesa una imagen y pulsa Publicar.'
                  : 'No hay más publicaciones.'),
            ),
          );
        },
      ),
    );
  }
}

/// Una publicación: autor, imagen procesada, filtro, likes, comentarios y descripción.
/// Al actualizar una publicación (like, reacción, comentario) el backend devuelve una URL firmada
/// NUEVA de la misma imagen. Si se usara, la foto se volvería a descargar (pantalla negra y
/// "cargando"). Como la imagen no cambió, se conserva la URL que ya se está mostrando.
Map<String, dynamic> conMismaImagen(Map<String, dynamic> anterior, Map<String, dynamic> nueva) {
  if (anterior['solicitud_id'] == nueva['solicitud_id'] && anterior['url_imagen'] != null) {
    return {...nueva, 'url_imagen': anterior['url_imagen']};
  }
  return nueva;
}

class TarjetaPublicacion extends StatefulWidget {
  final Map<String, dynamic> datos;
  final bool enPerfil;
  final void Function(Map<String, dynamic>) alCambiar;
  final void Function(String) alBorrar;

  const TarjetaPublicacion({
    super.key,
    required this.datos,
    required this.enPerfil,
    required this.alCambiar,
    required this.alBorrar,
  });

  @override
  State<TarjetaPublicacion> createState() => _TarjetaPublicacionState();
}

class _TarjetaPublicacionState extends State<TarjetaPublicacion> {
  bool _enviandoLike = false;
  bool _corazon = false;
  bool _enviandoReaccion = false;          // corazón grande al hacer doble toque

  Map<String, dynamic> get d => widget.datos;

  void _aviso(String texto) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(texto)));

  /// Cambia el corazón al instante y luego confirma con el total que devuelve el backend.
  Future<void> _like() async {
    if (_enviandoLike) return;
    final dar = d['yo_di_like'] != true;
    final antes = Map<String, dynamic>.from(d);
    widget.alCambiar({
      ...d,
      'yo_di_like': dar,
      'total_likes': ((d['total_likes'] as num?) ?? 0) + (dar ? 1 : -1),
    });
    _enviandoLike = true;
    try {
      final r = await Api.like(d['id'] as String, dar);
      widget.alCambiar({...antes, 'yo_di_like': r['yo_di_like'], 'total_likes': r['total_likes']});
    } catch (e) {
      widget.alCambiar(antes);
      if (mounted) _aviso('No se pudo actualizar el like: $e');
    } finally {
      _enviandoLike = false;
    }
  }

  Future<void> _editar() async {
    final texto = await pedirTexto(context,
        titulo: 'Editar descripción', inicial: (d['descripcion'] ?? '') as String, maximo: 500);
    if (texto == null) return;
    try {
      widget.alCambiar(await Api.editarPublicacion(d['id'] as String, texto));
    } catch (e) {
      if (mounted) _aviso('No se pudo editar: $e');
    }
  }

  Future<void> _borrar() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('¿Borrar la publicación?'),
        content: const Text('Se borrarán también sus likes y comentarios. '
            'La imagen procesada sigue en tu historial.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Borrar')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await Api.borrarPublicacion(d['id'] as String);
      widget.alBorrar(d['id'] as String);
      cambiosHistorial.value++;
    } catch (e) {
      if (mounted) _aviso('No se pudo borrar: $e');
    }
  }

  /// Pone, cambia o quita (si se toca la misma) la reacción con contexto. Se ve al instante
  /// y luego se confirma con lo que devuelve el backend.
  Future<void> _reaccionar(String tipo) async {
    if (_enviandoReaccion) return;
    final antes = Map<String, dynamic>.from(d);
    final actual = d['mi_reaccion'] as String?;
    final nueva = actual == tipo ? null : tipo;
    final conteos = Map<String, dynamic>.from((d['reacciones'] ?? {}) as Map);
    if (actual != null) conteos[actual] = ((conteos[actual] as num?) ?? 1) - 1;
    if (nueva != null) conteos[nueva] = ((conteos[nueva] as num?) ?? 0) + 1;
    widget.alCambiar({...d, 'mi_reaccion': nueva, 'reacciones': conteos});
    _enviandoReaccion = true;
    try {
      widget.alCambiar(await Api.reaccionar(d['id'] as String, nueva));
      if (nueva == 'quiero_ir' && mounted) _aviso('📍 Guardado en tu lista "Quiero probar"');
      if (nueva == 'donde_es' && actual != 'donde_es' && mounted) {
        _aviso('❓ Tu pregunta se publicó en los comentarios; el autor te responderá ahí');
      }
    } catch (e) {
      widget.alCambiar(antes);
      if (mounted) _aviso('No se pudo reaccionar: $e');
    } finally {
      _enviandoReaccion = false;
    }
  }

  /// Doble toque sobre la foto: corazón grande animado y like (si aún no lo tenía).
  void _dobleToque() {
    setState(() => _corazon = true);
    Future.delayed(const Duration(milliseconds: 750), () {
      if (mounted) setState(() => _corazon = false);
    });
    if (d['yo_di_like'] != true) _like();
  }

  void _abrirPerfil() {
    if (widget.enPerfil) return;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PantallaPerfil(usuarioId: d['usuario_id'] as String, username: d['username'] as String),
      ),
    );
  }

  void _abrirComentarios() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => PantallaComentarios(publicacion: d)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final username = (d['username'] ?? '') as String;
    final url = d['url_imagen'] as String?;
    final ancho = (d['ancho'] as num?)?.toDouble() ?? 1;
    final alto = (d['alto'] as num?)?.toDouble() ?? 1;
    final descripcion = d['descripcion'] as String?;
    final meGusta = d['yo_di_like'] == true;
    final likes = (d['total_likes'] as num?)?.toInt() ?? 0;
    final comentarios = (d['total_comentarios'] as num?)?.toInt() ?? 0;
    const negrita = TextStyle(fontWeight: FontWeight.w700, color: Colors.white);

    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Encabezado: avatar, usuario y filtro usado (donde Instagram pone la ubicación)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
            child: Row(
              children: [
                GestureDetector(
                    onTap: _abrirPerfil,
                    child: AvatarAnillo(nombre: username, icono: PerfilVisual.de(username, '').icono)),
                const SizedBox(width: 10),
                Expanded(
                  child: GestureDetector(
                    onTap: _abrirPerfil,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(username, style: negrita),
                        Text('✨ ${d['filtro_nombre']} · ${fmtParametros(d['parametros'])}',
                            style: const TextStyle(fontSize: 12, color: Tema.textoSuave)),
                      ],
                    ),
                  ),
                ),
                if (d['es_mia'] == true)
                  PopupMenuButton<String>(
                    icon: const Icon(Icons.more_horiz),
                    onSelected: (v) => v == 'editar' ? _editar() : _borrar(),
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 'editar', child: Text('Editar descripción')),
                      PopupMenuItem(value: 'borrar', child: Text('Borrar', style: TextStyle(color: Colors.redAccent))),
                    ],
                  ),
              ],
            ),
          ),

          // Foto COMPLETA a todo lo ancho (sin recortar, para que se vea el marco y el logo UPS).
          // Si es muy alta se limita al 70 % de la pantalla y se ajusta dentro con fondo negro.
          GestureDetector(
            onDoubleTap: _dobleToque,
            child: LayoutBuilder(builder: (context, c) {
              final altoMax = MediaQuery.of(context).size.height * 0.70;
              final altoFoto = (c.maxWidth * alto / ancho).clamp(120.0, altoMax);
              return SizedBox(
                width: c.maxWidth,
                height: altoFoto,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    ColoredBox(
                      color: Tema.fondo,
                      child: url == null
                          ? const Icon(Icons.image_not_supported, color: Tema.textoSuave)
                          : Image.network(
                              url,
                              fit: BoxFit.contain,
                              gaplessPlayback: true,          // si la URL cambia, deja la foto anterior hasta tener la nueva
                              loadingBuilder: (c, child, p) => p == null
                                  ? child
                                  : const Center(child: CircularProgressIndicator(strokeWidth: 2)),
                              errorBuilder: (c, e, s) => const Icon(Icons.broken_image, color: Tema.textoSuave),
                            ),
                    ),
                    Center(
                      child: AnimatedScale(
                        scale: _corazon ? 1 : 0.4,
                        duration: const Duration(milliseconds: 250),
                        curve: Curves.easeOutBack,
                        child: AnimatedOpacity(
                          opacity: _corazon ? 0.95 : 0,
                          duration: const Duration(milliseconds: 200),
                          child: const Icon(Icons.favorite, color: Colors.white, size: 110,
                              shadows: [Shadow(blurRadius: 20, color: Colors.black54)]),
                        ),
                      ),
                    ),
                  ],
                ),
              );
            }),
          ),

          // Acciones
          Row(
            children: [
              IconButton(
                onPressed: _like,
                icon: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 200),
                  transitionBuilder: (c, a) => ScaleTransition(scale: a, child: c),
                  child: Icon(
                    meGusta ? Icons.favorite : Icons.favorite_border,
                    key: ValueKey(meGusta),
                    color: meGusta ? const Color(0xFFFF3040) : Colors.white,
                    size: 28,
                  ),
                ),
              ),
              IconButton(
                onPressed: _abrirComentarios,
                icon: const Icon(Icons.mode_comment_outlined, size: 26),
              ),
            ],
          ),

          // Reacciones con contexto (además del ❤️)
          SizedBox(
            height: 38,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              children: [
                for (final t in reaccionesContexto)
                  _ChipReaccion(
                    tipo: t,
                    total: ((d['reacciones'] as Map?)?[t.id] as num?)?.toInt() ?? 0,
                    marcada: d['mi_reaccion'] == t.id,
                    alTocar: () => _reaccionar(t.id),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 6),

          // Likes, descripción, comentarios y fecha
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (likes > 0) Text(likes == 1 ? '1 Me gusta' : '$likes Me gusta', style: negrita),
                if (descripcion != null && descripcion.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text.rich(TextSpan(children: [
                      TextSpan(text: '$username ', style: negrita),
                      TextSpan(text: descripcion),
                    ])),
                  ),
                if (comentarios > 0)
                  GestureDetector(
                    onTap: _abrirComentarios,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        comentarios == 1 ? 'Ver 1 comentario' : 'Ver los $comentarios comentarios',
                        style: const TextStyle(color: Tema.textoSuave),
                      ),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    '${fmtFecha(d['creado_en'])}${d['editado_en'] != null ? ' · editado' : ''}',
                    style: const TextStyle(fontSize: 12, color: Tema.textoSuave),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ChipReaccion extends StatelessWidget {
  final TipoReaccion tipo;
  final int total;
  final bool marcada;
  final VoidCallback alTocar;

  const _ChipReaccion({required this.tipo, required this.total, required this.marcada, required this.alTocar});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 3),
      child: GestureDetector(
        onTap: alTocar,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: marcada ? Tema.amarillo.withValues(alpha: 0.18) : Tema.superficie,
            borderRadius: BorderRadius.circular(19),
            border: Border.all(color: marcada ? Tema.amarillo : Tema.borde),
          ),
          child: Text(
            '${tipo.emoji} ${tipo.texto}${total > 0 ? ' $total' : ''}',
            style: TextStyle(
              fontSize: 13,
              fontWeight: marcada ? FontWeight.w700 : FontWeight.w500,
              color: marcada ? Tema.amarillo : Colors.white,
            ),
          ),
        ),
      ),
    );
  }
}

/// Lista personal "Quiero probar": publicaciones que marqué con 📍 Quiero ir.
class PantallaQuieroProbar extends StatefulWidget {
  const PantallaQuieroProbar({super.key});

  @override
  State<PantallaQuieroProbar> createState() => _PantallaQuieroProbarState();
}

class _PantallaQuieroProbarState extends State<PantallaQuieroProbar> {
  List<Map<String, dynamic>>? _items;
  String? _error;

  @override
  void initState() {
    super.initState();
    _cargar();
  }

  Future<void> _cargar() async {
    try {
      final lista = await conReintento(() => Api.misReacciones(tipo: 'quiero_ir'));
      if (mounted) setState(() { _items = lista; _error = null; });
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
  }

  void _cambiar(Map<String, dynamic> pub) {
    setState(() {
      if (pub['mi_reaccion'] != 'quiero_ir') {
        _items!.removeWhere((e) => e['id'] == pub['id']);     // la quitó de la lista
      } else {
        final i = _items!.indexWhere((e) => e['id'] == pub['id']);
        if (i >= 0) _items![i] = conMismaImagen(_items![i], pub);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final items = _items;
    return Scaffold(
      appBar: AppBar(title: const Text('📍 Quiero probar')),
      body: _error != null
          ? Center(child: TextButton(onPressed: _cargar, child: Text('No se pudo cargar. Reintentar\n$_error')))
          : items == null
              ? const Center(child: CircularProgressIndicator())
              : RefreshIndicator(
                  onRefresh: _cargar,
                  child: items.isEmpty
                      ? ListView(children: const [
                          Padding(
                            padding: EdgeInsets.all(32),
                            child: Text(
                              'Tu lista está vacía.\nToca "📍 Quiero ir" en una publicación del feed y aparecerá aquí.',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: Tema.textoSuave),
                            ),
                          ),
                        ])
                      : ListView.builder(
                          itemCount: items.length,
                          itemBuilder: (context, i) => TarjetaPublicacion(
                            datos: items[i],
                            enPerfil: false,
                            alCambiar: _cambiar,
                            alBorrar: (id) => setState(() => items.removeWhere((e) => e['id'] == id)),
                          ),
                        ),
                ),
    );
  }
}
