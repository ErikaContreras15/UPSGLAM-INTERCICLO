import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../servicios/api.dart';

/// Comentarios de una publicación, EN TIEMPO REAL.

/// (Supabase Realtime sobre la tabla 'comentarios', filtrada por publicacion_id).
class PantallaComentarios extends StatefulWidget {
  final Map<String, dynamic> publicacion;

  const PantallaComentarios({super.key, required this.publicacion});

  @override
  State<PantallaComentarios> createState() => _PantallaComentariosState();
}

class _PantallaComentariosState extends State<PantallaComentarios> {
  final _texto = TextEditingController();
  final _scroll = ScrollController();
  List<Map<String, dynamic>> _lista = [];
  RealtimeChannel? _canal;
  bool _cargando = true;
  bool _enviando = false;
  String? _error;

  String get _pubId => widget.publicacion['id'] as String;
  bool get _soyDuenoPublicacion => widget.publicacion['es_mia'] == true;

  @override
  void initState() {
    super.initState();
    _cargar();
    _canal = Supabase.instance.client
        .channel('comentarios-$_pubId-${DateTime.now().millisecondsSinceEpoch}')
        // Nuevos comentarios de ESTA publicación
        .onPostgresChanges(
          event: PostgresChangeEvent.insert,
          schema: 'public',
          table: 'comentarios',
          filter: PostgresChangeFilter(type: PostgresChangeFilterType.eq, column: 'publicacion_id', value: _pubId),
          callback: (_) => _cargar(),
        )
        // Borrados: el aviso solo trae el id, se quita si está en la lista
        .onPostgresChanges(
          event: PostgresChangeEvent.delete,
          schema: 'public',
          table: 'comentarios',
          callback: (p) {
            final id = p.oldRecord['id'];
            if (mounted && _lista.any((c) => c['id'] == id)) {
              setState(() => _lista.removeWhere((c) => c['id'] == id));
            }
          },
        )
        .subscribe();
  }

  @override
  void dispose() {
    if (_canal != null) Supabase.instance.client.removeChannel(_canal!);
    _texto.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _cargar() async {
    try {
      final lista = await Api.comentarios(_pubId);
      if (!mounted) return;
      final alFinal = !_scroll.hasClients || _scroll.position.pixels >= _scroll.position.maxScrollExtent - 40;
      setState(() {
        _lista = lista;
        _error = null;
      });
      if (alFinal) _bajar();
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _cargando = false);
    }
  }

  void _bajar() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(_scroll.position.maxScrollExtent,
            duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
      }
    });
  }

  Future<void> _enviar() async {
    final texto = _texto.text.trim();
    if (texto.isEmpty || _enviando) return;
    setState(() => _enviando = true);
    try {
      final nuevo = await Api.comentar(_pubId, texto);
      _texto.clear();
      if (!mounted) return;
      // Puede llegar antes por tiempo real: se evita duplicarlo
      if (!_lista.any((c) => c['id'] == nuevo['id'])) setState(() => _lista.add(nuevo));
      _bajar();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('No se pudo comentar: $e')));
    } finally {
      if (mounted) setState(() => _enviando = false);
    }
  }

  Future<void> _borrar(Map<String, dynamic> c) async {
    try {
      await Api.borrarComentario(c['id'] as String);
      if (mounted) setState(() => _lista.removeWhere((x) => x['id'] == c['id']));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('No se pudo borrar: $e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final pub = widget.publicacion;
    return Scaffold(
      appBar: AppBar(title: Text('Comentarios · @${pub['username']}')),
      body: Column(
        children: [
          Expanded(child: _cuerpo()),
          const Divider(height: 1),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _texto,
                      maxLength: 500,
                      minLines: 1,
                      maxLines: 4,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => _enviar(),
                      decoration: const InputDecoration(hintText: 'Escribe un comentario…', counterText: ''),
                    ),
                  ),
                  IconButton(
                    onPressed: _enviando ? null : _enviar,
                    icon: _enviando
                        ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.send),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _cuerpo() {
    if (_cargando) return const Center(child: CircularProgressIndicator());
    if (_error != null && _lista.isEmpty) {
      return Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(padding: const EdgeInsets.all(24), child: Text('No se pudieron cargar: $_error')),
          TextButton(onPressed: _cargar, child: const Text('Reintentar')),
        ]),
      );
    }
    if (_lista.isEmpty) return const Center(child: Text('Sé el primero en comentar.'));
    return ListView.builder(
      controller: _scroll,
      itemCount: _lista.length,
      itemBuilder: (context, i) {
        final c = _lista[i];
        final usuario = (c['username'] ?? '') as String;
        final puedoBorrar = c['es_mio'] == true || _soyDuenoPublicacion;
        return ListTile(
          leading: CircleAvatar(child: Text(usuario.isEmpty ? '?' : usuario[0].toUpperCase())),
          title: Text.rich(TextSpan(children: [
            TextSpan(text: '@$usuario ', style: const TextStyle(fontWeight: FontWeight.w600)),
            TextSpan(text: '${c['contenido']}'),
          ])),
          subtitle: Text(fmtFecha(c['creado_en'])),
          trailing: puedoBorrar
              ? IconButton(icon: const Icon(Icons.delete_outline), onPressed: () => _borrar(c))
              : null,
        );
      },
    );
  }
}
