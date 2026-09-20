import 'dart:convert';

// Direccion del servidor. Por defecto es el backend local.
// Para probar desde otra computadora se compila indicando otra direccion:
//   flutter build web --dart-define=API_URL=https://mi-direccion.trycloudflare.com
// En el emulador de Android usar http://10.0.2.2:8000
const String apiBaseUrl = String.fromEnvironment(
  'API_URL',
  defaultValue: 'http://127.0.0.1:8000',
);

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