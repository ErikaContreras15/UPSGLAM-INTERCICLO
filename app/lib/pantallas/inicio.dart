import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../widgets/marca.dart';
import 'ajustes.dart';
import 'feed.dart';
import 'historial.dart';
import 'procesar.dart';

/// Pantalla principal con barra inferior de solo íconos (estilo Instagram).
/// IndexedStack conserva el estado de cada pestaña.
class PantallaInicio extends StatefulWidget {
  const PantallaInicio({super.key});

  @override
  State<PantallaInicio> createState() => _PantallaInicioState();
}

class _PantallaInicioState extends State<PantallaInicio> {
  int _indice = 0;

  String get _miUsuario {
    final u = Supabase.instance.client.auth.currentUser;
    final nombre = u?.userMetadata?['username'] as String?;
    return (nombre != null && nombre.isNotEmpty) ? nombre : (u?.email ?? '').split('@').first;
  }

  PreferredSizeWidget _barraSuperior() {
    switch (_indice) {
      case 0:
        return AppBar(
          title: const LogoUpsGlam(),
          actions: [
            IconButton(
              tooltip: 'Nueva publicación',
              icon: const Icon(Icons.add_box_outlined),
              onPressed: () => setState(() => _indice = 1),
            ),
          ],
        );
      case 1:
        return AppBar(title: const Text('Nueva publicación · GPU'));
      case 2:   // encabezado estilo Instagram; ➕ abre Procesar y ☰ abre Ajustes
        return AppBar(
          leading: IconButton(icon: const Icon(Icons.add), onPressed: () => setState(() => _indice = 1)),
          centerTitle: true,
          title: Row(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.lock_outline, size: 18),
            const SizedBox(width: 4),
            Text(_miUsuario),
            const Icon(Icons.keyboard_arrow_down),
            const SizedBox(width: 4),
            Container(
                width: 8, height: 8, decoration: const BoxDecoration(color: Colors.red, shape: BoxShape.circle)),
          ]),
          actions: [
            IconButton(icon: const Icon(Icons.alternate_email), onPressed: () {}),
            IconButton(icon: const Icon(Icons.menu), onPressed: () => setState(() => _indice = 3)),
          ],
        );
      default:
        return AppBar(title: const Text('Ajustes'));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: _barraSuperior(),
      body: IndexedStack(
        index: _indice,
        children: [
          const PantallaFeed(),
          PantallaProcesar(activa: _indice == 1),   // la cámara solo se enciende en esta pestaña
          const PantallaHistorial(),
          const PantallaAjustes(),
        ],
      ),
      bottomNavigationBar: DecoratedBox(
        decoration: const BoxDecoration(border: Border(top: BorderSide(color: Tema.borde, width: 0.5))),
        child: BottomNavigationBar(
          currentIndex: _indice,
          onTap: (i) => setState(() => _indice = i),
          type: BottomNavigationBarType.fixed,
          backgroundColor: Tema.fondo,
          selectedItemColor: Colors.white,
          unselectedItemColor: Colors.white70,
          showSelectedLabels: false,
          showUnselectedLabels: false,
          iconSize: 28,
          items: const [
            BottomNavigationBarItem(icon: Icon(Icons.home_outlined), activeIcon: Icon(Icons.home), label: 'Feed'),
            BottomNavigationBarItem(
                icon: Icon(Icons.add_box_outlined), activeIcon: Icon(Icons.add_box), label: 'Procesar'),
            BottomNavigationBarItem(
                icon: Icon(Icons.person_outline), activeIcon: Icon(Icons.person), label: 'Perfil'),
            BottomNavigationBarItem(
                icon: Icon(Icons.settings_outlined), activeIcon: Icon(Icons.settings), label: 'Ajustes'),
          ],
        ),
      ),
    );
  }
}
