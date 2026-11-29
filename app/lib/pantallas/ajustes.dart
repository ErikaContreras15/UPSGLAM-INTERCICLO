import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../servicios/api.dart';

/// Ajustes: URL de la API (cambia según la red), prueba de conexión, tamaño de fotos y cerrar sesión.
class PantallaAjustes extends StatefulWidget {
  const PantallaAjustes({super.key});

  @override
  State<PantallaAjustes> createState() => _PantallaAjustesState();
}

class _PantallaAjustesState extends State<PantallaAjustes> {
  final _url = TextEditingController(text: Api.base);
  bool _probando = false;
  String? _estado;

  @override
  void dispose() {
    _url.dispose();
    super.dispose();
  }

  Future<void> _guardarYProbar() async {
    setState(() {
      _probando = true;
      _estado = null;
    });
    await Api.guardarBase(_url.text);
    try {
      final s = await Api.salud();
      final bd = Map<String, dynamic>.from((s['base_datos'] ?? {}) as Map);
      final gpu = Map<String, dynamic>.from((s['servicio_gpu'] ?? {}) as Map);
      setState(() => _estado = 'Backend: ${s['backend']}\n'
          'Base de datos: ${bd['estado']} (${bd['filtros'] ?? '-'} filtros)\n'
          'Servicio GPU: ${gpu['estado']} · ${gpu['gpu'] ?? '-'} · ${gpu['entorno'] ?? '-'}');
    } catch (e) {
      setState(() => _estado = 'Sin conexión: $e');
    } finally {
      if (mounted) setState(() => _probando = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final usuario = Supabase.instance.client.auth.currentUser;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        ListTile(
          leading: const CircleAvatar(child: Icon(Icons.person)),
          title: Text(usuario?.email ?? '—'),
          subtitle: Text('${usuario?.userMetadata?['username'] ?? ''}'),
        ),
        const Divider(),
        Text('URL de la API (backend)', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        TextField(
          controller: _url,
          keyboardType: TextInputType.url,
          decoration: const InputDecoration(
            hintText: 'http://192.168.1.6:8080',
            helperText: 'IP de la laptop servidor en la red WiFi y puerto 8080',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 8),
        FilledButton.tonal(
          onPressed: _probando ? null : _guardarYProbar,
          child: Text(_probando ? 'Probando…' : 'Guardar y probar conexión'),
        ),
        if (_estado != null) Padding(padding: const EdgeInsets.all(8), child: Text(_estado!)),
        const Divider(),
        SwitchListTile(
          title: const Text('Reducir fotos a 2048 px'),
          subtitle: const Text('Sube más rápido. Desactívalo para procesar la foto original completa.'),
          value: Api.reducirFotos,
          onChanged: (v) async {
            await Api.guardarReducir(v);
            setState(() {});
          },
        ),
        const Divider(),
        OutlinedButton.icon(
          onPressed: () => Supabase.instance.client.auth.signOut(),
          icon: const Icon(Icons.logout),
          label: const Text('Cerrar sesión'),
        ),
      ],
    );
  }
}
