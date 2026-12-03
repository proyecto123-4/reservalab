import 'package:flutter/material.dart';

// Fondo de las pantallas de acceso (inicio de sesion y recuperacion de
// contrasena): fotografia desenfocada con una capa oscura encima y un
// degradado con los colores de la facultad (violeta de la aplicacion y
// turquesa del logo de la FCEA).
//
// La fotografia es opcional: si 'assets/fondo_login.webp' no existe, se ve
// solo el degradado oscuro con la cuadricula, sin errores.
const String _rutaFondo = 'assets/fondo_login.webp';

// Color de las tarjetas de acceso: beige muy claro, mas suave que el blanco.
const Color colorTarjetaAcceso = Color(0xFFF5F2EC);

class FondoAcceso extends StatelessWidget {
  final Widget child;

  const FondoAcceso({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        // Base oscura (se ve completa si no hay fotografia).
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                Color(0xFF160C32),
                Color(0xFF241B52),
                Color(0xFF0A3A40),
              ],
            ),
          ),
        ),
        // Fotografia (ya desenfocada al prepararla).
        Image.asset(
          _rutaFondo,
          fit: BoxFit.cover,
          errorBuilder: (context, error, stackTrace) =>
              const SizedBox.shrink(),
        ),
        // Capa oscura con tinte institucional.
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                Color(0xCC160C32),
                Color(0xBF241B52),
                Color(0xCC0A3A40),
              ],
            ),
          ),
        ),
        // Brillos de color en las esquinas.
        const Positioned(
          top: -140,
          left: -140,
          child: IgnorePointer(
            child: _Brillo(color: Color(0xFF6750A4), tamano: 460),
          ),
        ),
        const Positioned(
          bottom: -160,
          right: -160,
          child: IgnorePointer(
            child: _Brillo(color: Color(0xFF20C0C0), tamano: 480),
          ),
        ),
        // Cuadricula tenue, aspecto tecnologico.
        const IgnorePointer(
          child: SizedBox.expand(
            child: CustomPaint(painter: _CuadriculaPainter()),
          ),
        ),
        SafeArea(child: child),
      ],
    );
  }
}

class _Brillo extends StatelessWidget {
  final Color color;
  final double tamano;

  const _Brillo({required this.color, required this.tamano});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: tamano,
      height: tamano,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: RadialGradient(
          colors: [
            color.withAlpha(90),
            color.withAlpha(0),
          ],
        ),
      ),
    );
  }
}

class _CuadriculaPainter extends CustomPainter {
  const _CuadriculaPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final pincel = Paint()
      ..color = const Color(0x0DFFFFFF)
      ..strokeWidth = 1;

    const paso = 48.0;

    for (double x = 0; x < size.width; x += paso) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), pincel);
    }
    for (double y = 0; y < size.height; y += paso) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), pincel);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

extension FondoAccesoWidget on Widget {
  // Envuelve el widget con el fondo de las pantallas de acceso.
  Widget conFondoAcceso() => FondoAcceso(child: this);
}
