import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import 'config.dart';
import 'sesion.dart';
import 'validadores.dart';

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
        scaffoldBackgroundColor: const Color(0xFFFEF7FF),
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
    SesionUsuario.registrarActividad();

    return false;
  }

  void _revisarInactividad() {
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
      onPointerDown: (_) => SesionUsuario.registrarActividad(),
      onPointerMove: (_) => SesionUsuario.registrarActividad(),
      onPointerHover: (_) => SesionUsuario.registrarActividad(),
      onPointerSignal: (_) => SesionUsuario.registrarActividad(),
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

Future<void> bloquearSesion({bool notificarServidor = true}) async {
  if (!SesionUsuario.activa || SesionUsuario.bloqueada) return;

  final navegador = navegadorKey.currentState;

  if (navegador == null) return;

  SesionUsuario.bloqueada = true;

  navegador.push(
    MaterialPageRoute(
      builder: (context) => const PantallaBloqueoPage(),
    ),
  );

  if (!notificarServidor) return;

  try {
    await ApiAutenticada.post('/sesion/bloquear', {});
  } catch (_) {
    // La pantalla ya quedó bloqueada aunque el servidor no responda.
  }
}

Future<void> cerrarSesion(BuildContext context) async {
  await SesionUsuario.cerrar();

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

class CampoTexto extends StatefulWidget {
  final TextEditingController controller;
  final FocusNode focusNode;
  final String etiqueta;
  final IconData icono;
  final String? Function(String?) validator;
  final bool validarAlEscribir;
  final String? errorServidor;
  final VoidCallback? onCambio;
  final bool esPassword;
  final TextInputType? teclado;
  final TextInputAction accion;
  final ValueChanged<String>? onEnviar;
  final Listenable? revalidarCuando;

  const CampoTexto({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.etiqueta,
    required this.icono,
    required this.validator,
    this.validarAlEscribir = false,
    this.errorServidor,
    this.onCambio,
    this.esPassword = false,
    this.teclado,
    this.accion = TextInputAction.next,
    this.onEnviar,
    this.revalidarCuando,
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
        border: const OutlineInputBorder(),
        prefixIcon: Icon(widget.icono),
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
              elevation: 4,
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Form(
                  key: _formKey,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.computer,
                        size: 70,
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
      ),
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
      appBar: AppBar(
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
              elevation: 4,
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
      ),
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
  String? errorToken;
  String? errorPassword;

  Future<void> restablecerPassword() async {
    setState(() {
      validarAlEscribir = true;
    });

    if (!_formKey.currentState!.validate()) {
      enfocarPrimerError([
        (
          tokenFocusNode,
          () => Validadores.codigoRecuperacion(tokenController.text),
        ),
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

        if (errores.containsKey('token') ||
            errores.containsKey('nueva_password')) {
          setState(() {
            errorToken = errores['token'];
            errorPassword = errores['nueva_password'];
          });

          if (errorToken != null) {
            tokenFocusNode.requestFocus();
          } else {
            passwordFocusNode.requestFocus();
          }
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
      appBar: AppBar(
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
              elevation: 4,
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Form(
                  key: _formKey,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.password,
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
                      const SizedBox(height: 24),
                      CampoTexto(
                        controller: tokenController,
                        focusNode: tokenFocusNode,
                        etiqueta: 'Código de recuperación',
                        icono: Icons.key,
                        validator: Validadores.codigoRecuperacion,
                        validarAlEscribir: validarAlEscribir,
                        errorServidor: errorToken,
                        onCambio: () {
                          if (errorToken != null) {
                            setState(() {
                              errorToken = null;
                            });
                          }
                        },
                        onEnviar: (_) {
                          passwordFocusNode.requestFocus();
                        },
                      ),
                      const SizedBox(height: 16),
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
                              : const Text(
                                  'Restablecer contraseña',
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
      ),
    );
  }
}

class OpcionMenu {
  final IconData icon;
  final String titulo;
  final String descripcion;
  final VoidCallback? accion;

  const OpcionMenu({
    required this.icon,
    required this.titulo,
    required this.descripcion,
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

  const MetricaDashboard(this.icon, this.titulo, this.detalle);
}

class PanelPrincipalPage extends StatelessWidget {
  final String usuario;
  final String rol;

  const PanelPrincipalPage({
    super.key,
    required this.usuario,
    required this.rol,
  });

  bool get esAdministrador => rol == 'ADMINISTRADOR';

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
              accion: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (context) => UsuariosPage(
                      usuario: usuario,
                      rol: rol,
                    ),
                  ),
                );
              },
            ),
            const OpcionMenu(
              icon: Icons.inventory_2,
              titulo: 'Mantenimiento de recursos',
              descripcion:
                  'Administración de laboratorios y recursos académicos.',
            ),
          ],
        ),
        const SeccionMenu(
          'Reservas',
          Icons.calendar_month,
          [
            OpcionMenu(
              icon: Icons.event_available,
              titulo: 'Gestión de solicitud de reservas',
              descripcion: 'Revisión y respuesta a las solicitudes de reserva.',
            ),
            OpcionMenu(
              icon: Icons.pending_actions,
              titulo: 'Gestión de estado de reservas',
              descripcion:
                  'Reservas pendientes, aprobadas, rechazadas, canceladas y finalizadas.',
            ),
          ],
        ),
        const SeccionMenu(
          'Reportes',
          Icons.bar_chart,
          [
            OpcionMenu(
              icon: Icons.assessment,
              titulo: 'Reporte de reservas',
              descripcion: 'Reportes por fecha, recurso y estado de reserva.',
            ),
            OpcionMenu(
              icon: Icons.history,
              titulo: 'Historial de cambios',
              descripcion:
                  'Registro de los cambios realizados sobre las reservas.',
            ),
          ],
        ),
      ];
    }

    if (rol == 'SOLICITANTE') {
      return const [
        SeccionMenu(
          'Reservas',
          Icons.calendar_month,
          [
            OpcionMenu(
              icon: Icons.add_circle_outline,
              titulo: 'Solicitar reserva',
              descripcion: 'Registro de una nueva solicitud de reserva.',
            ),
            OpcionMenu(
              icon: Icons.list_alt,
              titulo: 'Consultar mis reservas',
              descripcion: 'Consulta de tus reservas y su estado.',
            ),
            OpcionMenu(
              icon: Icons.cancel_outlined,
              titulo: 'Cancelar mis reservas',
              descripcion: 'Cancelación de tus reservas cuando corresponda.',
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
        ),
        MetricaDashboard(
          Icons.hourglass_top,
          'Reservas pendientes',
          'Requieren revisión',
        ),
        MetricaDashboard(
          Icons.check_circle_outline,
          'Reservas aprobadas',
          'Listas para uso',
        ),
        MetricaDashboard(
          Icons.cancel_outlined,
          'Reservas canceladas',
          'Fuera de término',
        ),
        MetricaDashboard(
          Icons.task_alt,
          'Reservas finalizadas',
          'Ciclo completado',
        ),
      ];
    }

    return const [
      MetricaDashboard(
        Icons.event_note,
        'Mis reservas',
        'Historial acumulado',
      ),
      MetricaDashboard(
        Icons.hourglass_top,
        'Mis reservas pendientes',
        'Esperando respuesta',
      ),
      MetricaDashboard(
        Icons.check_circle_outline,
        'Mis reservas aprobadas',
        'Listas para uso',
      ),
      MetricaDashboard(
        Icons.cancel_outlined,
        'Mis reservas canceladas',
        'Fuera de término',
      ),
      MetricaDashboard(
        Icons.task_alt,
        'Mis reservas finalizadas',
        'Ciclo completado',
      ),
    ];
  }

  Widget menuUsuario(BuildContext context, {bool mostrarNombre = true}) {
    return PopupMenuButton<String>(
      tooltip: 'Cuenta',
      offset: const Offset(0, 48),
      onSelected: (valor) {
        if (valor == 'bloquear') {
          bloquearSesion();
        } else if (valor == 'salir') {
          cerrarSesion(context);
        }
      },
      itemBuilder: (context) => const [
        PopupMenuItem<String>(
          value: 'bloquear',
          child: Row(
            children: [
              Icon(Icons.lock_clock),
              SizedBox(width: 12),
              Text('Bloquear sesión'),
            ],
          ),
        ),
        PopupMenuItem<String>(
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

  AppBar barraMovil(BuildContext context) {
    return AppBar(
      backgroundColor: Theme.of(context).colorScheme.surfaceContainerHigh,
      title: const Text('ReservaLab'),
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
                      title: Text(
                        opcion.titulo,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          color: opcion.disponible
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
      selectedIndex: 0,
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
        if (indice == 0) return;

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
            const Text(
              '—',
              style: TextStyle(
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
        subtitle: Text('— · ${metrica.detalle}'),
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
                  Icon(Icons.info_outline, color: colores.primary),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      'Las métricas mostrarán datos reales cuando el módulo de reservas esté implementado. Mientras tanto se muestran como "—".',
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
            Expanded(child: contenido(context, true)),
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
      body: contenido(context, false),
      bottomNavigationBar:
          secciones.isEmpty ? null : barraInferior(context, secciones),
    );
  }
}

class PantallaBloqueoPage extends StatefulWidget {
  const PantallaBloqueoPage({super.key});

  @override
  State<PantallaBloqueoPage> createState() => _PantallaBloqueoPageState();
}

class _PantallaBloqueoPageState extends State<PantallaBloqueoPage> {
  final passwordController = TextEditingController();

  bool cargando = false;
  bool ocultar = true;
  String? error;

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

      if (!mounted || !SesionUsuario.activa) return;

      if (respuesta.statusCode == 200) {
        SesionUsuario.bloqueada = false;
        SesionUsuario.registrarActividad();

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

class UsuariosPage extends StatefulWidget {
  final String usuario;
  final String rol;

  const UsuariosPage({
    super.key,
    required this.usuario,
    required this.rol,
  });

  @override
  State<UsuariosPage> createState() => _UsuariosPageState();
}

class _UsuariosPageState extends State<UsuariosPage> {
  List<dynamic> usuarios = [];
  bool cargando = true;

  @override
  void initState() {
    super.initState();
    cargarUsuarios();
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

    final confirmado = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(darDeBaja ? 'Dar de baja al usuario' : 'Reactivar usuario'),
        content: Text(
          darDeBaja
              ? '¿Deseas dar de baja a "$nombreUsuario"?\n\n'
                  'No podrá iniciar sesión y se cerrarán sus sesiones abiertas. '
                  'Sus datos se conservan y podrás reactivarlo cuando quieras.'
              : '¿Deseas reactivar a "$nombreUsuario"?\n\n'
                  'Podrá volver a iniciar sesión.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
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

  @override
  Widget build(BuildContext context) {
    if (!SesionUsuario.activa) return const LoginPage();

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'Gestión de usuarios',
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: 16,
            ),
            child: Center(
              child: Text(
                'Usuario: ${widget.usuario}',
              ),
            ),
          ),
          IconButton(
            tooltip: 'Cerrar sesión',
            icon: const Icon(
              Icons.logout,
            ),
            onPressed: () {
              cerrarSesion(context);
            },
          ),
        ],
      ),
      body: cargando
          ? const Center(
              child: CircularProgressIndicator(),
            )
          : Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                children: [
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'Usuarios registrados',
                          style: TextStyle(
                            fontSize: 26,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      ElevatedButton.icon(
                        onPressed: () async {
                          await Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (context) => const AgregarUsuarioPage(),
                            ),
                          );

                          cargarUsuarios();
                        },
                        icon: const Icon(
                          Icons.person_add,
                        ),
                        label: const Text(
                          'Agregar usuario',
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 20),
                  Expanded(
                    child: usuarios.isEmpty
                        ? const Center(
                            child: Text(
                              'No hay usuarios registrados',
                            ),
                          )
                        : ListView.builder(
                            itemCount: usuarios.length,
                            itemBuilder: (context, index) {
                              final usuario = usuarios[index];

                              final estado = usuario['estado'] ?? 'ACTIVO';
                              final esCuentaPropia =
                                  usuario['usuario'] == widget.usuario;
                              final textoEstado = estado == 'ACTIVO'
                                  ? 'ACTIVO'
                                  : 'INACTIVO (dado de baja)';

                              return Card(
                                margin: const EdgeInsets.only(
                                  bottom: 12,
                                ),
                                color: estado == 'ACTIVO'
                                    ? null
                                    : Colors.grey.shade200,
                                child: ListTile(
                                  leading: CircleAvatar(
                                    child: Text(
                                      (usuario['usuario'] ?? '?')
                                          .toString()
                                          .substring(0, 1)
                                          .toUpperCase(),
                                    ),
                                  ),
                                  title: Text(
                                    usuario['usuario'] ?? 'Sin usuario',
                                  ),
                                  subtitle: Text(
                                    '${usuario['nombre_completo'] ?? 'Sin nombre'}\n'
                                    'Tipo: ${usuario['tipo_persona'] ?? 'Sin tipo'}\n'
                                    'Rol: ${usuario['rol'] ?? 'Sin rol'}\n'
                                    'Estado: $textoEstado',
                                  ),
                                  isThreeLine: true,
                                  trailing: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      IconButton(
                                        tooltip: 'Modificar usuario',
                                        icon: const Icon(
                                          Icons.edit,
                                        ),
                                        onPressed: () async {
                                          await Navigator.push(
                                            context,
                                            MaterialPageRoute(
                                              builder: (context) =>
                                                  ModificarUsuarioPage(
                                                usuario: usuario,
                                              ),
                                            ),
                                          );

                                          cargarUsuarios();
                                        },
                                      ),
                                      IconButton(
                                        tooltip: esCuentaPropia
                                            ? 'No puedes darte de baja a ti mismo'
                                            : estado == 'ACTIVO'
                                                ? 'Dar de baja'
                                                : 'Reactivar',
                                        icon: Icon(
                                          estado == 'ACTIVO'
                                              ? Icons.person_off
                                              : Icons.person_add_alt_1,
                                        ),
                                        onPressed: esCuentaPropia
                                            ? null
                                            : () {
                                                confirmarCambioEstado(
                                                  usuario['id'],
                                                  usuario['usuario'],
                                                  estado,
                                                );
                                              },
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
    );
  }
}

class AgregarUsuarioPage extends StatefulWidget {
  const AgregarUsuarioPage({super.key});

  @override
  State<AgregarUsuarioPage> createState() => _AgregarUsuarioPageState();
}

class _AgregarUsuarioPageState extends State<AgregarUsuarioPage> {
  final _formKey = GlobalKey<FormState>();

  final usuarioController = TextEditingController();
  final passwordController = TextEditingController();
  final repetirPasswordController = TextEditingController();
  final emailController = TextEditingController();
  final nombreController = TextEditingController();
  final carreraController = TextEditingController();
  final cursoController = TextEditingController();

  final usuarioFocusNode = FocusNode();
  final passwordFocusNode = FocusNode();
  final repetirPasswordFocusNode = FocusNode();
  final emailFocusNode = FocusNode();
  final nombreFocusNode = FocusNode();
  final carreraFocusNode = FocusNode();
  final cursoFocusNode = FocusNode();

  String tipoPersona = 'ALUMNO';

  bool cargando = false;
  bool validarAlEscribir = false;
  Map<String, String> erroresServidor = {};

  void limpiarError(String campo) {
    if (erroresServidor.containsKey(campo)) {
      setState(() {
        erroresServidor.remove(campo);
      });
    }
  }

  Future<void> registrarUsuario() async {
    setState(() {
      validarAlEscribir = true;
    });

    final esAlumno = tipoPersona == 'ALUMNO';

    if (!_formKey.currentState!.validate()) {
      enfocarPrimerError([
        (usuarioFocusNode, () => Validadores.usuario(usuarioController.text)),
        (
          passwordFocusNode,
          () => Validadores.password(passwordController.text),
        ),
        (
          repetirPasswordFocusNode,
          () => Validadores.repetirPassword(
                repetirPasswordController.text,
                passwordController.text,
              ),
        ),
        (emailFocusNode, () => Validadores.email(emailController.text)),
        (
          nombreFocusNode,
          () => Validadores.nombreCompleto(nombreController.text),
        ),
        (
          carreraFocusNode,
          () => esAlumno ? Validadores.carrera(carreraController.text) : null,
        ),
        (
          cursoFocusNode,
          () => esAlumno ? Validadores.curso(cursoController.text) : null,
        ),
      ]);
      return;
    }

    final datos = {
      'usuario': usuarioController.text.trim(),
      'password': passwordController.text,
      'email': emailController.text.trim(),
      'nombre_completo': nombreController.text.trim(),
      'tipo_persona': tipoPersona,
      'carrera': esAlumno ? carreraController.text.trim() : null,
      'curso': esAlumno ? cursoController.text.trim() : null,
    };

    setState(() {
      cargando = true;
    });

    try {
      final respuesta = await ApiAutenticada.post('/registro', datos);

      if (!mounted) return;

      setState(() {
        cargando = false;
      });

      if (!SesionUsuario.activa) return;

      final resultado = decodificar(respuesta.body);

      if (respuesta.statusCode == 200 || respuesta.statusCode == 201) {
        mostrarMensaje(context, 'Usuario registrado correctamente');

        Navigator.pop(context);
      } else {
        final focos = {
          'usuario': usuarioFocusNode,
          'password': passwordFocusNode,
          'email': emailFocusNode,
          'nombre_completo': nombreFocusNode,
          'carrera': carreraFocusNode,
          'curso': cursoFocusNode,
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
            mensajeDe(resultado, 'No se pudo registrar el usuario'),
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
    usuarioController.dispose();
    passwordController.dispose();
    repetirPasswordController.dispose();
    emailController.dispose();
    nombreController.dispose();
    carreraController.dispose();
    cursoController.dispose();

    usuarioFocusNode.dispose();
    passwordFocusNode.dispose();
    repetirPasswordFocusNode.dispose();
    emailFocusNode.dispose();
    nombreFocusNode.dispose();
    carreraFocusNode.dispose();
    cursoFocusNode.dispose();

    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final esAlumno = tipoPersona == 'ALUMNO';

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'Agregar usuario',
        ),
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: SizedBox(
            width: 500,
            child: Card(
              elevation: 4,
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Form(
                  key: _formKey,
                  child: Column(
                    children: [
                      const Text(
                        'Nuevo usuario',
                        style: TextStyle(
                          fontSize: 26,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 24),
                      CampoTexto(
                        controller: usuarioController,
                        focusNode: usuarioFocusNode,
                        etiqueta: 'Usuario',
                        icono: Icons.person,
                        validator: Validadores.usuario,
                        validarAlEscribir: validarAlEscribir,
                        errorServidor: erroresServidor['usuario'],
                        onCambio: () => limpiarError('usuario'),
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
                        validator: Validadores.password,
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
                      const SizedBox(height: 16),
                      CampoTexto(
                        controller: repetirPasswordController,
                        focusNode: repetirPasswordFocusNode,
                        etiqueta: 'Repetir contraseña',
                        icono: Icons.lock_outline,
                        esPassword: true,
                        validator: (valor) => Validadores.repetirPassword(
                          valor,
                          passwordController.text,
                        ),
                        validarAlEscribir: validarAlEscribir,
                        revalidarCuando: passwordController,
                        onEnviar: (_) {
                          emailFocusNode.requestFocus();
                        },
                      ),
                      const SizedBox(height: 16),
                      CampoTexto(
                        controller: emailController,
                        focusNode: emailFocusNode,
                        etiqueta: 'Correo electrónico',
                        icono: Icons.email,
                        teclado: TextInputType.emailAddress,
                        validator: Validadores.email,
                        validarAlEscribir: validarAlEscribir,
                        errorServidor: erroresServidor['email'],
                        onCambio: () => limpiarError('email'),
                        onEnviar: (_) {
                          nombreFocusNode.requestFocus();
                        },
                      ),
                      const SizedBox(height: 16),
                      CampoTexto(
                        controller: nombreController,
                        focusNode: nombreFocusNode,
                        etiqueta: 'Nombre completo',
                        icono: Icons.badge,
                        validator: Validadores.nombreCompleto,
                        validarAlEscribir: validarAlEscribir,
                        errorServidor: erroresServidor['nombre_completo'],
                        onCambio: () => limpiarError('nombre_completo'),
                        accion: esAlumno
                            ? TextInputAction.next
                            : TextInputAction.done,
                        onEnviar: (_) {
                          if (esAlumno) {
                            carreraFocusNode.requestFocus();
                          } else {
                            registrarUsuario();
                          }
                        },
                      ),
                      const SizedBox(height: 16),
                      DropdownButtonFormField<String>(
                        initialValue: tipoPersona,
                        decoration: const InputDecoration(
                          labelText: 'Tipo de persona',
                          border: OutlineInputBorder(),
                        ),
                        items: const [
                          DropdownMenuItem(
                            value: 'ALUMNO',
                            child: Text('Alumno'),
                          ),
                          DropdownMenuItem(
                            value: 'PROFESOR',
                            child: Text('Profesor'),
                          ),
                          DropdownMenuItem(
                            value: 'FUNCIONARIO',
                            child: Text('Funcionario'),
                          ),
                        ],
                        onChanged: (valor) {
                          if (valor == null) return;

                          setState(() {
                            tipoPersona = valor;
                          });
                        },
                      ),
                      const SizedBox(height: 16),
                      if (esAlumno) ...[
                        CampoTexto(
                          controller: carreraController,
                          focusNode: carreraFocusNode,
                          etiqueta: 'Carrera',
                          icono: Icons.school,
                          validator: Validadores.carrera,
                          validarAlEscribir: validarAlEscribir,
                          errorServidor: erroresServidor['carrera'],
                          onCambio: () => limpiarError('carrera'),
                          onEnviar: (_) {
                            cursoFocusNode.requestFocus();
                          },
                        ),
                        const SizedBox(height: 16),
                        CampoTexto(
                          controller: cursoController,
                          focusNode: cursoFocusNode,
                          etiqueta: 'Curso',
                          icono: Icons.class_,
                          validator: Validadores.curso,
                          validarAlEscribir: validarAlEscribir,
                          errorServidor: erroresServidor['curso'],
                          onCambio: () => limpiarError('curso'),
                          accion: TextInputAction.done,
                          onEnviar: (_) {
                            registrarUsuario();
                          },
                        ),
                      ],
                      const SizedBox(height: 24),
                      SizedBox(
                        width: double.infinity,
                        child: ElevatedButton.icon(
                          onPressed: cargando ? null : registrarUsuario,
                          icon: const Icon(
                            Icons.save,
                          ),
                          label: cargando
                              ? const SizedBox(
                                  width: 22,
                                  height: 22,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Text(
                                  'Registrar usuario',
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
      ),
    );
  }
}

class ModificarUsuarioPage extends StatefulWidget {
  final Map<String, dynamic> usuario;

  const ModificarUsuarioPage({
    super.key,
    required this.usuario,
  });

  @override
  State<ModificarUsuarioPage> createState() => _ModificarUsuarioPageState();
}

class _ModificarUsuarioPageState extends State<ModificarUsuarioPage> {
  final _formKey = GlobalKey<FormState>();

  late final TextEditingController usuarioController;
  late final TextEditingController emailController;
  late final TextEditingController nombreController;
  late final TextEditingController carreraController;
  late final TextEditingController cursoController;

  late final FocusNode usuarioFocusNode;
  late final FocusNode emailFocusNode;
  late final FocusNode nombreFocusNode;
  late final FocusNode carreraFocusNode;
  late final FocusNode cursoFocusNode;

  late String tipoPersona;

  bool cargando = false;
  bool validarAlEscribir = false;
  Map<String, String> erroresServidor = {};

  @override
  void initState() {
    super.initState();

    usuarioController = TextEditingController(
      text: widget.usuario['usuario']?.toString() ?? '',
    );

    emailController = TextEditingController(
      text: widget.usuario['email']?.toString() ?? '',
    );

    nombreController = TextEditingController(
      text: widget.usuario['nombre_completo']?.toString() ?? '',
    );

    carreraController = TextEditingController(
      text: widget.usuario['carrera']?.toString() ?? '',
    );

    cursoController = TextEditingController(
      text: widget.usuario['curso']?.toString() ?? '',
    );

    usuarioFocusNode = FocusNode();
    emailFocusNode = FocusNode();
    nombreFocusNode = FocusNode();
    carreraFocusNode = FocusNode();
    cursoFocusNode = FocusNode();

    tipoPersona = widget.usuario['tipo_persona']?.toString() ?? 'ALUMNO';
  }

  void limpiarError(String campo) {
    if (erroresServidor.containsKey(campo)) {
      setState(() {
        erroresServidor.remove(campo);
      });
    }
  }

  Future<void> modificarUsuario() async {
    setState(() {
      validarAlEscribir = true;
    });

    final esAlumno = tipoPersona == 'ALUMNO';

    if (!_formKey.currentState!.validate()) {
      enfocarPrimerError([
        (usuarioFocusNode, () => Validadores.usuario(usuarioController.text)),
        (emailFocusNode, () => Validadores.email(emailController.text)),
        (
          nombreFocusNode,
          () => Validadores.nombreCompleto(nombreController.text),
        ),
        (
          carreraFocusNode,
          () => esAlumno ? Validadores.carrera(carreraController.text) : null,
        ),
        (
          cursoFocusNode,
          () => esAlumno ? Validadores.curso(cursoController.text) : null,
        ),
      ]);
      return;
    }

    final datos = {
      'usuario': usuarioController.text.trim(),
      'email': emailController.text.trim(),
      'nombre_completo': nombreController.text.trim(),
      'tipo_persona': tipoPersona,
      'carrera': esAlumno ? carreraController.text.trim() : null,
      'curso': esAlumno ? cursoController.text.trim() : null,
    };

    setState(() {
      cargando = true;
    });

    try {
      final respuesta = await ApiAutenticada.put(
        '/usuarios/${widget.usuario['id']}',
        datos,
      );

      if (!mounted) return;

      setState(() {
        cargando = false;
      });

      if (!SesionUsuario.activa) return;

      final resultado = decodificar(respuesta.body);

      if (respuesta.statusCode == 200) {
        mostrarMensaje(context, 'Usuario modificado correctamente');

        Navigator.pop(context);
      } else {
        final focos = {
          'usuario': usuarioFocusNode,
          'email': emailFocusNode,
          'nombre_completo': nombreFocusNode,
          'carrera': carreraFocusNode,
          'curso': cursoFocusNode,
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
            mensajeDe(resultado, 'No se pudo modificar el usuario'),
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
    usuarioController.dispose();
    emailController.dispose();
    nombreController.dispose();
    carreraController.dispose();
    cursoController.dispose();

    usuarioFocusNode.dispose();
    emailFocusNode.dispose();
    nombreFocusNode.dispose();
    carreraFocusNode.dispose();
    cursoFocusNode.dispose();

    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final esAlumno = tipoPersona == 'ALUMNO';

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'Modificar usuario',
        ),
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: SizedBox(
            width: 500,
            child: Card(
              elevation: 4,
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Form(
                  key: _formKey,
                  child: Column(
                    children: [
                      const Text(
                        'Modificar usuario',
                        style: TextStyle(
                          fontSize: 26,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 24),
                      CampoTexto(
                        controller: usuarioController,
                        focusNode: usuarioFocusNode,
                        etiqueta: 'Usuario',
                        icono: Icons.person,
                        validator: Validadores.usuario,
                        validarAlEscribir: validarAlEscribir,
                        errorServidor: erroresServidor['usuario'],
                        onCambio: () => limpiarError('usuario'),
                        onEnviar: (_) {
                          emailFocusNode.requestFocus();
                        },
                      ),
                      const SizedBox(height: 16),
                      CampoTexto(
                        controller: emailController,
                        focusNode: emailFocusNode,
                        etiqueta: 'Correo electrónico',
                        icono: Icons.email,
                        teclado: TextInputType.emailAddress,
                        validator: Validadores.email,
                        validarAlEscribir: validarAlEscribir,
                        errorServidor: erroresServidor['email'],
                        onCambio: () => limpiarError('email'),
                        onEnviar: (_) {
                          nombreFocusNode.requestFocus();
                        },
                      ),
                      const SizedBox(height: 16),
                      CampoTexto(
                        controller: nombreController,
                        focusNode: nombreFocusNode,
                        etiqueta: 'Nombre completo',
                        icono: Icons.badge,
                        validator: Validadores.nombreCompleto,
                        validarAlEscribir: validarAlEscribir,
                        errorServidor: erroresServidor['nombre_completo'],
                        onCambio: () => limpiarError('nombre_completo'),
                        accion: esAlumno
                            ? TextInputAction.next
                            : TextInputAction.done,
                        onEnviar: (_) {
                          if (esAlumno) {
                            carreraFocusNode.requestFocus();
                          } else {
                            modificarUsuario();
                          }
                        },
                      ),
                      const SizedBox(height: 16),
                      DropdownButtonFormField<String>(
                        initialValue: tipoPersona,
                        decoration: const InputDecoration(
                          labelText: 'Tipo de persona',
                          border: OutlineInputBorder(),
                        ),
                        items: const [
                          DropdownMenuItem(
                            value: 'ALUMNO',
                            child: Text('Alumno'),
                          ),
                          DropdownMenuItem(
                            value: 'PROFESOR',
                            child: Text('Profesor'),
                          ),
                          DropdownMenuItem(
                            value: 'FUNCIONARIO',
                            child: Text('Funcionario'),
                          ),
                        ],
                        onChanged: (valor) {
                          if (valor == null) return;

                          setState(() {
                            tipoPersona = valor;

                            if (tipoPersona != 'ALUMNO') {
                              carreraController.clear();
                              cursoController.clear();
                            }
                          });
                        },
                      ),
                      const SizedBox(height: 16),
                      if (esAlumno) ...[
                        CampoTexto(
                          controller: carreraController,
                          focusNode: carreraFocusNode,
                          etiqueta: 'Carrera',
                          icono: Icons.school,
                          validator: Validadores.carrera,
                          validarAlEscribir: validarAlEscribir,
                          errorServidor: erroresServidor['carrera'],
                          onCambio: () => limpiarError('carrera'),
                          onEnviar: (_) {
                            cursoFocusNode.requestFocus();
                          },
                        ),
                        const SizedBox(height: 16),
                        CampoTexto(
                          controller: cursoController,
                          focusNode: cursoFocusNode,
                          etiqueta: 'Curso',
                          icono: Icons.class_,
                          validator: Validadores.curso,
                          validarAlEscribir: validarAlEscribir,
                          errorServidor: erroresServidor['curso'],
                          onCambio: () => limpiarError('curso'),
                          accion: TextInputAction.done,
                          onEnviar: (_) {
                            modificarUsuario();
                          },
                        ),
                      ],
                      const SizedBox(height: 24),
                      SizedBox(
                        width: double.infinity,
                        child: ElevatedButton.icon(
                          onPressed: cargando ? null : modificarUsuario,
                          icon: const Icon(
                            Icons.save,
                          ),
                          label: cargando
                              ? const SizedBox(
                                  width: 22,
                                  height: 22,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Text(
                                  'Guardar cambios',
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
      ),
    );
  }
}