// Versión para plataformas que no son web (Windows, Android): no hay
// varias pestañas, así que no hace nada.
class BloqueoPestanas {
  static void escuchar({
    required void Function() alBloquear,
    required void Function() alCerrar,
    void Function()? alActividad,
  }) {}

  static void avisarBloqueo() {}

  static void avisarCierre() {}

  static void avisarActividad() {}
}
