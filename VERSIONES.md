# Versiones de ReservaLab

Proyecto del Grupo 2 – Ingeniería de Software IV (UNC, Concepción – Paraguay).
Las versiones están marcadas con etiquetas (tags) de Git en este repositorio.

| Versión | Etiqueta | Commit | Fecha | Fase del cronograma |
|---|---|---|---|---|
| v0.1 | `v0.1` | `1f5fd4f` | 14/09/2026 | Configuración y arquitectura (línea base) |
| v0.5 | `v0.5` | `7fe4db6` | 02/10/2026 | Construcción del MVP |
| v1.0 | `v1.0` | ver etiqueta | 26/10/2026 | Release final |

## v0.1 – Línea base
- Repositorio Git y estructura del proyecto (Flutter + FastAPI).
- Backend inicial conectado a PostgreSQL.
- Inicio de sesión desde la aplicación Flutter.
- Variables de entorno protegidas (el archivo `.env` no se sube al repositorio).

## v0.5 – MVP (funciones esenciales operativas)
- Seguridad: sesión con token, cierre de sesión, bloqueo temporal por intentos fallidos y bloqueo por inactividad.
- Mantenimiento de usuarios con baja lógica y menú según el rol.
- Mantenimiento de recursos (laboratorios y equipos).
- Solicitud de reservas con validación de disponibilidad y de superposición de horarios.
- Aprobación, rechazo y corrección de reservas.
- Historial de cambios (auditoría de cada acción).
- Dashboard con métricas reales y reporte de reservas con filtros y exportación a CSV.
- Recuperación de contraseña por correo (API HTTP de Brevo).
- Publicación en Render (frontend, backend y base de datos).

## v1.0 – Release final
- Cédula de identidad única, estados de reserva Entregada y Devuelta y cancelación automática de reservas vencidas.
- Reportes exportables a CSV, Excel y PDF, con opción de imprimir.
- Versión de escritorio para Windows (instalador `ReservaLab_Setup.exe`) y opción «Descargar app» en el menú del usuario.
- Aplicación instalable desde el navegador (PWA) para uso móvil.
- Nuevo ícono y nombre ReservaLab.
- Documentación, casos de prueba y evidencias en Web, Escritorio y Móvil.

## Cómo ver cada versión
```
git checkout v0.1
git checkout v0.5
git checkout v1.0
git checkout feature/login   # volver a la rama de trabajo
```
