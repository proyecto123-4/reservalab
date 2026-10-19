class RequisitoPassword {
  final String texto;
  final bool cumplido;

  const RequisitoPassword(this.texto, this.cumplido);
}

class Validadores {
  static const int minPassword = 8;
  static const int maxPassword = 128;

  static final RegExp _email = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');
  static final RegExp _mayuscula = RegExp(r'\p{Lu}', unicode: true);
  static final RegExp _minuscula = RegExp(r'\p{Ll}', unicode: true);
  static final RegExp _numero = RegExp(r'[0-9]');
  static final RegExp _especial = RegExp(r'[^\p{L}\p{N}\s]', unicode: true);

  static String? obligatorio(
    String? valor,
    String mensaje, {
    int? max,
    String? mensajeMax,
  }) {
    final texto = (valor ?? '').trim();

    if (texto.isEmpty) return mensaje;

    if (max != null && texto.length > max) {
      return mensajeMax ?? 'No puede superar $max caracteres.';
    }

    return null;
  }

  static String? usuario(String? valor) => obligatorio(
        valor,
        'Introduce el usuario.',
        max: 50,
        mensajeMax: 'El usuario no puede superar 50 caracteres.',
      );

  static String? nombreCompleto(String? valor) => obligatorio(
        valor,
        'Introduce el nombre completo.',
        max: 100,
        mensajeMax: 'El nombre completo no puede superar 100 caracteres.',
      );

  // Cedula de identidad: solo numeros, de 5 a 10 digitos.
  static String? ci(String? valor) {
    final texto = (valor ?? '').trim();

    if (texto.isEmpty) return 'Introduce la cédula de identidad.';

    if (!RegExp(r'^[0-9]+$').hasMatch(texto)) {
      return 'La cédula solo puede contener números.';
    }

    if (texto.length < 5 || texto.length > 10) {
      return 'La cédula debe tener entre 5 y 10 dígitos.';
    }

    return null;
  }

  static String? carrera(String? valor) => obligatorio(
        valor,
        'Introduce la carrera.',
        max: 150,
        mensajeMax: 'La carrera no puede superar 150 caracteres.',
      );

  static String? curso(String? valor) => obligatorio(
        valor,
        'Introduce el curso.',
        max: 30,
        mensajeMax: 'El curso no puede superar 30 caracteres.',
      );

  static String? codigoRecuperacion(String? valor) =>
      obligatorio(valor, 'Introduce el código de recuperación.');

  static String? email(String? valor) {
    final texto = (valor ?? '').trim();

    if (texto.isEmpty) return 'Introduce el correo electrónico.';

    if (!_email.hasMatch(texto)) {
      return 'El correo electrónico no es válido.';
    }

    return null;
  }

  static String? passwordLogin(String? valor) {
    if ((valor ?? '').isEmpty) return 'Introduce la contraseña.';

    return null;
  }

  static List<RequisitoPassword> requisitosPassword(String password) {
    return [
      RequisitoPassword(
        'Al menos $minPassword caracteres',
        password.length >= minPassword,
      ),
      RequisitoPassword(
        'Una letra mayúscula',
        _mayuscula.hasMatch(password),
      ),
      RequisitoPassword(
        'Una letra minúscula',
        _minuscula.hasMatch(password),
      ),
      RequisitoPassword(
        'Un número',
        _numero.hasMatch(password),
      ),
      RequisitoPassword(
        'Un carácter especial (por ejemplo ! @ # \$ %)',
        _especial.hasMatch(password),
      ),
    ];
  }

  static String? password(
    String? valor, {
    String mensajeVacio = 'Introduce la contraseña.',
  }) {
    final password = valor ?? '';

    if (password.isEmpty) return mensajeVacio;

    if (password.length > maxPassword) {
      return 'La contraseña no puede superar $maxPassword caracteres.';
    }

    final cumple =
        requisitosPassword(password).every((requisito) => requisito.cumplido);

    if (!cumple) return 'La contraseña no cumple los requisitos.';

    return null;
  }

  static String? repetirPassword(
    String? valor,
    String original, {
    String mensajeVacio = 'Introduce la contraseña nuevamente.',
  }) {
    final repetida = valor ?? '';

    if (repetida.isEmpty) return mensajeVacio;

    if (repetida != original) return 'Las contraseñas no coinciden.';

    return null;
  }
}