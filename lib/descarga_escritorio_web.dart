import 'dart:js_interop';

// Instalador de Windows, publicado junto con la web (carpeta web/descargas).
const String _rutaDescarga = 'descargas/ReservaLab_Setup.exe';

// Pagina de ReservaLab en Microsoft Store.
const String _urlTienda = 'https://apps.microsoft.com/detail/9nsxxdwc6rxf';

extension type _Navegador._(JSObject _) implements JSObject {
  external String get userAgent;
}

extension type _Enlace._(JSObject _) implements JSObject {
  external set href(String valor);

  external set download(String valor);

  external set target(String valor);

  external void click();
}

extension type _Documento._(JSObject _) implements JSObject {
  external _Enlace createElement(String etiqueta);
}

@JS('navigator')
external _Navegador get _navegador;

@JS('document')
external _Documento get _documento;

// Funcion definida en web/index.html: indica si el sistema ya se abrio como
// app instalada (en ese caso no se ofrece la descarga).
@JS('reservalabEsAppInstalada')
external bool _esAppInstalada();

// La opcion "Descargar app" se muestra solo en Windows y cuando el sistema se
// abre en el navegador (no dentro de la app ya instalada).
bool get puedeDescargarEscritorio {
  try {
    if (_esAppInstalada()) return false;
    return _navegador.userAgent.contains('Windows');
  } catch (_) {
    return false;
  }
}

// Abre la pagina de ReservaLab en Microsoft Store (instalacion sin avisos de
// Windows y con actualizaciones automaticas).
void abrirTiendaWindows() {
  final enlace = _documento.createElement('a');
  enlace.href = _urlTienda;
  enlace.target = '_blank';
  enlace.click();
}

// Descarga el instalador de la version de escritorio para Windows.
void descargarEscritorio() {
  final enlace = _documento.createElement('a');
  enlace.href = _rutaDescarga;
  enlace.download = 'ReservaLab_Setup.exe';
  enlace.click();
}
