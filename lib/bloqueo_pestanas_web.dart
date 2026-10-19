import 'dart:js_interop';

// Canal de mensajes entre pestañas del mismo navegador (BroadcastChannel).
@JS('BroadcastChannel')
extension type _CanalBroadcast._(JSObject _) implements JSObject {
  external _CanalBroadcast(String nombre);

  external void postMessage(JSAny? mensaje);

  external set onmessage(JSFunction? manejador);
}

extension type _EventoMensaje._(JSObject _) implements JSObject {
  external JSAny? get data;
}

// Cuando una pestaña bloquea o cierra la sesión, avisa a las demás pestañas
// abiertas del sistema para que hagan lo mismo.
class BloqueoPestanas {
  static _CanalBroadcast? _canal;

  static _CanalBroadcast? _obtenerCanal() {
    try {
      _canal ??= _CanalBroadcast('reservalab_bloqueo');
      return _canal;
    } catch (_) {
      return null;
    }
  }

  // Se llama una vez al iniciar la app: queda atento a los avisos.
  static void escuchar({
    required void Function() alBloquear,
    required void Function() alCerrar,
    void Function()? alActividad,
  }) {
    final canal = _obtenerCanal();

    if (canal == null) return;

    canal.onmessage = ((JSObject evento) {
      final mensaje = _EventoMensaje._(evento).data.dartify();

      if (mensaje == 'bloquear') {
        alBloquear();
      } else if (mensaje == 'cerrar') {
        alCerrar();
      } else if (mensaje == 'actividad') {
        alActividad?.call();
      }
    }).toJS;
  }

  static void _enviar(String mensaje) {
    try {
      _obtenerCanal()?.postMessage(mensaje.toJS);
    } catch (_) {
      // Si el navegador no soporta el canal, solo afecta a esta pestaña.
    }
  }

  // Avisa a las otras pestañas que esta se acaba de bloquear.
  static void avisarBloqueo() => _enviar('bloquear');

  // Avisa a las otras pestañas que en esta se cerró la sesión.
  static void avisarCierre() => _enviar('cerrar');

  // Avisa a las otras pestañas que el usuario esta usando el sistema, para
  // que no se bloqueen por inactividad mientras se trabaja en otra pestaña.
  static void avisarActividad() => _enviar('actividad');
}
