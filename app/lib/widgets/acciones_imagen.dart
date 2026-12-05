import 'package:flutter/material.dart';
import 'package:gal/gal.dart';

import '../servicios/api.dart';

/// Botones "Publicar" y "Guardar" para una imagen procesada.
/// Se usa en el resultado de Procesar y en el detalle del Historial.
class AccionesImagen extends StatefulWidget {
  final String solicitudId;
  final String? urlResultado;
  final bool publicada;

  const AccionesImagen({super.key, required this.solicitudId, this.urlResultado, this.publicada = false});

  @override
  State<AccionesImagen> createState() => _AccionesImagenState();
}

class _AccionesImagenState extends State<AccionesImagen> {
  late bool _publicada = widget.publicada;
  bool _publicando = false;
  bool _guardando = false;

  void _aviso(String texto) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(texto)));
  }

  Future<void> _publicar() async {
    final descripcion = await pedirTexto(context,
        titulo: 'Publicar en el feed', pista: 'Escribe una descripción (opcional)', maximo: 500);
    if (descripcion == null) return; // canceló
    setState(() => _publicando = true);
    try {
      await Api.publicar(widget.solicitudId, descripcion);
      setState(() => _publicada = true);
      cambiosFeed.value++;
      cambiosHistorial.value++;
      _aviso('Publicada en el feed');
    } catch (e) {
      _aviso('No se pudo publicar: $e');
    } finally {
      if (mounted) setState(() => _publicando = false);
    }
  }

  Future<void> _guardar() async {
    final url = widget.urlResultado;
    if (url == null) return;
    setState(() => _guardando = true);
    try {
      final error = await guardarEnGaleria(url, widget.solicitudId);
      _aviso(error ?? 'Imagen guardada en la galería');
    } finally {
      if (mounted) setState(() => _guardando = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: FilledButton.icon(
            onPressed: _publicada || _publicando ? null : _publicar,
            icon: _publicando
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : Icon(_publicada ? Icons.check : Icons.send),
            label: Text(_publicada ? 'Publicada' : 'Publicar'),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: OutlinedButton.icon(
            onPressed: widget.urlResultado == null || _guardando ? null : _guardar,
            icon: _guardando
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.download),
            label: const Text('Guardar'),
          ),
        ),
      ],
    );
  }
}

/// Descarga la imagen procesada (URL firmada) y la guarda en la galería del celular.
/// Devuelve null si salió bien, o el mensaje de error.
Future<String?> guardarEnGaleria(String url, String solicitudId) async {
  try {
    if (!await Gal.hasPermission()) {
      if (!await Gal.requestPermission()) return 'Sin permiso para guardar en la galería.';
    }
    final bytes = await Api.descargar(url);
    await Gal.putImageBytes(bytes, name: 'upsglam_${solicitudId.substring(0, 8)}');
    return null;
  } catch (e) {
    return 'No se pudo guardar: $e';
  }
}

/// Diálogo con un campo de texto. Devuelve null si el usuario cancela.
Future<String?> pedirTexto(BuildContext context,
    {required String titulo, String pista = '', String inicial = '', int maximo = 500}) {
  final control = TextEditingController(text: inicial);
  return showDialog<String>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(titulo),
      content: TextField(
        controller: control,
        autofocus: true,
        maxLength: maximo,
        maxLines: 4,
        minLines: 1,
        decoration: InputDecoration(hintText: pista),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancelar')),
        FilledButton(onPressed: () => Navigator.pop(c, control.text.trim()), child: const Text('Aceptar')),
      ],
    ),
  );
}
