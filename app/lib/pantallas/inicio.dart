import 'package:flutter/material.dart';

import 'ajustes.dart';
import 'historial.dart';
import 'procesar.dart';

/// Pantalla principal con navegación inferior. IndexedStack conserva el estado de cada pestaña.
class PantallaInicio extends StatefulWidget {
  const PantallaInicio({super.key});

  @override
  State<PantallaInicio> createState() => _PantallaInicioState();
}

class _PantallaInicioState extends State<PantallaInicio> {
  int _indice = 0;

  static const _titulos = ['Procesar en GPU', 'Historial', 'Ajustes'];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('UPSGlam · ${_titulos[_indice]}')),
      body: IndexedStack(
        index: _indice,
        children: const [PantallaProcesar(), PantallaHistorial(), PantallaAjustes()],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _indice,
        onDestinationSelected: (i) => setState(() => _indice = i),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.auto_awesome), label: 'Procesar'),
          NavigationDestination(icon: Icon(Icons.history), label: 'Historial'),
          NavigationDestination(icon: Icon(Icons.settings), label: 'Ajustes'),
        ],
      ),
    );
  }
}
