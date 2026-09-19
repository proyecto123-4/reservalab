import 'dart:convert';

// En el emulador de Android usar http://10.0.2.2:8000
const String apiBaseUrl = 'http://127.0.0.1:8000';

Uri apiUri(String ruta) => Uri.parse('$apiBaseUrl$ruta');

dynamic decodificar(String cuerpo) {
  try {
    return jsonDecode(cuerpo);
  } catch (_) {
    return null;
  }
}

String mensajeDe(dynamic datos, String porDefecto) {
  if (datos is Map && datos['detail'] is String) {
    return datos['detail'] as String;
  }
  return porDefecto;
}

Map<String, String> erroresDe(dynamic datos) {
  if (datos is Map && datos['errores'] is Map) {
    return (datos['errores'] as Map).map(
      (clave, valor) => MapEntry(clave.toString(), valor.toString()),
    );
  }
  return {};
}