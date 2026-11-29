import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../config.dart';

/// Error que devuelve el backend ({estado, error, mensaje}) o un problema de red.
class ApiException implements Exception {
  final int estadoHttp;
  final String codigo;
  final String mensaje;

  ApiException(this.estadoHttp, this.codigo, this.mensaje);

  @override
  String toString() => mensaje;
}

/// Filtro del catálogo (GET /api/filtros).
class Filtro {
  final String id;
  final String nombre;
  final String origen;
  final String tipo;
  final String descripcion;
  final Map<String, dynamic> parametros;

  Filtro.desdeJson(Map<String, dynamic> j)
      : id = j['id'] as String,
        nombre = j['nombre'] as String,
        origen = j['origen'] as String,
        tipo = j['tipo'] as String,
        descripcion = j['descripcion'] as String,
        parametros = Map<String, dynamic>.from(j['parametros'] as Map);

  bool get usaK => parametros.containsKey('k');
  bool get usaIntensidad => parametros.containsKey('intensidad');

  List<int> get valoresK =>
      usaK ? (parametros['k']['valores'] as List).map((v) => (v as num).toInt()).toList() : const [];
  int get kPorDefecto => usaK ? (parametros['k']['defecto'] as num).toInt() : 3;

  double get intensidadMin => (parametros['intensidad']['minimo'] as num).toDouble();
  double get intensidadMax => (parametros['intensidad']['maximo'] as num).toDouble();
  double get intensidadPorDefecto => (parametros['intensidad']['defecto'] as num).toDouble();
}

/// Aviso para que el historial se recargue después de un procesamiento.
final cambiosHistorial = ValueNotifier<int>(0);

/// Cliente REST del backend WebFlux. Cada solicitud protegida lleva el token de Supabase:
///   Authorization: Bearer <access_token>
class Api {
  static const _claveUrl = 'api_url';
  static const _claveReducir = 'reducir_fotos';

  static String _base = Config.apiUrlPorDefecto;
  static bool _reducirFotos = true;

  static String get base => _base;
  static bool get reducirFotos => _reducirFotos;

  /// Lee la configuración guardada en el teléfono.
  static Future<void> cargar() async {
    final p = await SharedPreferences.getInstance();
    _base = p.getString(_claveUrl) ?? Config.apiUrlPorDefecto;
    _reducirFotos = p.getBool(_claveReducir) ?? true;
  }

  /// Guarda la URL de la API (requisito: configurar la URL para distintos entornos).
  static Future<void> guardarBase(String url) async {
    var u = url.trim();
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    _base = u;
    final p = await SharedPreferences.getInstance();
    await p.setString(_claveUrl, u);
  }

  static Future<void> guardarReducir(bool valor) async {
    _reducirFotos = valor;
    final p = await SharedPreferences.getInstance();
    await p.setBool(_claveReducir, valor);
  }

  static Map<String, String> _cabeceras() {
    final token = Supabase.instance.client.auth.currentSession?.accessToken;
    return {if (token != null) 'Authorization': 'Bearer $token'};
  }

  static dynamic _decodificar(http.Response r) {
    dynamic cuerpo;
    try {
      cuerpo = jsonDecode(utf8.decode(r.bodyBytes));
    } catch (_) {
      cuerpo = null;
    }
    if (r.statusCode >= 200 && r.statusCode < 300) {
      return cuerpo;
    }
    if (r.statusCode == 401) {
      throw ApiException(401, 'no_autorizado', 'La sesión expiró. Vuelva a iniciar sesión.');
    }
    final m = cuerpo is Map ? cuerpo : const {};
    throw ApiException(r.statusCode, (m['error'] ?? 'error_http').toString(),
        (m['mensaje'] ?? 'Error HTTP ${r.statusCode}').toString());
  }

  /// Traduce los errores de red a mensajes claros.
  static Future<T> _red<T>(Future<T> Function() accion) async {
    try {
      return await accion();
    } on ApiException {
      rethrow;
    } on SocketException {
      throw ApiException(0, 'sin_conexion',
          'No se pudo conectar con $_base. Revise la URL de la API y que el celular esté en la misma red WiFi.');
    } on TimeoutException {
      throw ApiException(0, 'tiempo_agotado', 'El servidor tardó demasiado en responder.');
    } on http.ClientException catch (e) {
      throw ApiException(0, 'sin_conexion', 'Error de conexión: ${e.message}');
    }
  }

  static Future<Map<String, dynamic>> salud() => _red(() async {
        final r = await http.get(Uri.parse('$_base/api/salud')).timeout(const Duration(seconds: 10));
        return Map<String, dynamic>.from(_decodificar(r) as Map);
      });

  static Future<List<Filtro>> filtros() => _red(() async {
        final r = await http.get(Uri.parse('$_base/api/filtros')).timeout(const Duration(seconds: 15));
        final lista = _decodificar(r) as List;
        return lista.map((f) => Filtro.desdeJson(Map<String, dynamic>.from(f as Map))).toList();
      });

  /// Envía la foto al backend, que la procesa en la GPU y la guarda en Supabase Storage.
  static Future<Map<String, dynamic>> procesar(File imagen, Filtro filtro,
          {int? k, double? intensidad}) =>
      _red(() async {
        final req = http.MultipartRequest('POST', Uri.parse('$_base/api/procesar'));
        req.headers.addAll(_cabeceras());
        req.fields['filtro'] = filtro.id;
        if (filtro.usaK && k != null) req.fields['k'] = '$k';
        if (filtro.usaIntensidad && intensidad != null) {
          req.fields['intensidad'] = intensidad.toStringAsFixed(2);
        }
        req.files.add(await http.MultipartFile.fromPath('imagen', imagen.path));
        final enviado = await req.send().timeout(const Duration(seconds: 180));
        final r = await http.Response.fromStream(enviado);
        return Map<String, dynamic>.from(_decodificar(r) as Map);
      });

  static Future<List<Map<String, dynamic>>> historial({int limite = 30}) => _red(() async {
        final r = await http
            .get(Uri.parse('$_base/api/historial?limite=$limite'), headers: _cabeceras())
            .timeout(const Duration(seconds: 30));
        return (_decodificar(r) as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
      });
}

// ---------- Formato de valores para mostrar ----------
String fmtMs(dynamic v) => v == null ? '—' : '${(v as num).toStringAsFixed(3)} ms';

String fmtMiles(dynamic v) {
  if (v == null) return '—';
  final s = (v as num).round().toString();
  final b = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) b.write('.');
    b.write(s[i]);
  }
  return b.toString();
}

String fmtParametros(dynamic p) {
  if (p is! Map) return '';
  if (p['k'] != null) return '${p['k']}×${p['k']}';
  if (p['intensidad'] != null) return 'intensidad ${p['intensidad']}';
  return '';
}
