// Elige la versión según la plataforma: en web usa BroadcastChannel; en el
// resto (Windows, Android) no hace nada.
export 'bloqueo_pestanas_stub.dart'
    if (dart.library.js_interop) 'bloqueo_pestanas_web.dart';
