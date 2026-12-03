import 'dart:async';
import 'dart:convert';
import 'package:file_saver/file_saver.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import 'bloqueo_pestanas.dart';
import 'config.dart';
import 'descarga_escritorio.dart';
import 'exportar_reporte.dart';
import 'fondo_acceso.dart';
import 'sesion.dart';
import 'validadores.dart';

Future<void> guardarCsv(String contenido, String nombre) async {
  final bytes = Uint8List.fromList(
    utf8.encode('\uFEFF$contenido'),
  );

  await FileSaver.instance.saveFile(
    name: nombre,
    bytes: bytes,
    fileExtension: 'csv',
    mimeType: MimeType.csv,
  );
}

final GlobalKey<NavigatorState> navegadorKey = GlobalKey<NavigatorState>();

void main() {
  SesionUsuario.alInvalidarse = (mensaje) {
    navegadorKey.currentState?.pushAndRemoveUntil(
      MaterialPageRoute(
        builder: (context) => LoginPage(mensajeInicial: mensaje),
      ),
      (route) => false,
    );
  };

  SesionUsuario.alBloquearse = () {
    bloquearSesion(notificarServidor: false);
  };

  // Si se bloquea o se cierra la sesión en otra pestaña del navegador, esta
  // hace lo mismo (sin volver a avisar a las demás).
  BloqueoPestanas.escuchar(
    alBloquear: () {
      bloquearSesion(difundir: false);
    },
    alCerrar: () {
      cerrarSesionPorOtraPestana();
    },
    // Se desbloqueó en otra pestaña: esta también se desbloquea al instante.
    alDesbloquear: () {
      if (SesionUsuario.activa &&
          SesionUsuario.bloqueada &&
          PantallaBloqueoPage.cerrarDesdeFuera?.call() == true) {
        SesionUsuario.bloqueada = false;
        SesionUsuario.registrarActividad();
      }
    },
    // El usuario esta trabajando en otra pestaña: esta no cuenta como
    // inactiva.
    alActividad: () {
      SesionUsuario.registrarActividad();
    },
    // Una pestana nueva pregunta si ya hay una sesion abierta: se le da la
    // misma (una sola sesion por navegador, compartida entre pestanas).
    alPedirSesion: () {
      if (SesionUsuario.activa) {
        BloqueoPestanas.compartirSesion(SesionUsuario.comoMapa());
      }
    },
    alRecibirSesion: (datos) {
      adoptarSesionDeOtraPestana(datos);
    },
  );

  runApp(const ReservaLabApp());
}

class ReservaLabApp extends StatelessWidget {
  const ReservaLabApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: navegadorKey,
      debugShowCheckedModeBanner: false,
      title: 'ReservaLab',
      theme: ThemeData(
        colorSchemeSeed: const Color(0xFF6750A4),
        scaffoldBackgroundColor: const Color(0xFFE9EAEF),
        useMaterial3: true,
      ),
      builder: (context, child) {
        return GuardaInactividad(
          child: child ?? const SizedBox.shrink(),
        );
      },
      home: const LoginPage(),
    );
  }
}

class GuardaInactividad extends StatefulWidget {
  final Widget child;

  const GuardaInactividad({
    super.key,
    required this.child,
  });

  @override
  State<GuardaInactividad> createState() => _GuardaInactividadState();
}

class _GuardaInactividadState extends State<GuardaInactividad> {
  Timer? _reloj;
  bool _consultando = false;

  @override
  void initState() {
    super.initState();

    HardwareKeyboard.instance.addHandler(_alPulsarTecla);

    _reloj = Timer.periodic(
      const Duration(seconds: 1),
      (_) => _revisarInactividad(),
    );
  }

  bool _alPulsarTecla(KeyEvent evento) {
    _registrarActividad();

    return false;
  }

  DateTime _ultimoAvisoActividad = DateTime.fromMillisecondsSinceEpoch(0);

  // Registra la actividad en esta pestaña y, como mucho una vez por segundo,
  // se la avisa a las demas: el tiempo de inactividad cuenta para todo el
  // navegador, no por pestaña.
  void _registrarActividad() {
    SesionUsuario.registrarActividad();

    final ahora = DateTime.now();

    if (ahora.difference(_ultimoAvisoActividad) >=
        const Duration(seconds: 1)) {
      _ultimoAvisoActividad = ahora;

      if (SesionUsuario.activa && !SesionUsuario.bloqueada) {
        BloqueoPestanas.avisarActividad();
      }
    }
  }

  // Cada segundo consulta al servidor si la sesión sigue siendo válida.
  // Si un administrador inactivó la cuenta (o cambió su contraseña), el
  // servidor responde 401 y ApiAutenticada cierra la sesión sola.
  Future<void> _verificarSesionActiva() async {
    if (!SesionUsuario.activa || _consultando) return;

    _consultando = true;

    try {
      final respuesta = await ApiAutenticada.get('/sesion');

      if (respuesta.statusCode == 423) {
        // El servidor la tiene bloqueada: nada que reenviar.
        SesionUsuario.bloqueoPendiente = false;
      } else if (respuesta.statusCode == 200 &&
          SesionUsuario.activa &&
          SesionUsuario.bloqueada) {
        await _sincronizarBloqueoLocal();
      }
    } catch (_) {
      // Sin conexión: se reintenta en la próxima vuelta.
    } finally {
      _consultando = false;
    }
  }

  // Esta sesión está bloqueada en pantalla pero el servidor la da por activa:
  // o falta avisarle del bloqueo (no había conexión), o el usuario la
  // desbloqueó desde otro dispositivo (web o escritorio).
  Future<void> _sincronizarBloqueoLocal() async {
    if (SesionUsuario.bloqueoPendiente) {
      final respuesta = await ApiAutenticada.post('/sesion/bloquear', {});

      if (respuesta.statusCode == 200) SesionUsuario.bloqueoPendiente = false;

      return;
    }

    // Una respuesta en vuelo de antes del bloqueo no cuenta.
    if (DateTime.now().difference(SesionUsuario.bloqueadaDesde) <
        const Duration(seconds: 5)) {
      return;
    }

    if (PantallaBloqueoPage.cerrarDesdeFuera?.call() == true) {
      SesionUsuario.bloqueada = false;
      SesionUsuario.registrarActividad();
    }
  }

  void _revisarInactividad() {
    _verificarSesionActiva();

    if (!SesionUsuario.activa || SesionUsuario.bloqueada) return;

    final inactivo = DateTime.now().difference(SesionUsuario.ultimaActividad);

    if (inactivo >= Duration(minutes: SesionUsuario.inactividadMinutos)) {
      bloquearSesion();
    }
  }

  @override
  void dispose() {
    _reloj?.cancel();
    HardwareKeyboard.instance.removeHandler(_alPulsarTecla);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _registrarActividad(),
      onPointerMove: (_) => _registrarActividad(),
      onPointerHover: (_) => _registrarActividad(),
      onPointerSignal: (_) => _registrarActividad(),
      child: widget.child,
    );
  }
}

const Map<String, String> _cabeceraJson = {
  'Content-Type': 'application/json',
};

void mostrarMensaje(BuildContext context, String mensaje) {
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(content: Text(mensaje)),
  );
}

// Bloquea la sesión de este navegador o aplicación. Las pestañas del mismo
// navegador comparten la sesión, así que se bloquean juntas; otro navegador
// u otra aplicación (por ejemplo la de escritorio) tiene su propia sesión y
// su propio tiempo de inactividad.
Future<void> bloquearSesion({
  bool notificarServidor = true,
  bool difundir = true,
}) async {
  if (!SesionUsuario.activa || SesionUsuario.bloqueada) return;

  final navegador = navegadorKey.currentState;

  if (navegador == null) return;

  SesionUsuario.bloqueada = true;
  SesionUsuario.bloqueadaDesde = DateTime.now();

  navegador.push(
    MaterialPageRoute(
      builder: (context) => const PantallaBloqueoPage(),
    ),
  );

  // Avisa a las demás pestañas abiertas para que se bloqueen también.
  if (difundir) BloqueoPestanas.avisarBloqueo();

  if (!notificarServidor) return;

  try {
    final respuesta = await ApiAutenticada.post('/sesion/bloquear', {});

    SesionUsuario.bloqueoPendiente = respuesta.statusCode != 200;
  } catch (_) {
    // La pantalla ya quedó bloqueada; se reintenta cuando haya conexión.
    SesionUsuario.bloqueoPendiente = true;
  }
}

// Se cerró la sesión en otra pestaña: aquí también se cierra y se vuelve al
// inicio de sesión.
Future<void> cerrarSesionPorOtraPestana() async {
  if (!SesionUsuario.activa) return;

  await SesionUsuario.cerrar();

  navegadorKey.currentState?.pushAndRemoveUntil(
    MaterialPageRoute(
      builder: (context) => const LoginPage(
        mensajeInicial: 'Cerraste la sesión en otra pestaña.',
      ),
    ),
    (route) => false,
  );
}

// Otra pestana del navegador tiene una sesion abierta: esta entra con la
// misma, sin pedir usuario y contrasena. Asi no se pueden tener dos usuarios
// distintos en el mismo navegador (en navegadores distintos si se puede).
void adoptarSesionDeOtraPestana(Map<String, dynamic> datos) {
  if (SesionUsuario.activa) return;

  final token = datos['token'];
  final usuario = datos['usuario'];
  final rol = datos['rol'];

  if (token is! String || usuario is! String || rol is! String) return;

  final navegador = navegadorKey.currentState;

  if (navegador == null) return;

  SesionUsuario.iniciar(
    token: token,
    usuario: usuario,
    rol: rol,
    expiraEn: DateTime.tryParse(datos['expira_en']?.toString() ?? ''),
    inactividadMinutos: (datos['inactividad'] as num?)?.toInt() ?? 5,
  );

  navegador.pushAndRemoveUntil(
    MaterialPageRoute(
      builder: (context) => PanelPrincipalPage(usuario: usuario, rol: rol),
    ),
    (route) => false,
  );

  // Si la sesion estaba bloqueada en la otra pestana, esta tambien.
  if (datos['bloqueada'] == true) {
    bloquearSesion(notificarServidor: false, difundir: false);
  }
}

Future<void> cerrarSesion(BuildContext context) async {
  await SesionUsuario.cerrar();

  // Avisa a las demás pestañas abiertas para que también cierren sesión.
  BloqueoPestanas.avisarCierre();

  if (!context.mounted) return;

  Navigator.pushAndRemoveUntil(
    context,
    MaterialPageRoute(
      builder: (context) => const LoginPage(),
    ),
    (route) => false,
  );
}

void enfocarPrimerError(List<(FocusNode, String? Function())> campos) {
  for (final (foco, error) in campos) {
    if (error() != null) {
      foco.requestFocus();
      return;
    }
  }
}

// Convierte una fecha en formato ISO ('AAAA-MM-DD', como la devuelve el
// backend) a formato visible ('DD/MM/AAAA').
String formatearFechaIso(String iso) {
  final partes = iso.split('-');

  if (partes.length != 3) return iso;

  return '${partes[2]}/${partes[1]}/${partes[0]}';
}

// Convierte una fecha y hora en UTC (como las devuelve el backend, con "Z")
// a formato visible en hora local: 'DD/MM/AAAA HH:MM'. Si es nula, '—'.
String formatearFechaHoraIso(String? iso) {
  if (iso == null || iso.isEmpty) return '—';

  final fecha = DateTime.tryParse(iso);

  if (fecha == null) return iso;

  final local = fecha.toLocal();
  String dos(int v) => v.toString().padLeft(2, '0');

  return '${dos(local.day)}/${dos(local.month)}/${local.year} '
      '${dos(local.hour)}:${dos(local.minute)}';
}

const String mensajeSolicitudVencida =
    'No fue evaluada por un administrador y ya pasó la fecha de la '
    'solicitud. Ya no es válida: hay que volver a solicitarla.';

// Aviso que se muestra en una solicitud PENDIENTE a la que ya le paso la
// hora de fin sin ser aprobada ni rechazada.
Widget avisoSolicitudVencida(BuildContext context) {
  final colores = Theme.of(context).colorScheme;

  return Container(
    width: double.infinity,
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: colores.errorContainer.withValues(alpha: 0.4),
      borderRadius: BorderRadius.circular(8),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.info_outline, size: 18, color: colores.error),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            mensajeSolicitudVencida,
            style: const TextStyle(fontSize: 13),
          ),
        ),
      ],
    ),
  );
}

// Estado en una fila de tabla: el chip y, si la solicitud esta vencida, una
// etiqueta corta debajo.
Widget estadoConAvisoVencida(
  BuildContext context,
  Widget chip,
  Map<String, dynamic> reserva,
) {
  if (reserva['vencida'] != true) return chip;

  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      chip,
      const SizedBox(height: 4),
      Text(
        'Sin evaluar: ya pasó la fecha',
        style: TextStyle(
          fontSize: 11,
          color: Theme.of(context).colorScheme.error,
        ),
      ),
    ],
  );
}

// Boton "Actualizar" de las pantallas con listados: en pantallas anchas lleva
// texto; en las angostas queda solo el icono para que entre en el encabezado.
Widget botonActualizar({
  required VoidCallback? onPressed,
  required bool amplio,
}) {
  if (amplio) {
    return OutlinedButton.icon(
      onPressed: onPressed,
      icon: const Icon(Icons.refresh),
      label: const Text('Actualizar'),
    );
  }

  return IconButton.outlined(
    tooltip: 'Actualizar',
    onPressed: onPressed,
    icon: const Icon(Icons.refresh),
  );
}

class CampoTexto extends StatefulWidget {
  final TextEditingController controller;
  final FocusNode focusNode;
  final String etiqueta;
  final IconData? icono;
  final String? Function(String?) validator;
  final bool validarAlEscribir;
  final String? errorServidor;
  final VoidCallback? onCambio;
  final bool esPassword;
  final TextInputType? teclado;
  final TextInputAction accion;
  final ValueChanged<String>? onEnviar;
  final Listenable? revalidarCuando;
  final int? maxLength;
  final bool soloNumeros;

  const CampoTexto({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.etiqueta,
    this.icono,
    required this.validator,
    this.validarAlEscribir = false,
    this.errorServidor,
    this.onCambio,
    this.esPassword = false,
    this.teclado,
    this.accion = TextInputAction.next,
    this.onEnviar,
    this.revalidarCuando,
    this.maxLength,
    this.soloNumeros = false,
  });

  @override
  State<CampoTexto> createState() => _CampoTextoState();
}

class _CampoTextoState extends State<CampoTexto> {
  final GlobalKey<FormFieldState<String>> _campoKey =
      GlobalKey<FormFieldState<String>>();

  bool _tocado = false;
  bool _validadoAlSalir = false;
  bool _ocultar = true;

  @override
  void initState() {
    super.initState();
    widget.focusNode.addListener(_alCambiarFoco);
    widget.revalidarCuando?.addListener(_alCambiarOtroCampo);
  }

  void _alCambiarFoco() {
    if (!widget.focusNode.hasFocus && _tocado) {
      _campoKey.currentState?.validate();

      if (mounted && !_validadoAlSalir) {
        setState(() {
          _validadoAlSalir = true;
        });
      }
    }
  }

  void _alCambiarOtroCampo() {
    if (_tocado) {
      _campoKey.currentState?.validate();
    }
  }

  @override
  void dispose() {
    widget.focusNode.removeListener(_alCambiarFoco);
    widget.revalidarCuando?.removeListener(_alCambiarOtroCampo);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final validar = widget.validarAlEscribir || _validadoAlSalir;

    return TextFormField(
      key: _campoKey,
      controller: widget.controller,
      focusNode: widget.focusNode,
      obscureText: widget.esPassword && _ocultar,
      keyboardType: widget.teclado,
      textInputAction: widget.accion,
      // Con maxLength el campo deja de aceptar caracteres al llegar al tope
      // (tambien al pegar texto largo). No se muestra contador.
      inputFormatters: [
        if (widget.soloNumeros) FilteringTextInputFormatter.digitsOnly,
        if (widget.maxLength != null)
          LengthLimitingTextInputFormatter(widget.maxLength),
      ],
      autovalidateMode: validar
          ? AutovalidateMode.onUserInteraction
          : AutovalidateMode.disabled,
      validator: widget.validator,
      forceErrorText: widget.errorServidor,
      onChanged: (_) {
        _tocado = true;
        widget.onCambio?.call();
      },
      onFieldSubmitted: widget.onEnviar,
      decoration: InputDecoration(
        labelText: widget.etiqueta,
        counterText: '',
        border: const OutlineInputBorder(),
        prefixIcon: widget.icono == null ? null : Icon(widget.icono),
        suffixIcon: widget.esPassword
            ? IconButton(
                tooltip: _ocultar ? 'Mostrar contraseña' : 'Ocultar contraseña',
                icon: Icon(
                  _ocultar ? Icons.visibility : Icons.visibility_off,
                ),
                onPressed: () {
                  setState(() {
                    _ocultar = !_ocultar;
                  });
                },
              )
            : null,
      ),
    );
  }
}

class RequisitosPassword extends StatelessWidget {
  final TextEditingController controller;
  final FocusNode focusNode;

  const RequisitosPassword({
    super.key,
    required this.controller,
    required this.focusNode,
  });

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([controller, focusNode]),
      builder: (context, _) {
        final requisitos =
            Validadores.requisitosPassword(controller.text);

        final completo = requisitos.every((r) => r.cumplido);

        final visible =
            (focusNode.hasFocus || controller.text.isNotEmpty) && !completo;

        if (!visible) return const SizedBox.shrink();

        return Padding(
          padding: const EdgeInsets.only(top: 10, left: 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final requisito in requisitos)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    children: [
                      Icon(
                        requisito.cumplido
                            ? Icons.check_circle
                            : Icons.radio_button_unchecked,
                        size: 16,
                        color: requisito.cumplido
                            ? Colors.green
                            : Colors.grey,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          requisito.texto,
                          style: TextStyle(
                            fontSize: 13,
                            color: requisito.cumplido
                                ? Colors.green
                                : Colors.grey[700],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class MensajeError extends StatelessWidget {
  final String texto;

  const MensajeError({super.key, required this.texto});

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.error;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        border: Border.all(color: color.withValues(alpha: 0.5)),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline, color: color, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              texto,
              style: TextStyle(color: color),
            ),
          ),
        ],
      ),
    );
  }
}

class LoginPage extends StatefulWidget {
  final String? mensajeInicial;

  const LoginPage({super.key, this.mensajeInicial});

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final _formKey = GlobalKey<FormState>();

  final usuarioController = TextEditingController();
  final passwordController = TextEditingController();

  final usuarioFocusNode = FocusNode();
  final passwordFocusNode = FocusNode();

  bool cargando = false;
  bool validarAlEscribir = false;
  String? errorGeneral;

  @override
  void initState() {
    super.initState();

    errorGeneral = widget.mensajeInicial;

    // Si ya hay una sesion abierta en otra pestana de este navegador, se
    // entra con esa misma. Solo se pregunta en una pestana nueva (sin aviso
    // previo), para no recuperar una sesion que acaba de caducar.
    if (widget.mensajeInicial == null) BloqueoPestanas.pedirSesion();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      usuarioFocusNode.requestFocus();
    });
  }

  void limpiarErrorGeneral() {
    if (errorGeneral != null) {
      setState(() {
        errorGeneral = null;
      });
    }
  }

  Future<void> iniciarSesion() async {
    setState(() {
      validarAlEscribir = true;
      errorGeneral = null;
    });

    if (!_formKey.currentState!.validate()) {
      enfocarPrimerError([
        (
          usuarioFocusNode,
          () => Validadores.usuario(usuarioController.text),
        ),
        (
          passwordFocusNode,
          () => Validadores.passwordLogin(passwordController.text),
        ),
      ]);
      return;
    }

    final usuario = usuarioController.text.trim();
    final password = passwordController.text;

    setState(() {
      cargando = true;
    });

    try {
      final respuesta = await http.post(
        apiUri('/login'),
        headers: _cabeceraJson,
        body: jsonEncode({
          'usuario': usuario,
          'password': password,
        }),
      );

      if (!mounted) return;

      setState(() {
        cargando = false;
      });

      final datos = decodificar(respuesta.body);

      if (respuesta.statusCode == 200 &&
          datos is Map &&
          datos['token'] is String) {
        SesionUsuario.iniciar(
          token: datos['token'],
          usuario: datos['usuario'],
          rol: datos['rol'],
          expiraEn: DateTime.tryParse(datos['expira_en']?.toString() ?? ''),
          inactividadMinutos:
              (datos['inactividad_minutos'] as num?)?.toInt() ?? 5,
        );

        // Las demas pestanas de este navegador entran con esta misma sesion.
        BloqueoPestanas.compartirSesion(SesionUsuario.comoMapa());

        Navigator.pushReplacement(
          context,
          MaterialPageRoute(
            builder: (context) => PanelPrincipalPage(
              usuario: datos['usuario'],
              rol: datos['rol'],
            ),
          ),
        );
      } else {
        setState(() {
          errorGeneral = mensajeDe(
            datos,
            'Usuario o contraseña incorrectos',
          );
        });
      }
    } catch (e) {
      if (!mounted) return;

      setState(() {
        cargando = false;
        errorGeneral = 'No se pudo conectar con el servidor';
      });
    }
  }

  @override
  void dispose() {
    usuarioController.dispose();
    passwordController.dispose();
    usuarioFocusNode.dispose();
    passwordFocusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: SizedBox(
            width: 400,
            child: Card(
              elevation: 16,
              color: colorTarjetaAcceso,
              surfaceTintColor: Colors.transparent,
              shadowColor: Colors.black,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20),
              ),
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Form(
                  key: _formKey,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(16),
                        child: Image.asset(
                          'assets/logo.png',
                          width: 96,
                          height: 96,
                          fit: BoxFit.cover,
                        ),
                      ),
                      const SizedBox(height: 16),
                      const Text(
                        'ReservaLab',
                        style: TextStyle(
                          fontSize: 30,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 8),
                      const Text(
                        'Gestión de reservas de laboratorio',
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 32),
                      CampoTexto(
                        controller: usuarioController,
                        focusNode: usuarioFocusNode,
                        etiqueta: 'Usuario',
                        icono: Icons.person,
                        validator: Validadores.usuario,
                        validarAlEscribir: validarAlEscribir,
                        onCambio: limpiarErrorGeneral,
                        onEnviar: (_) {
                          passwordFocusNode.requestFocus();
                        },
                      ),
                      const SizedBox(height: 16),
                      CampoTexto(
                        controller: passwordController,
                        focusNode: passwordFocusNode,
                        etiqueta: 'Contraseña',
                        icono: Icons.lock,
                        esPassword: true,
                        validator: Validadores.passwordLogin,
                        validarAlEscribir: validarAlEscribir,
                        accion: TextInputAction.done,
                        onCambio: limpiarErrorGeneral,
                        onEnviar: (_) {
                          iniciarSesion();
                        },
                      ),
                      const SizedBox(height: 12),
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton(
                          onPressed: () {
                            Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (context) =>
                                    const RecuperarPasswordPage(),
                              ),
                            );
                          },
                          child: const Text(
                            '¿Olvidó su contraseña?',
                          ),
                        ),
                      ),
                      if (errorGeneral != null) ...[
                        const SizedBox(height: 4),
                        MensajeError(texto: errorGeneral!),
                      ],
                      const SizedBox(height: 12),
                      SizedBox(
                        width: double.infinity,
                        child: ElevatedButton(
                          onPressed: cargando ? null : iniciarSesion,
                          child: cargando
                              ? const SizedBox(
                                  width: 22,
                                  height: 22,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Text(
                                  'Ingresar',
                                ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ).conFondoAcceso(),
    );
  }
}

class RecuperarPasswordPage extends StatefulWidget {
  const RecuperarPasswordPage({super.key});

  @override
  State<RecuperarPasswordPage> createState() =>
      _RecuperarPasswordPageState();
}

class _RecuperarPasswordPageState extends State<RecuperarPasswordPage> {
  final _formKey = GlobalKey<FormState>();

  final emailController = TextEditingController();
  final emailFocusNode = FocusNode();

  bool cargando = false;
  bool validarAlEscribir = false;
  String? errorEmail;

  Future<void> recuperarPassword() async {
    setState(() {
      validarAlEscribir = true;
    });

    if (!_formKey.currentState!.validate()) {
      emailFocusNode.requestFocus();
      return;
    }

    final email = emailController.text.trim();

    setState(() {
      cargando = true;
    });

    try {
      final respuesta = await http.post(
        apiUri('/recuperar-password'),
        headers: _cabeceraJson,
        body: jsonEncode({
          'email': email,
        }),
      );

      if (!mounted) return;

      setState(() {
        cargando = false;
      });

      final datos = decodificar(respuesta.body);

      if (respuesta.statusCode == 200) {
        mostrarMensaje(
          context,
          datos is Map && datos['mensaje'] is String
              ? datos['mensaje'] as String
              : 'Se envió el correo de recuperación',
        );

        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => const RestablecerPasswordPage(),
          ),
        );
      } else {
        final mensajeEmail = erroresDe(datos)['email'] ??
            (respuesta.statusCode == 404 ? mensajeDe(datos, '') : null);

        if (mensajeEmail != null && mensajeEmail.isNotEmpty) {
          setState(() {
            errorEmail = mensajeEmail;
          });
          emailFocusNode.requestFocus();
        } else {
          mostrarMensaje(
            context,
            mensajeDe(datos, 'No se pudo procesar la solicitud'),
          );
        }
      }
    } catch (e) {
      if (!mounted) return;

      setState(() {
        cargando = false;
      });

      mostrarMensaje(context, 'No se pudo conectar con el servidor');
    }
  }

  @override
  void dispose() {
    emailController.dispose();
    emailFocusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        foregroundColor: Colors.white,
        elevation: 0,
        scrolledUnderElevation: 0,
        title: const Text(
          'Recuperar contraseña',
        ),
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: SizedBox(
            width: 400,
            child: Card(
              elevation: 16,
              color: colorTarjetaAcceso,
              surfaceTintColor: Colors.transparent,
              shadowColor: Colors.black,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20),
              ),
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Form(
                  key: _formKey,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.lock_reset,
                        size: 60,
                      ),
                      const SizedBox(height: 20),
                      const Text(
                        'Recuperar contraseña',
                        style: TextStyle(
                          fontSize: 26,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 12),
                      const Text(
                        'Ingrese el correo asociado a su cuenta.',
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 24),
                      CampoTexto(
                        controller: emailController,
                        focusNode: emailFocusNode,
                        etiqueta: 'Correo electrónico',
                        icono: Icons.email,
                        teclado: TextInputType.emailAddress,
                        validator: Validadores.email,
                        validarAlEscribir: validarAlEscribir,
                        errorServidor: errorEmail,
                        accion: TextInputAction.done,
                        onCambio: () {
                          if (errorEmail != null) {
                            setState(() {
                              errorEmail = null;
                            });
                          }
                        },
                        onEnviar: (_) {
                          recuperarPassword();
                        },
                      ),
                      const SizedBox(height: 20),
                      SizedBox(
                        width: double.infinity,
                        child: ElevatedButton(
                          onPressed: cargando ? null : recuperarPassword,
                          child: cargando
                              ? const SizedBox(
                                  width: 22,
                                  height: 22,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Text(
                                  'Enviar correo',
                                ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextButton(
                        onPressed: () {
                          Navigator.pop(context);
                        },
                        child: const Text(
                          'Volver al inicio de sesión',
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ).conFondoAcceso(),
    );
  }
}

class RestablecerPasswordPage extends StatefulWidget {
  const RestablecerPasswordPage({super.key});

  @override
  State<RestablecerPasswordPage> createState() =>
      _RestablecerPasswordPageState();
}

class _RestablecerPasswordPageState extends State<RestablecerPasswordPage> {
  final _formKey = GlobalKey<FormState>();

  final tokenController = TextEditingController();
  final passwordController = TextEditingController();
  final repetirPasswordController = TextEditingController();

  final tokenFocusNode = FocusNode();
  final passwordFocusNode = FocusNode();
  final repetirPasswordFocusNode = FocusNode();

  bool cargando = false;
  bool validarAlEscribir = false;

  // Paso 1: se pide solo el código. Paso 2 (codigoVerificado): se piden las
  // contraseñas nuevas.
  bool codigoVerificado = false;
  String? errorToken;
  String? errorPassword;

  Future<void> verificarCodigo() async {
    setState(() {
      validarAlEscribir = true;
    });

    if (!_formKey.currentState!.validate()) {
      tokenFocusNode.requestFocus();
      return;
    }

    final token = tokenController.text.trim();

    setState(() {
      cargando = true;
    });

    try {
      final respuesta = await http.post(
        apiUri('/verificar-codigo-recuperacion'),
        headers: _cabeceraJson,
        body: jsonEncode({'token': token}),
      );

      if (!mounted) return;

      setState(() {
        cargando = false;
      });

      final datos = decodificar(respuesta.body);

      if (respuesta.statusCode == 200) {
        setState(() {
          codigoVerificado = true;
          validarAlEscribir = false;
          errorToken = null;
        });

        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) passwordFocusNode.requestFocus();
        });
      } else {
        final errores = erroresDe(datos);

        if (errores.containsKey('token')) {
          setState(() {
            errorToken = errores['token'];
          });
          tokenFocusNode.requestFocus();
        } else {
          mostrarMensaje(
            context,
            mensajeDe(datos, 'No se pudo verificar el código'),
          );
        }
      }
    } catch (e) {
      if (!mounted) return;

      setState(() {
        cargando = false;
      });

      mostrarMensaje(context, 'No se pudo conectar con el servidor');
    }
  }

  Future<void> restablecerPassword() async {
    setState(() {
      validarAlEscribir = true;
    });

    if (!_formKey.currentState!.validate()) {
      enfocarPrimerError([
        (
          passwordFocusNode,
          () => Validadores.password(
                passwordController.text,
                mensajeVacio: 'Introduce la nueva contraseña.',
              ),
        ),
        (
          repetirPasswordFocusNode,
          () => Validadores.repetirPassword(
                repetirPasswordController.text,
                passwordController.text,
              ),
        ),
      ]);
      return;
    }

    final token = tokenController.text.trim();
    final nuevaPassword = passwordController.text;

    setState(() {
      cargando = true;
    });

    try {
      final respuesta = await http.post(
        apiUri('/restablecer-password'),
        headers: _cabeceraJson,
        body: jsonEncode({
          'token': token,
          'nueva_password': nuevaPassword,
        }),
      );

      if (!mounted) return;

      setState(() {
        cargando = false;
      });

      final datos = decodificar(respuesta.body);

      if (respuesta.statusCode == 200) {
        mostrarMensaje(
          context,
          datos is Map && datos['mensaje'] is String
              ? datos['mensaje'] as String
              : 'Contraseña restablecida correctamente',
        );

        Navigator.pushAndRemoveUntil(
          context,
          MaterialPageRoute(
            builder: (context) => const LoginPage(),
          ),
          (route) => false,
        );
      } else {
        final errores = erroresDe(datos);

        if (errores.containsKey('token')) {
          // El código venció mientras se escribía la contraseña: se vuelve
          // al paso 1 mostrando el motivo.
          setState(() {
            codigoVerificado = false;
            validarAlEscribir = false;
            errorToken = errores['token'];
            passwordController.clear();
            repetirPasswordController.clear();
          });

          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) tokenFocusNode.requestFocus();
          });
        } else if (errores.containsKey('nueva_password')) {
          setState(() {
            errorPassword = errores['nueva_password'];
          });
          passwordFocusNode.requestFocus();
        } else {
          mostrarMensaje(
            context,
            mensajeDe(datos, 'No se pudo restablecer la contraseña'),
          );
        }
      }
    } catch (e) {
      if (!mounted) return;

      setState(() {
        cargando = false;
      });

      mostrarMensaje(context, 'No se pudo conectar con el servidor');
    }
  }

  @override
  void dispose() {
    tokenController.dispose();
    passwordController.dispose();
    repetirPasswordController.dispose();
    tokenFocusNode.dispose();
    passwordFocusNode.dispose();
    repetirPasswordFocusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        foregroundColor: Colors.white,
        elevation: 0,
        scrolledUnderElevation: 0,
        title: const Text(
          'Restablecer contraseña',
        ),
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: SizedBox(
            width: 400,
            child: Card(
              elevation: 16,
              color: colorTarjetaAcceso,
              surfaceTintColor: Colors.transparent,
              shadowColor: Colors.black,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20),
              ),
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Form(
                  key: _formKey,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        codigoVerificado ? Icons.lock_reset : Icons.password,
                        size: 60,
                      ),
                      const SizedBox(height: 20),
                      const Text(
                        'Restablecer contraseña',
                        style: TextStyle(
                          fontSize: 26,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        codigoVerificado
                            ? 'Código verificado. Elige tu nueva contraseña.'
                            : 'Introduce el código de recuperación que enviamos a tu correo.',
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 24),
                      if (!codigoVerificado) ...[
                        CampoTexto(
                          controller: tokenController,
                          focusNode: tokenFocusNode,
                          etiqueta: 'Código de recuperación',
                          icono: Icons.key,
                          validator: Validadores.codigoRecuperacion,
                          validarAlEscribir: validarAlEscribir,
                          errorServidor: errorToken,
                          accion: TextInputAction.done,
                          onCambio: () {
                            if (errorToken != null) {
                              setState(() {
                                errorToken = null;
                              });
                            }
                          },
                          onEnviar: (_) {
                            verificarCodigo();
                          },
                        ),
                        const SizedBox(height: 20),
                        SizedBox(
                          width: double.infinity,
                          child: ElevatedButton(
                            onPressed: cargando ? null : verificarCodigo,
                            child: cargando
                                ? const SizedBox(
                                    width: 22,
                                    height: 22,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Text('Verificar código'),
                          ),
                        ),
                      ] else ...[
                        CampoTexto(
                          controller: passwordController,
                          focusNode: passwordFocusNode,
                          etiqueta: 'Nueva contraseña',
                          icono: Icons.lock,
                          esPassword: true,
                          validator: (valor) => Validadores.password(
                            valor,
                            mensajeVacio: 'Introduce la nueva contraseña.',
                          ),
                          validarAlEscribir: validarAlEscribir,
                          errorServidor: errorPassword,
                          onCambio: () {
                            if (errorPassword != null) {
                              setState(() {
                                errorPassword = null;
                              });
                            }
                          },
                          onEnviar: (_) {
                            repetirPasswordFocusNode.requestFocus();
                          },
                        ),
                        RequisitosPassword(
                          controller: passwordController,
                          focusNode: passwordFocusNode,
                        ),
                        const SizedBox(height: 16),
                        CampoTexto(
                          controller: repetirPasswordController,
                          focusNode: repetirPasswordFocusNode,
                          etiqueta: 'Repetir nueva contraseña',
                          icono: Icons.lock_outline,
                          esPassword: true,
                          validator: (valor) => Validadores.repetirPassword(
                            valor,
                            passwordController.text,
                          ),
                          validarAlEscribir: validarAlEscribir,
                          accion: TextInputAction.done,
                          revalidarCuando: passwordController,
                          onEnviar: (_) {
                            restablecerPassword();
                          },
                        ),
                        const SizedBox(height: 20),
                        SizedBox(
                          width: double.infinity,
                          child: ElevatedButton(
                            onPressed: cargando ? null : restablecerPassword,
                            child: cargando
                                ? const SizedBox(
                                    width: 22,
                                    height: 22,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Text('Restablecer contraseña'),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ).conFondoAcceso(),
    );
  }
}

class OpcionMenu {
  final IconData icon;
  final String titulo;
  final String descripcion;
  final String? clave;
  final VoidCallback? accion;

  const OpcionMenu({
    required this.icon,
    required this.titulo,
    required this.descripcion,
    this.clave,
    this.accion,
  });

  bool get disponible => accion != null;
}

class SeccionMenu {
  final String titulo;
  final IconData icon;
  final List<OpcionMenu> opciones;

  const SeccionMenu(this.titulo, this.icon, this.opciones);
}

class MetricaDashboard {
  final IconData icon;
  final String titulo;
  final String detalle;
  final String clave;

  const MetricaDashboard(this.icon, this.titulo, this.detalle, this.clave);
}

class PanelPrincipalPage extends StatefulWidget {
  final String usuario;
  final String rol;

  const PanelPrincipalPage({
    super.key,
    required this.usuario,
    required this.rol,
  });

  @override
  State<PanelPrincipalPage> createState() => _PanelPrincipalPageState();
}

enum VistaPanel {
  inicio,
  usuarios,
  usuarioNuevo,
  usuarioEditar,
  recursos,
  recursoNuevo,
  recursoEditar,
  reservaNueva,
  estadoReservas,
  misReservas,
  reporteReservas,
  historialCambios,
}

class _PanelPrincipalPageState extends State<PanelPrincipalPage> {
  VistaPanel vista = VistaPanel.inicio;
  Map<String, dynamic>? usuarioEnEdicion;
  Map<String, dynamic>? recursoEnEdicion;

  Map<String, dynamic>? valoresMetricas;
  bool cargandoMetricas = true;

  String get usuario => widget.usuario;
  String get rol => widget.rol;

  bool get esAdministrador => rol == 'ADMINISTRADOR';

  @override
  void initState() {
    super.initState();
    cargarMetricas();
  }

  Future<void> cargarMetricas() async {
    setState(() {
      cargandoMetricas = true;
    });

    try {
      final respuesta = await ApiAutenticada.get('/dashboard/metricas');

      if (!mounted || !SesionUsuario.activa) return;

      if (respuesta.statusCode == 200) {
        setState(() {
          valoresMetricas = decodificar(respuesta.body) as Map<String, dynamic>?;
          cargandoMetricas = false;
        });
      } else {
        setState(() {
          cargandoMetricas = false;
        });
      }
    } catch (e) {
      if (!mounted) return;

      setState(() {
        cargandoMetricas = false;
      });
    }
  }

  // Vistas que solo puede abrir un administrador. El resto (inicio y
  // reservaNueva) estan permitidas para cualquier usuario autenticado.
  static const _vistasAdministrador = {
    VistaPanel.usuarios,
    VistaPanel.usuarioNuevo,
    VistaPanel.usuarioEditar,
    VistaPanel.recursos,
    VistaPanel.recursoNuevo,
    VistaPanel.recursoEditar,
    VistaPanel.estadoReservas,
    VistaPanel.reporteReservas,
    VistaPanel.historialCambios,
  };

  void abrirVista(
    VistaPanel nueva, {
    Map<String, dynamic>? usuarioEditar,
    Map<String, dynamic>? recursoEditar,
  }) {
    if (!esAdministrador && _vistasAdministrador.contains(nueva)) return;

    setState(() {
      vista = nueva;
      usuarioEnEdicion = usuarioEditar;
      recursoEnEdicion = recursoEditar;
    });

    if (nueva == VistaPanel.inicio) {
      cargarMetricas();
    }
  }

  bool estaSeleccionada(OpcionMenu opcion) {
    if (opcion.clave == 'usuarios') {
      return vista == VistaPanel.usuarios ||
          vista == VistaPanel.usuarioNuevo ||
          vista == VistaPanel.usuarioEditar;
    }

    if (opcion.clave == 'recursos') {
      return vista == VistaPanel.recursos ||
          vista == VistaPanel.recursoNuevo ||
          vista == VistaPanel.recursoEditar;
    }

    if (opcion.clave == 'reservaNueva') {
      return vista == VistaPanel.reservaNueva;
    }

    if (opcion.clave == 'estadoReservas') {
      return vista == VistaPanel.estadoReservas;
    }

    if (opcion.clave == 'misReservas') {
      return vista == VistaPanel.misReservas;
    }

    if (opcion.clave == 'reporteReservas') {
      return vista == VistaPanel.reporteReservas;
    }

    if (opcion.clave == 'historialCambios') {
      return vista == VistaPanel.historialCambios;
    }

    return false;
  }

  int indiceBarraInferior(List<SeccionMenu> secciones) {
    if (vista == VistaPanel.inicio) return 0;

    for (var i = 0; i < secciones.length; i++) {
      if (secciones[i].opciones.any(estaSeleccionada)) return i + 1;
    }

    return 0;
  }

  String get nombreRol {
    switch (rol) {
      case 'ADMINISTRADOR':
        return 'Administrador';
      case 'SOLICITANTE':
        return 'Solicitante';
      default:
        return rol;
    }
  }

  String get inicial {
    if (usuario.isEmpty) return '?';

    return usuario.substring(0, 1).toUpperCase();
  }

  void abrirOpcion(BuildContext context, OpcionMenu opcion) {
    if (opcion.accion != null) {
      opcion.accion!();
      return;
    }

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '${opcion.titulo} se encuentra en desarrollo',
        ),
      ),
    );
  }

  List<SeccionMenu> menuSegunRol(BuildContext context) {
    if (rol == 'ADMINISTRADOR') {
      return [
        SeccionMenu(
          'Administración',
          Icons.settings,
          [
            OpcionMenu(
              icon: Icons.people,
              titulo: 'Mantenimiento de usuarios',
              descripcion: 'Alta, baja, modificación y consulta de usuarios.',
              clave: 'usuarios',
              accion: () => abrirVista(VistaPanel.usuarios),
            ),
            OpcionMenu(
              icon: Icons.inventory_2,
              titulo: 'Mantenimiento de recursos',
              descripcion:
                  'Administración de laboratorios y recursos académicos.',
              clave: 'recursos',
              accion: () => abrirVista(VistaPanel.recursos),
            ),
          ],
        ),
        SeccionMenu(
          'Reservas',
          Icons.calendar_month,
          [
            // "Solicitud de reservas" (reservaNueva) es exclusivo del rol
            // SOLICITANTE: el administrador no solicita reservas, solo las
            // evalua. Ver menuSegunRol para SOLICITANTE, mas abajo.
            OpcionMenu(
              icon: Icons.pending_actions,
              titulo: 'Estado de reservas',
              descripcion:
                  'Revisión y aprobación o rechazo de solicitudes de reserva.',
              clave: 'estadoReservas',
              accion: () => abrirVista(VistaPanel.estadoReservas),
            ),
          ],
        ),
        SeccionMenu(
          'Reportes',
          Icons.bar_chart,
          [
            OpcionMenu(
              icon: Icons.assessment,
              titulo: 'Reporte de reservas',
              descripcion: 'Reportes por fecha, recurso y estado de reserva.',
              clave: 'reporteReservas',
              accion: () => abrirVista(VistaPanel.reporteReservas),
            ),
            OpcionMenu(
              icon: Icons.history,
              titulo: 'Historial de cambios',
              descripcion:
                  'Registro de los cambios realizados sobre las reservas.',
              clave: 'historialCambios',
              accion: () => abrirVista(VistaPanel.historialCambios),
            ),
          ],
        ),
      ];
    }

    if (rol == 'SOLICITANTE') {
      return [
        SeccionMenu(
          'Reservas',
          Icons.calendar_month,
          [
            OpcionMenu(
              icon: Icons.add_circle_outline,
              titulo: 'Solicitar reserva',
              descripcion: 'Registro de una nueva solicitud de reserva.',
              clave: 'reservaNueva',
              accion: () => abrirVista(VistaPanel.reservaNueva),
            ),
            OpcionMenu(
              icon: Icons.list_alt,
              titulo: 'Consultar mis reservas',
              descripcion: 'Consulta de tus reservas y cancelación cuando corresponda.',
              clave: 'misReservas',
              accion: () => abrirVista(VistaPanel.misReservas),
            ),
          ],
        ),
      ];
    }

    return const [];
  }

  List<MetricaDashboard> metricas() {
    if (esAdministrador) {
      return const [
        MetricaDashboard(
          Icons.event_note,
          'Total de reservas',
          'Historial acumulado',
          'total',
        ),
        MetricaDashboard(
          Icons.hourglass_top,
          'Reservas pendientes',
          'Requieren revisión',
          'pendientes',
        ),
        MetricaDashboard(
          Icons.check_circle_outline,
          'Reservas aprobadas',
          'Listas para uso',
          'aprobadas',
        ),
        MetricaDashboard(
          Icons.cancel_outlined,
          'Reservas canceladas',
          'Fuera de término',
          'canceladas',
        ),
        MetricaDashboard(
          Icons.local_shipping_outlined,
          'Reservas entregadas',
          'Recursos en uso',
          'entregadas',
        ),
        MetricaDashboard(
          Icons.assignment_returned_outlined,
          'Reservas devueltas',
          'Recursos recibidos',
          'devueltas',
        ),
      ];
    }

    return const [
      MetricaDashboard(
        Icons.event_note,
        'Mis reservas',
        'Historial acumulado',
        'total',
      ),
      MetricaDashboard(
        Icons.hourglass_top,
        'Mis reservas pendientes',
        'Esperando respuesta',
        'pendientes',
      ),
      MetricaDashboard(
        Icons.check_circle_outline,
        'Mis reservas aprobadas',
        'Listas para uso',
        'aprobadas',
      ),
      MetricaDashboard(
        Icons.cancel_outlined,
        'Mis reservas canceladas',
        'Fuera de término',
        'canceladas',
      ),
      MetricaDashboard(
        Icons.local_shipping_outlined,
        'Mis reservas entregadas',
        'Recursos que tenés',
        'entregadas',
      ),
      MetricaDashboard(
        Icons.assignment_returned_outlined,
        'Mis reservas devueltas',
        'Recursos devueltos',
        'devueltas',
      ),
    ];
  }

  String valorMetrica(MetricaDashboard metrica) {
    final valor = valoresMetricas?[metrica.clave];

    if (valor == null) return '—';

    return valor.toString();
  }

  Widget menuUsuario(BuildContext context, {bool mostrarNombre = true}) {
    return PopupMenuButton<String>(
      tooltip: 'Cuenta',
      offset: const Offset(0, 48),
      onSelected: (valor) {
        if (valor == 'descargar') {
          descargarEscritorio();
        } else if (valor == 'tienda') {
          abrirTiendaWindows();
        } else if (valor == 'bloquear') {
          bloquearSesion();
        } else if (valor == 'salir') {
          cerrarSesion(context);
        }
      },
      itemBuilder: (context) => [
        const PopupMenuItem<String>(
          value: 'bloquear',
          child: Row(
            children: [
              Icon(Icons.lock_clock),
              SizedBox(width: 12),
              Text('Bloquear sesión'),
            ],
          ),
        ),
        if (puedeDescargarEscritorio)
          const PopupMenuItem<String>(
            value: 'tienda',
            child: Row(
              children: [
                Icon(Icons.storefront),
                SizedBox(width: 12),
                Text('Instalar desde Microsoft Store'),
              ],
            ),
          ),
        if (puedeDescargarEscritorio)
          const PopupMenuItem<String>(
            value: 'descargar',
            child: Row(
              children: [
                Icon(Icons.download),
                SizedBox(width: 12),
                Text('Descargar instalador (.exe)'),
              ],
            ),
          ),
        const PopupMenuItem<String>(
          value: 'salir',
          child: Row(
            children: [
              Icon(Icons.logout),
              SizedBox(width: 12),
              Text('Cerrar sesión'),
            ],
          ),
        ),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (mostrarNombre)
              Padding(
                padding: const EdgeInsets.only(right: 12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      usuario,
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      nombreRol,
                      style: const TextStyle(fontSize: 12),
                    ),
                  ],
                ),
              ),
            CircleAvatar(
              backgroundColor:
                  Theme.of(context).colorScheme.primaryContainer,
              child: Text(
                inicial,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onPrimaryContainer,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  AppBar barraEscritorio(BuildContext context) {
    final colores = Theme.of(context).colorScheme;

    return AppBar(
      automaticallyImplyLeading: false,
      backgroundColor: colores.surfaceContainerHigh,
      title: Row(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: 14,
              vertical: 6,
            ),
            decoration: BoxDecoration(
              color: colores.primary,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              'ReservaLab',
              style: TextStyle(
                color: colores.onPrimary,
                fontSize: 18,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
          const SizedBox(width: 16),
          const Flexible(
            child: Text(
              'Sistema de Reservas de Laboratorios y Recursos Académicos',
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 15),
            ),
          ),
        ],
      ),
      actions: [
        menuUsuario(context),
        const SizedBox(width: 16),
      ],
    );
  }

  String get tituloMovil {
    switch (vista) {
      case VistaPanel.usuarios:
        return 'Usuarios';
      case VistaPanel.usuarioNuevo:
        return 'Nuevo usuario';
      case VistaPanel.usuarioEditar:
        return 'Editar usuario';
      case VistaPanel.recursos:
        return 'Recursos';
      case VistaPanel.recursoNuevo:
        return 'Nuevo recurso';
      case VistaPanel.recursoEditar:
        return 'Editar recurso';
      case VistaPanel.reservaNueva:
        return 'Solicitud de reservas';
      case VistaPanel.estadoReservas:
        return 'Estado de reservas';
      case VistaPanel.misReservas:
        return 'Mis reservas';
      case VistaPanel.reporteReservas:
        return 'Reporte de reservas';
      case VistaPanel.historialCambios:
        return 'Historial de cambios';
      case VistaPanel.inicio:
        return 'ReservaLab';
    }
  }

  String? get subtituloMovil {
    switch (vista) {
      case VistaPanel.usuarios:
        return 'ReservaLab';
      case VistaPanel.usuarioNuevo:
        return 'Crear perfil';
      case VistaPanel.usuarioEditar:
        return 'Modificar perfil';
      case VistaPanel.recursos:
        return 'ReservaLab';
      case VistaPanel.recursoNuevo:
        return 'Crear recurso';
      case VistaPanel.recursoEditar:
        return 'Modificar recurso';
      case VistaPanel.reservaNueva:
        return 'Nueva solicitud';
      case VistaPanel.estadoReservas:
        return 'ReservaLab';
      case VistaPanel.misReservas:
        return 'ReservaLab';
      case VistaPanel.reporteReservas:
        return 'ReservaLab';
      case VistaPanel.historialCambios:
        return 'ReservaLab';
      case VistaPanel.inicio:
        return null;
    }
  }

  AppBar barraMovil(BuildContext context) {
    final subtitulo = subtituloMovil;

    return AppBar(
      centerTitle: true,
      backgroundColor: Theme.of(context).colorScheme.surfaceContainerHigh,
      title: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            tituloMovil,
            style: const TextStyle(fontSize: 20),
          ),
          if (subtitulo != null)
            Text(
              subtitulo,
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
              ),
            ),
        ],
      ),
      actions: [
        menuUsuario(context, mostrarNombre: false),
        const SizedBox(width: 8),
      ],
    );
  }

  Widget menuLateral(
    BuildContext context,
    List<SeccionMenu> secciones, {
    VoidCallback? antesDeAbrir,
  }) {
    final colores = Theme.of(context).colorScheme;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(4, 8, 4, 16),
          child: Text(
            'Menú Principal',
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
        Card(
          elevation: 0,
          margin: const EdgeInsets.only(bottom: 14),
          child: ListTile(
            dense: true,
            selected: vista == VistaPanel.inicio,
            selectedColor: colores.primary,
            selectedTileColor: colores.primaryContainer.withValues(alpha: 0.6),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
            leading: const Icon(Icons.home_outlined, size: 20),
            title: const Text(
              'Inicio',
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
            ),
            onTap: () {
              antesDeAbrir?.call();
              abrirVista(VistaPanel.inicio);
            },
          ),
        ),
        for (final seccion in secciones)
          Card(
            elevation: 0,
            margin: const EdgeInsets.only(bottom: 14),
            child: Theme(
              data: Theme.of(context).copyWith(
                dividerColor: Colors.transparent,
              ),
              child: ExpansionTile(
                initiallyExpanded: true,
                title: Text(
                  seccion.titulo,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: colores.primary,
                  ),
                ),
                children: [
                  for (final opcion in seccion.opciones)
                    ListTile(
                      dense: true,
                      selected: estaSeleccionada(opcion),
                      selectedColor: colores.primary,
                      selectedTileColor:
                          colores.primaryContainer.withValues(alpha: 0.6),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      title: Text(
                        opcion.titulo,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: estaSeleccionada(opcion)
                              ? FontWeight.w600
                              : FontWeight.w400,
                          color: estaSeleccionada(opcion)
                              ? colores.primary
                              : opcion.disponible
                                  ? colores.onSurface
                                  : colores.onSurfaceVariant,
                        ),
                      ),
                      trailing: opcion.disponible
                          ? const Icon(Icons.chevron_right, size: 18)
                          : const Tooltip(
                              message: 'En desarrollo',
                              child: Icon(
                                Icons.construction_outlined,
                                size: 16,
                              ),
                            ),
                      onTap: () {
                        antesDeAbrir?.call();
                        abrirOpcion(context, opcion);
                      },
                    ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget barraInferior(BuildContext context, List<SeccionMenu> secciones) {
    return NavigationBar(
      selectedIndex: indiceBarraInferior(secciones),
      destinations: [
        const NavigationDestination(
          icon: Icon(Icons.home_outlined),
          selectedIcon: Icon(Icons.home),
          label: 'Inicio',
        ),
        for (final seccion in secciones)
          NavigationDestination(
            icon: Icon(seccion.icon),
            label: seccion.titulo,
          ),
      ],
      onDestinationSelected: (indice) {
        if (indice == 0) {
          abrirVista(VistaPanel.inicio);
          return;
        }

        mostrarOpciones(context, secciones[indice - 1]);
      },
    );
  }

  void mostrarOpciones(BuildContext context, SeccionMenu seccion) {
    showModalBottomSheet<void>(
      context: context,
      builder: (hojaContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 20, 24, 8),
              child: Text(
                seccion.titulo,
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            for (final opcion in seccion.opciones)
              ListTile(
                leading: Icon(opcion.icon),
                title: Text(opcion.titulo),
                subtitle: opcion.disponible ? null : const Text('En desarrollo'),
                onTap: () {
                  Navigator.pop(hojaContext);
                  abrirOpcion(context, opcion);
                },
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Widget tarjetaMetrica(BuildContext context, MetricaDashboard metrica) {
    final colores = Theme.of(context).colorScheme;

    return Card.outlined(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    metrica.titulo,
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                Icon(metrica.icon, color: colores.primary),
              ],
            ),
            const SizedBox(height: 16),
            cargandoMetricas
                ? const SizedBox(
                    height: 48,
                    width: 48,
                    child: Padding(
                      padding: EdgeInsets.all(8),
                      child: CircularProgressIndicator(strokeWidth: 3),
                    ),
                  )
                : Text(
                    valorMetrica(metrica),
                    style: const TextStyle(
                      fontSize: 48,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
            const SizedBox(height: 8),
            Text(
              metrica.detalle,
              style: TextStyle(
                fontSize: 13,
                color: colores.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget tarjetaMetricaMovil(BuildContext context, MetricaDashboard metrica) {
    final colores = Theme.of(context).colorScheme;

    return Card.outlined(
      margin: const EdgeInsets.only(bottom: 12),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 8,
        ),
        leading: CircleAvatar(
          backgroundColor: colores.primaryContainer,
          child: Icon(metrica.icon, color: colores.onPrimaryContainer),
        ),
        title: Text(
          metrica.titulo,
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        subtitle: Text(
          cargandoMetricas
              ? 'Cargando… · ${metrica.detalle}'
              : '${valorMetrica(metrica)} · ${metrica.detalle}',
        ),
      ),
    );
  }

  Widget filaMetricas(BuildContext context, List<MetricaDashboard> fila) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: SizedBox(
        height: 190,
        child: Row(
          children: [
            for (var i = 0; i < fila.length; i++) ...[
              if (i > 0) const SizedBox(width: 16),
              Expanded(child: tarjetaMetrica(context, fila[i])),
            ],
          ],
        ),
      ),
    );
  }

  Widget contenido(BuildContext context, bool esEscritorio) {
    final colores = Theme.of(context).colorScheme;
    final lista = metricas();

    return SingleChildScrollView(
      padding: EdgeInsets.all(esEscritorio ? 32 : 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Dashboard',
            style: TextStyle(
              fontSize: esEscritorio ? 34 : 28,
              fontWeight: FontWeight.w400,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            esAdministrador
                ? 'Estado operacional de recursos y solicitudes.'
                : 'Información relacionada con tus reservas.',
            style: TextStyle(
              fontSize: 15,
              color: colores.onSurfaceVariant,
            ),
          ),
          SizedBox(height: esEscritorio ? 32 : 20),
          Text(
            esAdministrador ? 'Métricas del Sistema' : 'Mis reservas',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w500,
              color: colores.primary,
            ),
          ),
          const SizedBox(height: 16),
          LayoutBuilder(
            builder: (context, restricciones) {
              if (restricciones.maxWidth < 700) {
                return Column(
                  children: [
                    for (final metrica in lista)
                      tarjetaMetricaMovil(context, metrica),
                  ],
                );
              }

              return Column(
                children: [
                  filaMetricas(context, lista.sublist(0, 3)),
                  filaMetricas(context, lista.sublist(3)),
                ],
              );
            },
          ),
          const SizedBox(height: 8),
          Card.outlined(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  OutlinedButton.icon(
                    icon: const Icon(Icons.refresh),
                    label: const Text('Actualizar'),
                    onPressed: cargandoMetricas ? null : cargarMetricas,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      esAdministrador
                          ? 'Datos reales del sistema, calculados en el momento.'
                          : 'Datos reales de tus reservas, calculados en el momento.',
                      style: TextStyle(color: colores.onSurfaceVariant),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget contenidoActual(BuildContext context, bool esEscritorio) {
    switch (vista) {
      case VistaPanel.usuarios:
        return UsuariosPage(
          key: const ValueKey('usuarios'),
          usuarioActual: usuario,
          alNuevo: () => abrirVista(VistaPanel.usuarioNuevo),
          alEditar: (datos) => abrirVista(
            VistaPanel.usuarioEditar,
            usuarioEditar: datos,
          ),
        );
      case VistaPanel.usuarioNuevo:
        return FormularioUsuarioPage(
          key: const ValueKey('usuario-nuevo'),
          usuarioActual: usuario,
          alTerminar: () => abrirVista(VistaPanel.usuarios),
        );
      case VistaPanel.usuarioEditar:
        return FormularioUsuarioPage(
          key: ValueKey('usuario-editar-${usuarioEnEdicion?['id']}'),
          usuario: usuarioEnEdicion,
          usuarioActual: usuario,
          alTerminar: () => abrirVista(VistaPanel.usuarios),
        );
      case VistaPanel.recursos:
        return RecursosPage(
          key: const ValueKey('recursos'),
          alNuevo: () => abrirVista(VistaPanel.recursoNuevo),
          alEditar: (datos) => abrirVista(
            VistaPanel.recursoEditar,
            recursoEditar: datos,
          ),
        );
      case VistaPanel.recursoNuevo:
        return FormularioRecursoPage(
          key: const ValueKey('recurso-nuevo'),
          alTerminar: () => abrirVista(VistaPanel.recursos),
        );
      case VistaPanel.recursoEditar:
        return FormularioRecursoPage(
          key: ValueKey('recurso-editar-${recursoEnEdicion?['id']}'),
          recurso: recursoEnEdicion,
          alTerminar: () => abrirVista(VistaPanel.recursos),
        );
      case VistaPanel.reservaNueva:
        return FormularioReservaPage(
          key: const ValueKey('reserva-nueva'),
          alTerminar: () => abrirVista(VistaPanel.inicio),
        );
      case VistaPanel.estadoReservas:
        return const GestionEstadoReservasPage(
          key: ValueKey('estado-reservas'),
        );
      case VistaPanel.misReservas:
        return const MisReservasPage(
          key: ValueKey('mis-reservas'),
        );
      case VistaPanel.reporteReservas:
        return const ReporteReservasPage(
          key: ValueKey('reporte-reservas'),
        );
      case VistaPanel.historialCambios:
        return const HistorialCambiosPage(
          key: ValueKey('historial-cambios'),
        );
      case VistaPanel.inicio:
        return contenido(context, esEscritorio);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!SesionUsuario.activa) return const LoginPage();

    final secciones = menuSegunRol(context);
    final esEscritorio = MediaQuery.of(context).size.width >= 900;

    if (esEscritorio) {
      return Scaffold(
        appBar: barraEscritorio(context),
        body: Row(
          children: [
            SizedBox(
              width: 300,
              child: menuLateral(context, secciones),
            ),
            const VerticalDivider(width: 1),
            Expanded(child: contenidoActual(context, true)),
          ],
        ),
      );
    }

    return Scaffold(
      appBar: barraMovil(context),
      drawer: Drawer(
        child: SafeArea(
          child: menuLateral(
            context,
            secciones,
            antesDeAbrir: () {
              Navigator.pop(context);
            },
          ),
        ),
      ),
      body: contenidoActual(context, false),
      bottomNavigationBar:
          secciones.isEmpty ? null : barraInferior(context, secciones),
    );
  }
}

class PantallaBloqueoPage extends StatefulWidget {
  const PantallaBloqueoPage({super.key});

  // Cierra la pantalla de bloqueo cuando la sesión se desbloqueó desde otro
  // dispositivo. Devuelve false si no se pudo (por ejemplo, si aquí mismo
  // se está desbloqueando).
  static bool Function()? cerrarDesdeFuera;

  @override
  State<PantallaBloqueoPage> createState() => _PantallaBloqueoPageState();
}

class _PantallaBloqueoPageState extends State<PantallaBloqueoPage> {
  final passwordController = TextEditingController();

  bool cargando = false;
  bool ocultar = true;
  bool _cerrada = false;
  String? error;

  @override
  void initState() {
    super.initState();

    PantallaBloqueoPage.cerrarDesdeFuera = _cerrarDesdeFuera;
  }

  bool _cerrarDesdeFuera() {
    if (!mounted || cargando || _cerrada) return false;

    _cerrada = true;
    Navigator.of(context).pop();

    return true;
  }

  Future<void> desbloquear() async {
    if (passwordController.text.isEmpty) {
      setState(() {
        error = 'Introduce tu contraseña.';
      });
      return;
    }

    setState(() {
      cargando = true;
      error = null;
    });

    try {
      final respuesta = await ApiAutenticada.post(
        '/sesion/desbloquear',
        {'password': passwordController.text},
      );

      if (!mounted || !SesionUsuario.activa || _cerrada) return;

      if (respuesta.statusCode == 200) {
        _cerrada = true;

        SesionUsuario.bloqueada = false;
        SesionUsuario.registrarActividad();

        // Avisa a las demás pestañas para que se desbloqueen también.
        BloqueoPestanas.avisarDesbloqueo();

        Navigator.of(context).pop();
        return;
      }

      setState(() {
        cargando = false;
        error = mensajeDe(
          decodificar(respuesta.body),
          'No se pudo desbloquear la sesión',
        );
        passwordController.clear();
      });
    } catch (e) {
      if (!mounted) return;

      setState(() {
        cargando = false;
        error = 'No se pudo conectar con el servidor';
      });
    }
  }

  @override
  void dispose() {
    if (PantallaBloqueoPage.cerrarDesdeFuera == _cerrarDesdeFuera) {
      PantallaBloqueoPage.cerrarDesdeFuera = null;
    }

    passwordController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: Scaffold(
        body: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: SizedBox(
              width: 400,
              child: Card(
                elevation: 4,
                child: Padding(
                  padding: const EdgeInsets.all(32),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.lock_outline,
                        size: 56,
                      ),
                      const SizedBox(height: 16),
                      const Text(
                        'Sesión bloqueada',
                        style: TextStyle(
                          fontSize: 24,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Usuario: ${SesionUsuario.usuario ?? ''}',
                        style: const TextStyle(fontSize: 15),
                      ),
                      const SizedBox(height: 8),
                      const Text(
                        'Ingresa tu contraseña para continuar.',
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 20),
                      TextField(
                        controller: passwordController,
                        obscureText: ocultar,
                        autofocus: true,
                        enabled: !cargando,
                        onSubmitted: (_) => desbloquear(),
                        decoration: InputDecoration(
                          labelText: 'Contraseña',
                          border: const OutlineInputBorder(),
                          suffixIcon: IconButton(
                            tooltip:
                                ocultar ? 'Mostrar contraseña' : 'Ocultar contraseña',
                            icon: Icon(
                              ocultar
                                  ? Icons.visibility
                                  : Icons.visibility_off,
                            ),
                            onPressed: () {
                              setState(() {
                                ocultar = !ocultar;
                              });
                            },
                          ),
                        ),
                      ),
                      if (error != null) ...[
                        const SizedBox(height: 12),
                        MensajeError(texto: error!),
                      ],
                      const SizedBox(height: 20),
                      SizedBox(
                        width: double.infinity,
                        height: 48,
                        child: ElevatedButton(
                          onPressed: cargando ? null : desbloquear,
                          child: cargando
                              ? const SizedBox(
                                  width: 22,
                                  height: 22,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Text('Desbloquear'),
                        ),
                      ),
                      const SizedBox(height: 8),
                      TextButton(
                        onPressed: cargando
                            ? null
                            : () {
                                cerrarSesion(context);
                              },
                        child: const Text('Cerrar sesión'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}


class CambiarPasswordDialog extends StatefulWidget {
  final int usuarioId;
  final String nombreUsuario;

  const CambiarPasswordDialog({
    super.key,
    required this.usuarioId,
    required this.nombreUsuario,
  });

  @override
  State<CambiarPasswordDialog> createState() => _CambiarPasswordDialogState();
}

class _CambiarPasswordDialogState extends State<CambiarPasswordDialog> {
  final _formKey = GlobalKey<FormState>();
  final passwordController = TextEditingController();
  final repetirController = TextEditingController();
  final passwordFocusNode = FocusNode();
  final repetirFocusNode = FocusNode();

  bool cargando = false;
  bool validarAlEscribir = false;
  String? errorServidor;

  @override
  void dispose() {
    passwordController.dispose();
    repetirController.dispose();
    passwordFocusNode.dispose();
    repetirFocusNode.dispose();
    super.dispose();
  }

  Future<void> guardar() async {
    setState(() {
      validarAlEscribir = true;
    });

    if (!_formKey.currentState!.validate()) return;

    setState(() {
      cargando = true;
      errorServidor = null;
    });

    try {
      final respuesta = await ApiAutenticada.put(
        '/usuarios/${widget.usuarioId}/password',
        {'nueva_password': passwordController.text},
      );

      if (!mounted) return;

      if (respuesta.statusCode == 200) {
        Navigator.pop(context, true);
        return;
      }

      final resultado = decodificar(respuesta.body);

      setState(() {
        cargando = false;
        errorServidor = erroresDe(resultado)['nueva_password'] ??
            mensajeDe(resultado, 'No se pudo cambiar la contraseña');
      });
    } catch (e) {
      if (!mounted) return;

      setState(() {
        cargando = false;
      });

      mostrarMensaje(context, 'No se pudo conectar con el servidor');
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Cambiar contraseña'),
      content: SizedBox(
        width: 420,
        child: Form(
          key: _formKey,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  "Define una nueva contraseña para '${widget.nombreUsuario}'. "
                  'Si tiene sesiones abiertas, se cerrarán y su cuenta '
                  'quedará desbloqueada.',
                ),
                const SizedBox(height: 16),
                CampoTexto(
                  controller: passwordController,
                  focusNode: passwordFocusNode,
                  etiqueta: 'Nueva contraseña *',
                  esPassword: true,
                  validator: Validadores.password,
                  validarAlEscribir: validarAlEscribir,
                  errorServidor: errorServidor,
                  onCambio: () {
                    if (errorServidor != null) {
                      setState(() {
                        errorServidor = null;
                      });
                    }
                  },
                  onEnviar: (_) {
                    repetirFocusNode.requestFocus();
                  },
                ),
                RequisitosPassword(
                  controller: passwordController,
                  focusNode: passwordFocusNode,
                ),
                const SizedBox(height: 16),
                CampoTexto(
                  controller: repetirController,
                  focusNode: repetirFocusNode,
                  etiqueta: 'Confirmar contraseña *',
                  esPassword: true,
                  validator: (valor) => Validadores.repetirPassword(
                    valor,
                    passwordController.text,
                  ),
                  validarAlEscribir: validarAlEscribir,
                  revalidarCuando: passwordController,
                  accion: TextInputAction.done,
                  onEnviar: (_) {
                    guardar();
                  },
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: cargando ? null : () => Navigator.pop(context, false),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: cargando ? null : guardar,
          child: cargando
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Guardar'),
        ),
      ],
    );
  }
}

class UsuariosPage extends StatefulWidget {
  final String usuarioActual;
  final VoidCallback alNuevo;
  final ValueChanged<Map<String, dynamic>> alEditar;

  const UsuariosPage({
    super.key,
    required this.usuarioActual,
    required this.alNuevo,
    required this.alEditar,
  });

  @override
  State<UsuariosPage> createState() => _UsuariosPageState();
}

class _UsuariosPageState extends State<UsuariosPage> {
  static const TextStyle estiloEncabezado = TextStyle(
    fontSize: 13,
    fontWeight: FontWeight.w600,
    letterSpacing: 0.3,
  );

  final busquedaController = TextEditingController();

  List<dynamic> usuarios = [];
  bool cargando = true;
  String busqueda = '';

  @override
  void initState() {
    super.initState();
    cargarUsuarios();
  }

  @override
  void dispose() {
    busquedaController.dispose();
    super.dispose();
  }

  Future<void> cargarUsuarios() async {
    setState(() {
      cargando = true;
    });

    try {
      final respuesta = await ApiAutenticada.get('/usuarios');

      if (!mounted || !SesionUsuario.activa) return;

      if (respuesta.statusCode == 200) {
        setState(() {
          usuarios = decodificar(respuesta.body) as List<dynamic>;
          cargando = false;
        });
      } else {
        setState(() {
          cargando = false;
        });

        mostrarMensaje(
          context,
          mensajeDe(
            decodificar(respuesta.body),
            'No se pudieron cargar los usuarios',
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;

      setState(() {
        cargando = false;
      });

      mostrarMensaje(context, 'No se pudo conectar con el servidor');
    }
  }

  Future<void> confirmarCambioEstado(
    int usuarioId,
    String nombreUsuario,
    String estadoActual,
  ) async {
    final darDeBaja = estadoActual == 'ACTIVO';
    final colores = Theme.of(context).colorScheme;

    final textoBaja =
        "El usuario '$nombreUsuario' pasará a estado INACTIVO. "
        "Esto revocará inmediatamente su capacidad de iniciar sesión y "
        "cerrará sus sesiones abiertas. Sus datos se conservan y podrá ser "
        "reactivado posteriormente por un administrador.";

    final textoReactivar =
        "El usuario '$nombreUsuario' pasará a estado ACTIVO y podrá "
        "volver a iniciar sesión.";

    final confirmado = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          darDeBaja ? 'Confirmar dar de baja' : 'Confirmar reactivación',
        ),
        content: Text(darDeBaja ? textoBaja : textoReactivar),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: darDeBaja
                ? TextButton.styleFrom(foregroundColor: colores.error)
                : null,
            child: Text(darDeBaja ? 'Dar de baja' : 'Reactivar'),
          ),
        ],
      ),
    );

    if (confirmado != true || !mounted) return;

    await cambiarEstado(usuarioId, estadoActual);
  }

  Future<void> cambiarEstado(
    int usuarioId,
    String estadoActual,
  ) async {
    final nuevoEstado = estadoActual == 'ACTIVO' ? 'INACTIVO' : 'ACTIVO';

    try {
      final respuesta = await ApiAutenticada.patch(
        '/usuarios/$usuarioId/estado',
        {'estado': nuevoEstado},
      );

      if (!mounted || !SesionUsuario.activa) return;

      if (respuesta.statusCode == 200) {
        mostrarMensaje(
          context,
          nuevoEstado == 'INACTIVO'
              ? 'Usuario dado de baja correctamente'
              : 'Usuario reactivado correctamente',
        );

        cargarUsuarios();
      } else {
        mostrarMensaje(
          context,
          mensajeDe(
            decodificar(respuesta.body),
            'No se pudo cambiar el estado',
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;

      mostrarMensaje(context, 'No se pudo conectar con el servidor');
    }
  }

  List<dynamic> get usuariosFiltrados {
    final texto = busqueda.trim().toLowerCase();

    if (texto.isEmpty) return usuarios;

    return usuarios.where((usuario) {
      final campos = [
        usuario['nombre_completo'],
        usuario['usuario'],
        usuario['email'],
        usuario['ci'],
      ];

      return campos.any(
        (campo) => (campo ?? '').toString().toLowerCase().contains(texto),
      );
    }).toList();
  }

  String iniciales(String nombre) {
    final partes = nombre
        .trim()
        .split(RegExp(r'\s+'))
        .where((parte) => parte.isNotEmpty)
        .toList();

    if (partes.isEmpty) return '?';

    if (partes.length == 1) return partes.first.substring(0, 1).toUpperCase();

    return (partes.first.substring(0, 1) + partes.last.substring(0, 1))
        .toUpperCase();
  }

  Widget chipTipo(BuildContext context, String tipo) {
    final colores = Theme.of(context).colorScheme;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        border: Border.all(color: colores.outline),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        tipo,
        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
      ),
    );
  }

  Widget chipEstado(String estado) {
    final activo = estado == 'ACTIVO';

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      decoration: BoxDecoration(
        color: activo ? const Color(0xFFE2F4E5) : const Color(0xFFFFE4C7),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        estado,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.4,
          color: activo ? const Color(0xFF1B6B2F) : const Color(0xFFB4470A),
        ),
      ),
    );
  }

  Widget encabezado(BuildContext context, bool amplio) {
    final colores = Theme.of(context).colorScheme;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                amplio ? 'Mantenimiento de usuarios' : 'Mantenimiento',
                style: TextStyle(
                  fontSize: amplio ? 34 : 26,
                  fontWeight: FontWeight.w400,
                ),
              ),
              if (amplio) ...[
                const SizedBox(height: 8),
                Text(
                  'Administra los perfiles, tipos de personas, roles y estados de los usuarios en el sistema.',
                  style: TextStyle(
                    fontSize: 15,
                    color: colores.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(width: 16),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            botonActualizar(
              onPressed: cargando ? null : cargarUsuarios,
              amplio: amplio,
            ),
            FilledButton.icon(
              onPressed: widget.alNuevo,
              icon: const Icon(Icons.add),
              label: const Text('Nuevo usuario'),
            ),
          ],
        ),
      ],
    );
  }

  Widget barraBusqueda(BuildContext context) {
    final colores = Theme.of(context).colorScheme;

    return Card.outlined(
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: BorderSide(color: colores.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: TextField(
          controller: busquedaController,
          onChanged: (valor) {
            setState(() {
              busqueda = valor;
            });
          },
          decoration: InputDecoration(
            hintText: 'Buscar por nombre, usuario o correo...',
            prefixIcon: const Icon(Icons.search),
            suffixIcon: busqueda.isEmpty
                ? null
                : IconButton(
                    tooltip: 'Limpiar búsqueda',
                    icon: const Icon(Icons.close),
                    onPressed: () {
                      busquedaController.clear();

                      setState(() {
                        busqueda = '';
                      });
                    },
                  ),
            filled: true,
            fillColor: colores.surfaceContainerHighest,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(30),
              borderSide: BorderSide.none,
            ),
          ),
        ),
      ),
    );
  }

  Widget celdaEncabezado(String texto, int flex) {
    return Expanded(
      flex: flex,
      child: Text(texto, style: estiloEncabezado),
    );
  }

  Future<void> cambiarPassword(Map<String, dynamic> usuario) async {
    final cambiado = await showDialog<bool>(
      context: context,
      builder: (context) => CambiarPasswordDialog(
        usuarioId: usuario['id'] as int,
        nombreUsuario: (usuario['usuario'] ?? '').toString(),
      ),
    );

    if (cambiado == true && mounted) {
      mostrarMensaje(context, 'Contraseña actualizada correctamente');
    }
  }

  Future<void> confirmarEliminar(Map<String, dynamic> usuario) async {
    final colores = Theme.of(context).colorScheme;
    final nombreUsuario = (usuario['usuario'] ?? '').toString();

    final confirmado = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Eliminar usuario definitivamente'),
        content: Text(
          "El usuario '$nombreUsuario' y sus datos personales se borrarán "
          'de forma permanente y no se podrán recuperar.\n\n'
          'Solo se puede eliminar a un usuario que nunca hizo una reserva. '
          'Si ya tiene actividad, inactiva su cuenta desde Editar para '
          'conservar su historial.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(foregroundColor: colores.error),
            child: const Text('Eliminar'),
          ),
        ],
      ),
    );

    if (confirmado != true || !mounted) return;

    try {
      final respuesta = await ApiAutenticada.delete(
        '/usuarios/${usuario['id']}',
      );

      if (!mounted || !SesionUsuario.activa) return;

      if (respuesta.statusCode == 200) {
        mostrarMensaje(context, 'Usuario eliminado definitivamente');
        cargarUsuarios();
      } else {
        mostrarMensaje(
          context,
          mensajeDe(
            decodificar(respuesta.body),
            'No se pudo eliminar el usuario',
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;

      mostrarMensaje(context, 'No se pudo conectar con el servidor');
    }
  }

  Widget botonPassword(
    Map<String, dynamic> usuario, {
    required bool compacto,
  }) {
    if (compacto) {
      return IconButton(
        tooltip: 'Cambiar contraseña',
        icon: const Icon(Icons.lock_reset),
        onPressed: () => cambiarPassword(usuario),
      );
    }

    return OutlinedButton.icon(
      onPressed: () => cambiarPassword(usuario),
      icon: const Icon(Icons.lock_reset, size: 18),
      label: const Text('Contraseña'),
    );
  }

  Widget botonEliminar(
    Map<String, dynamic> usuario, {
    required bool compacto,
  }) {
    final esCuentaPropia = usuario['usuario'] == widget.usuarioActual;

    final accion = esCuentaPropia ? null : () => confirmarEliminar(usuario);

    final tooltip = esCuentaPropia
        ? 'No puedes eliminar tu propia cuenta'
        : 'Eliminar definitivamente';

    if (compacto) {
      return IconButton(
        tooltip: tooltip,
        icon: const Icon(Icons.delete_forever_outlined),
        onPressed: accion,
      );
    }

    final boton = OutlinedButton.icon(
      onPressed: accion,
      icon: const Icon(Icons.delete_forever_outlined, size: 18),
      label: const Text('Eliminar'),
    );

    if (esCuentaPropia) {
      return Tooltip(message: tooltip, child: boton);
    }

    return boton;
  }

  Widget botonBaja(
    Map<String, dynamic> usuario,
    String estado, {
    required bool compacto,
  }) {
    final activo = estado == 'ACTIVO';
    final esCuentaPropia = usuario['usuario'] == widget.usuarioActual;

    final tooltip = esCuentaPropia
        ? 'No puedes darte de baja a ti mismo'
        : activo
            ? 'Dar de baja'
            : 'Reactivar';

    final accion = esCuentaPropia
        ? null
        : () {
            confirmarCambioEstado(
              usuario['id'],
              usuario['usuario'],
              estado,
            );
          };

    // Basurero para dar de baja (baja logica: no se borra nada).
    // Basurero con flecha de retorno para reactivar.
    final icono =
        activo ? Icons.delete_outline : Icons.restore_from_trash_outlined;

    if (compacto) {
      return IconButton(
        tooltip: tooltip,
        icon: Icon(icono),
        onPressed: accion,
      );
    }

    final boton = OutlinedButton.icon(
      onPressed: accion,
      icon: Icon(icono, size: 18),
      label: Text(activo ? 'Dar de baja' : 'Reactivar'),
    );

    if (esCuentaPropia) {
      return Tooltip(message: tooltip, child: boton);
    }

    return boton;
  }

  Widget filaTabla(BuildContext context, Map<String, dynamic> usuario) {
    final colores = Theme.of(context).colorScheme;

    final estado = (usuario['estado'] ?? 'ACTIVO').toString();
    final activo = estado == 'ACTIVO';
    final nombre = (usuario['nombre_completo'] ?? 'Sin nombre').toString();

    final estiloTexto = TextStyle(
      fontSize: 14,
      color: activo ? colores.onSurface : colores.onSurfaceVariant,
    );

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
      child: Row(
        children: [
          Expanded(
            flex: 3,
            child: Row(
              children: [
                CircleAvatar(
                  radius: 20,
                  backgroundColor: colores.primaryContainer,
                  child: Text(
                    iniciales(nombre),
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: colores.onPrimaryContainer,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    nombre,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: estiloTexto.copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            flex: 2,
            child: Text(
              (usuario['usuario'] ?? '').toString(),
              overflow: TextOverflow.ellipsis,
              style: estiloTexto,
            ),
          ),
          Expanded(
            flex: 2,
            child: Text(
              (usuario['ci'] ?? '—').toString(),
              overflow: TextOverflow.ellipsis,
              style: estiloTexto,
            ),
          ),
          Expanded(
            flex: 3,
            child: Text(
              (usuario['email'] ?? '').toString(),
              overflow: TextOverflow.ellipsis,
              style: estiloTexto,
            ),
          ),
          Expanded(
            flex: 3,
            child: Align(
              alignment: Alignment.centerLeft,
              child: chipTipo(
                context,
                (usuario['tipo_persona'] ?? '').toString(),
              ),
            ),
          ),
          Expanded(
            flex: 3,
            child: Text(
              (usuario['rol'] ?? '').toString(),
              overflow: TextOverflow.ellipsis,
              style: estiloTexto,
            ),
          ),
          Expanded(
            flex: 2,
            child: Align(
              alignment: Alignment.centerLeft,
              child: chipEstado(estado),
            ),
          ),
          SizedBox(
            width: 144,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                IconButton(
                  tooltip: 'Modificar usuario',
                  icon: const Icon(Icons.edit_outlined),
                  onPressed: () => widget.alEditar(usuario),
                ),
                botonPassword(usuario, compacto: true),
                botonEliminar(usuario, compacto: true),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget tabla(BuildContext context, List<dynamic> lista) {
    final colores = Theme.of(context).colorScheme;

    return Card.outlined(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: colores.outlineVariant),
      ),
      child: Column(
        children: [
          Container(
            color: colores.surfaceContainerHigh,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
            child: Row(
              children: [
                celdaEncabezado('Nombre', 3),
                celdaEncabezado('Usuario', 2),
                celdaEncabezado('CI', 2),
                celdaEncabezado('Correo electrónico', 3),
                celdaEncabezado('Tipo de persona', 3),
                celdaEncabezado('Rol de acceso', 3),
                celdaEncabezado('Estado', 2),
                const SizedBox(
                  width: 144,
                  child: Text(
                    'Acciones',
                    textAlign: TextAlign.right,
                    style: estiloEncabezado,
                  ),
                ),
              ],
            ),
          ),
          for (final usuario in lista) ...[
            Divider(height: 1, color: colores.outlineVariant),
            filaTabla(context, usuario),
          ],
        ],
      ),
    );
  }

  Widget tarjetaUsuario(BuildContext context, Map<String, dynamic> usuario) {
    final colores = Theme.of(context).colorScheme;

    final estado = (usuario['estado'] ?? 'ACTIVO').toString();
    final activo = estado == 'ACTIVO';
    final nombre = (usuario['nombre_completo'] ?? 'Sin nombre').toString();
    final nombreUsuario = (usuario['usuario'] ?? '').toString();
    final tipo = (usuario['tipo_persona'] ?? '').toString();
    final rol = (usuario['rol'] ?? '').toString();

    return Card.outlined(
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: colores.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        nombre,
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w600,
                          color: activo
                              ? colores.onSurface
                              : colores.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '@$nombreUsuario • CI ${usuario['ci'] ?? '—'} • $tipo • $rol',
                        style: TextStyle(
                          fontSize: 13,
                          color: colores.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                chipEstado(estado),
              ],
            ),
            const SizedBox(height: 12),
            Divider(height: 1, color: colores.outlineVariant),
            const SizedBox(height: 12),
            Row(
              children: [
                Text(
                  'Acciones:',
                  style: TextStyle(
                    fontSize: 13,
                    color: colores.onSurfaceVariant,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Wrap(
                    alignment: WrapAlignment.end,
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        onPressed: () => widget.alEditar(usuario),
                        icon: const Icon(Icons.edit_outlined, size: 18),
                        label: const Text('Editar'),
                      ),
                      botonPassword(usuario, compacto: false),
                      botonEliminar(usuario, compacto: false),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget cuerpoLista(BuildContext context, bool esTabla) {
    if (cargando) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 48),
        child: Center(child: CircularProgressIndicator()),
      );
    }

    final lista = usuariosFiltrados;

    if (lista.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 48),
        child: Center(
          child: Text(
            usuarios.isEmpty
                ? 'No hay usuarios registrados'
                : 'No se encontraron usuarios para "$busqueda"',
          ),
        ),
      );
    }

    if (esTabla) return tabla(context, lista);

    return Column(
      children: [
        for (final usuario in lista) tarjetaUsuario(context, usuario),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!SesionUsuario.activa) return const LoginPage();

    return LayoutBuilder(
      builder: (context, restricciones) {
        final ancho = restricciones.maxWidth;
        final amplio = ancho >= 600;
        final esTabla = ancho >= 940;

        return SingleChildScrollView(
          padding: EdgeInsets.all(amplio ? 32 : 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              encabezado(context, amplio),
              SizedBox(height: amplio ? 24 : 16),
              barraBusqueda(context),
              const SizedBox(height: 20),
              cuerpoLista(context, esTabla),
            ],
          ),
        );
      },
    );
  }
}

class FormularioUsuarioPage extends StatefulWidget {
  final Map<String, dynamic>? usuario;
  final String usuarioActual;
  final VoidCallback alTerminar;

  const FormularioUsuarioPage({
    super.key,
    this.usuario,
    required this.usuarioActual,
    required this.alTerminar,
  });

  @override
  State<FormularioUsuarioPage> createState() => _FormularioUsuarioPageState();
}

class _FormularioUsuarioPageState extends State<FormularioUsuarioPage> {
  final _formKey = GlobalKey<FormState>();

  late final TextEditingController usuarioController;
  late final TextEditingController emailController;
  late final TextEditingController nombreController;
  late final TextEditingController ciController;
  late final TextEditingController carreraController;
  late final TextEditingController cursoController;
  final passwordController = TextEditingController();
  final repetirPasswordController = TextEditingController();

  final usuarioFocusNode = FocusNode();
  final emailFocusNode = FocusNode();
  final nombreFocusNode = FocusNode();
  final ciFocusNode = FocusNode();
  final carreraFocusNode = FocusNode();
  final cursoFocusNode = FocusNode();
  final passwordFocusNode = FocusNode();
  final repetirPasswordFocusNode = FocusNode();

  late String tipoPersona;
  late String rol;
  late String estado;

  bool cargando = false;
  bool validarAlEscribir = false;
  Map<String, String> erroresServidor = {};

  bool get esEdicion => widget.usuario != null;

  bool get esCuentaPropia =>
      esEdicion && widget.usuario!['usuario'] == widget.usuarioActual;

  @override
  void initState() {
    super.initState();

    final usuario = widget.usuario;

    usuarioController = TextEditingController(
      text: usuario?['usuario']?.toString() ?? '',
    );

    emailController = TextEditingController(
      text: usuario?['email']?.toString() ?? '',
    );

    nombreController = TextEditingController(
      text: usuario?['nombre_completo']?.toString() ?? '',
    );

    ciController = TextEditingController(
      text: usuario?['ci']?.toString() ?? '',
    );

    carreraController = TextEditingController(
      text: usuario?['carrera']?.toString() ?? '',
    );

    cursoController = TextEditingController(
      text: usuario?['curso']?.toString() ?? '',
    );

    tipoPersona = usuario?['tipo_persona']?.toString() ?? 'ALUMNO';
    rol = usuario?['rol']?.toString() ?? 'SOLICITANTE';
    estado = usuario?['estado']?.toString() ?? 'ACTIVO';
  }

  @override
  void dispose() {
    usuarioController.dispose();
    emailController.dispose();
    nombreController.dispose();
    ciController.dispose();
    carreraController.dispose();
    cursoController.dispose();
    passwordController.dispose();
    repetirPasswordController.dispose();

    usuarioFocusNode.dispose();
    emailFocusNode.dispose();
    nombreFocusNode.dispose();
    ciFocusNode.dispose();
    carreraFocusNode.dispose();
    cursoFocusNode.dispose();
    passwordFocusNode.dispose();
    repetirPasswordFocusNode.dispose();

    super.dispose();
  }

  void limpiarError(String campo) {
    if (erroresServidor.containsKey(campo)) {
      setState(() {
        erroresServidor.remove(campo);
      });
    }
  }

  String? validarPassword(String? valor) => Validadores.password(valor);

  String? validarRepetirPassword(String? valor) =>
      Validadores.repetirPassword(valor, passwordController.text);

  Future<void> guardar() async {
    setState(() {
      validarAlEscribir = true;
    });

    final esAlumno = tipoPersona == 'ALUMNO';

    if (!_formKey.currentState!.validate()) {
      final campos = <(FocusNode, String? Function())>[
        (
          nombreFocusNode,
          () => Validadores.nombreCompleto(nombreController.text),
        ),
        (ciFocusNode, () => Validadores.ci(ciController.text)),
        (
          carreraFocusNode,
          () => esAlumno ? Validadores.carrera(carreraController.text) : null,
        ),
        (
          cursoFocusNode,
          () => esAlumno ? Validadores.curso(cursoController.text) : null,
        ),
        (usuarioFocusNode, () => Validadores.usuario(usuarioController.text)),
        (emailFocusNode, () => Validadores.email(emailController.text)),
      ];

      // La contraseña solo se valida al crear el usuario.
      if (!esEdicion) {
        campos.add(
          (
            passwordFocusNode,
            () => validarPassword(passwordController.text),
          ),
        );

        campos.add(
          (
            repetirPasswordFocusNode,
            () => validarRepetirPassword(repetirPasswordController.text),
          ),
        );
      }

      enfocarPrimerError(campos);
      return;
    }

    final datos = <String, dynamic>{
      'usuario': usuarioController.text.trim(),
      'email': emailController.text.trim(),
      'nombre_completo': nombreController.text.trim(),
      'ci': ciController.text.trim(),
      'tipo_persona': tipoPersona,
      'carrera': esAlumno ? carreraController.text.trim() : null,
      'curso': esAlumno ? cursoController.text.trim() : null,
      'rol': rol,
      'estado': estado,
    };

    // La contraseña solo se define al crear el usuario. Al modificar no se
    // envia: la cambia el propio usuario con la recuperacion por correo.
    if (!esEdicion) {
      datos['password'] = passwordController.text;
    }

    setState(() {
      cargando = true;
    });

    try {
      final respuesta = esEdicion
          ? await ApiAutenticada.put(
              '/usuarios/${widget.usuario!['id']}',
              datos,
            )
          : await ApiAutenticada.post('/registro', datos);

      if (!mounted) return;

      setState(() {
        cargando = false;
      });

      if (!SesionUsuario.activa) return;

      final resultado = decodificar(respuesta.body);

      if (respuesta.statusCode == 200 || respuesta.statusCode == 201) {
        final canceladas =
            (resultado is Map ? resultado['reservas_canceladas'] : null);

        mostrarMensaje(
          context,
          esEdicion
              ? (canceladas is int && canceladas > 0
                  ? 'Usuario modificado correctamente. Se cancelaron '
                      '$canceladas solicitud(es) pendiente(s) del usuario.'
                  : 'Usuario modificado correctamente')
              : 'Usuario registrado correctamente',
        );

        widget.alTerminar();
      } else {
        final focos = {
          'nombre_completo': nombreFocusNode,
          'ci': ciFocusNode,
          'carrera': carreraFocusNode,
          'curso': cursoFocusNode,
          'usuario': usuarioFocusNode,
          'email': emailFocusNode,
          'password': passwordFocusNode,
        };

        final errores = {
          for (final entrada in erroresDe(resultado).entries)
            if (focos.containsKey(entrada.key)) entrada.key: entrada.value,
        };

        if (errores.isNotEmpty) {
          setState(() {
            erroresServidor = errores;
          });

          for (final campo in focos.keys) {
            if (errores.containsKey(campo)) {
              focos[campo]!.requestFocus();
              break;
            }
          }
        } else if (erroresDe(resultado).containsKey('rol')) {
          mostrarMensaje(context, erroresDe(resultado)['rol']!);
        } else {
          mostrarMensaje(
            context,
            mensajeDe(
              resultado,
              esEdicion
                  ? 'No se pudo modificar el usuario'
                  : 'No se pudo registrar el usuario',
            ),
          );
        }
      }
    } catch (e) {
      if (!mounted) return;

      setState(() {
        cargando = false;
      });

      mostrarMensaje(context, 'No se pudo conectar con el servidor');
    }
  }

  Widget fila(bool ancho, Widget primero, Widget segundo) {
    if (!ancho) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          primero,
          const SizedBox(height: 16),
          segundo,
        ],
      );
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: primero),
        const SizedBox(width: 16),
        Expanded(child: segundo),
      ],
    );
  }

  Widget tituloSeccion(BuildContext context, String texto) {
    return Text(
      texto,
      style: TextStyle(
        fontSize: 20,
        color: Theme.of(context).colorScheme.primary,
      ),
    );
  }

  Widget encabezado(BuildContext context, bool amplio) {
    final colores = Theme.of(context).colorScheme;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        IconButton.filledTonal(
          tooltip: 'Volver',
          onPressed: widget.alTerminar,
          icon: const Icon(Icons.arrow_back),
        ),
        const SizedBox(width: 16),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                esEdicion ? 'Editar usuario' : 'Nuevo usuario',
                style: TextStyle(
                  fontSize: amplio ? 32 : 26,
                  fontWeight: FontWeight.w400,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                esEdicion
                    ? 'Actualiza la información personal, tipo de persona, estado de cuenta y rol administrativo.'
                    : 'Registrar una nueva persona en ReservaLab con sus datos y perfil de acceso correspondientes.',
                style: TextStyle(
                  fontSize: 15,
                  color: colores.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // Campo de solo lectura: se muestra como en el diseño pero no se puede editar.
  Widget campoBloqueado(String etiqueta) {
    return TextFormField(
      enabled: false,
      initialValue: '••••••••••••',
      decoration: InputDecoration(
        labelText: etiqueta,
        border: const OutlineInputBorder(),
        suffixIcon: const Icon(Icons.lock_outline),
      ),
    );
  }

  Widget campoEstado(bool ancho) {
    if (ancho) {
      return DropdownButtonFormField<String>(
        initialValue: estado,
        decoration: const InputDecoration(
          labelText: 'Estado *',
          border: OutlineInputBorder(),
        ),
        items: const [
          DropdownMenuItem(value: 'ACTIVO', child: Text('ACTIVO')),
          DropdownMenuItem(value: 'INACTIVO', child: Text('INACTIVO')),
        ],
        onChanged: esCuentaPropia
            ? null
            : (valor) {
                if (valor == null) return;

                setState(() {
                  estado = valor;
                });
              },
      );
    }

    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: Text('Estado * ($estado)'),
      value: estado == 'ACTIVO',
      onChanged: esCuentaPropia
          ? null
          : (activo) {
              setState(() {
                estado = activo ? 'ACTIVO' : 'INACTIVO';
              });
            },
    );
  }

  @override
  Widget build(BuildContext context) {
    final colores = Theme.of(context).colorScheme;
    final esAlumno = tipoPersona == 'ALUMNO';

    return LayoutBuilder(
      builder: (context, restricciones) {
        final amplio = restricciones.maxWidth >= 600;
        final ancho = restricciones.maxWidth >= 720;

        final campoNombre = CampoTexto(
          controller: nombreController,
          focusNode: nombreFocusNode,
          etiqueta: 'Nombre completo *',
          maxLength: 100,
          validator: Validadores.nombreCompleto,
          validarAlEscribir: validarAlEscribir,
          errorServidor: erroresServidor['nombre_completo'],
          onCambio: () => limpiarError('nombre_completo'),
          onEnviar: (_) {
            ciFocusNode.requestFocus();
          },
        );

        final campoCi = CampoTexto(
          controller: ciController,
          focusNode: ciFocusNode,
          etiqueta: 'CI (cédula de identidad) *',
          teclado: TextInputType.number,
          soloNumeros: true,
          maxLength: 10,
          validator: Validadores.ci,
          validarAlEscribir: validarAlEscribir,
          errorServidor: erroresServidor['ci'],
          onCambio: () => limpiarError('ci'),
          onEnviar: (_) {
            if (esAlumno) {
              carreraFocusNode.requestFocus();
            } else {
              usuarioFocusNode.requestFocus();
            }
          },
        );

        final campoTipo = DropdownButtonFormField<String>(
          initialValue: tipoPersona,
          decoration: const InputDecoration(
            labelText: 'Tipo *',
            border: OutlineInputBorder(),
          ),
          items: const [
            DropdownMenuItem(value: 'ALUMNO', child: Text('ALUMNO')),
            DropdownMenuItem(value: 'PROFESOR', child: Text('PROFESOR')),
            DropdownMenuItem(value: 'FUNCIONARIO', child: Text('FUNCIONARIO')),
          ],
          onChanged: (valor) {
            if (valor == null) return;

            setState(() {
              tipoPersona = valor;

              if (valor != 'ALUMNO') {
                carreraController.clear();
                cursoController.clear();
              } else {
                // Un alumno no puede ser administrador.
                rol = 'SOLICITANTE';
              }
            });
          },
        );

        final campoCarrera = CampoTexto(
          controller: carreraController,
          focusNode: carreraFocusNode,
          etiqueta: 'Carrera *',
          maxLength: 150,
          validator: Validadores.carrera,
          validarAlEscribir: validarAlEscribir,
          errorServidor: erroresServidor['carrera'],
          onCambio: () => limpiarError('carrera'),
          onEnviar: (_) {
            cursoFocusNode.requestFocus();
          },
        );

        final campoCurso = CampoTexto(
          controller: cursoController,
          focusNode: cursoFocusNode,
          etiqueta: 'Curso *',
          maxLength: 30,
          validator: Validadores.curso,
          validarAlEscribir: validarAlEscribir,
          errorServidor: erroresServidor['curso'],
          onCambio: () => limpiarError('curso'),
          onEnviar: (_) {
            usuarioFocusNode.requestFocus();
          },
        );

        final campoUsuario = CampoTexto(
          controller: usuarioController,
          focusNode: usuarioFocusNode,
          etiqueta: 'Usuario *',
          maxLength: 50,
          validator: Validadores.usuario,
          validarAlEscribir: validarAlEscribir,
          errorServidor: erroresServidor['usuario'],
          onCambio: () => limpiarError('usuario'),
          onEnviar: (_) {
            emailFocusNode.requestFocus();
          },
        );

        final campoEmail = CampoTexto(
          controller: emailController,
          focusNode: emailFocusNode,
          etiqueta: 'Email *',
          teclado: TextInputType.emailAddress,
          validator: Validadores.email,
          validarAlEscribir: validarAlEscribir,
          errorServidor: erroresServidor['email'],
          onCambio: () => limpiarError('email'),
          onEnviar: (_) {
            passwordFocusNode.requestFocus();
          },
        );

        final Widget campoPassword = esEdicion
            ? campoBloqueado('Contraseña *')
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  CampoTexto(
                    controller: passwordController,
                    focusNode: passwordFocusNode,
                    etiqueta: 'Contraseña *',
                    esPassword: true,
                    validator: validarPassword,
                    validarAlEscribir: validarAlEscribir,
                    errorServidor: erroresServidor['password'],
                    onCambio: () => limpiarError('password'),
                    onEnviar: (_) {
                      repetirPasswordFocusNode.requestFocus();
                    },
                  ),
                  RequisitosPassword(
                    controller: passwordController,
                    focusNode: passwordFocusNode,
                  ),
                ],
              );

        final Widget campoRepetir = esEdicion
            ? campoBloqueado('Confirmar contraseña *')
            : CampoTexto(
                controller: repetirPasswordController,
                focusNode: repetirPasswordFocusNode,
                etiqueta: 'Confirmar contraseña *',
                esPassword: true,
                validator: validarRepetirPassword,
                validarAlEscribir: validarAlEscribir,
                revalidarCuando: passwordController,
                accion: TextInputAction.done,
                onEnviar: (_) {
                  guardar();
                },
              );

        final campoRol = DropdownButtonFormField<String>(
          // La clave fuerza a reconstruir el campo cuando el rol cambia por
          // programa (por ejemplo al elegir el tipo ALUMNO).
          key: ValueKey('rol-$rol-$esAlumno'),
          initialValue: rol,
          decoration: InputDecoration(
            labelText: 'Rol *',
            border: const OutlineInputBorder(),
            helperText: esAlumno && !esCuentaPropia
                ? 'Un alumno solo puede ser solicitante.'
                : null,
          ),
          items: const [
            DropdownMenuItem(value: 'SOLICITANTE', child: Text('SOLICITANTE')),
            DropdownMenuItem(
              value: 'ADMINISTRADOR',
              child: Text('ADMINISTRADOR'),
            ),
          ],
          onChanged: (esCuentaPropia || esAlumno)
              ? null
              : (valor) {
                  if (valor == null) return;

                  setState(() {
                    rol = valor;
                  });
                },
        );

        return SingleChildScrollView(
          padding: EdgeInsets.all(amplio ? 32 : 16),
          child: Align(
            alignment: Alignment.topLeft,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1100),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  encabezado(context, amplio),
                  const SizedBox(height: 24),
                  Card.outlined(
                    margin: EdgeInsets.zero,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(24),
                      side: BorderSide(color: colores.outlineVariant),
                    ),
                    child: Padding(
                      padding: EdgeInsets.all(amplio ? 32 : 20),
                      child: Form(
                        key: _formKey,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            tituloSeccion(context, 'Datos personales'),
                            const SizedBox(height: 16),
                            fila(ancho, campoNombre, campoTipo),
                            const SizedBox(height: 16),
                            fila(ancho, campoCi, const SizedBox.shrink()),
                            if (esAlumno) ...[
                              const SizedBox(height: 16),
                              Container(
                                padding: const EdgeInsets.all(16),
                                decoration: BoxDecoration(
                                  border: Border.all(
                                    color: colores.outlineVariant,
                                  ),
                                  borderRadius: BorderRadius.circular(16),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'Información académica',
                                      style: TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600,
                                        color: colores.primary,
                                      ),
                                    ),
                                    const SizedBox(height: 16),
                                    fila(ancho, campoCarrera, campoCurso),
                                  ],
                                ),
                              ),
                            ],
                            const SizedBox(height: 24),
                            Divider(color: colores.outlineVariant),
                            const SizedBox(height: 24),
                            tituloSeccion(context, 'Acceso y seguridad'),
                            const SizedBox(height: 16),
                            fila(ancho, campoUsuario, campoEmail),
                            const SizedBox(height: 16),
                            fila(ancho, campoPassword, campoRepetir),
                            if (esEdicion) ...[
                              const SizedBox(height: 8),
                              Text(
                                'La contraseña no se puede modificar desde aquí. Si el usuario la olvida, puede recuperarla con la opción de recuperar contraseña del inicio de sesión.',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: colores.onSurfaceVariant,
                                ),
                              ),
                            ],
                            const SizedBox(height: 16),
                            fila(
                              ancho,
                              campoRol,
                              esEdicion
                                  ? campoEstado(ancho)
                                  : TextFormField(
                                      enabled: false,
                                      initialValue: 'ACTIVO',
                                      decoration: const InputDecoration(
                                        labelText: 'Estado',
                                        border: OutlineInputBorder(),
                                        helperText:
                                            'Todo usuario nuevo se crea activo.',
                                      ),
                                    ),
                            ),
                            if (esEdicion &&
                                estado == 'INACTIVO' &&
                                widget.usuario!['estado'] != 'INACTIVO') ...[
                              const SizedBox(height: 8),
                              Text(
                                'Al guardar, se cerrarán las sesiones abiertas de este usuario y se cancelarán sus solicitudes de reserva pendientes.',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: colores.error,
                                ),
                              ),
                            ],
                            if (esCuentaPropia) ...[
                              const SizedBox(height: 8),
                              Text(
                                'Estás editando tu propia cuenta: no puedes cambiar tu rol ni tu estado.',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: colores.onSurfaceVariant,
                                ),
                              ),
                            ],
                            const SizedBox(height: 28),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: [
                                OutlinedButton(
                                  onPressed:
                                      cargando ? null : widget.alTerminar,
                                  child: const Text('Cancelar'),
                                ),
                                const SizedBox(width: 12),
                                FilledButton(
                                  onPressed: cargando ? null : guardar,
                                  child: cargando
                                      ? const SizedBox(
                                          width: 20,
                                          height: 20,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        )
                                      : const Text('Guardar'),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class RecursosPage extends StatefulWidget {
  final VoidCallback alNuevo;
  final ValueChanged<Map<String, dynamic>> alEditar;

  const RecursosPage({
    super.key,
    required this.alNuevo,
    required this.alEditar,
  });

  @override
  State<RecursosPage> createState() => _RecursosPageState();
}

class _RecursosPageState extends State<RecursosPage> {
  static const TextStyle estiloEncabezado = TextStyle(
    fontSize: 13,
    fontWeight: FontWeight.w600,
    letterSpacing: 0.3,
  );

  final busquedaController = TextEditingController();

  List<dynamic> recursos = [];
  bool cargando = true;
  String busqueda = '';

  @override
  void initState() {
    super.initState();
    cargarRecursos();
  }

  @override
  void dispose() {
    busquedaController.dispose();
    super.dispose();
  }

  Future<void> cargarRecursos() async {
    setState(() {
      cargando = true;
    });

    try {
      final respuesta = await ApiAutenticada.get('/recursos');

      if (!mounted || !SesionUsuario.activa) return;

      if (respuesta.statusCode == 200) {
        setState(() {
          recursos = decodificar(respuesta.body) as List<dynamic>;
          cargando = false;
        });
      } else {
        setState(() {
          cargando = false;
        });

        mostrarMensaje(
          context,
          mensajeDe(
            decodificar(respuesta.body),
            'No se pudieron cargar los recursos',
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;

      setState(() {
        cargando = false;
      });

      mostrarMensaje(context, 'No se pudo conectar con el servidor');
    }
  }

  Future<void> confirmarCambioEstado(
    int recursoId,
    String codigo,
    String nombre,
    String estadoActual,
  ) async {
    final darDeBaja = estadoActual == 'DISPONIBLE';
    final colores = Theme.of(context).colorScheme;

    final textoBaja =
        "El recurso '[$codigo] $nombre' pasará a estado NO DISPONIBLE. "
        "No podrá recibir nuevas solicitudes de reservas académicas, pero "
        "se conservará el historial previo de reservas.";

    final textoReactivar =
        "El recurso '[$codigo] $nombre' volverá a estado DISPONIBLE y "
        "podrá recibir nuevas solicitudes de reservas académicas.";

    final confirmado = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          darDeBaja ? 'Confirmar dar de baja' : 'Confirmar reactivación',
        ),
        content: Text(darDeBaja ? textoBaja : textoReactivar),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: darDeBaja
                ? TextButton.styleFrom(foregroundColor: colores.error)
                : null,
            child: Text(darDeBaja ? 'Dar de baja' : 'Reactivar'),
          ),
        ],
      ),
    );

    if (confirmado != true || !mounted) return;

    await cambiarEstado(recursoId, estadoActual);
  }

  Future<void> cambiarEstado(
    int recursoId,
    String estadoActual,
  ) async {
    final nuevoEstado =
        estadoActual == 'DISPONIBLE' ? 'NO_DISPONIBLE' : 'DISPONIBLE';

    try {
      final respuesta = await ApiAutenticada.patch(
        '/recursos/$recursoId/estado',
        {'estado': nuevoEstado},
      );

      if (!mounted || !SesionUsuario.activa) return;

      if (respuesta.statusCode == 200) {
        mostrarMensaje(
          context,
          nuevoEstado == 'NO_DISPONIBLE'
              ? 'Recurso dado de baja correctamente'
              : 'Recurso reactivado correctamente',
        );

        cargarRecursos();
      } else {
        mostrarMensaje(
          context,
          mensajeDe(
            decodificar(respuesta.body),
            'No se pudo cambiar el estado',
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;

      mostrarMensaje(context, 'No se pudo conectar con el servidor');
    }
  }

  List<dynamic> get recursosFiltrados {
    final texto = busqueda.trim().toLowerCase();

    if (texto.isEmpty) return recursos;

    return recursos.where((recurso) {
      final campos = [
        recurso['nombre'],
        recurso['codigo_inventario'],
        recurso['ubicacion'],
      ];

      return campos.any(
        (campo) => (campo ?? '').toString().toLowerCase().contains(texto),
      );
    }).toList();
  }

  String iniciales(String nombre) {
    final partes = nombre
        .trim()
        .split(RegExp(r'\s+'))
        .where((parte) => parte.isNotEmpty)
        .toList();

    if (partes.isEmpty) return '?';

    if (partes.length == 1) return partes.first.substring(0, 1).toUpperCase();

    return (partes.first.substring(0, 1) + partes.last.substring(0, 1))
        .toUpperCase();
  }

  Widget chipTipo(BuildContext context, String tipo) {
    final colores = Theme.of(context).colorScheme;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        border: Border.all(color: colores.outline),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        tipo,
        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
      ),
    );
  }

  Widget chipEstado(String estado) {
    final disponible = estado == 'DISPONIBLE';

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      decoration: BoxDecoration(
        color: disponible
            ? const Color(0xFFE2F4E5)
            : const Color(0xFFFFE4C7),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        disponible ? 'DISPONIBLE' : 'NO DISPONIBLE',
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.4,
          color: disponible
              ? const Color(0xFF1B6B2F)
              : const Color(0xFFB4470A),
        ),
      ),
    );
  }

  Widget encabezado(BuildContext context, bool amplio) {
    final colores = Theme.of(context).colorScheme;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                amplio ? 'Mantenimiento de recursos' : 'Mantenimiento',
                style: TextStyle(
                  fontSize: amplio ? 34 : 26,
                  fontWeight: FontWeight.w400,
                ),
              ),
              if (amplio) ...[
                const SizedBox(height: 8),
                Text(
                  'Administra los laboratorios y recursos académicos disponibles para reservas.',
                  style: TextStyle(
                    fontSize: 15,
                    color: colores.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(width: 16),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            botonActualizar(
              onPressed: cargando ? null : cargarRecursos,
              amplio: amplio,
            ),
            FilledButton.icon(
              onPressed: widget.alNuevo,
              icon: const Icon(Icons.add),
              label: const Text('Nuevo recurso'),
            ),
          ],
        ),
      ],
    );
  }

  Widget barraBusqueda(BuildContext context) {
    final colores = Theme.of(context).colorScheme;

    return Card.outlined(
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: BorderSide(color: colores.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: TextField(
          controller: busquedaController,
          onChanged: (valor) {
            setState(() {
              busqueda = valor;
            });
          },
          decoration: InputDecoration(
            hintText: 'Buscar por código, nombre o ubicación...',
            prefixIcon: const Icon(Icons.search),
            suffixIcon: busqueda.isEmpty
                ? null
                : IconButton(
                    tooltip: 'Limpiar búsqueda',
                    icon: const Icon(Icons.close),
                    onPressed: () {
                      busquedaController.clear();

                      setState(() {
                        busqueda = '';
                      });
                    },
                  ),
            filled: true,
            fillColor: colores.surfaceContainerHighest,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(30),
              borderSide: BorderSide.none,
            ),
          ),
        ),
      ),
    );
  }

  Widget celdaEncabezado(String texto, int flex) {
    return Expanded(
      flex: flex,
      child: Text(texto, style: estiloEncabezado),
    );
  }

  Widget botonBaja(
    Map<String, dynamic> recurso,
    String estado, {
    required bool compacto,
  }) {
    final disponible = estado == 'DISPONIBLE';

    final tooltip = disponible ? 'Dar de baja' : 'Reactivar';

    void accion() {
      confirmarCambioEstado(
        recurso['id'],
        (recurso['codigo_inventario'] ?? '').toString(),
        (recurso['nombre'] ?? '').toString(),
        estado,
      );
    }

    // Basurero para dar de baja (baja logica: no se borra nada).
    // Basurero con flecha de retorno para reactivar.
    final icono =
        disponible ? Icons.delete_outline : Icons.restore_from_trash_outlined;

    if (compacto) {
      return IconButton(
        tooltip: tooltip,
        icon: Icon(icono),
        onPressed: accion,
      );
    }

    return OutlinedButton.icon(
      onPressed: accion,
      icon: Icon(icono, size: 18),
      label: Text(disponible ? 'Dar de baja' : 'Reactivar'),
    );
  }

  Widget filaTabla(BuildContext context, Map<String, dynamic> recurso) {
    final colores = Theme.of(context).colorScheme;

    final estado = (recurso['estado'] ?? 'DISPONIBLE').toString();
    final disponible = estado == 'DISPONIBLE';
    final nombre = (recurso['nombre'] ?? 'Sin nombre').toString();

    final estiloTexto = TextStyle(
      fontSize: 14,
      color: disponible ? colores.onSurface : colores.onSurfaceVariant,
    );

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
      child: Row(
        children: [
          Expanded(
            flex: 2,
            child: Text(
              (recurso['codigo_inventario'] ?? '').toString(),
              overflow: TextOverflow.ellipsis,
              style: estiloTexto.copyWith(fontWeight: FontWeight.w600),
            ),
          ),
          Expanded(
            flex: 3,
            child: Row(
              children: [
                CircleAvatar(
                  radius: 20,
                  backgroundColor: colores.primaryContainer,
                  child: Text(
                    iniciales(nombre),
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: colores.onPrimaryContainer,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    nombre,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: estiloTexto.copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            flex: 2,
            child: Align(
              alignment: Alignment.centerLeft,
              child: chipTipo(
                context,
                (recurso['tipo_recurso'] ?? '').toString(),
              ),
            ),
          ),
          Expanded(
            flex: 3,
            child: Text(
              (recurso['ubicacion'] ?? '').toString(),
              overflow: TextOverflow.ellipsis,
              style: estiloTexto,
            ),
          ),
          Expanded(
            flex: 2,
            child: Align(
              alignment: Alignment.centerLeft,
              child: chipEstado(estado),
            ),
          ),
          SizedBox(
            width: 96,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                IconButton(
                  tooltip: 'Modificar recurso',
                  icon: const Icon(Icons.edit_outlined),
                  onPressed: () => widget.alEditar(recurso),
                ),
                botonBaja(recurso, estado, compacto: true),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget tabla(BuildContext context, List<dynamic> lista) {
    final colores = Theme.of(context).colorScheme;

    return Card.outlined(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: colores.outlineVariant),
      ),
      child: Column(
        children: [
          Container(
            color: colores.surfaceContainerHigh,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
            child: Row(
              children: [
                celdaEncabezado('Código', 2),
                celdaEncabezado('Recurso', 3),
                celdaEncabezado('Tipo', 2),
                celdaEncabezado('Ubicación', 3),
                celdaEncabezado('Estado', 2),
                const SizedBox(
                  width: 96,
                  child: Text(
                    'Acciones',
                    textAlign: TextAlign.right,
                    style: estiloEncabezado,
                  ),
                ),
              ],
            ),
          ),
          for (final recurso in lista) ...[
            Divider(height: 1, color: colores.outlineVariant),
            filaTabla(context, recurso),
          ],
        ],
      ),
    );
  }

  Widget tarjetaRecurso(BuildContext context, Map<String, dynamic> recurso) {
    final colores = Theme.of(context).colorScheme;

    final estado = (recurso['estado'] ?? 'DISPONIBLE').toString();
    final disponible = estado == 'DISPONIBLE';
    final nombre = (recurso['nombre'] ?? 'Sin nombre').toString();
    final codigo = (recurso['codigo_inventario'] ?? '').toString();
    final tipo = (recurso['tipo_recurso'] ?? '').toString();
    final ubicacion = (recurso['ubicacion'] ?? '').toString();

    return Card.outlined(
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: colores.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        nombre,
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w600,
                          color: disponible
                              ? colores.onSurface
                              : colores.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '[$codigo] • $tipo',
                        style: TextStyle(
                          fontSize: 13,
                          color: colores.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        ubicacion,
                        style: TextStyle(
                          fontSize: 13,
                          color: colores.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                chipEstado(estado),
              ],
            ),
            const SizedBox(height: 12),
            Divider(height: 1, color: colores.outlineVariant),
            const SizedBox(height: 12),
            Row(
              children: [
                Text(
                  'Acciones:',
                  style: TextStyle(
                    fontSize: 13,
                    color: colores.onSurfaceVariant,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Wrap(
                    alignment: WrapAlignment.end,
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        onPressed: () => widget.alEditar(recurso),
                        icon: const Icon(Icons.edit_outlined, size: 18),
                        label: const Text('Editar'),
                      ),
                      botonBaja(recurso, estado, compacto: false),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget cuerpoLista(BuildContext context, bool esTabla) {
    if (cargando) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 48),
        child: Center(child: CircularProgressIndicator()),
      );
    }

    final lista = recursosFiltrados;

    if (lista.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 48),
        child: Center(
          child: Text(
            recursos.isEmpty
                ? 'No hay recursos registrados'
                : 'No se encontraron recursos para "$busqueda"',
          ),
        ),
      );
    }

    if (esTabla) return tabla(context, lista);

    return Column(
      children: [
        for (final recurso in lista) tarjetaRecurso(context, recurso),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!SesionUsuario.activa) return const LoginPage();

    return LayoutBuilder(
      builder: (context, restricciones) {
        final ancho = restricciones.maxWidth;
        final amplio = ancho >= 600;
        final esTabla = ancho >= 940;

        return SingleChildScrollView(
          padding: EdgeInsets.all(amplio ? 32 : 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              encabezado(context, amplio),
              SizedBox(height: amplio ? 24 : 16),
              barraBusqueda(context),
              const SizedBox(height: 20),
              cuerpoLista(context, esTabla),
            ],
          ),
        );
      },
    );
  }
}

class FormularioRecursoPage extends StatefulWidget {
  final Map<String, dynamic>? recurso;
  final VoidCallback alTerminar;

  const FormularioRecursoPage({
    super.key,
    this.recurso,
    required this.alTerminar,
  });

  @override
  State<FormularioRecursoPage> createState() => _FormularioRecursoPageState();
}

class _FormularioRecursoPageState extends State<FormularioRecursoPage> {
  final _formKey = GlobalKey<FormState>();

  late final TextEditingController codigoController;
  late final TextEditingController nombreController;
  late final TextEditingController ubicacionController;
  late final TextEditingController descripcionController;

  final codigoFocusNode = FocusNode();
  final nombreFocusNode = FocusNode();
  final ubicacionFocusNode = FocusNode();
  final descripcionFocusNode = FocusNode();

  late String tipoRecurso;
  late String estado;

  bool cargando = false;
  bool validarAlEscribir = false;
  Map<String, String> erroresServidor = {};

  bool get esEdicion => widget.recurso != null;

  @override
  void initState() {
    super.initState();

    final recurso = widget.recurso;

    codigoController = TextEditingController(
      text: recurso?['codigo_inventario']?.toString() ?? '',
    );

    nombreController = TextEditingController(
      text: recurso?['nombre']?.toString() ?? '',
    );

    ubicacionController = TextEditingController(
      text: recurso?['ubicacion']?.toString() ?? '',
    );

    descripcionController = TextEditingController(
      text: recurso?['descripcion']?.toString() ?? '',
    );

    tipoRecurso = recurso?['tipo_recurso']?.toString() ?? 'LABORATORIO';
    estado = recurso?['estado']?.toString() ?? 'DISPONIBLE';
  }

  @override
  void dispose() {
    codigoController.dispose();
    nombreController.dispose();
    ubicacionController.dispose();
    descripcionController.dispose();

    codigoFocusNode.dispose();
    nombreFocusNode.dispose();
    ubicacionFocusNode.dispose();
    descripcionFocusNode.dispose();

    super.dispose();
  }

  void limpiarError(String campo) {
    if (erroresServidor.containsKey(campo)) {
      setState(() {
        erroresServidor.remove(campo);
      });
    }
  }

  String? validarCodigo(String? valor) {
    final texto = (valor ?? '').trim();

    if (texto.isEmpty) return 'Introduce el código del recurso.';
    if (texto.length > 50) {
      return 'El código no puede superar los 50 caracteres.';
    }

    return null;
  }

  String? validarNombre(String? valor) {
    final texto = (valor ?? '').trim();

    if (texto.isEmpty) return 'Introduce el nombre del recurso.';
    if (texto.length > 150) {
      return 'El nombre no puede superar los 150 caracteres.';
    }

    return null;
  }

  String? validarUbicacion(String? valor) {
    final texto = (valor ?? '').trim();

    if (texto.isEmpty) return 'Introduce la ubicación física.';
    if (texto.length > 150) {
      return 'La ubicación no puede superar los 150 caracteres.';
    }

    return null;
  }

  String? validarDescripcion(String? valor) {
    final texto = (valor ?? '').trim();

    if (texto.length > 500) {
      return 'La descripción no puede superar los 500 caracteres.';
    }

    return null;
  }

  Future<void> guardar() async {
    setState(() {
      validarAlEscribir = true;
    });

    if (!_formKey.currentState!.validate()) {
      enfocarPrimerError([
        (codigoFocusNode, () => esEdicion ? null : validarCodigo(codigoController.text)),
        (nombreFocusNode, () => validarNombre(nombreController.text)),
        (ubicacionFocusNode, () => validarUbicacion(ubicacionController.text)),
        (
          descripcionFocusNode,
          () => validarDescripcion(descripcionController.text),
        ),
      ]);
      return;
    }

    final datos = <String, dynamic>{
      'nombre': nombreController.text.trim(),
      'tipo_recurso': tipoRecurso,
      'ubicacion': ubicacionController.text.trim(),
      'descripcion': descripcionController.text.trim().isEmpty
          ? null
          : descripcionController.text.trim(),
      'estado': estado,
    };

    // El codigo de inventario solo se define al crear el recurso: luego
    // queda fijo porque identifica al bien fisico.
    if (!esEdicion) {
      datos['codigo_inventario'] = codigoController.text.trim();
    }

    setState(() {
      cargando = true;
    });

    try {
      final respuesta = esEdicion
          ? await ApiAutenticada.put(
              '/recursos/${widget.recurso!['id']}',
              datos,
            )
          : await ApiAutenticada.post('/recursos', datos);

      if (!mounted) return;

      setState(() {
        cargando = false;
      });

      if (!SesionUsuario.activa) return;

      final resultado = decodificar(respuesta.body);

      if (respuesta.statusCode == 200 || respuesta.statusCode == 201) {
        mostrarMensaje(
          context,
          esEdicion
              ? 'Recurso modificado correctamente'
              : 'Recurso registrado correctamente',
        );

        widget.alTerminar();
      } else {
        final focos = {
          'codigo_inventario': codigoFocusNode,
          'nombre': nombreFocusNode,
          'ubicacion': ubicacionFocusNode,
          'descripcion': descripcionFocusNode,
        };

        final errores = {
          for (final entrada in erroresDe(resultado).entries)
            if (focos.containsKey(entrada.key)) entrada.key: entrada.value,
        };

        if (errores.isNotEmpty) {
          setState(() {
            erroresServidor = errores;
          });

          for (final campo in focos.keys) {
            if (errores.containsKey(campo)) {
              focos[campo]!.requestFocus();
              break;
            }
          }
        } else {
          mostrarMensaje(
            context,
            mensajeDe(
              resultado,
              esEdicion
                  ? 'No se pudo modificar el recurso'
                  : 'No se pudo registrar el recurso',
            ),
          );
        }
      }
    } catch (e) {
      if (!mounted) return;

      setState(() {
        cargando = false;
      });

      mostrarMensaje(context, 'No se pudo conectar con el servidor');
    }
  }

  Widget fila(bool ancho, Widget primero, Widget segundo) {
    if (!ancho) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          primero,
          const SizedBox(height: 16),
          segundo,
        ],
      );
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: primero),
        const SizedBox(width: 16),
        Expanded(child: segundo),
      ],
    );
  }

  Widget tituloSeccion(BuildContext context, String texto) {
    return Text(
      texto,
      style: TextStyle(
        fontSize: 20,
        color: Theme.of(context).colorScheme.primary,
      ),
    );
  }

  Widget encabezado(BuildContext context, bool amplio) {
    final colores = Theme.of(context).colorScheme;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        IconButton.filledTonal(
          tooltip: 'Volver',
          onPressed: widget.alTerminar,
          icon: const Icon(Icons.arrow_back),
        ),
        const SizedBox(width: 16),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                esEdicion ? 'Editar recurso' : 'Nuevo recurso',
                style: TextStyle(
                  fontSize: amplio ? 32 : 26,
                  fontWeight: FontWeight.w400,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                esEdicion
                    ? 'Actualiza la información, ubicación y disponibilidad del recurso académico.'
                    : 'Registrar un nuevo laboratorio o recurso académico disponible para reservas institucionales.',
                style: TextStyle(
                  fontSize: 15,
                  color: colores.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // Campo de solo lectura: el codigo de inventario identifica al bien
  // fisico y no se puede editar luego de crear el recurso.
  Widget campoCodigoBloqueado() {
    return TextFormField(
      enabled: false,
      initialValue: codigoController.text,
      decoration: const InputDecoration(
        labelText: 'Código del recurso *',
        border: OutlineInputBorder(),
        suffixIcon: Icon(Icons.lock_outline),
      ),
    );
  }

  Widget campoEstado(bool ancho) {
    if (ancho) {
      return DropdownButtonFormField<String>(
        initialValue: estado,
        decoration: const InputDecoration(
          labelText: 'Estado *',
          border: OutlineInputBorder(),
        ),
        items: const [
          DropdownMenuItem(value: 'DISPONIBLE', child: Text('DISPONIBLE')),
          DropdownMenuItem(
            value: 'NO_DISPONIBLE',
            child: Text('NO DISPONIBLE'),
          ),
        ],
        onChanged: (valor) {
          if (valor == null) return;

          setState(() {
            estado = valor;
          });
        },
      );
    }

    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(
        'Estado * (${estado == 'DISPONIBLE' ? 'DISPONIBLE' : 'NO DISPONIBLE'})',
      ),
      value: estado == 'DISPONIBLE',
      onChanged: (disponible) {
        setState(() {
          estado = disponible ? 'DISPONIBLE' : 'NO_DISPONIBLE';
        });
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final colores = Theme.of(context).colorScheme;

    return LayoutBuilder(
      builder: (context, restricciones) {
        final amplio = restricciones.maxWidth >= 600;
        final ancho = restricciones.maxWidth >= 720;

        final campoCodigo = esEdicion
            ? campoCodigoBloqueado()
            : CampoTexto(
                controller: codigoController,
                focusNode: codigoFocusNode,
                etiqueta: 'Código del recurso *',
                validator: validarCodigo,
                validarAlEscribir: validarAlEscribir,
                errorServidor: erroresServidor['codigo_inventario'],
                onCambio: () => limpiarError('codigo_inventario'),
                onEnviar: (_) {
                  nombreFocusNode.requestFocus();
                },
              );

        final campoTipo = DropdownButtonFormField<String>(
          initialValue: tipoRecurso,
          decoration: const InputDecoration(
            labelText: 'Tipo de recurso *',
            border: OutlineInputBorder(),
          ),
          items: const [
            DropdownMenuItem(
              value: 'LABORATORIO',
              child: Text('LABORATORIO'),
            ),
            DropdownMenuItem(value: 'EQUIPO', child: Text('EQUIPO')),
          ],
          onChanged: (valor) {
            if (valor == null) return;

            setState(() {
              tipoRecurso = valor;
            });
          },
        );

        final campoNombre = CampoTexto(
          controller: nombreController,
          focusNode: nombreFocusNode,
          etiqueta: 'Nombre del recurso *',
          validator: validarNombre,
          validarAlEscribir: validarAlEscribir,
          errorServidor: erroresServidor['nombre'],
          onCambio: () => limpiarError('nombre'),
          onEnviar: (_) {
            ubicacionFocusNode.requestFocus();
          },
        );

        final campoUbicacion = CampoTexto(
          controller: ubicacionController,
          focusNode: ubicacionFocusNode,
          etiqueta: 'Ubicación física *',
          validator: validarUbicacion,
          validarAlEscribir: validarAlEscribir,
          errorServidor: erroresServidor['ubicacion'],
          onCambio: () => limpiarError('ubicacion'),
          onEnviar: (_) {
            descripcionFocusNode.requestFocus();
          },
        );

        final campoDescripcion = TextFormField(
          controller: descripcionController,
          focusNode: descripcionFocusNode,
          maxLines: 3,
          textInputAction: TextInputAction.done,
          autovalidateMode: (validarAlEscribir)
              ? AutovalidateMode.onUserInteraction
              : AutovalidateMode.disabled,
          validator: validarDescripcion,
          forceErrorText: erroresServidor['descripcion'],
          onChanged: (_) => limpiarError('descripcion'),
          onFieldSubmitted: (_) => guardar(),
          decoration: const InputDecoration(
            labelText: 'Descripción y características principales',
            border: OutlineInputBorder(),
            alignLabelWithHint: true,
          ),
        );

        return SingleChildScrollView(
          padding: EdgeInsets.all(amplio ? 32 : 16),
          child: Align(
            alignment: Alignment.topLeft,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1100),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  encabezado(context, amplio),
                  const SizedBox(height: 24),
                  Card.outlined(
                    margin: EdgeInsets.zero,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(24),
                      side: BorderSide(color: colores.outlineVariant),
                    ),
                    child: Padding(
                      padding: EdgeInsets.all(amplio ? 32 : 20),
                      child: Form(
                        key: _formKey,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            tituloSeccion(context, 'Datos del recurso'),
                            const SizedBox(height: 16),
                            fila(ancho, campoCodigo, campoTipo),
                            const SizedBox(height: 16),
                            fila(ancho, campoNombre, campoUbicacion),
                            const SizedBox(height: 16),
                            campoDescripcion,
                            const SizedBox(height: 16),
                            campoEstado(ancho),
                            const SizedBox(height: 28),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: [
                                OutlinedButton(
                                  onPressed:
                                      cargando ? null : widget.alTerminar,
                                  child: const Text('Cancelar'),
                                ),
                                const SizedBox(width: 12),
                                FilledButton(
                                  onPressed: cargando ? null : guardar,
                                  child: cargando
                                      ? const SizedBox(
                                          width: 20,
                                          height: 20,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        )
                                      : const Text('Guardar'),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class FormularioReservaPage extends StatefulWidget {
  final VoidCallback alTerminar;

  const FormularioReservaPage({
    super.key,
    required this.alTerminar,
  });

  @override
  State<FormularioReservaPage> createState() => _FormularioReservaPageState();
}

class _FormularioReservaPageState extends State<FormularioReservaPage> {
  final _formKey = GlobalKey<FormState>();

  late final TextEditingController motivoController;
  final motivoFocusNode = FocusNode();

  List<dynamic> recursos = [];
  bool cargandoRecursos = true;

  int? recursoSeleccionadoId;
  DateTime? fecha;
  TimeOfDay? horaInicio;
  TimeOfDay? horaFin;

  bool cargando = false;
  bool validarAlEscribir = false;
  Map<String, String> erroresServidor = {};

  @override
  void initState() {
    super.initState();

    motivoController = TextEditingController();
    cargarRecursos();
  }

  @override
  void dispose() {
    motivoController.dispose();
    motivoFocusNode.dispose();
    super.dispose();
  }

  String etiquetaRecurso(dynamic recurso) {
    final nombre = recurso['nombre']?.toString() ?? '';
    final codigo = recurso['codigo_inventario']?.toString() ?? '';

    return '$nombre ($codigo)';
  }

  dynamic get recursoSeleccionado {
    if (recursoSeleccionadoId == null) return null;

    for (final recurso in recursos) {
      if (recurso['id'] == recursoSeleccionadoId) return recurso;
    }

    return null;
  }

  Future<void> cargarRecursos() async {
    setState(() {
      cargandoRecursos = true;
    });

    try {
      final respuesta = await ApiAutenticada.get('/recursos/disponibles');

      if (!mounted || !SesionUsuario.activa) return;

      if (respuesta.statusCode == 200) {
        setState(() {
          recursos = decodificar(respuesta.body) as List<dynamic>;
          cargandoRecursos = false;
        });
      } else {
        setState(() {
          cargandoRecursos = false;
        });

        mostrarMensaje(
          context,
          mensajeDe(
            decodificar(respuesta.body),
            'No se pudieron cargar los recursos disponibles',
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;

      setState(() {
        cargandoRecursos = false;
      });

      mostrarMensaje(context, 'No se pudo conectar con el servidor');
    }
  }

  void limpiarErrorMotivo() {
    if (erroresServidor.containsKey('motivo')) {
      setState(() {
        erroresServidor.remove('motivo');
      });
    }
  }

  String? validarMotivo(String? valor) {
    final texto = (valor ?? '').trim();

    if (texto.isEmpty) return 'Indica el motivo de la reserva.';
    if (texto.length > 500) {
      return 'El motivo no puede superar los 500 caracteres.';
    }

    return null;
  }

  bool horaFinPosteriorAInicio() {
    if (horaInicio == null || horaFin == null) return true;

    final minutosInicio = horaInicio!.hour * 60 + horaInicio!.minute;
    final minutosFin = horaFin!.hour * 60 + horaFin!.minute;

    return minutosFin > minutosInicio;
  }

  // Si la fecha elegida es hoy, la hora de inicio no puede ser una hora
  // que ya paso.
  bool horaInicioYaPaso() {
    if (fecha == null || horaInicio == null) return false;

    final ahora = DateTime.now();
    final esHoy = fecha!.year == ahora.year &&
        fecha!.month == ahora.month &&
        fecha!.day == ahora.day;

    if (!esHoy) return false;

    final minutosAhora = ahora.hour * 60 + ahora.minute;
    final minutosInicio = horaInicio!.hour * 60 + horaInicio!.minute;

    return minutosInicio < minutosAhora;
  }

  String _dosDigitos(int valor) => valor.toString().padLeft(2, '0');

  String formatearFechaApi(DateTime valor) {
    return '${valor.year.toString().padLeft(4, '0')}-'
        '${_dosDigitos(valor.month)}-${_dosDigitos(valor.day)}';
  }

  String formatearFechaVisible(DateTime valor) {
    return '${_dosDigitos(valor.day)}/${_dosDigitos(valor.month)}/${valor.year}';
  }

  String formatearHora(TimeOfDay valor) {
    return '${_dosDigitos(valor.hour)}:${_dosDigitos(valor.minute)}';
  }

  Future<void> seleccionarFecha() async {
    final hoy = DateTime.now();
    final inicioHoy = DateTime(hoy.year, hoy.month, hoy.day);

    final seleccionada = await showDatePicker(
      context: context,
      initialDate: fecha ?? inicioHoy,
      firstDate: inicioHoy,
      lastDate: DateTime(hoy.year + 1, hoy.month, hoy.day),
    );

    if (seleccionada == null) return;

    setState(() {
      fecha = seleccionada;
    });
  }

  Future<void> seleccionarHora(bool esInicio) async {
    final seleccionada = await showTimePicker(
      context: context,
      initialTime: (esInicio ? horaInicio : horaFin) ?? TimeOfDay.now(),
      builder: (context, child) {
        return MediaQuery(
          data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
          child: child!,
        );
      },
    );

    if (seleccionada == null) return;

    setState(() {
      if (esInicio) {
        horaInicio = seleccionada;
      } else {
        horaFin = seleccionada;
      }
    });
  }

  Future<void> guardar() async {
    setState(() {
      validarAlEscribir = true;
    });

    if (recursoSeleccionadoId == null) {
      mostrarMensaje(context, 'Selecciona un recurso.');
      return;
    }

    if (fecha == null) {
      mostrarMensaje(context, 'Selecciona la fecha de la reserva.');
      return;
    }

    if (horaInicio == null) {
      mostrarMensaje(context, 'Selecciona la hora de inicio.');
      return;
    }

    if (horaFin == null) {
      mostrarMensaje(context, 'Selecciona la hora de fin.');
      return;
    }

    if (horaInicioYaPaso()) {
      mostrarMensaje(
        context,
        'La hora de inicio no puede ser anterior a la hora actual.',
      );
      return;
    }

    if (!horaFinPosteriorAInicio()) {
      mostrarMensaje(
        context,
        'La hora de fin debe ser posterior a la hora de inicio.',
      );
      return;
    }

    if (!_formKey.currentState!.validate()) {
      motivoFocusNode.requestFocus();
      return;
    }

    final datos = <String, dynamic>{
      'recurso_id': recursoSeleccionadoId,
      'fecha': formatearFechaApi(fecha!),
      'hora_inicio': formatearHora(horaInicio!),
      'hora_fin': formatearHora(horaFin!),
      'motivo': motivoController.text.trim(),
    };

    setState(() {
      cargando = true;
    });

    try {
      final respuesta = await ApiAutenticada.post('/reservas', datos);

      if (!mounted) return;

      setState(() {
        cargando = false;
      });

      if (!SesionUsuario.activa) return;

      final resultado = decodificar(respuesta.body);

      if (respuesta.statusCode == 200 || respuesta.statusCode == 201) {
        mostrarMensaje(context, 'Solicitud de reserva enviada correctamente');
        widget.alTerminar();
      } else {
        final errores = erroresDe(resultado);

        if (errores.containsKey('motivo')) {
          setState(() {
            erroresServidor = {'motivo': errores['motivo']!};
          });

          motivoFocusNode.requestFocus();
        } else if (errores.isNotEmpty) {
          mostrarMensaje(context, errores.values.first);
        } else {
          mostrarMensaje(
            context,
            mensajeDe(resultado, 'No se pudo enviar la solicitud de reserva'),
          );
        }
      }
    } catch (e) {
      if (!mounted) return;

      setState(() {
        cargando = false;
      });

      mostrarMensaje(context, 'No se pudo conectar con el servidor');
    }
  }

  Widget fila(bool ancho, Widget primero, Widget segundo) {
    if (!ancho) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          primero,
          const SizedBox(height: 16),
          segundo,
        ],
      );
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: primero),
        const SizedBox(width: 16),
        Expanded(child: segundo),
      ],
    );
  }

  Widget tituloSeccion(BuildContext context, String texto) {
    return Text(
      texto,
      style: TextStyle(
        fontSize: 20,
        color: Theme.of(context).colorScheme.primary,
      ),
    );
  }

  Widget encabezado(BuildContext context, bool amplio) {
    final colores = Theme.of(context).colorScheme;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        IconButton.filledTonal(
          tooltip: 'Volver',
          onPressed: widget.alTerminar,
          icon: const Icon(Icons.arrow_back),
        ),
        const SizedBox(width: 16),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Solicitud de reservas',
                style: TextStyle(
                  fontSize: amplio ? 32 : 26,
                  fontWeight: FontWeight.w400,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Completa los datos para solicitar la reserva de un '
                'laboratorio o recurso académico.',
                style: TextStyle(
                  fontSize: 15,
                  color: colores.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget campoRecurso() {
    if (cargandoRecursos) {
      return const LinearProgressIndicator();
    }

    if (recursos.isEmpty) {
      return Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          border: Border.all(
            color: Theme.of(context).colorScheme.outlineVariant,
          ),
          borderRadius: BorderRadius.circular(8),
        ),
        child: const Text(
          'No hay recursos disponibles para reservar en este momento.',
        ),
      );
    }

    return DropdownButtonFormField<int>(
      initialValue: recursoSeleccionadoId,
      decoration: const InputDecoration(
        labelText: 'Recurso *',
        border: OutlineInputBorder(),
      ),
      items: [
        for (final recurso in recursos)
          DropdownMenuItem(
            value: recurso['id'] as int,
            child: Text(etiquetaRecurso(recurso)),
          ),
      ],
      onChanged: (valor) {
        setState(() {
          recursoSeleccionadoId = valor;
        });
      },
    );
  }

  Widget tarjetaRecurso(BuildContext context) {
    final recurso = recursoSeleccionado;

    if (recurso == null) return const SizedBox.shrink();

    final colores = Theme.of(context).colorScheme;
    final descripcion = recurso['descripcion'] as String?;
    final ubicacion = recurso['ubicacion']?.toString() ?? '';

    return Card.outlined(
      margin: const EdgeInsets.only(top: 16),
      color: colores.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              recurso['tipo_recurso'] == 'LABORATORIO'
                  ? Icons.science_outlined
                  : Icons.inventory_2_outlined,
              color: colores.primary,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    recurso['nombre']?.toString() ?? '',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 4),
                  Text('Ubicación: $ubicacion'),
                  if (descripcion != null && descripcion.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(descripcion),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget campoFecha() {
    return InkWell(
      onTap: seleccionarFecha,
      child: InputDecorator(
        decoration: const InputDecoration(
          labelText: 'Fecha *',
          border: OutlineInputBorder(),
          suffixIcon: Icon(Icons.calendar_today_outlined),
        ),
        child: Text(
          fecha == null ? 'Selecciona una fecha' : formatearFechaVisible(fecha!),
        ),
      ),
    );
  }

  Widget campoHora(String etiqueta, bool esInicio) {
    final valor = esInicio ? horaInicio : horaFin;

    return InkWell(
      onTap: () => seleccionarHora(esInicio),
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: etiqueta,
          border: const OutlineInputBorder(),
          suffixIcon: const Icon(Icons.access_time_outlined),
        ),
        child: Text(
          valor == null ? 'Selecciona una hora' : formatearHora(valor),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, restricciones) {
        final amplio = restricciones.maxWidth >= 600;
        final ancho = restricciones.maxWidth >= 720;

        final colores = Theme.of(context).colorScheme;

        final campoMotivo = TextFormField(
          controller: motivoController,
          focusNode: motivoFocusNode,
          maxLines: 4,
          maxLength: 500,
          textInputAction: TextInputAction.done,
          autovalidateMode: (validarAlEscribir)
              ? AutovalidateMode.onUserInteraction
              : AutovalidateMode.disabled,
          validator: validarMotivo,
          forceErrorText: erroresServidor['motivo'],
          onChanged: (_) => limpiarErrorMotivo(),
          decoration: const InputDecoration(
            labelText: 'Motivo de la reserva *',
            border: OutlineInputBorder(),
            alignLabelWithHint: true,
          ),
        );

        return SingleChildScrollView(
          padding: EdgeInsets.all(amplio ? 32 : 16),
          child: Align(
            alignment: Alignment.topLeft,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1100),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  encabezado(context, amplio),
                  const SizedBox(height: 24),
                  Card.outlined(
                    margin: EdgeInsets.zero,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(24),
                      side: BorderSide(color: colores.outlineVariant),
                    ),
                    child: Padding(
                      padding: EdgeInsets.all(amplio ? 32 : 20),
                      child: Form(
                        key: _formKey,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            tituloSeccion(context, 'Datos de la reserva'),
                            const SizedBox(height: 16),
                            campoRecurso(),
                            tarjetaRecurso(context),
                            const SizedBox(height: 16),
                            campoFecha(),
                            const SizedBox(height: 16),
                            fila(
                              ancho,
                              campoHora('Hora de inicio *', true),
                              campoHora('Hora de fin *', false),
                            ),
                            const SizedBox(height: 16),
                            campoMotivo,
                            const SizedBox(height: 28),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: [
                                OutlinedButton(
                                  onPressed:
                                      cargando ? null : widget.alTerminar,
                                  child: const Text('Cancelar'),
                                ),
                                const SizedBox(width: 12),
                                FilledButton(
                                  onPressed: cargando ? null : guardar,
                                  child: cargando
                                      ? const SizedBox(
                                          width: 20,
                                          height: 20,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        )
                                      : const Text('Enviar solicitud'),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class GestionEstadoReservasPage extends StatefulWidget {
  const GestionEstadoReservasPage({super.key});

  @override
  State<GestionEstadoReservasPage> createState() =>
      _GestionEstadoReservasPageState();
}

class _GestionEstadoReservasPageState
    extends State<GestionEstadoReservasPage> {
  static const TextStyle estiloEncabezado = TextStyle(
    fontSize: 13,
    fontWeight: FontWeight.w600,
    letterSpacing: 0.3,
  );

  static const Map<String, (Color, Color)> _coloresEstado = {
    'PENDIENTE': (Color(0xFFFFE9C7), Color(0xFF8A5A00)),
    'APROBADA': (Color(0xFFE2F4E5), Color(0xFF1B6B2F)),
    'RECHAZADA': (Color(0xFFFCE1E1), Color(0xFFA3231F)),
    'CANCELADA': (Color(0xFFE7E7E7), Color(0xFF555555)),
    'ENTREGADA': (Color(0xFFD7F1EF), Color(0xFF0B6B66)),
    'DEVUELTA': (Color(0xFFEADDF7), Color(0xFF5B2A86)),
  };

  final busquedaController = TextEditingController();

  List<dynamic> reservas = [];
  bool cargando = true;
  String busqueda = '';
  String filtroEstado = 'TODAS';

  // Momento en que se cargaron las reservas: sirve para saber cuando llega
  // la hora de retiro y habilitar el boton "Entregar" sin recargar.
  DateTime cargadoEn = DateTime.now();
  Timer? _reloj;

  @override
  void initState() {
    super.initState();
    cargarReservas();

    _reloj = Timer.periodic(const Duration(seconds: 15), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _reloj?.cancel();
    busquedaController.dispose();
    super.dispose();
  }

  Future<void> cargarReservas() async {
    setState(() {
      cargando = true;
    });

    try {
      final respuesta = await ApiAutenticada.get('/reservas');

      if (!mounted || !SesionUsuario.activa) return;

      if (respuesta.statusCode == 200) {
        setState(() {
          reservas = decodificar(respuesta.body) as List<dynamic>;
          cargadoEn = DateTime.now();
          cargando = false;
        });
      } else {
        setState(() {
          cargando = false;
        });

        mostrarMensaje(
          context,
          mensajeDe(
            decodificar(respuesta.body),
            'No se pudieron cargar las reservas',
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;

      setState(() {
        cargando = false;
      });

      mostrarMensaje(context, 'No se pudo conectar con el servidor');
    }
  }

  int contar(String estado) {
    if (estado == 'TODAS') return reservas.length;

    return reservas.where((reserva) => reserva['estado'] == estado).length;
  }

  List<dynamic> get reservasFiltradas {
    final texto = busqueda.trim().toLowerCase();

    return reservas.where((reserva) {
      if (filtroEstado != 'TODAS' && reserva['estado'] != filtroEstado) {
        return false;
      }

      if (texto.isEmpty) return true;

      final campos = [
        reserva['recurso_nombre'],
        reserva['recurso_codigo_inventario'],
      ];

      return campos.any(
        (campo) => (campo ?? '').toString().toLowerCase().contains(texto),
      );
    }).toList();
  }

  Future<void> abrirEvaluar(Map<String, dynamic> reserva) async {
    final resultado = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => EvaluarReservaDialog(reserva: reserva),
    );

    if (resultado == true) {
      cargarReservas();
    }
  }

  // Registra la entrega o la devolucion del recurso. El backend guarda la
  // fecha y hora del momento en que el administrador confirma.
  Future<void> registrarMovimiento(
    Map<String, dynamic> reserva, {
    required bool entrega,
  }) async {
    final observacionController = TextEditingController();

    final confirmado = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(entrega ? 'Registrar entrega' : 'Registrar devolución'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                entrega
                    ? '¿Entregaste "${reserva['recurso_nombre']}" a '
                          '${reserva['solicitante_nombre']}? Se guardará la '
                          'fecha y hora actuales como momento de entrega.'
                    : '¿Recibiste de vuelta "${reserva['recurso_nombre']}" de '
                          '${reserva['solicitante_nombre']}? Se guardará la '
                          'fecha y hora actuales como momento de devolución.',
              ),
              const SizedBox(height: 16),
              TextField(
                controller: observacionController,
                maxLength: 500,
                maxLines: 2,
                decoration: const InputDecoration(
                  labelText: 'Observaciones (opcional)',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Volver'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(entrega ? 'Registrar entrega' : 'Registrar devolución'),
          ),
        ],
      ),
    );

    final observacion = observacionController.text.trim();
    observacionController.dispose();

    if (confirmado != true || !mounted) return;

    try {
      final respuesta = await ApiAutenticada.patch(
        '/reservas/${reserva['id']}/${entrega ? 'entregar' : 'devolver'}',
        {'observaciones': observacion.isEmpty ? null : observacion},
      );

      if (!mounted || !SesionUsuario.activa) return;

      final resultado = decodificar(respuesta.body);

      if (respuesta.statusCode == 200) {
        mostrarMensaje(
          context,
          mensajeDe(
            resultado,
            entrega
                ? 'Entrega registrada correctamente'
                : 'Devolución registrada correctamente',
          ),
        );

        cargarReservas();
      } else {
        mostrarMensaje(
          context,
          mensajeDe(resultado, 'No se pudo registrar el movimiento'),
        );

        // La reserva pudo cambiar de estado mientras tanto: se recarga.
        cargarReservas();
      }
    } catch (e) {
      if (!mounted) return;

      mostrarMensaje(context, 'No se pudo conectar con el servidor');
    }
  }

  void abrirDetalles(Map<String, dynamic> reserva) {
    showDialog(
      context: context,
      builder: (context) => DetalleReservaDialog(reserva: reserva),
    );
  }

  Widget chipEstadoReserva(String estado) {
    final (fondo, texto) =
        _coloresEstado[estado] ?? (const Color(0xFFE7E7E7), const Color(0xFF555555));

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      decoration: BoxDecoration(
        color: fondo,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        estado,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.4,
          color: texto,
        ),
      ),
    );
  }

  Widget encabezado(BuildContext context, bool amplio) {
    final colores = Theme.of(context).colorScheme;

    final titulo = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Estado de reservas',
          style: TextStyle(
            fontSize: amplio ? 34 : 26,
            fontWeight: FontWeight.w400,
          ),
        ),
        if (amplio) ...[
          const SizedBox(height: 8),
          Text(
            'Seguimiento y control de las solicitudes de reserva de '
            'laboratorios y recursos académicos.',
            style: TextStyle(fontSize: 15, color: colores.onSurfaceVariant),
          ),
        ],
      ],
    );

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: titulo),
        const SizedBox(width: 12),
        botonActualizar(
          onPressed: cargando ? null : cargarReservas,
          amplio: amplio,
        ),
      ],
    );
  }

  Widget barraBusqueda(BuildContext context) {
    final colores = Theme.of(context).colorScheme;

    return Card.outlined(
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: BorderSide(color: colores.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: TextField(
          controller: busquedaController,
          onChanged: (valor) {
            setState(() {
              busqueda = valor;
            });
          },
          decoration: InputDecoration(
            hintText: 'Buscar por recurso o código...',
            prefixIcon: const Icon(Icons.search),
            suffixIcon: busqueda.isEmpty
                ? null
                : IconButton(
                    tooltip: 'Limpiar búsqueda',
                    icon: const Icon(Icons.close),
                    onPressed: () {
                      busquedaController.clear();

                      setState(() {
                        busqueda = '';
                      });
                    },
                  ),
            filled: true,
            fillColor: colores.surfaceContainerHighest,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(30),
              borderSide: BorderSide.none,
            ),
          ),
        ),
      ),
    );
  }

  Widget filtros(BuildContext context) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        ChoiceChip(
          label: Text('Todas ${contar('TODAS')}'),
          selected: filtroEstado == 'TODAS',
          onSelected: (_) => setState(() => filtroEstado = 'TODAS'),
        ),
        ChoiceChip(
          label: Text('Pendientes ${contar('PENDIENTE')}'),
          selected: filtroEstado == 'PENDIENTE',
          onSelected: (_) => setState(() => filtroEstado = 'PENDIENTE'),
        ),
        ChoiceChip(
          label: Text('Aprobadas ${contar('APROBADA')}'),
          selected: filtroEstado == 'APROBADA',
          onSelected: (_) => setState(() => filtroEstado = 'APROBADA'),
        ),
        ChoiceChip(
          label: Text('Rechazadas ${contar('RECHAZADA')}'),
          selected: filtroEstado == 'RECHAZADA',
          onSelected: (_) => setState(() => filtroEstado = 'RECHAZADA'),
        ),
        ChoiceChip(
          label: Text('Entregadas ${contar('ENTREGADA')}'),
          selected: filtroEstado == 'ENTREGADA',
          onSelected: (_) => setState(() => filtroEstado = 'ENTREGADA'),
        ),
        ChoiceChip(
          label: Text('Devueltas ${contar('DEVUELTA')}'),
          selected: filtroEstado == 'DEVUELTA',
          onSelected: (_) => setState(() => filtroEstado = 'DEVUELTA'),
        ),
      ],
    );
  }

  Widget celdaEncabezado(String texto, int flex) {
    return Expanded(
      flex: flex,
      child: Text(texto, style: estiloEncabezado),
    );
  }

  Widget botonAccion(Map<String, dynamic> reserva) {
    // Solicitud que nadie evaluo y a la que ya le paso la hora de fin: ya no
    // se puede aprobar ni rechazar, solo consultar.
    if (reserva['vencida'] == true) {
      return OutlinedButton(
        onPressed: () => abrirDetalles(Map<String, dynamic>.from(reserva)),
        child: const Text('Detalles'),
      );
    }

    final pendiente = reserva['estado'] == 'PENDIENTE';

    if (pendiente) {
      return FilledButton(
        onPressed: () => abrirEvaluar(Map<String, dynamic>.from(reserva)),
        child: const Text('Evaluar'),
      );
    }

    // Recurso entregado: el unico paso que sigue es registrar su devolucion.
    if (reserva['puede_devolver'] == true) {
      return FilledButton(
        onPressed: () => registrarMovimiento(
          Map<String, dynamic>.from(reserva),
          entrega: false,
        ),
        child: const Text('Devolver'),
      );
    }

    // Reserva ya aprobada o rechazada, pero todavia no llego su hora de
    // inicio: el backend permite corregir la decision (ver campo
    // "puede_corregir"). Reutiliza el mismo dialogo de evaluacion, que
    // se adapta solo cuando detecta que la reserva ya tiene una
    // decision tomada.
    final puedeCorregir = reserva['puede_corregir'] == true;

    // La entrega solo se habilita a partir de la hora de inicio de la
    // reserva. El servidor informa cuantos segundos faltan; aca se descuenta
    // el tiempo transcurrido desde que se cargo la lista.
    final segundosEspera = reserva['segundos_para_entrega'];
    final faltan = segundosEspera is int
        ? segundosEspera - DateTime.now().difference(cargadoEn).inSeconds
        : 0;
    final esperandoHora = segundosEspera is int && faltan > 0;
    final puedeEntregar = reserva['puede_entregar'] == true ||
        (segundosEspera is int && faltan <= 0);

    if (puedeEntregar || esperandoHora || puedeCorregir) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (puedeEntregar)
            FilledButton(
              onPressed: () => registrarMovimiento(
                Map<String, dynamic>.from(reserva),
                entrega: true,
              ),
              child: const Text('Entregar'),
            ),
          if (esperandoHora) ...[
            const FilledButton(
              onPressed: null,
              child: Text('Entregar'),
            ),
            const SizedBox(height: 2),
            Text(
              'Desde las ${reserva['hora_inicio']}',
              style: TextStyle(
                fontSize: 11,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
          if ((puedeEntregar || esperandoHora) && puedeCorregir)
            const SizedBox(height: 6),
          if (puedeCorregir)
            OutlinedButton(
              onPressed: () =>
                  abrirEvaluar(Map<String, dynamic>.from(reserva)),
              child: const Text('Corregir'),
            ),
        ],
      );
    }

    return OutlinedButton(
      onPressed: () => abrirDetalles(Map<String, dynamic>.from(reserva)),
      child: const Text('Detalles'),
    );
  }

  Widget filaTabla(BuildContext context, Map<String, dynamic> reserva) {
    final colores = Theme.of(context).colorScheme;
    final estado = (reserva['estado'] ?? '').toString();

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 3,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  (reserva['solicitante_nombre'] ?? '').toString(),
                  style: const TextStyle(fontWeight: FontWeight.w600),
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  (reserva['solicitante_tipo_persona'] ?? '').toString(),
                  style: TextStyle(
                    fontSize: 12,
                    color: colores.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            flex: 3,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '[${reserva['recurso_codigo_inventario']}] '
                  '${reserva['recurso_nombre']}',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  (reserva['recurso_ubicacion'] ?? '').toString(),
                  style: TextStyle(
                    fontSize: 12,
                    color: colores.onSurfaceVariant,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          Expanded(
            flex: 2,
            child: Text(formatearFechaIso((reserva['fecha'] ?? '').toString())),
          ),
          Expanded(
            flex: 2,
            child: Text('${reserva['hora_inicio']} - ${reserva['hora_fin']}'),
          ),
          Expanded(
            flex: 3,
            child: Text(
              (reserva['motivo'] ?? '').toString(),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Expanded(
            flex: 2,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                estadoConAvisoVencida(
                  context,
                  chipEstadoReserva(estado),
                  reserva,
                ),
                if (reserva['fecha_entrega'] != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      'Entrega: ${formatearFechaHoraIso(reserva['fecha_entrega']?.toString())}',
                      style: TextStyle(
                        fontSize: 12,
                        color: colores.onSurfaceVariant,
                      ),
                    ),
                  ),
                if (reserva['fecha_devolucion'] != null)
                  Text(
                    'Devolución: ${formatearFechaHoraIso(reserva['fecha_devolucion']?.toString())}',
                    style: TextStyle(
                      fontSize: 12,
                      color: colores.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
          SizedBox(
            width: 120,
            child: Align(
              alignment: Alignment.centerRight,
              child: botonAccion(reserva),
            ),
          ),
        ],
      ),
    );
  }

  Widget tabla(BuildContext context, List<dynamic> lista) {
    final colores = Theme.of(context).colorScheme;

    return Card.outlined(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: colores.outlineVariant),
      ),
      child: Column(
        children: [
          Container(
            color: colores.surfaceContainerHigh,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
            child: Row(
              children: [
                celdaEncabezado('Solicitante', 3),
                celdaEncabezado('Recurso y ubicación', 3),
                celdaEncabezado('Fecha', 2),
                celdaEncabezado('Horario', 2),
                celdaEncabezado('Motivo', 3),
                celdaEncabezado('Estado', 2),
                const SizedBox(
                  width: 120,
                  child: Text(
                    'Acción',
                    textAlign: TextAlign.right,
                    style: estiloEncabezado,
                  ),
                ),
              ],
            ),
          ),
          for (final reserva in lista) ...[
            Divider(height: 1, color: colores.outlineVariant),
            filaTabla(context, reserva),
          ],
        ],
      ),
    );
  }

  Widget tarjetaReserva(BuildContext context, Map<String, dynamic> reserva) {
    final colores = Theme.of(context).colorScheme;
    final estado = (reserva['estado'] ?? '').toString();

    return Card.outlined(
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: colores.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        (reserva['solicitante_nombre'] ?? '').toString(),
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 16,
                        ),
                      ),
                      Text(
                        (reserva['solicitante_tipo_persona'] ?? '').toString(),
                        style: TextStyle(
                          fontSize: 12,
                          color: colores.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                chipEstadoReserva(estado),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              '[${reserva['recurso_codigo_inventario']}] '
              '${reserva['recurso_nombre']}',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            Text(
              (reserva['recurso_ubicacion'] ?? '').toString(),
              style: TextStyle(fontSize: 13, color: colores.onSurfaceVariant),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Icon(
                  Icons.calendar_today_outlined,
                  size: 14,
                  color: colores.onSurfaceVariant,
                ),
                const SizedBox(width: 4),
                Text(formatearFechaIso((reserva['fecha'] ?? '').toString())),
                const SizedBox(width: 12),
                Icon(
                  Icons.access_time_outlined,
                  size: 14,
                  color: colores.onSurfaceVariant,
                ),
                const SizedBox(width: 4),
                Text('${reserva['hora_inicio']} - ${reserva['hora_fin']}'),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              (reserva['motivo'] ?? '').toString(),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 13, color: colores.onSurfaceVariant),
            ),
            if (reserva['vencida'] == true) ...[
              const SizedBox(height: 12),
              avisoSolicitudVencida(context),
            ],
            if (reserva['fecha_entrega'] != null) ...[
              const SizedBox(height: 8),
              Text(
                'Entrega: ${formatearFechaHoraIso(reserva['fecha_entrega']?.toString())}',
                style: TextStyle(
                  fontSize: 13,
                  color: colores.onSurfaceVariant,
                ),
              ),
            ],
            if (reserva['fecha_devolucion'] != null)
              Text(
                'Devolución: ${formatearFechaHoraIso(reserva['fecha_devolucion']?.toString())}',
                style: TextStyle(
                  fontSize: 13,
                  color: colores.onSurfaceVariant,
                ),
              ),
            const SizedBox(height: 12),
            Divider(height: 1, color: colores.outlineVariant),
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerRight,
              child: botonAccion(reserva),
            ),
          ],
        ),
      ),
    );
  }

  Widget cuerpoLista(BuildContext context, bool esTabla) {
    if (cargando) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 48),
        child: Center(child: CircularProgressIndicator()),
      );
    }

    final lista = reservasFiltradas;

    if (lista.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 48),
        child: Center(
          child: Text(
            reservas.isEmpty
                ? 'No hay solicitudes de reserva registradas'
                : 'No se encontraron solicitudes para los filtros aplicados',
          ),
        ),
      );
    }

    if (esTabla) return tabla(context, lista);

    return Column(
      children: [
        for (final reserva in lista) tarjetaReserva(context, reserva),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!SesionUsuario.activa) return const LoginPage();

    return LayoutBuilder(
      builder: (context, restricciones) {
        final ancho = restricciones.maxWidth;
        final amplio = ancho >= 600;
        final esTabla = ancho >= 1000;

        return SingleChildScrollView(
          padding: EdgeInsets.all(amplio ? 32 : 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              encabezado(context, amplio),
              SizedBox(height: amplio ? 24 : 16),
              barraBusqueda(context),
              const SizedBox(height: 16),
              filtros(context),
              const SizedBox(height: 20),
              cuerpoLista(context, esTabla),
            ],
          ),
        );
      },
    );
  }
}

class EvaluarReservaDialog extends StatefulWidget {
  final Map<String, dynamic> reserva;

  const EvaluarReservaDialog({
    super.key,
    required this.reserva,
  });

  @override
  State<EvaluarReservaDialog> createState() => _EvaluarReservaDialogState();
}

class _EvaluarReservaDialogState extends State<EvaluarReservaDialog> {
  final observacionController = TextEditingController();

  bool cargando = false;
  String? errorObservacion;

  static const TextStyle estiloSeccion = TextStyle(
    fontSize: 12,
    fontWeight: FontWeight.w600,
    letterSpacing: 0.3,
  );

  @override
  void dispose() {
    observacionController.dispose();
    super.dispose();
  }

  // Si la reserva que llega ya tiene una decision tomada (APROBADA o
  // RECHAZADA), este dialogo pasa a modo "corregir" en vez de "evaluar
  // por primera vez". El backend solo lo permite mientras la reserva
  // no haya llegado a su hora de inicio (ver "puede_corregir").
  bool get esCorreccion =>
      widget.reserva['estado'] == 'APROBADA' ||
      widget.reserva['estado'] == 'RECHAZADA';

  Future<void> resolver(String estado) async {
    final faltaObservacion = observacionController.text.trim().isEmpty;

    if (estado == 'RECHAZADA' && faltaObservacion) {
      setState(() {
        errorObservacion = 'Indica el motivo del rechazo.';
      });
      return;
    }

    if (esCorreccion && faltaObservacion) {
      setState(() {
        errorObservacion = 'Indica el motivo de la corrección.';
      });
      return;
    }

    setState(() {
      cargando = true;
      errorObservacion = null;
    });

    try {
      final respuesta = await ApiAutenticada.patch(
        '/reservas/${widget.reserva['id']}/estado',
        {
          'estado': estado,
          'observacion_administrativa':
              observacionController.text.trim().isEmpty
              ? null
              : observacionController.text.trim(),
        },
      );

      if (!mounted) return;

      if (!SesionUsuario.activa) return;

      final resultado = decodificar(respuesta.body);

      if (respuesta.statusCode == 200) {
        mostrarMensaje(
          context,
          esCorreccion
              ? (estado == 'APROBADA'
                    ? 'Corrección registrada: la solicitud ahora está aprobada'
                    : 'Corrección registrada: la solicitud ahora está rechazada')
              : (estado == 'APROBADA'
                    ? 'Solicitud aprobada correctamente'
                    : 'Solicitud rechazada correctamente'),
        );

        Navigator.pop(context, true);
      } else {
        setState(() {
          cargando = false;
        });

        final errores = erroresDe(resultado);

        if (errores.containsKey('observacion_administrativa')) {
          setState(() {
            errorObservacion = errores['observacion_administrativa'];
          });
        } else {
          mostrarMensaje(
            context,
            mensajeDe(resultado, 'No se pudo procesar la solicitud'),
          );
        }
      }
    } catch (e) {
      if (!mounted) return;

      setState(() {
        cargando = false;
      });

      mostrarMensaje(context, 'No se pudo conectar con el servidor');
    }
  }

  @override
  Widget build(BuildContext context) {
    final reserva = widget.reserva;
    final colores = Theme.of(context).colorScheme;
    final recursoDisponible = reserva['recurso_estado'] == 'DISPONIBLE';

    // canPop: false bloquea cualquier intento de cerrar el dialogo que no
    // sea a traves de los 3 botones (clic afuera, tecla Esc, boton
    // "atras" en movil): esos botones son los unicos que llaman a
    // Navigator.pop.
    return PopScope(
      canPop: false,
      child: AlertDialog(
      title: Text(
        esCorreccion ? 'Corregir decisión' : 'Evaluar solicitud de reserva',
      ),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (esCorreccion) ...[
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: colores.secondaryContainer.withValues(alpha: 0.5),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Esta solicitud ya fue '
                        '${reserva['estado'] == 'APROBADA' ? 'aprobada' : 'rechazada'}.',
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Podés corregir esa decisión porque todavía no '
                        'llegó la hora de inicio de la reserva. Al '
                        'confirmar, se va a registrar como una '
                        'corrección en el historial de cambios.',
                        style: TextStyle(
                          fontSize: 13,
                          color: colores.onSurfaceVariant,
                        ),
                      ),
                      if ((reserva['observacion_administrativa'] ?? '')
                          .toString()
                          .isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Text(
                          'Observación anterior: '
                          '"${reserva['observacion_administrativa']}"',
                          style: const TextStyle(fontStyle: FontStyle.italic),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 16),
              ],
              Text(
                'Revisión técnica y decisión administrativa para la '
                'asignación del recurso.',
                style: TextStyle(fontSize: 13, color: colores.onSurfaceVariant),
              ),
              const SizedBox(height: 16),
              const Text('DATOS DEL SOLICITANTE', style: estiloSeccion),
              const SizedBox(height: 4),
              Text(
                '${reserva['solicitante_nombre']} '
                '(${reserva['solicitante_tipo_persona']})',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              Text((reserva['solicitante_email'] ?? '').toString()),
              const SizedBox(height: 16),
              const Text('RECURSO SOLICITADO', style: estiloSeccion),
              const SizedBox(height: 4),
              Text(
                '[${reserva['recurso_codigo_inventario']}] '
                '${reserva['recurso_nombre']}',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              Text((reserva['recurso_ubicacion'] ?? '').toString()),
              const SizedBox(height: 4),
              Row(
                children: [
                  Icon(
                    recursoDisponible
                        ? Icons.check_circle
                        : Icons.warning_amber,
                    size: 16,
                    color: recursoDisponible ? Colors.green : colores.error,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      recursoDisponible
                          ? 'Disponibilidad técnica confirmada'
                          : 'El recurso ya no está disponible',
                      style: TextStyle(
                        fontSize: 13,
                        color: recursoDisponible
                            ? Colors.green[700]
                            : colores.error,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              const Text('PERÍODO DE USO PROGRAMADO', style: estiloSeccion),
              const SizedBox(height: 4),
              Text(
                '${formatearFechaIso((reserva['fecha'] ?? '').toString())} • '
                '${reserva['hora_inicio']} a ${reserva['hora_fin']}',
              ),
              const SizedBox(height: 16),
              const Text('MOTIVO DE LA SOLICITUD', style: estiloSeccion),
              const SizedBox(height: 4),
              Text(
                '"${reserva['motivo']}"',
                style: const TextStyle(fontStyle: FontStyle.italic),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: observacionController,
                maxLines: 3,
                maxLength: 500,
                enabled: !cargando,
                decoration: InputDecoration(
                  labelText: 'Observación administrativa / Motivo de decisión',
                  helperText: esCorreccion
                      ? 'Obligatoria: explicá el motivo de la corrección.'
                      : 'Obligatoria solo si rechazás la solicitud.',
                  border: const OutlineInputBorder(),
                  errorText: errorObservacion,
                ),
                onChanged: (_) {
                  if (errorObservacion != null) {
                    setState(() {
                      errorObservacion = null;
                    });
                  }
                },
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: cargando ? null : () => Navigator.pop(context, false),
          child: const Text('Cancelar / Cerrar'),
        ),
        // En una evaluacion normal se muestran los dos botones. En una
        // correccion, la solicitud ya tiene un estado, asi que solo
        // tiene sentido ofrecer el estado contrario (el backend
        // rechaza con error si se manda el mismo estado que ya tiene).
        if (!esCorreccion || reserva['estado'] != 'RECHAZADA')
          OutlinedButton(
            onPressed: cargando ? null : () => resolver('RECHAZADA'),
            style: OutlinedButton.styleFrom(foregroundColor: colores.error),
            child: Text(esCorreccion ? 'Corregir a rechazada' : 'Rechazar'),
          ),
        if (!esCorreccion || reserva['estado'] != 'APROBADA')
          FilledButton(
            onPressed: cargando ? null : () => resolver('APROBADA'),
            child: cargando
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(
                    esCorreccion ? 'Corregir a aprobada' : 'Aprobar solicitud',
                  ),
          ),
      ],
      ),
    );
  }
}

class DetalleReservaDialog extends StatelessWidget {
  final Map<String, dynamic> reserva;

  const DetalleReservaDialog({
    super.key,
    required this.reserva,
  });

  static const TextStyle estiloSeccion = TextStyle(
    fontSize: 12,
    fontWeight: FontWeight.w600,
    letterSpacing: 0.3,
  );

  @override
  Widget build(BuildContext context) {
    final colores = Theme.of(context).colorScheme;
    final estado = (reserva['estado'] ?? '').toString();
    final observacion = reserva['observacion_administrativa'] as String?;

    return AlertDialog(
      title: const Text('Detalle de la reserva'),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('DATOS DEL SOLICITANTE', style: estiloSeccion),
              const SizedBox(height: 4),
              Text(
                '${reserva['solicitante_nombre']} '
                '(${reserva['solicitante_tipo_persona']})',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              Text((reserva['solicitante_email'] ?? '').toString()),
              const SizedBox(height: 16),
              const Text('RECURSO SOLICITADO', style: estiloSeccion),
              const SizedBox(height: 4),
              Text(
                '[${reserva['recurso_codigo_inventario']}] '
                '${reserva['recurso_nombre']}',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              Text((reserva['recurso_ubicacion'] ?? '').toString()),
              const SizedBox(height: 16),
              const Text('PERÍODO DE USO PROGRAMADO', style: estiloSeccion),
              const SizedBox(height: 4),
              Text(
                '${formatearFechaIso((reserva['fecha'] ?? '').toString())} • '
                '${reserva['hora_inicio']} a ${reserva['hora_fin']}',
              ),
              const SizedBox(height: 16),
              const Text('MOTIVO DE LA SOLICITUD', style: estiloSeccion),
              const SizedBox(height: 4),
              Text(
                '"${reserva['motivo']}"',
                style: const TextStyle(fontStyle: FontStyle.italic),
              ),
              const SizedBox(height: 16),
              const Text('ESTADO', style: estiloSeccion),
              const SizedBox(height: 6),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: colores.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  estado,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.4,
                  ),
                ),
              ),
              if (reserva['vencida'] == true) ...[
                const SizedBox(height: 16),
                avisoSolicitudVencida(context),
              ],
              if (reserva['fecha_entrega'] != null ||
                  reserva['fecha_devolucion'] != null) ...[
                const SizedBox(height: 16),
                const Text('ENTREGA Y DEVOLUCIÓN', style: estiloSeccion),
                const SizedBox(height: 4),
                Text(
                  'Entregado: '
                  '${formatearFechaHoraIso(reserva['fecha_entrega']?.toString())}',
                ),
                Text(
                  'Devuelto: '
                  '${formatearFechaHoraIso(reserva['fecha_devolucion']?.toString())}',
                ),
              ],
              if (observacion != null && observacion.isNotEmpty) ...[
                const SizedBox(height: 16),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: colores.errorContainer.withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        estado == 'RECHAZADA'
                            ? 'Motivo de rechazo:'
                            : 'Observación administrativa:',
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 4),
                      Text(observacion),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cerrar'),
        ),
      ],
    );
  }
}

class MisReservasPage extends StatefulWidget {
  const MisReservasPage({super.key});

  @override
  State<MisReservasPage> createState() => _MisReservasPageState();
}

class _MisReservasPageState extends State<MisReservasPage> {
  static const TextStyle estiloEncabezado = TextStyle(
    fontSize: 13,
    fontWeight: FontWeight.w600,
    letterSpacing: 0.3,
  );

  static const Map<String, (Color, Color)> _coloresEstado = {
    'PENDIENTE': (Color(0xFFFFE9C7), Color(0xFF8A5A00)),
    'APROBADA': (Color(0xFFE2F4E5), Color(0xFF1B6B2F)),
    'RECHAZADA': (Color(0xFFFCE1E1), Color(0xFFA3231F)),
    'CANCELADA': (Color(0xFFE7E7E7), Color(0xFF555555)),
    'ENTREGADA': (Color(0xFFD7F1EF), Color(0xFF0B6B66)),
    'DEVUELTA': (Color(0xFFEADDF7), Color(0xFF5B2A86)),
  };

  final busquedaController = TextEditingController();

  List<dynamic> reservas = [];
  bool cargando = true;
  String busqueda = '';
  String filtroEstado = 'TODAS';

  @override
  void initState() {
    super.initState();
    cargarReservas();
  }

  @override
  void dispose() {
    busquedaController.dispose();
    super.dispose();
  }

  Future<void> cargarReservas() async {
    setState(() {
      cargando = true;
    });

    try {
      final respuesta = await ApiAutenticada.get('/reservas/mias');

      if (!mounted || !SesionUsuario.activa) return;

      if (respuesta.statusCode == 200) {
        setState(() {
          reservas = decodificar(respuesta.body) as List<dynamic>;
          cargando = false;
        });
      } else {
        setState(() {
          cargando = false;
        });

        mostrarMensaje(
          context,
          mensajeDe(
            decodificar(respuesta.body),
            'No se pudieron cargar tus reservas',
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;

      setState(() {
        cargando = false;
      });

      mostrarMensaje(context, 'No se pudo conectar con el servidor');
    }
  }

  int contar(String estado) {
    if (estado == 'TODAS') return reservas.length;

    return reservas.where((reserva) => reserva['estado'] == estado).length;
  }

  List<dynamic> get reservasFiltradas {
    final texto = busqueda.trim().toLowerCase();

    return reservas.where((reserva) {
      if (filtroEstado != 'TODAS' && reserva['estado'] != filtroEstado) {
        return false;
      }

      if (texto.isEmpty) return true;

      final campos = [
        reserva['recurso_nombre'],
        reserva['recurso_codigo_inventario'],
      ];

      return campos.any(
        (campo) => (campo ?? '').toString().toLowerCase().contains(texto),
      );
    }).toList();
  }

  Future<void> confirmarCancelar(Map<String, dynamic> reserva) async {
    final colores = Theme.of(context).colorScheme;
    final motivoController = TextEditingController();

    final confirmado = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Cancelar reserva'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '¿Querés cancelar la reserva de '
                '"${reserva['recurso_nombre']}" para el '
                '${formatearFechaIso((reserva['fecha'] ?? '').toString())} de '
                '${reserva['hora_inicio']} a ${reserva['hora_fin']}? '
                'Esta acción no se puede deshacer.',
              ),
              if (reserva['estado'] == 'APROBADA' &&
                  reserva['cancelar_hasta'] != null) ...[
                const SizedBox(height: 8),
                Text(
                  'Podés cancelarla hasta el ${reserva['cancelar_hasta']}.',
                  style: TextStyle(
                    fontSize: 13,
                    color: colores.onSurfaceVariant,
                  ),
                ),
              ],
              const SizedBox(height: 16),
              TextField(
                controller: motivoController,
                maxLength: 500,
                maxLines: 2,
                decoration: const InputDecoration(
                  labelText: 'Motivo de la cancelación (opcional)',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Volver'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(foregroundColor: colores.error),
            child: const Text('Cancelar reserva'),
          ),
        ],
      ),
    );

    if (confirmado != true || !mounted) {
      motivoController.dispose();
      return;
    }

    final motivo = motivoController.text.trim();
    motivoController.dispose();

    try {
      final respuesta = await ApiAutenticada.patch(
        '/reservas/${reserva['id']}/cancelar',
        {'motivo_cancelacion': motivo.isEmpty ? null : motivo},
      );

      if (!mounted || !SesionUsuario.activa) return;

      if (respuesta.statusCode == 200) {
        mostrarMensaje(
          context,
          mensajeDe(
            decodificar(respuesta.body),
            'Reserva cancelada correctamente',
          ),
        );
        cargarReservas();
      } else {
        mostrarMensaje(
          context,
          mensajeDe(
            decodificar(respuesta.body),
            'No se pudo cancelar la reserva',
          ),
        );

        // El plazo pudo vencer mientras tanto: se recarga para actualizar
        // los botones.
        cargarReservas();
      }
    } catch (e) {
      if (!mounted) return;

      mostrarMensaje(context, 'No se pudo conectar con el servidor');
    }
  }

  void abrirDetalles(Map<String, dynamic> reserva) {
    showDialog(
      context: context,
      builder: (context) => DetalleReservaDialog(reserva: reserva),
    );
  }

  Widget chipEstadoReserva(String estado) {
    final (fondo, texto) =
        _coloresEstado[estado] ?? (const Color(0xFFE7E7E7), const Color(0xFF555555));

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      decoration: BoxDecoration(
        color: fondo,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        estado,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.4,
          color: texto,
        ),
      ),
    );
  }

  Widget encabezado(BuildContext context, bool amplio) {
    final colores = Theme.of(context).colorScheme;

    final titulo = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Mis reservas',
          style: TextStyle(
            fontSize: amplio ? 34 : 26,
            fontWeight: FontWeight.w400,
          ),
        ),
        if (amplio) ...[
          const SizedBox(height: 8),
          Text(
            'Consulta el estado de tus solicitudes de reserva y cancelá '
            'las que todavía estén pendientes.',
            style: TextStyle(fontSize: 15, color: colores.onSurfaceVariant),
          ),
        ],
      ],
    );

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: titulo),
        const SizedBox(width: 12),
        botonActualizar(
          onPressed: cargando ? null : cargarReservas,
          amplio: amplio,
        ),
      ],
    );
  }

  Widget barraBusqueda(BuildContext context) {
    final colores = Theme.of(context).colorScheme;

    return Card.outlined(
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: BorderSide(color: colores.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: TextField(
          controller: busquedaController,
          onChanged: (valor) {
            setState(() {
              busqueda = valor;
            });
          },
          decoration: InputDecoration(
            hintText: 'Buscar por recurso o código...',
            prefixIcon: const Icon(Icons.search),
            suffixIcon: busqueda.isEmpty
                ? null
                : IconButton(
                    tooltip: 'Limpiar búsqueda',
                    icon: const Icon(Icons.close),
                    onPressed: () {
                      busquedaController.clear();

                      setState(() {
                        busqueda = '';
                      });
                    },
                  ),
            filled: true,
            fillColor: colores.surfaceContainerHighest,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(30),
              borderSide: BorderSide.none,
            ),
          ),
        ),
      ),
    );
  }

  Widget filtros(BuildContext context) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        ChoiceChip(
          label: Text('Todas ${contar('TODAS')}'),
          selected: filtroEstado == 'TODAS',
          onSelected: (_) => setState(() => filtroEstado = 'TODAS'),
        ),
        ChoiceChip(
          label: Text('Pendientes ${contar('PENDIENTE')}'),
          selected: filtroEstado == 'PENDIENTE',
          onSelected: (_) => setState(() => filtroEstado = 'PENDIENTE'),
        ),
        ChoiceChip(
          label: Text('Aprobadas ${contar('APROBADA')}'),
          selected: filtroEstado == 'APROBADA',
          onSelected: (_) => setState(() => filtroEstado = 'APROBADA'),
        ),
        ChoiceChip(
          label: Text('Rechazadas ${contar('RECHAZADA')}'),
          selected: filtroEstado == 'RECHAZADA',
          onSelected: (_) => setState(() => filtroEstado = 'RECHAZADA'),
        ),
        ChoiceChip(
          label: Text('Canceladas ${contar('CANCELADA')}'),
          selected: filtroEstado == 'CANCELADA',
          onSelected: (_) => setState(() => filtroEstado = 'CANCELADA'),
        ),
        ChoiceChip(
          label: Text('Entregadas ${contar('ENTREGADA')}'),
          selected: filtroEstado == 'ENTREGADA',
          onSelected: (_) => setState(() => filtroEstado = 'ENTREGADA'),
        ),
        ChoiceChip(
          label: Text('Devueltas ${contar('DEVUELTA')}'),
          selected: filtroEstado == 'DEVUELTA',
          onSelected: (_) => setState(() => filtroEstado = 'DEVUELTA'),
        ),
      ],
    );
  }

  Widget celdaEncabezado(String texto, int flex) {
    return Expanded(
      flex: flex,
      child: Text(texto, style: estiloEncabezado),
    );
  }

  Widget botonAccion(Map<String, dynamic> reserva) {
    final colores = Theme.of(context).colorScheme;
    final aprobada = reserva['estado'] == 'APROBADA';
    final limite = reserva['cancelar_hasta']?.toString();

    // Se puede cancelar una solicitud pendiente, o una reserva aprobada
    // mientras no haya vencido el plazo que calcula el servidor.
    if (reserva['puede_cancelar'] == true) {
      final botonCancelar = OutlinedButton.icon(
        onPressed: () => confirmarCancelar(Map<String, dynamic>.from(reserva)),
        icon: const Icon(Icons.cancel_outlined, size: 18),
        label: const Text('Cancelar'),
        style: OutlinedButton.styleFrom(foregroundColor: colores.error),
      );

      if (!aprobada || limite == null) return botonCancelar;

      return Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        mainAxisSize: MainAxisSize.min,
        children: [
          botonCancelar,
          const SizedBox(height: 2),
          Text(
            'Hasta el $limite',
            textAlign: TextAlign.end,
            style: TextStyle(fontSize: 11, color: colores.onSurfaceVariant),
          ),
        ],
      );
    }

    final botonDetalles = OutlinedButton(
      onPressed: () => abrirDetalles(Map<String, dynamic>.from(reserva)),
      child: const Text('Detalles'),
    );

    // Aprobada pero con el plazo de cancelacion vencido: se avisa.
    if (aprobada && limite != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        mainAxisSize: MainAxisSize.min,
        children: [
          botonDetalles,
          const SizedBox(height: 2),
          Text(
            'Plazo para cancelar vencido',
            textAlign: TextAlign.end,
            style: TextStyle(fontSize: 11, color: colores.onSurfaceVariant),
          ),
        ],
      );
    }

    return botonDetalles;
  }

  Widget filaTabla(BuildContext context, Map<String, dynamic> reserva) {
    final colores = Theme.of(context).colorScheme;
    final estado = (reserva['estado'] ?? '').toString();

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 3,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '[${reserva['recurso_codigo_inventario']}] '
                  '${reserva['recurso_nombre']}',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  (reserva['recurso_ubicacion'] ?? '').toString(),
                  style: TextStyle(
                    fontSize: 12,
                    color: colores.onSurfaceVariant,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          Expanded(
            flex: 2,
            child: Text(formatearFechaIso((reserva['fecha'] ?? '').toString())),
          ),
          Expanded(
            flex: 2,
            child: Text('${reserva['hora_inicio']} - ${reserva['hora_fin']}'),
          ),
          Expanded(
            flex: 3,
            child: Text(
              (reserva['motivo'] ?? '').toString(),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Expanded(
            flex: 2,
            child: Align(
              alignment: Alignment.centerLeft,
              child: estadoConAvisoVencida(
                context,
                chipEstadoReserva(estado),
                reserva,
              ),
            ),
          ),
          SizedBox(
            width: 120,
            child: Align(
              alignment: Alignment.centerRight,
              child: botonAccion(reserva),
            ),
          ),
        ],
      ),
    );
  }

  Widget tabla(BuildContext context, List<dynamic> lista) {
    final colores = Theme.of(context).colorScheme;

    return Card.outlined(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: colores.outlineVariant),
      ),
      child: Column(
        children: [
          Container(
            color: colores.surfaceContainerHigh,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
            child: Row(
              children: [
                celdaEncabezado('Recurso y ubicación', 3),
                celdaEncabezado('Fecha', 2),
                celdaEncabezado('Horario', 2),
                celdaEncabezado('Motivo', 3),
                celdaEncabezado('Estado', 2),
                const SizedBox(
                  width: 120,
                  child: Text(
                    'Acción',
                    textAlign: TextAlign.right,
                    style: estiloEncabezado,
                  ),
                ),
              ],
            ),
          ),
          for (final reserva in lista) ...[
            Divider(height: 1, color: colores.outlineVariant),
            filaTabla(context, reserva),
          ],
        ],
      ),
    );
  }

  Widget tarjetaReserva(BuildContext context, Map<String, dynamic> reserva) {
    final colores = Theme.of(context).colorScheme;
    final estado = (reserva['estado'] ?? '').toString();

    return Card.outlined(
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: colores.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '[${reserva['recurso_codigo_inventario']}] '
                        '${reserva['recurso_nombre']}',
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 16,
                        ),
                      ),
                      Text(
                        (reserva['recurso_ubicacion'] ?? '').toString(),
                        style: TextStyle(
                          fontSize: 13,
                          color: colores.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                chipEstadoReserva(estado),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Icon(
                  Icons.calendar_today_outlined,
                  size: 14,
                  color: colores.onSurfaceVariant,
                ),
                const SizedBox(width: 4),
                Text(formatearFechaIso((reserva['fecha'] ?? '').toString())),
                const SizedBox(width: 12),
                Icon(
                  Icons.access_time_outlined,
                  size: 14,
                  color: colores.onSurfaceVariant,
                ),
                const SizedBox(width: 4),
                Text('${reserva['hora_inicio']} - ${reserva['hora_fin']}'),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              (reserva['motivo'] ?? '').toString(),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 13, color: colores.onSurfaceVariant),
            ),
            if (reserva['vencida'] == true) ...[
              const SizedBox(height: 12),
              avisoSolicitudVencida(context),
            ],
            const SizedBox(height: 12),
            Divider(height: 1, color: colores.outlineVariant),
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerRight,
              child: botonAccion(reserva),
            ),
          ],
        ),
      ),
    );
  }

  Widget cuerpoLista(BuildContext context, bool esTabla) {
    if (cargando) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 48),
        child: Center(child: CircularProgressIndicator()),
      );
    }

    final lista = reservasFiltradas;

    if (lista.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 48),
        child: Center(
          child: Text(
            reservas.isEmpty
                ? 'Todavía no tenés solicitudes de reserva'
                : 'No se encontraron solicitudes para los filtros aplicados',
          ),
        ),
      );
    }

    if (esTabla) return tabla(context, lista);

    return Column(
      children: [
        for (final reserva in lista) tarjetaReserva(context, reserva),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!SesionUsuario.activa) return const LoginPage();

    return LayoutBuilder(
      builder: (context, restricciones) {
        final ancho = restricciones.maxWidth;
        final amplio = ancho >= 600;
        final esTabla = ancho >= 1000;

        return SingleChildScrollView(
          padding: EdgeInsets.all(amplio ? 32 : 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              encabezado(context, amplio),
              SizedBox(height: amplio ? 24 : 16),
              barraBusqueda(context),
              const SizedBox(height: 16),
              filtros(context),
              const SizedBox(height: 20),
              cuerpoLista(context, esTabla),
            ],
          ),
        );
      },
    );
  }
}

class ReporteReservasPage extends StatefulWidget {
  const ReporteReservasPage({super.key});

  @override
  State<ReporteReservasPage> createState() => _ReporteReservasPageState();
}

class _ReporteReservasPageState extends State<ReporteReservasPage> {
  static const TextStyle estiloEncabezado = TextStyle(
    fontSize: 13,
    fontWeight: FontWeight.w600,
    letterSpacing: 0.3,
  );

  static const Map<String, (Color, Color)> _coloresEstado = {
    'PENDIENTE': (Color(0xFFFFE9C7), Color(0xFF8A5A00)),
    'APROBADA': (Color(0xFFE2F4E5), Color(0xFF1B6B2F)),
    'RECHAZADA': (Color(0xFFFCE1E1), Color(0xFFA3231F)),
    'CANCELADA': (Color(0xFFE7E7E7), Color(0xFF555555)),
    'ENTREGADA': (Color(0xFFD7F1EF), Color(0xFF0B6B66)),
    'DEVUELTA': (Color(0xFFEADDF7), Color(0xFF5B2A86)),
  };

  final recursoController = TextEditingController();


  List<dynamic> reservas = [];
  bool cargando = true;

  // Valores que el usuario esta eligiendo en el formulario de filtros,
  // todavia no aplicados al listado.
  DateTime? fechaDesde;
  DateTime? fechaHasta;
  String recursoBuscado = '';
  String estadoSeleccionado = 'TODOS';

  // Valores realmente aplicados al listado. Solo cambian cuando se
  // presiona "Filtrar reporte" (o "Limpiar campos").
  DateTime? fechaDesdeAplicada;
  DateTime? fechaHastaAplicada;
  String recursoAplicado = '';
  String estadoAplicado = 'TODOS';

  // Mensaje de error de los filtros de fecha (ambas son obligatorias).
  String? errorFechas;

  // El reporte solo se genera cuando se aplico un rango completo.
  bool get rangoAplicado =>
      fechaDesdeAplicada != null && fechaHastaAplicada != null;

  @override
  void initState() {
    super.initState();
    cargarReservas();
  }

  @override
  void dispose() {
    recursoController.dispose();
    super.dispose();
  }

  Future<void> cargarReservas() async {
    setState(() {
      cargando = true;
    });

    try {
      final respuesta = await ApiAutenticada.get('/reservas');

      if (!mounted || !SesionUsuario.activa) return;

      if (respuesta.statusCode == 200) {
        setState(() {
          reservas = decodificar(respuesta.body) as List<dynamic>;
          cargando = false;
        });
      } else {
        setState(() {
          cargando = false;
        });

        mostrarMensaje(
          context,
          mensajeDe(
            decodificar(respuesta.body),
            'No se pudieron cargar las reservas',
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;

      setState(() {
        cargando = false;
      });

      mostrarMensaje(context, 'No se pudo conectar con el servidor');
    }
  }

  String _dosDigitos(int valor) => valor.toString().padLeft(2, '0');

  String formatearFechaApi(DateTime valor) {
    return '${valor.year.toString().padLeft(4, '0')}-'
        '${_dosDigitos(valor.month)}-${_dosDigitos(valor.day)}';
  }

  String formatearFechaVisible(DateTime valor) {
    return '${_dosDigitos(valor.day)}/${_dosDigitos(valor.month)}/${valor.year}';
  }

  Future<void> seleccionarFechaDesde() async {
    final hoy = DateTime.now();

    final seleccionada = await showDatePicker(
      context: context,
      initialDate: fechaDesde ?? DateTime(hoy.year, hoy.month, hoy.day),
      firstDate: DateTime(2020),
      lastDate: DateTime(hoy.year + 1, hoy.month, hoy.day),
    );

    if (seleccionada == null) return;

    setState(() {
      fechaDesde = seleccionada;
      errorFechas = null;
    });
  }

  Future<void> seleccionarFechaHasta() async {
    final hoy = DateTime.now();

    final seleccionada = await showDatePicker(
      context: context,
      initialDate: fechaHasta ?? DateTime(hoy.year, hoy.month, hoy.day),
      firstDate: DateTime(2020),
      lastDate: DateTime(hoy.year + 1, hoy.month, hoy.day),
    );

    if (seleccionada == null) return;

    setState(() {
      fechaHasta = seleccionada;
      errorFechas = null;
    });
  }

  void aplicarFiltros() {
    FocusScope.of(context).unfocus();

    if (fechaDesde == null || fechaHasta == null) {
      setState(() {
        errorFechas =
            'Debés seleccionar la fecha desde y la fecha hasta para '
            'generar el reporte.';
      });
      return;
    }

    if (fechaHasta!.isBefore(fechaDesde!)) {
      setState(() {
        errorFechas =
            'La fecha hasta no puede ser anterior a la fecha desde.';
      });
      return;
    }

    setState(() {
      errorFechas = null;
      fechaDesdeAplicada = fechaDesde;
      fechaHastaAplicada = fechaHasta;
      recursoAplicado = recursoBuscado;
      estadoAplicado = estadoSeleccionado;
    });
  }

  void limpiarFiltros() {
    recursoController.clear();

    setState(() {
      errorFechas = null;
      fechaDesde = null;
      fechaHasta = null;
      recursoBuscado = '';
      estadoSeleccionado = 'TODOS';

      fechaDesdeAplicada = null;
      fechaHastaAplicada = null;
      recursoAplicado = '';
      estadoAplicado = 'TODOS';
    });
  }

  List<dynamic> get reservasFiltradas {
    // Sin rango de fechas aplicado no se muestra ni se exporta nada.
    if (!rangoAplicado) return [];

    final texto = recursoAplicado.trim().toLowerCase();

    final lista = reservas.where((reserva) {
      if (estadoAplicado != 'TODOS' &&
          reserva['estado'] != estadoAplicado) {
        return false;
      }

      final fechaReserva = (reserva['fecha'] ?? '').toString();

      if (fechaDesdeAplicada != null &&
          fechaReserva.compareTo(formatearFechaApi(fechaDesdeAplicada!)) < 0) {
        return false;
      }

      if (fechaHastaAplicada != null &&
          fechaReserva.compareTo(formatearFechaApi(fechaHastaAplicada!)) > 0) {
        return false;
      }

      if (texto.isNotEmpty) {
        final nombreRecurso =
            (reserva['recurso_nombre'] ?? '').toString().toLowerCase();

        if (!nombreRecurso.contains(texto)) return false;
      }

      return true;
    }).toList();

    lista.sort((a, b) => (a['id'] as int).compareTo(b['id'] as int));

    return lista;
  }

  String _escaparCsv(String valor) {
    if (valor.contains(',') || valor.contains('"') || valor.contains('\n')) {
      return '"${valor.replaceAll('"', '""')}"';
    }

    return valor;
  }

  // Arma los datos del reporte con los filtros aplicados. Devuelve null (y
  // avisa) si no hay nada para exportar.
  DatosReporte? _prepararReporte() {
    if (!rangoAplicado) {
      mostrarMensaje(
        context,
        'Para exportar, seleccioná la fecha desde y la fecha hasta y '
        'presioná "Filtrar reporte".',
      );
      return null;
    }

    final lista = reservasFiltradas;

    if (lista.isEmpty) {
      mostrarMensaje(
        context,
        'No hay registros para exportar con los filtros aplicados',
      );
      return null;
    }

    return DatosReporte(
      reservas: [
        for (final reserva in lista)
          Map<String, dynamic>.from(reserva as Map),
      ],
      filtros: [
        (
          'Fecha desde',
          fechaDesdeAplicada == null
              ? 'Sin definir'
              : formatearFechaVisible(fechaDesdeAplicada!),
        ),
        (
          'Fecha hasta',
          fechaHastaAplicada == null
              ? 'Sin definir'
              : formatearFechaVisible(fechaHastaAplicada!),
        ),
        (
          'Recurso',
          recursoAplicado.trim().isEmpty ? 'Todos' : recursoAplicado.trim(),
        ),
        (
          'Estado',
          estadoAplicado == 'TODOS'
              ? 'Todos'
              : etiquetaEstadoReserva(estadoAplicado),
        ),
      ],
      generadoPor: SesionUsuario.usuario ?? '',
      generado: DateTime.now(),
    );
  }

  Future<void> exportarExcel() async {
    final datos = _prepararReporte();

    if (datos == null) return;

    try {
      await guardarReporteExcel(datos);

      if (!mounted) return;
      mostrarMensaje(context, 'Reporte exportado a Excel correctamente');
    } catch (e) {
      if (!mounted) return;
      mostrarMensaje(context, 'No se pudo exportar a Excel: $e');
    }
  }

  Future<void> exportarPdf() async {
    final datos = _prepararReporte();

    if (datos == null) return;

    // El PDF se guarda directamente, sin preguntar nada (como el "guardar
    // como PDF" de Word): hoja A4 vertical, que es el formato estandar.
    try {
      await guardarReportePdf(datos, vertical: true, tamano: 'A4');

      if (!mounted) return;
      mostrarMensaje(context, 'Reporte exportado a PDF correctamente');
    } catch (e) {
      if (!mounted) return;
      mostrarMensaje(context, 'No se pudo exportar a PDF: $e');
    }
  }

  Future<void> imprimir() async {
    final datos = _prepararReporte();

    if (datos == null) return;

    // Se abre directamente el cuadro de impresion del sistema, sin pasar por
    // ningun cuadro propio. El documento sale en A4 vertical.
    try {
      await imprimirReporte(datos, vertical: true, tamano: 'A4');
    } catch (e) {
      if (!mounted) return;
      mostrarMensaje(context, 'No se pudo imprimir el reporte: $e');
    }
  }

  Future<void>  exportarCsv() async {
    if (!rangoAplicado) {
      mostrarMensaje(
        context,
        'Para exportar, seleccioná la fecha desde y la fecha hasta y '
        'presioná "Filtrar reporte".',
      );
      return;
    }

    final lista = reservasFiltradas;

    if (lista.isEmpty) {
      mostrarMensaje(
        context,
        'No hay registros para exportar con los filtros aplicados',
      );
      return;
    }

    final filas = <List<String>>[
      [
        'Codigo',
        'Recurso',
        'Ubicacion',
        'Solicitante',
        'Email',
        'Fecha',
        'Hora inicio',
        'Hora fin',
        'Estado',
        'Fecha y hora de entrega',
        'Fecha y hora de devolucion',
        'Proposito',
      ],
      for (final reserva in lista)
        [
          '${reserva['id']}',
          (reserva['recurso_nombre'] ?? '').toString(),
          (reserva['recurso_ubicacion'] ?? '').toString(),
          (reserva['solicitante_nombre'] ?? '').toString(),
          (reserva['solicitante_email'] ?? '').toString(),
          formatearFechaIso((reserva['fecha'] ?? '').toString()),
          (reserva['hora_inicio'] ?? '').toString(),
          (reserva['hora_fin'] ?? '').toString(),
          (reserva['estado'] ?? '').toString(),
          reserva['fecha_entrega'] == null
              ? ''
              : formatearFechaHoraIso(reserva['fecha_entrega']?.toString()),
          reserva['fecha_devolucion'] == null
              ? ''
              : formatearFechaHoraIso(reserva['fecha_devolucion']?.toString()),
          (reserva['motivo'] ?? '').toString(),
        ],
    ];

    final contenido =
        filas.map((fila) => fila.map(_escaparCsv).join(',')).join('\r\n');

    // El BOM al inicio hace que Excel reconozca los acentos correctamente.
    try {
  await guardarCsv(
    contenido,
    'reporte_reservas_${DateTime.now().millisecondsSinceEpoch}',
  );

  if (!mounted) return;
  mostrarMensaje(context, 'Reporte exportado correctamente');
} catch (e) {
  if (!mounted) return;
  mostrarMensaje(context, 'No se pudo exportar el reporte: $e');
}
  }

  Widget chipEstadoReserva(String estado) {
    final (fondo, texto) = _coloresEstado[estado] ??
        (const Color(0xFFE7E7E7), const Color(0xFF555555));

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      decoration: BoxDecoration(
        color: fondo,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        estado,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.4,
          color: texto,
        ),
      ),
    );
  }

  Widget encabezado(BuildContext context, bool amplio) {
    final colores = Theme.of(context).colorScheme;

    final titulo = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Reporte de reservas',
          style: TextStyle(
            fontSize: amplio ? 34 : 26,
            fontWeight: FontWeight.w400,
          ),
        ),
        if (amplio) ...[
          const SizedBox(height: 8),
          Text(
            'Consulta y exportación de reportes detallados del sistema.',
            style: TextStyle(fontSize: 15, color: colores.onSurfaceVariant),
          ),
        ],
      ],
    );

    final botonesAccion = Wrap(
      spacing: 8,
      runSpacing: 8,
      alignment: amplio ? WrapAlignment.end : WrapAlignment.start,
      children: [
        OutlinedButton.icon(
          onPressed: cargando ? null : cargarReservas,
          icon: const Icon(Icons.refresh),
          label: const Text('Actualizar'),
        ),
        FilledButton.icon(
          onPressed: exportarExcel,
          icon: const Icon(Icons.table_chart_outlined),
          label: const Text('Excel'),
        ),
        FilledButton.icon(
          onPressed: exportarPdf,
          icon: const Icon(Icons.picture_as_pdf_outlined),
          label: const Text('PDF'),
        ),
        OutlinedButton.icon(
          onPressed: imprimir,
          icon: const Icon(Icons.print_outlined),
          label: const Text('Imprimir'),
        ),
        OutlinedButton.icon(
          onPressed: exportarCsv,
          icon: const Icon(Icons.download),
          label: const Text('CSV'),
        ),
      ],
    );

    final botonExportar = Column(
      crossAxisAlignment:
          amplio ? CrossAxisAlignment.end : CrossAxisAlignment.start,
      children: [
        botonesAccion,
      ],
    );

    if (amplio) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: titulo),
          const SizedBox(width: 16),
          Flexible(child: botonExportar),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        titulo,
        const SizedBox(height: 16),
        botonExportar,
      ],
    );
  }

  Widget tarjetaFiltros(BuildContext context, bool amplio) {
    final colores = Theme.of(context).colorScheme;

    final campoFechaDesde = InkWell(
      onTap: seleccionarFechaDesde,
      child: InputDecorator(
        decoration: const InputDecoration(
          labelText: 'Fecha desde *',
          border: OutlineInputBorder(),
          suffixIcon: Icon(Icons.calendar_today_outlined),
        ),
        child: Text(
          fechaDesde == null ? 'Seleccionar' : formatearFechaVisible(fechaDesde!),
        ),
      ),
    );

    final campoFechaHasta = InkWell(
      onTap: seleccionarFechaHasta,
      child: InputDecorator(
        decoration: const InputDecoration(
          labelText: 'Fecha hasta *',
          border: OutlineInputBorder(),
          suffixIcon: Icon(Icons.calendar_today_outlined),
        ),
        child: Text(
          fechaHasta == null ? 'Seleccionar' : formatearFechaVisible(fechaHasta!),
        ),
      ),
    );

    final campoRecurso = TextField(
      controller: recursoController,
      onChanged: (valor) {
        setState(() {
          recursoBuscado = valor;
        });
      },
      decoration: const InputDecoration(
        labelText: 'Nombre del recurso',
        hintText: 'Ej. Lab 1, Proyector...',
        prefixIcon: Icon(Icons.search),
        border: OutlineInputBorder(),
      ),
    );

    final campoEstado = DropdownButtonFormField<String>(
      initialValue: estadoSeleccionado,
      decoration: const InputDecoration(
        labelText: 'Estado',
        border: OutlineInputBorder(),
      ),
      items: const [
        DropdownMenuItem(value: 'TODOS', child: Text('Todos los estados')),
        DropdownMenuItem(value: 'PENDIENTE', child: Text('Pendiente')),
        DropdownMenuItem(value: 'APROBADA', child: Text('Aprobada')),
        DropdownMenuItem(value: 'RECHAZADA', child: Text('Rechazada')),
        DropdownMenuItem(value: 'CANCELADA', child: Text('Cancelada')),
        DropdownMenuItem(value: 'ENTREGADA', child: Text('Entregada')),
        DropdownMenuItem(value: 'DEVUELTA', child: Text('Devuelta')),
      ],
      onChanged: (valor) {
        if (valor == null) return;

        setState(() {
          estadoSeleccionado = valor;
        });
      },
    );

    final campos = amplio
        ? Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: campoFechaDesde),
              const SizedBox(width: 12),
              Expanded(child: campoFechaHasta),
              const SizedBox(width: 12),
              Expanded(flex: 2, child: campoRecurso),
              const SizedBox(width: 12),
              Expanded(child: campoEstado),
            ],
          )
        : Column(
            children: [
              campoFechaDesde,
              const SizedBox(height: 12),
              campoFechaHasta,
              const SizedBox(height: 12),
              campoRecurso,
              const SizedBox(height: 12),
              campoEstado,
            ],
          );

    return Card.outlined(
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: colores.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.tune, size: 18, color: colores.onSurfaceVariant),
                const SizedBox(width: 8),
                Text(
                  'FILTROS DE BÚSQUEDA',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.6,
                    color: colores.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            campos,
            if (errorFechas != null) ...[
              const SizedBox(height: 12),
              Text(
                errorFechas!,
                style: TextStyle(color: colores.error, fontSize: 13),
              ),
            ],
            const SizedBox(height: 16),
            Wrap(
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 8,
              children: [
                TextButton(
                  onPressed: limpiarFiltros,
                  child: const Text('Limpiar campos'),
                ),
                FilledButton.icon(
                  onPressed: aplicarFiltros,
                  icon: const Icon(Icons.filter_alt_outlined),
                  label: const Text('Filtrar reporte'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget encabezadoListado(List<dynamic> lista) {
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 12,
      runSpacing: 4,
      children: [
        const Text(
          'Listado detallado',
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
        ),
        Text('Total de registros encontrados: ${lista.length}'),
      ],
    );
  }

  Widget celdaEncabezado(String texto, int flex) {
    return Expanded(
      flex: flex,
      child: Text(texto, style: estiloEncabezado),
    );
  }

  Widget filaTabla(BuildContext context, Map<String, dynamic> reserva) {
    final colores = Theme.of(context).colorScheme;
    final estado = (reserva['estado'] ?? '').toString();

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 60,
            child: Text(
              '#${reserva['id']}',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          Expanded(
            flex: 3,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  (reserva['recurso_nombre'] ?? '').toString(),
                  style: const TextStyle(fontWeight: FontWeight.w600),
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  (reserva['recurso_ubicacion'] ?? '').toString(),
                  style: TextStyle(
                    fontSize: 12,
                    color: colores.onSurfaceVariant,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          Expanded(
            flex: 3,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  (reserva['solicitante_nombre'] ?? '').toString(),
                  style: const TextStyle(fontWeight: FontWeight.w600),
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  (reserva['solicitante_email'] ?? '').toString(),
                  style: TextStyle(
                    fontSize: 12,
                    color: colores.onSurfaceVariant,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          Expanded(
            flex: 2,
            child: Text(formatearFechaIso((reserva['fecha'] ?? '').toString())),
          ),
          Expanded(
            flex: 2,
            child: Text('${reserva['hora_inicio']} - ${reserva['hora_fin']}'),
          ),
          Expanded(
            flex: 2,
            child: Align(
              alignment: Alignment.centerLeft,
              child: chipEstadoReserva(estado),
            ),
          ),
          Expanded(
            flex: 3,
            child: Text(
              (reserva['motivo'] ?? '').toString(),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }

  Widget tabla(BuildContext context, List<dynamic> lista) {
    final colores = Theme.of(context).colorScheme;

    return Card.outlined(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: colores.outlineVariant),
      ),
      child: Column(
        children: [
          Container(
            color: colores.surfaceContainerHigh,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
            child: Row(
              children: [
                const SizedBox(
                  width: 60,
                  child: Text('Código', style: estiloEncabezado),
                ),
                celdaEncabezado('Recurso y ubicación', 3),
                celdaEncabezado('Solicitante', 3),
                celdaEncabezado('Fecha', 2),
                celdaEncabezado('Horario', 2),
                celdaEncabezado('Estado', 2),
                celdaEncabezado('Propósito', 3),
              ],
            ),
          ),
          for (final reserva in lista) ...[
            Divider(height: 1, color: colores.outlineVariant),
            filaTabla(context, reserva),
          ],
        ],
      ),
    );
  }

  Widget tarjetaReserva(BuildContext context, Map<String, dynamic> reserva) {
    final colores = Theme.of(context).colorScheme;
    final estado = (reserva['estado'] ?? '').toString();

    return Card.outlined(
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: colores.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(
                    '#${reserva['id']}',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: colores.onSurfaceVariant,
                    ),
                  ),
                ),
                chipEstadoReserva(estado),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              (reserva['recurso_nombre'] ?? '').toString(),
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
            ),
            Text(
              (reserva['recurso_ubicacion'] ?? '').toString(),
              style: TextStyle(fontSize: 13, color: colores.onSurfaceVariant),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Icon(
                  Icons.person_outline,
                  size: 14,
                  color: colores.onSurfaceVariant,
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    '${reserva['solicitante_nombre']} · ${reserva['solicitante_email']}',
                    style: TextStyle(fontSize: 13, color: colores.onSurfaceVariant),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Icon(
                  Icons.calendar_today_outlined,
                  size: 14,
                  color: colores.onSurfaceVariant,
                ),
                const SizedBox(width: 4),
                Text(formatearFechaIso((reserva['fecha'] ?? '').toString())),
                const SizedBox(width: 12),
                Icon(
                  Icons.access_time_outlined,
                  size: 14,
                  color: colores.onSurfaceVariant,
                ),
                const SizedBox(width: 4),
                Text('${reserva['hora_inicio']} - ${reserva['hora_fin']}'),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              (reserva['motivo'] ?? '').toString(),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 13, color: colores.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }

  Widget cuerpoLista(BuildContext context, bool esTabla, List<dynamic> lista) {
    if (cargando) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 48),
        child: Center(child: CircularProgressIndicator()),
      );
    }

    if (lista.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 48),
        child: Center(
          child: Text(
            !rangoAplicado
                ? 'Seleccioná la fecha desde y la fecha hasta y presioná '
                    '"Filtrar reporte" para generar el reporte.'
                : reservas.isEmpty
                    ? 'No hay reservas registradas'
                    : 'No se encontraron registros para los filtros '
                        'aplicados',
          ),
        ),
      );
    }

    if (esTabla) return tabla(context, lista);

    return Column(
      children: [
        for (final reserva in lista) tarjetaReserva(context, reserva),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!SesionUsuario.activa) return const LoginPage();

    return LayoutBuilder(
      builder: (context, restricciones) {
        final ancho = restricciones.maxWidth;
        final amplio = ancho >= 600;
        final esTabla = ancho >= 1000;
        final lista = cargando ? <dynamic>[] : reservasFiltradas;

        return SingleChildScrollView(
          padding: EdgeInsets.all(amplio ? 32 : 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              encabezado(context, amplio),
              SizedBox(height: amplio ? 24 : 16),
              tarjetaFiltros(context, amplio),
              const SizedBox(height: 24),
              encabezadoListado(lista),
              const SizedBox(height: 12),
              cuerpoLista(context, esTabla, lista),
            ],
          ),
        );
      },
    );
  }
}


class HistorialCambiosPage extends StatefulWidget {
  const HistorialCambiosPage({super.key});

  @override
  State<HistorialCambiosPage> createState() => 
  _HistorialCambiosPageState();
}

class _HistorialCambiosPageState extends State<HistorialCambiosPage> {
  static const TextStyle estiloEncabezado = TextStyle(
    fontSize: 13,
    fontWeight: FontWeight.w600,
    letterSpacing: 0.3,
  );

  static const Map<String, (Color, Color)> _coloresAccion = {
    'CREACION': (Color(0xFFE3E7FD), Color(0xFF32408F)),
    'APROBACION': (Color(0xFFE2F4E5), Color(0xFF1B6B2F)),
    'RECHAZO': (Color(0xFFFCE1E1), Color(0xFFA3231F)),
    'CANCELACION': (Color(0xFFE7E7E7), Color(0xFF555555)),
    'CORRECCION': (Color(0xFFFFE9C7), Color(0xFF8A5A00)),
    'VENCIMIENTO': (Color(0xFFE7E7E7), Color(0xFF555555)),
    'ENTREGA': (Color(0xFFD7F1EF), Color(0xFF0B6B66)),
    'DEVOLUCION': (Color(0xFFEADDF7), Color(0xFF5B2A86)),
  };

  static const Map<String, String> _etiquetaAccion = {
    'CREACION': 'Creación',
    'APROBACION': 'Aprobación',
    'RECHAZO': 'Rechazo',
    'CANCELACION': 'Cancelación',
    'CORRECCION': 'Corrección',
    'VENCIMIENTO': 'Vencimiento',
    'ENTREGA': 'Entrega',
    'DEVOLUCION': 'Devolución',
  };

  static const Map<String, (Color, Color)> _coloresEstado = {
    'PENDIENTE': (Color(0xFFFFE9C7), Color(0xFF8A5A00)),
    'APROBADA': (Color(0xFFE2F4E5), Color(0xFF1B6B2F)),
    'RECHAZADA': (Color(0xFFFCE1E1), Color(0xFFA3231F)),
    'CANCELADA': (Color(0xFFE7E7E7), Color(0xFF555555)),
    'ENTREGADA': (Color(0xFFD7F1EF), Color(0xFF0B6B66)),
    'DEVUELTA': (Color(0xFFEADDF7), Color(0xFF5B2A86)),
  };

  final busquedaController = TextEditingController();

  List<dynamic> historial = [];
  bool cargando = true;
  String busqueda = '';
  String accionSeleccionada = 'TODAS';
  DateTime? fechaDesde;
  DateTime? fechaHasta;

  @override
  void initState() {
    super.initState();
    cargarHistorial();
  }

  @override
  void dispose() {
    busquedaController.dispose();
    super.dispose();
  }

  Future<void> cargarHistorial() async {
    setState(() {
      cargando = true;
    });

    try {
      final respuesta = await ApiAutenticada.get('/historial');

      if (!mounted || !SesionUsuario.activa) return;

      if (respuesta.statusCode == 200) {
        setState(() {
          historial = decodificar(respuesta.body) as List<dynamic>;
          cargando = false;
        });
      } else {
        setState(() {
          cargando = false;
        });

        mostrarMensaje(
          context,
          mensajeDe(
            decodificar(respuesta.body),
            'No se pudo cargar el historial',
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;

      setState(() {
        cargando = false;
      });

      mostrarMensaje(context, 'No se pudo conectar con el servidor');
    }
  }

  String _dosDigitos(int valor) => valor.toString().padLeft(2, '0');

  String formatearFechaVisible(DateTime valor) {
    return '${_dosDigitos(valor.day)}/${_dosDigitos(valor.month)}/${valor.year}';
  }

  String formatearFechaHora(String iso) {
    final fecha = DateTime.tryParse(iso);
    if (fecha == null) return iso;

    final local = fecha.toLocal();
    return '${formatearFechaVisible(local)} '
        '${_dosDigitos(local.hour)}:${_dosDigitos(local.minute)}';
  }

  Future<void> seleccionarFechaDesde() async {
    final hoy = DateTime.now();

    final seleccionada = await showDatePicker(
      context: context,
      initialDate: fechaDesde ?? DateTime(hoy.year, hoy.month, hoy.day),
      firstDate: DateTime(2020),
      lastDate: DateTime(hoy.year + 1, hoy.month, hoy.day),
    );

    if (seleccionada == null) return;

    setState(() {
      fechaDesde = seleccionada;
    });
  }

  Future<void> seleccionarFechaHasta() async {
    final hoy = DateTime.now();

    final seleccionada = await showDatePicker(
      context: context,
      initialDate: fechaHasta ?? DateTime(hoy.year, hoy.month, hoy.day),
      firstDate: DateTime(2020),
      lastDate: DateTime(hoy.year + 1, hoy.month, hoy.day),
    );

    if (seleccionada == null) return;

    setState(() {
      fechaHasta = seleccionada;
    });
  }

  int contar(String accion) {
    if (accion == 'TODAS') return historial.length;

    return historial.where((item) => item['accion'] == accion).length;
  }

  List<dynamic> get historialFiltrado {
    final texto = busqueda.trim().toLowerCase();

    return historial.where((item) {
      if (accionSeleccionada != 'TODAS' &&
          item['accion'] != accionSeleccionada) {
        return false;
      }

      final fechaItem = DateTime.tryParse(
        (item['fecha_hora'] ?? '').toString(),
      )?.toLocal();

      if (fechaDesde != null) {
        final desde =
            DateTime(fechaDesde!.year, fechaDesde!.month, fechaDesde!.day);

        if (fechaItem == null || fechaItem.isBefore(desde)) return false;
      }

      if (fechaHasta != null) {
        final hasta = DateTime(
          fechaHasta!.year,
          fechaHasta!.month,
          fechaHasta!.day,
          23,
          59,
          59,
        );

        if (fechaItem == null || fechaItem.isAfter(hasta)) return false;
      }

      if (texto.isNotEmpty) {
        final idReserva = '${item['reserva_id']}';
        final usuarioLogin =
            (item['usuario_usuario'] ?? '').toString().toLowerCase();
        final usuarioNombre =
            (item['usuario_nombre'] ?? '').toString().toLowerCase();

        final coincide = idReserva.contains(texto) ||
            usuarioLogin.contains(texto) ||
            usuarioNombre.contains(texto);

        if (!coincide) return false;
      }

      return true;
    }).toList();
  }

  String _escaparCsv(String valor) {
    if (valor.contains(',') || valor.contains('"') || valor.contains('\n')) {
      return '"${valor.replaceAll('"', '""')}"';
    }

    return valor;
  }

  Future<void> exportarCsv() async {
    final lista = historialFiltrado;

    if (lista.isEmpty) {
      mostrarMensaje(
        context,
        'No hay registros para exportar con los filtros aplicados',
      );
      return;
    }

    final filas = <List<String>>[
      [
        'ID Cambio',
        'ID Reserva',
        'Recurso',
        'Usuario',
        'Nombre',
        'Accion',
        'Estado anterior',
        'Estado nuevo',
        'Fecha y hora',
        'Observaciones',
      ],
      for (final item in lista)
        [
          '${item['id']}',
          '${item['reserva_id']}',
          (item['recurso_nombre'] ?? '').toString(),
          (item['usuario_usuario'] ?? '').toString(),
          (item['usuario_nombre'] ?? '').toString(),
          _etiquetaAccion[item['accion']] ?? (item['accion'] ?? '').toString(),
          (item['estado_anterior'] ?? '-').toString(),
          (item['estado_nuevo'] ?? '').toString(),
          formatearFechaHora((item['fecha_hora'] ?? '').toString()),
          (item['observaciones'] ?? '').toString(),
        ],
    ];

    final contenido =
        filas.map((fila) => fila.map(_escaparCsv).join(',')).join('\r\n');

   try {
  await guardarCsv(
    contenido,
    'historial_cambios_${DateTime.now().millisecondsSinceEpoch}',
  );

  if (!mounted) return;
  mostrarMensaje(context, 'Historial exportado correctamente');
} catch (e) {
  if (!mounted) return;
  mostrarMensaje(context, 'No se pudo exportar el historial: $e');
}
}
  
  Widget chipAccion(String accion) {
    final (fondo, texto) = _coloresAccion[accion] ??
        (const Color(0xFFE7E7E7), const Color(0xFF555555));
    final etiqueta = _etiquetaAccion[accion] ?? accion;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      decoration: BoxDecoration(
        color: fondo,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        etiqueta,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.4,
          color: texto,
        ),
      ),
    );
  }

  Widget chipEstado(String estado) {
    final (fondo, texto) = _coloresEstado[estado] ??
        (const Color(0xFFE7E7E7), const Color(0xFF555555));

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: fondo,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        estado,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: texto,
        ),
      ),
    );
  }

  Widget transicionEstado(BuildContext context, Map<String, dynamic> item) {
    final colores = Theme.of(context).colorScheme;
    final anterior = item['estado_anterior'] as String?;
    final nuevo = (item['estado_nuevo'] ?? '').toString();

    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 6,
      runSpacing: 4,
      children: [
        anterior == null
            ? Text('—', style: TextStyle(color: colores.onSurfaceVariant))
            : chipEstado(anterior),
        Icon(Icons.arrow_forward, size: 14, color: colores.onSurfaceVariant),
        chipEstado(nuevo),
      ],
    );
  }

  Widget encabezado(BuildContext context, bool amplio) {
    final colores = Theme.of(context).colorScheme;

    final titulo = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Historial de cambios',
          style: TextStyle(
            fontSize: amplio ? 34 : 26,
            fontWeight: FontWeight.w400,
          ),
        ),
        if (amplio) ...[
          const SizedBox(height: 8),
          Text(
            'Registro de auditoría, trazabilidad del ciclo de vida de '
            'reservas y operaciones del sistema.',
            style: TextStyle(fontSize: 15, color: colores.onSurfaceVariant),
          ),
        ],
      ],
    );

    final botones = Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        OutlinedButton.icon(
          onPressed: cargando ? null : cargarHistorial,
          icon: const Icon(Icons.refresh),
          label: const Text('Actualizar'),
        ),
        FilledButton.icon(
          onPressed: exportarCsv,
          icon: const Icon(Icons.download),
          label: const Text('Exportar a CSV'),
        ),
      ],
    );

    if (amplio) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: titulo),
          const SizedBox(width: 16),
          botones,
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        titulo,
        const SizedBox(height: 16),
        botones,
      ],
    );
  }

  Widget barraFiltros(BuildContext context, bool amplio) {
    final colores = Theme.of(context).colorScheme;

    final campoBusqueda = TextField(
      controller: busquedaController,
      onChanged: (valor) {
        setState(() {
          busqueda = valor;
        });
      },
      decoration: InputDecoration(
        hintText: 'Buscar por ID de reserva o nombre de usuario...',
        prefixIcon: const Icon(Icons.search),
        suffixIcon: busqueda.isEmpty
            ? null
            : IconButton(
                tooltip: 'Limpiar búsqueda',
                icon: const Icon(Icons.close),
                onPressed: () {
                  busquedaController.clear();

                  setState(() {
                    busqueda = '';
                  });
                },
              ),
        filled: true,
        fillColor: colores.surfaceContainerHighest,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide.none,
        ),
      ),
    );

    final campoFechaDesde = InkWell(
      onTap: seleccionarFechaDesde,
      child: InputDecorator(
        decoration: const InputDecoration(
          labelText: 'Fecha desde',
          border: OutlineInputBorder(),
          suffixIcon: Icon(Icons.calendar_today_outlined),
        ),
        child: Text(
          fechaDesde == null ? 'Sin definir' : formatearFechaVisible(fechaDesde!),
        ),
      ),
    );

    final campoFechaHasta = InkWell(
      onTap: seleccionarFechaHasta,
      child: InputDecorator(
        decoration: const InputDecoration(
          labelText: 'Fecha hasta',
          border: OutlineInputBorder(),
          suffixIcon: Icon(Icons.calendar_today_outlined),
        ),
        child: Text(
          fechaHasta == null ? 'Sin definir' : formatearFechaVisible(fechaHasta!),
        ),
      ),
    );

    final campos = amplio
        ? Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(flex: 3, child: campoBusqueda),
              const SizedBox(width: 12),
              Expanded(flex: 2, child: campoFechaDesde),
              const SizedBox(width: 12),
              Expanded(flex: 2, child: campoFechaHasta),
            ],
          )
        : Column(
            children: [
              campoBusqueda,
              const SizedBox(height: 12),
              campoFechaDesde,
              const SizedBox(height: 12),
              campoFechaHasta,
            ],
          );

    return Card.outlined(
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: colores.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: campos,
      ),
    );
  }

  Widget filtrosAccion(BuildContext context) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        ChoiceChip(
          label: Text('Todas ${contar('TODAS')}'),
          selected: accionSeleccionada == 'TODAS',
          onSelected: (_) => setState(() => accionSeleccionada = 'TODAS'),
        ),
        ChoiceChip(
          label: Text('Aprobaciones ${contar('APROBACION')}'),
          selected: accionSeleccionada == 'APROBACION',
          onSelected: (_) => setState(() => accionSeleccionada = 'APROBACION'),
        ),
        ChoiceChip(
          label: Text('Rechazos ${contar('RECHAZO')}'),
          selected: accionSeleccionada == 'RECHAZO',
          onSelected: (_) => setState(() => accionSeleccionada = 'RECHAZO'),
        ),
        ChoiceChip(
          label: Text('Cancelaciones ${contar('CANCELACION')}'),
          selected: accionSeleccionada == 'CANCELACION',
          onSelected: (_) => setState(() => accionSeleccionada = 'CANCELACION'),
        ),
        ChoiceChip(
          label: Text('Creaciones ${contar('CREACION')}'),
          selected: accionSeleccionada == 'CREACION',
          onSelected: (_) => setState(() => accionSeleccionada = 'CREACION'),
        ),
        ChoiceChip(
          label: Text('Correcciones ${contar('CORRECCION')}'),
          selected: accionSeleccionada == 'CORRECCION',
          onSelected: (_) => setState(() => accionSeleccionada = 'CORRECCION'),
        ),
        ChoiceChip(
          label: Text('Vencimientos ${contar('VENCIMIENTO')}'),
          selected: accionSeleccionada == 'VENCIMIENTO',
          onSelected: (_) => setState(() => accionSeleccionada = 'VENCIMIENTO'),
        ),
        ChoiceChip(
          label: Text('Entregas ${contar('ENTREGA')}'),
          selected: accionSeleccionada == 'ENTREGA',
          onSelected: (_) => setState(() => accionSeleccionada = 'ENTREGA'),
        ),
        ChoiceChip(
          label: Text('Devoluciones ${contar('DEVOLUCION')}'),
          selected: accionSeleccionada == 'DEVOLUCION',
          onSelected: (_) => setState(() => accionSeleccionada = 'DEVOLUCION'),
        ),
      ],
    );
  }

  Widget encabezadoListado(List<dynamic> lista) {
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 12,
      runSpacing: 4,
      children: [
        const Text(
          'Trazabilidad de cambios',
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
        ),
        Text('Total encontrados: ${lista.length}'),
      ],
    );
  }

  Widget celdaEncabezado(String texto, int flex) {
    return Expanded(
      flex: flex,
      child: Text(texto, style: estiloEncabezado),
    );
  }

  Widget filaTabla(BuildContext context, Map<String, dynamic> item) {
    final colores = Theme.of(context).colorScheme;
    final observaciones = (item['observaciones'] ?? '').toString();

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 55,
            child: Text(
              '#${item['id']}',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          SizedBox(width: 65, child: Text('#${item['reserva_id']}')),
          Expanded(
            flex: 3,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  (item['usuario_nombre'] ?? '').toString(),
                  style: const TextStyle(fontWeight: FontWeight.w600),
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  '@${item['usuario_usuario']} · ${item['usuario_tipo_persona']}',
                  style: TextStyle(
                    fontSize: 12,
                    color: colores.onSurfaceVariant,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          Expanded(
            flex: 2,
            child: Align(
              alignment: Alignment.centerLeft,
              child: chipAccion((item['accion'] ?? '').toString()),
            ),
          ),
          Expanded(flex: 3, child: transicionEstado(context, item)),
          Expanded(
            flex: 2,
            child: Text(formatearFechaHora((item['fecha_hora'] ?? '').toString())),
          ),
          Expanded(
            flex: 3,
            child: observaciones.isEmpty
                ? Text('—', style: TextStyle(color: colores.onSurfaceVariant))
                : Text(
                    '"$observaciones"',
                    style: TextStyle(
                      fontStyle: FontStyle.italic,
                      color: colores.onSurfaceVariant,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
          ),
        ],
      ),
    );
  }

  Widget tabla(BuildContext context, List<dynamic> lista) {
    final colores = Theme.of(context).colorScheme;

    return Card.outlined(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: colores.outlineVariant),
      ),
      child: Column(
        children: [
          Container(
            color: colores.surfaceContainerHigh,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
            child: Row(
              children: [
                const SizedBox(
                  width: 55,
                  child: Text('ID', style: estiloEncabezado),
                ),
                const SizedBox(
                  width: 65,
                  child: Text('Reserva', style: estiloEncabezado),
                ),
                celdaEncabezado('Usuario responsable', 3),
                celdaEncabezado('Acción', 2),
                celdaEncabezado('Transición', 3),
                celdaEncabezado('Fecha y hora', 2),
                celdaEncabezado('Observaciones', 3),
              ],
            ),
          ),
          for (final item in lista) ...[
            Divider(height: 1, color: colores.outlineVariant),
            filaTabla(context, item),
          ],
        ],
      ),
    );
  }

  Widget tarjetaItem(BuildContext context, Map<String, dynamic> item) {
    final colores = Theme.of(context).colorScheme;
    final observaciones = (item['observaciones'] ?? '').toString();

    return Card.outlined(
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: colores.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(
                    '#${item['id']} · Reserva #${item['reserva_id']}',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: colores.onSurfaceVariant,
                    ),
                  ),
                ),
                chipAccion((item['accion'] ?? '').toString()),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              (item['usuario_nombre'] ?? '').toString(),
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
            ),
            Text(
              '@${item['usuario_usuario']} · ${item['usuario_tipo_persona']}',
              style: TextStyle(fontSize: 13, color: colores.onSurfaceVariant),
            ),
            const SizedBox(height: 10),
            transicionEstado(context, item),
            const SizedBox(height: 8),
            Row(
              children: [
                Icon(
                  Icons.schedule,
                  size: 14,
                  color: colores.onSurfaceVariant,
                ),
                const SizedBox(width: 4),
                Text(formatearFechaHora((item['fecha_hora'] ?? '').toString())),
              ],
            ),
            if (observaciones.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                '"$observaciones"',
                style: TextStyle(
                  fontStyle: FontStyle.italic,
                  color: colores.onSurfaceVariant,
                ),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget cuerpoLista(BuildContext context, bool esTabla, List<dynamic> lista) {
    if (cargando) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 48),
        child: Center(child: CircularProgressIndicator()),
      );
    }

    if (lista.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 48),
        child: Center(
          child: Text(
            historial.isEmpty
                ? 'Todavía no hay cambios registrados'
                : 'No se encontraron registros para los filtros aplicados',
          ),
        ),
      );
    }

    if (esTabla) return tabla(context, lista);

    return Column(
      children: [
        for (final item in lista) tarjetaItem(context, item),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!SesionUsuario.activa) return const LoginPage();

    return LayoutBuilder(
      builder: (context, restricciones) {
        final ancho = restricciones.maxWidth;
        final amplio = ancho >= 600;
        final esTabla = ancho >= 1100;
        final lista = cargando ? <dynamic>[] : historialFiltrado;

        return SingleChildScrollView(
          padding: EdgeInsets.all(amplio ? 32 : 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              encabezado(context, amplio),
              SizedBox(height: amplio ? 24 : 16),
              barraFiltros(context, amplio),
              const SizedBox(height: 16),
              filtrosAccion(context),
              const SizedBox(height: 24),
              encabezadoListado(lista),
              const SizedBox(height: 12),
              cuerpoLista(context, esTabla, lista),
            ],
          ),
        );
      },
    );
  }
}
