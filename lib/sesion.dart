import 'dart:convert';

import 'package:http/http.dart' as http;

import 'config.dart';

class SesionUsuario {
  static String? token;
  static String? usuario;
  static String? rol;
  static DateTime? expiraEn;

  static bool bloqueada = false;

  // Cuando se bloqueo esta sesion y si falta avisarle al servidor (por falta
  // de conexion). Evita que una respuesta tardia desbloquee la pantalla.
  static DateTime bloqueadaDesde = DateTime.fromMillisecondsSinceEpoch(0);
  static bool bloqueoPendiente = false;

  static int inactividadMinutos = 5;
  static DateTime ultimaActividad = DateTime.now();

  static void Function(String mensaje)? alInvalidarse;
  static void Function()? alBloquearse;

  static bool get activa => token != null;

  static void iniciar({
    required String token,
    required String usuario,
    required String rol,
    DateTime? expiraEn,
    int inactividadMinutos = 5,
  }) {
    SesionUsuario.token = token;
    SesionUsuario.usuario = usuario;
    SesionUsuario.rol = rol;
    SesionUsuario.expiraEn = expiraEn;
    SesionUsuario.inactividadMinutos = inactividadMinutos;
    bloqueada = false;
    ultimaActividad = DateTime.now();
  }

  // Datos de la sesion para compartirla con otras pestanas del navegador.
  static Map<String, dynamic> comoMapa() {
    return {
      'token': token,
      'usuario': usuario,
      'rol': rol,
      'expira_en': expiraEn?.toIso8601String(),
      'inactividad': inactividadMinutos,
      'bloqueada': bloqueada,
    };
  }

  static void registrarActividad() {
    if (activa && !bloqueada) {
      ultimaActividad = DateTime.now();
    }
  }

  static void limpiar() {
    token = null;
    usuario = null;
    rol = null;
    expiraEn = null;
    bloqueada = false;
    bloqueoPendiente = false;
  }

  static void invalidar(String mensaje) {
    if (!activa) return;

    limpiar();
    alInvalidarse?.call(mensaje);
  }

  static Future<void> cerrar() async {
    final tokenActual = token;

    limpiar();

    if (tokenActual == null) return;

    try {
      await http.post(
        apiUri('/logout'),
        headers: {'Authorization': 'Bearer $tokenActual'},
      ).timeout(const Duration(seconds: 3));
    } catch (_) {
      // La sesión local ya fue eliminada aunque el servidor no responda.
    }
  }
}

class ApiAutenticada {
  static Map<String, String> _cabeceras() {
    return {
      'Content-Type': 'application/json',
      if (SesionUsuario.token != null)
        'Authorization': 'Bearer ${SesionUsuario.token}',
    };
  }

  static Future<http.Response> _controlar(
    Future<http.Response> peticion,
  ) async {
    final respuesta = await peticion;

    if (respuesta.statusCode == 423) {
      SesionUsuario.alBloquearse?.call();
    }

    if (respuesta.statusCode == 401) {
      SesionUsuario.invalidar(
        mensajeDe(
          decodificar(respuesta.body),
          'La sesión ha expirado. Inicia sesión nuevamente.',
        ),
      );
    }

    return respuesta;
  }

  static Future<http.Response> get(String ruta) {
    return _controlar(http.get(apiUri(ruta), headers: _cabeceras()));
  }

  static Future<http.Response> post(String ruta, Object cuerpo) {
    return _controlar(
      http.post(apiUri(ruta), headers: _cabeceras(), body: jsonEncode(cuerpo)),
    );
  }

  static Future<http.Response> put(String ruta, Object cuerpo) {
    return _controlar(
      http.put(apiUri(ruta), headers: _cabeceras(), body: jsonEncode(cuerpo)),
    );
  }

  static Future<http.Response> delete(String ruta) {
    return _controlar(http.delete(apiUri(ruta), headers: _cabeceras()));
  }

  static Future<http.Response> patch(String ruta, Object cuerpo) {
    return _controlar(
      http.patch(apiUri(ruta), headers: _cabeceras(), body: jsonEncode(cuerpo)),
    );
  }
}