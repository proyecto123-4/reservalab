// Versión para plataformas que no son web (Windows, Android): no hay
// varias pestañas, así que no hace nada.
class BloqueoPestanas {
  static void escuchar({
    required void Function() alBloquear,
    required void Function() alCerrar,
    void Function()? alDesbloquear,
    void Function()? alActividad,
    void Function()? alPedirSesion,
    void Function(Map<String, dynamic> datos)? alRecibirSesion,
  }) {}

  static void avisarBloqueo() {}

  static void avisarDesbloqueo() {}

  static void avisarCierre() {}

  static void avisarActividad() {}

  static void pedirSesion() {}

  static void compartirSesion(Map<String, dynamic> datos) {}
}
