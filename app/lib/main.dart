import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'config.dart';
import 'pantallas/inicio.dart';
import 'pantallas/login.dart';
import 'servicios/api.dart';

/// UPSGlam · app móvil (Flutter).
/// Supabase Auth: registro, inicio y cierre de sesión. El backend WebFlux valida el token.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Supabase.initialize(
    url: Config.supabaseUrl,
    publishableKey: Config.supabasePublishableKey,
  );
  await Api.cargar();
  runApp(const UpsGlamApp());
}

class UpsGlamApp extends StatelessWidget {
  const UpsGlamApp({super.key});

  @override
  Widget build(BuildContext context) {
    final esquema = ColorScheme.fromSeed(
      seedColor: const Color(ColoresUps.azul),
      primary: const Color(ColoresUps.azul),
      secondary: const Color(ColoresUps.amarillo),
    );
    return MaterialApp(
      title: 'UPSGlam',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorScheme: esquema, useMaterial3: true),
      home: const Puerta(),
    );
  }
}

/// Muestra el login o la app según haya sesión. Se actualiza sola al iniciar o cerrar sesión.
class Puerta extends StatelessWidget {
  const Puerta({super.key});

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<AuthState>(
      stream: Supabase.instance.client.auth.onAuthStateChange,
      builder: (context, _) {
        final sesion = Supabase.instance.client.auth.currentSession;
        return sesion == null ? const PantallaLogin() : const PantallaInicio();
      },
    );
  }
}
