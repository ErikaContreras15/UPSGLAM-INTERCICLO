import 'dart:async';

/// Reintenta una CONSULTA (solo lecturas: feed, historial, filtros) si la primera falla.
///
/// Al abrir la app, el primer pedido a veces falla: el WiFi del celular se está "despertando"
/// o el pool de conexiones del backend descarta una conexión vieja con la base de datos.
/// El segundo intento casi siempre funciona, así que se hace solo, sin molestar al usuario.
/// No se usa para procesar ni publicar, porque repetirlos podría duplicar el trabajo.
Future<T> conReintento<T>(Future<T> Function() consulta,
    {int intentos = 3, Duration espera = const Duration(milliseconds: 1500)}) async {
  for (var i = 1;; i++) {
    try {
      return await consulta();
    } catch (_) {
      if (i >= intentos) rethrow;
      await Future.delayed(espera * i);   // 1,5 s y luego 3 s
    }
  }
}
