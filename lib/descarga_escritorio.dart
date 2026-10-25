// Descarga de la version de escritorio (instalador de Windows) desde la web.
// En web usa descarga_escritorio_web.dart; en Windows/Android no hace nada.
export 'descarga_escritorio_stub.dart'
    if (dart.library.js_interop) 'descarga_escritorio_web.dart';
