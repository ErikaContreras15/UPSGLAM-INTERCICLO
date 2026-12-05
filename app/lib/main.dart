import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'config.dart';
import 'pantallas/inicio.dart';
import 'pantallas/login.dart';
import 'servicios/api.dart';
import 'widgets/marca.dart';

/// UPSGlam · app móvil (Flutter).
/// Supabase Auth: registro, inicio y cierre de sesión. El backend WebFlux valida el token.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Supabase.initialize(
    url: Config.supabaseUrl,
    anonKey: Config.supabasePublishableKey,
  );
  await Api.cargar();
  runApp(const UpsGlamApp());
}

class UpsGlamApp extends StatelessWidget {
  const UpsGlamApp({super.key});

  @override
  Widget build(BuildContext context) {
    // Tema oscuro estilo Instagram: fondo negro, texto blanco y acentos UPS (amarillo y azul).
    final esquema = ColorScheme.fromSeed(
      seedColor: const Color(ColoresUps.azul),
      brightness: Brightness.dark,
    ).copyWith(
      primary: Tema.amarillo,
      onPrimary: const Color(0xFF1A1A1A),
      secondary: Tema.azulClaro,
      surface: Tema.fondo,
      onSurface: Colors.white,
      outline: Tema.borde,
      outlineVariant: Tema.borde,
    );
    return MaterialApp(
      title: 'UPSGlam',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: esquema,
        useMaterial3: true,
        scaffoldBackgroundColor: Tema.fondo,
        appBarTheme: const AppBarTheme(
          backgroundColor: Tema.fondo,
          foregroundColor: Colors.white,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          scrolledUnderElevation: 0,
          titleTextStyle: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: Colors.white),
        ),
        dividerTheme: const DividerThemeData(color: Tema.borde, thickness: 0.5),
        cardTheme: const CardThemeData(color: Tema.superficie, surfaceTintColor: Colors.transparent),
        dialogTheme: const DialogThemeData(backgroundColor: Tema.superficie, surfaceTintColor: Colors.transparent),
        snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: Tema.superficie,
          hintStyle: const TextStyle(color: Tema.textoSuave),
          border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: Tema.borde)),
          enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: Tema.borde)),
          focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: Tema.textoSuave)),
        ),
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            textStyle: const TextStyle(fontWeight: FontWeight.w700),
          ),
        ),
      ),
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
