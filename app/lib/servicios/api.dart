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

/// Aviso para que el feed se recargue después de publicar, editar o borrar.
final cambiosFeed = ValueNotifier<int>(0);

/// Id del usuario con sesión (el mismo 'sub' que el backend lee del token).
String? get miUsuarioId => Supabase.instance.client.auth.currentUser?.id;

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

  /// VISTA PREVIA: la imagen reducida pasa por el MISMO kernel en la GPU pero no se guarda.
  /// Devuelve el mapa del backend con 'imagen' (bytes PNG ya decodificados) y 'metricas'.
  static Future<Map<String, dynamic>> vistaPrevia(Uint8List png, Filtro filtro,
          {int? k, double? intensidad}) =>
      _red(() async {
        final req = http.MultipartRequest('POST', Uri.parse('$_base/api/vista-previa'));
        req.headers.addAll(_cabeceras());
        req.fields['filtro'] = filtro.id;
        if (filtro.usaK && k != null) req.fields['k'] = '$k';
        if (filtro.usaIntensidad && intensidad != null) {
          req.fields['intensidad'] = intensidad.toStringAsFixed(2);
        }
        req.files.add(http.MultipartFile.fromBytes('imagen', png, filename: 'previa.png'));
        final enviado = await req.send().timeout(const Duration(seconds: 60));
        final r = await http.Response.fromStream(enviado);
        final m = Map<String, dynamic>.from(_decodificar(r) as Map);
        m['imagen'] = base64Decode(m.remove('imagen_png_base64') as String);
        return m;
      });

  // ---------- Parte social: feed, publicaciones, likes y comentarios ----------

  static Map<String, String> _cabecerasJson() => {..._cabeceras(), 'Content-Type': 'application/json'};

  static List<Map<String, dynamic>> _lista(dynamic d) =>
      (d as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();

  /// Feed general (autor == null) o perfil de un usuario. 'antes' pagina por fecha.
  static Future<List<Map<String, dynamic>>> feed({String? autor, String? antes, int limite = 20}) =>
      _red(() async {
        final q = {
          'limite': '$limite',
          if (autor != null) 'usuario': autor,
          if (antes != null) 'antes': antes,
        };
        final uri = Uri.parse('$_base/api/feed').replace(queryParameters: q);
        final r = await http.get(uri, headers: _cabeceras()).timeout(const Duration(seconds: 30));
        return _lista(_decodificar(r));
      });

  static Future<Map<String, dynamic>> publicacion(String id) => _red(() async {
        final r = await http
            .get(Uri.parse('$_base/api/publicaciones/$id'), headers: _cabeceras())
            .timeout(const Duration(seconds: 20));
        return Map<String, dynamic>.from(_decodificar(r) as Map);
      });

  static Future<Map<String, dynamic>> publicar(String solicitudId, String descripcion) => _red(() async {
        final r = await http
            .post(Uri.parse('$_base/api/publicaciones'),
                headers: _cabecerasJson(),
                body: jsonEncode({'solicitud_id': solicitudId, 'descripcion': descripcion}))
            .timeout(const Duration(seconds: 20));
        return Map<String, dynamic>.from(_decodificar(r) as Map);
      });

  static Future<Map<String, dynamic>> editarPublicacion(String id, String descripcion) => _red(() async {
        final r = await http
            .patch(Uri.parse('$_base/api/publicaciones/$id'),
                headers: _cabecerasJson(), body: jsonEncode({'descripcion': descripcion}))
            .timeout(const Duration(seconds: 20));
        return Map<String, dynamic>.from(_decodificar(r) as Map);
      });

  static Future<void> borrarPublicacion(String id) => _red(() async {
        final r = await http
            .delete(Uri.parse('$_base/api/publicaciones/$id'), headers: _cabeceras())
            .timeout(const Duration(seconds: 20));
        _decodificar(r);
      });

  /// Da (dar = true) o quita el like. Devuelve {yo_di_like, total_likes}.
  static Future<Map<String, dynamic>> like(String publicacionId, bool dar) => _red(() async {
        final uri = Uri.parse('$_base/api/publicaciones/$publicacionId/like');
        final r = await (dar ? http.post(uri, headers: _cabeceras()) : http.delete(uri, headers: _cabeceras()))
            .timeout(const Duration(seconds: 20));
        return Map<String, dynamic>.from(_decodificar(r) as Map);
      });

  /// Pone, cambia (tipo) o quita (tipo == null) la reacción con contexto. Devuelve la publicación.
  static Future<Map<String, dynamic>> reaccionar(String publicacionId, String? tipo) => _red(() async {
        final uri = Uri.parse('$_base/api/publicaciones/$publicacionId/reaccion');
        final r = await (tipo == null
                ? http.delete(uri, headers: _cabeceras())
                : http.put(uri, headers: _cabecerasJson(), body: jsonEncode({'tipo': tipo})))
            .timeout(const Duration(seconds: 20));
        return Map<String, dynamic>.from(_decodificar(r) as Map);
      });

  /// Publicaciones a las que reaccioné con 'tipo' (lista "Quiero probar").
  static Future<List<Map<String, dynamic>>> misReacciones({String tipo = 'quiero_ir'}) => _red(() async {
        final r = await http
            .get(Uri.parse('$_base/api/mis-reacciones?tipo=$tipo'), headers: _cabeceras())
            .timeout(const Duration(seconds: 30));
        return _lista(_decodificar(r));
      });

  static Future<List<Map<String, dynamic>>> comentarios(String publicacionId) => _red(() async {
        final r = await http
            .get(Uri.parse('$_base/api/publicaciones/$publicacionId/comentarios'), headers: _cabeceras())
            .timeout(const Duration(seconds: 20));
        return _lista(_decodificar(r));
      });

  static Future<Map<String, dynamic>> comentar(String publicacionId, String contenido) => _red(() async {
        final r = await http
            .post(Uri.parse('$_base/api/publicaciones/$publicacionId/comentarios'),
                headers: _cabecerasJson(), body: jsonEncode({'contenido': contenido}))
            .timeout(const Duration(seconds: 20));
        return Map<String, dynamic>.from(_decodificar(r) as Map);
      });

  static Future<void> borrarComentario(String comentarioId) => _red(() async {
        final r = await http
            .delete(Uri.parse('$_base/api/comentarios/$comentarioId'), headers: _cabeceras())
            .timeout(const Duration(seconds: 20));
        _decodificar(r);
      });

  /// Descarga los bytes de una imagen (URL firmada de Storage) para guardarla en la galería.
  static Future<Uint8List> descargar(String url) => _red(() async {
        final r = await http.get(Uri.parse(url)).timeout(const Duration(seconds: 60));
        if (r.statusCode != 200) {
          throw ApiException(r.statusCode, 'descarga_fallida',
              'No se pudo descargar la imagen (HTTP ${r.statusCode}). Si pasó más de una hora, recargue.');
        }
        return r.bodyBytes;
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
  if (p['k'] != null) {
    final k = (p['k'] as num).toInt();
    return '$k×$k';
  }
  if (p['intensidad'] != null) return 'intensidad ${p['intensidad']}';
  return '';
}

/// Fecha relativa corta: "hace 5 min", "hace 2 h", "3/12/2026".
String fmtFecha(dynamic iso) {
  final f = DateTime.tryParse('${iso ?? ''}')?.toLocal();
  if (f == null) return '';
  final d = DateTime.now().difference(f);
  if (d.inMinutes < 1) return 'ahora';
  if (d.inMinutes < 60) return 'hace ${d.inMinutes} min';
  if (d.inHours < 24) return 'hace ${d.inHours} h';
  if (d.inDays < 7) return 'hace ${d.inDays} d';
  return '${f.day}/${f.month}/${f.year}';
}
