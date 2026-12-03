from fastapi import FastAPI, Depends, HTTPException, Request
from fastapi.exceptions import RequestValidationError
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import JSONResponse
from sqlalchemy import func, text, or_, and_
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session
from pydantic import BaseModel, EmailStr, Field, field_validator
import math
import secrets
from datetime import datetime, timedelta, date, time, timezone

from database import engine, Base
from models.usuario import Usuario, EstadoUsuario, RolUsuario
from models.sesion import Sesion
from models.persona import Persona, TipoPersona
from models.recurso import Recurso, TipoRecurso, EstadoRecurso
from models.reserva import Reserva, EstadoReserva
from models.historial_cambio import HistorialCambio, AccionHistorial
from security import verify_password, hash_password
from auth import (
    get_db,
    sesion_valida,
    sesion_actual,
    solo_admin,
    usuario_actual,
    crear_sesion,
    ahora_utc,
    cerrar_sesiones_usuario,
    registrar_cierre,
)
from validaciones import (
    ErrorCampo,
    texto_obligatorio,
    texto_opcional,
    traducir_errores,
    validar_ci,
    validar_password,
)

import httpx
from dotenv import load_dotenv
import os

load_dotenv()

SIMULAR_FALLO_REGISTRO = (
    os.getenv("SIMULAR_FALLO_REGISTRO", "false").lower() == "true"
)

MAX_INTENTOS_LOGIN = int(os.getenv("MAX_INTENTOS_LOGIN", 3))
MINUTOS_BLOQUEO = int(os.getenv("MINUTOS_BLOQUEO", 15))
INACTIVIDAD_MINUTOS = int(os.getenv("INACTIVIDAD_MINUTOS", 5))

if SIMULAR_FALLO_REGISTRO:
    print("MODO DEMOSTRACION: se simulara un fallo al registrar usuarios")

# Envio de correo via la API HTTP de Brevo (https://api.brevo.com), en
# lugar de SMTP: Render bloquea el trafico saliente a los puertos SMTP
# (25, 465, 587) en los Web Services del plan gratuito, asi que una
# conexion SMTP directa (smtp.gmail.com:587, como se usaba antes con
# fastapi_mail) se queda colgada y nunca llega a destino. La API de
# Brevo viaja por HTTPS (puerto 443), que no esta bloqueado.
BREVO_API_KEY = os.getenv("BREVO_API_KEY")
MAIL_FROM = os.getenv("MAIL_FROM")
MAIL_FROM_NOMBRE = os.getenv("MAIL_FROM_NOMBRE", "ReservaLab")

print("BREVO_API_KEY CARGADA:", bool(BREVO_API_KEY))
print("MAIL_FROM:", MAIL_FROM)


async def enviar_correo(destinatario: str, asunto: str, texto: str) -> None:
    if not BREVO_API_KEY or not MAIL_FROM:
        print(
            "[CORREO] BREVO_API_KEY o MAIL_FROM no configurados: "
            "no se envio el correo (solo se registra en el log)."
        )
        print(f"[CORREO] Para: {destinatario} | Asunto: {asunto}\n{texto}")
        return

    try:
        async with httpx.AsyncClient(timeout=10) as cliente:
            respuesta = await cliente.post(
                "https://api.brevo.com/v3/smtp/email",
                headers={
                    "api-key": BREVO_API_KEY,
                    "Content-Type": "application/json",
                    "Accept": "application/json",
                },
                json={
                    "sender": {
                        "name": MAIL_FROM_NOMBRE,
                        "email": MAIL_FROM,
                    },
                    "to": [{"email": destinatario}],
                    "subject": asunto,
                    "textContent": texto,
                },
            )

        if respuesta.status_code >= 400:
            print(
                f"[CORREO] Brevo respondio {respuesta.status_code}: "
                f"{respuesta.text}"
            )
    except httpx.HTTPError as error:
        # No se interrumpe el flujo por un fallo de envio: el codigo de
        # recuperacion ya quedo guardado en la base de datos.
        print(f"[CORREO] No se pudo conectar con la API de Brevo: {error}")

app = FastAPI(
    title="ReservaLab API",
    description="API para la gestion de reservas de laboratorios y recursos academicos",
    version="1.0.0"
)

app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)

Base.metadata.create_all(bind=engine)

# create_all() solo crea las tablas y los tipos ENUM de Postgres que
# todavia no existen: si el tipo "accion_historial" ya existia de un
# despliegue anterior (con CREACION/APROBACION/RECHAZO/CANCELACION),
# create_all() NO le agrega el valor nuevo CORRECCION por su cuenta.
# Sin este bloque, cualquier intento de corregir una decision rompe en
# el commit con un error de Postgres (valor invalido para el enum).
# "IF NOT EXISTS" hace que sea seguro correrlo en cada arranque.
with engine.begin() as conexion:
    conexion.execute(
        text("ALTER TYPE accion_historial ADD VALUE IF NOT EXISTS 'CORRECCION'")
    )
    # Y la accion VENCIMIENTO (solicitud pendiente que vencio sin respuesta).
    conexion.execute(
        text("ALTER TYPE accion_historial ADD VALUE IF NOT EXISTS 'VENCIMIENTO'")
    )
    # Cedula de identidad de las personas (campo nuevo). create_all() no
    # agrega columnas a una tabla que ya existe, asi que se agrega aqui.
    # Las personas anteriores quedan con CI vacia (NULL) hasta que el
    # administrador la complete al editar el usuario.
    conexion.execute(
        text("ALTER TABLE personas ADD COLUMN IF NOT EXISTS ci VARCHAR(15)")
    )
    # Estados nuevos de la reserva (Entregado / Devuelto) y sus acciones en
    # el historial, mas las columnas con la fecha y hora de cada paso.
    conexion.execute(
        text("ALTER TYPE estado_reserva ADD VALUE IF NOT EXISTS 'ENTREGADA'")
    )
    conexion.execute(
        text("ALTER TYPE estado_reserva ADD VALUE IF NOT EXISTS 'DEVUELTA'")
    )
    conexion.execute(
        text("ALTER TYPE accion_historial ADD VALUE IF NOT EXISTS 'ENTREGA'")
    )
    conexion.execute(
        text("ALTER TYPE accion_historial ADD VALUE IF NOT EXISTS 'DEVOLUCION'")
    )
    conexion.execute(
        text("ALTER TABLE reservas ADD COLUMN IF NOT EXISTS fecha_entrega TIMESTAMP")
    )
    conexion.execute(
        text("ALTER TABLE reservas ADD COLUMN IF NOT EXISTS fecha_devolucion TIMESTAMP")
    )

# El estado FINALIZADA (y la accion FINALIZACION del historial) se quitaron:
# una reserva aprobada que nadie retiro ahora pasa a CANCELADA. Las filas
# viejas se convierten aqui para que la base quede consistente. Va en una
# transaccion aparte porque usa valores del enum que se agregaron antes.
# Las comparaciones se hacen sobre ::text para que funcione aunque el tipo
# de Postgres todavia tenga (o ya no tenga) esos valores.
with engine.begin() as conexion:
    conexion.execute(text(
        "UPDATE reservas SET estado = 'CANCELADA', "
        "observacion_administrativa = COALESCE(observacion_administrativa, "
        "'Cancelada automaticamente: la reserva no fue retirada en el "
        "horario reservado.') "
        "WHERE estado::text = 'FINALIZADA'"
    ))
    conexion.execute(text(
        "UPDATE historial_cambios SET accion = 'VENCIMIENTO', "
        "estado_nuevo = 'CANCELADA', "
        "observaciones = 'Cancelada automaticamente: la reserva no fue "
        "retirada en el horario reservado.' "
        "WHERE accion::text = 'FINALIZACION'"
    ))
    conexion.execute(
        text(
            "CREATE UNIQUE INDEX IF NOT EXISTS personas_ci_key "
            "ON personas (ci)"
        )
    )


@app.exception_handler(ErrorCampo)
async def manejar_error_campo(request: Request, exc: ErrorCampo):
    return JSONResponse(
        status_code=exc.status_code,
        content={
            "detail": exc.mensaje,
            "errores": {exc.campo: exc.mensaje}
        }
    )


@app.exception_handler(RequestValidationError)
async def manejar_errores_validacion(
    request: Request,
    exc: RequestValidationError
):
    errores = traducir_errores(exc.errors())

    detalle = (
        next(iter(errores.values()))
        if errores
        else "Los datos enviados no son válidos."
    )

    return JSONResponse(
        status_code=422,
        content={
            "detail": detalle,
            "errores": errores
        }
    )


class LoginRequest(BaseModel):
    usuario: str
    password: str


class ValidacionesUsuario(BaseModel):
    @field_validator("usuario", "nombre_completo", check_fields=False)
    @classmethod
    def validar_texto_obligatorio(cls, valor: str) -> str:
        return texto_obligatorio(valor)

    @field_validator("carrera", "curso", check_fields=False)
    @classmethod
    def validar_texto_opcional(cls, valor: str | None) -> str | None:
        return texto_opcional(valor)

    @field_validator("ci", check_fields=False)
    @classmethod
    def validar_cedula(cls, valor: str) -> str:
        return validar_ci(valor)


class RegistroRequest(ValidacionesUsuario):
    usuario: str = Field(max_length=50)
    password: str
    email: EmailStr
    nombre_completo: str = Field(max_length=100)
    ci: str = Field(max_length=15)
    tipo_persona: TipoPersona
    carrera: str | None = Field(default=None, max_length=150)
    curso: str | None = Field(default=None, max_length=30)
    rol: RolUsuario = RolUsuario.SOLICITANTE
    estado: EstadoUsuario = EstadoUsuario.ACTIVO

    @field_validator("password")
    @classmethod
    def validar_password_registro(cls, valor: str) -> str:
        return validar_password(valor)


class ModificarUsuarioRequest(ValidacionesUsuario):
    # La contrasena NO se modifica aqui: la define el administrador al crear
    # la cuenta y luego solo la cambia su dueno con la recuperacion por correo.
    usuario: str = Field(max_length=50)
    email: EmailStr
    nombre_completo: str = Field(max_length=100)
    ci: str = Field(max_length=15)
    tipo_persona: TipoPersona
    carrera: str | None = Field(default=None, max_length=150)
    curso: str | None = Field(default=None, max_length=30)
    rol: RolUsuario | None = None
    estado: EstadoUsuario | None = None


class CambiarEstadoRequest(BaseModel):
    estado: EstadoUsuario


class CambiarPasswordUsuarioRequest(BaseModel):
    nueva_password: str

    @field_validator("nueva_password")
    @classmethod
    def validar_nueva_password_admin(cls, valor: str) -> str:
        return validar_password(valor)


class RecuperarPasswordRequest(BaseModel):
    email: EmailStr


class DesbloquearRequest(BaseModel):
    password: str


class VerificarCodigoRequest(BaseModel):
    token: str

    @field_validator("token")
    @classmethod
    def validar_token(cls, valor: str) -> str:
        return texto_obligatorio(valor)


class RestablecerPasswordRequest(BaseModel):
    token: str
    nueva_password: str

    @field_validator("token")
    @classmethod
    def validar_token(cls, valor: str) -> str:
        return texto_obligatorio(valor)

    @field_validator("nueva_password")
    @classmethod
    def validar_nueva_password(cls, valor: str) -> str:
        return validar_password(valor)


class ValidacionesRecurso(BaseModel):
    @field_validator(
        "codigo_inventario", "nombre", "ubicacion", check_fields=False
    )
    @classmethod
    def validar_texto_obligatorio(cls, valor: str) -> str:
        return texto_obligatorio(valor)

    @field_validator("descripcion", check_fields=False)
    @classmethod
    def validar_texto_opcional(cls, valor: str | None) -> str | None:
        return texto_opcional(valor)


class CrearRecursoRequest(ValidacionesRecurso):
    codigo_inventario: str = Field(max_length=50)
    nombre: str = Field(max_length=150)
    tipo_recurso: TipoRecurso
    ubicacion: str = Field(max_length=150)
    descripcion: str | None = Field(default=None, max_length=500)
    estado: EstadoRecurso = EstadoRecurso.DISPONIBLE


class ModificarRecursoRequest(ValidacionesRecurso):
    # El codigo_inventario NO se modifica aqui: identifica al bien
    # fisico y queda fijo luego de crear el recurso.
    nombre: str = Field(max_length=150)
    tipo_recurso: TipoRecurso
    ubicacion: str = Field(max_length=150)
    descripcion: str | None = Field(default=None, max_length=500)
    estado: EstadoRecurso


class CambiarEstadoRecursoRequest(BaseModel):
    estado: EstadoRecurso


class ValidacionesReserva(BaseModel):
    @field_validator("motivo", check_fields=False)
    @classmethod
    def validar_motivo(cls, valor: str) -> str:
        return texto_obligatorio(valor)


class CrearReservaRequest(ValidacionesReserva):
    recurso_id: int
    fecha: date
    hora_inicio: time
    hora_fin: time
    motivo: str = Field(max_length=500)


class EvaluarReservaRequest(BaseModel):
    estado: EstadoReserva
    observacion_administrativa: str | None = Field(default=None, max_length=500)

    @field_validator("observacion_administrativa")
    @classmethod
    def validar_observacion(cls, valor: str | None) -> str | None:
        return texto_opcional(valor)


class CancelarReservaRequest(BaseModel):
    motivo_cancelacion: str | None = Field(default=None, max_length=500)

    @field_validator("motivo_cancelacion")
    @classmethod
    def validar_motivo_cancelacion(cls, valor: str | None) -> str | None:
        return texto_opcional(valor)


class RegistroEntregaRequest(BaseModel):
    # Comentario opcional del administrador al registrar la entrega o la
    # devolucion del recurso (por ejemplo: "se devolvio con un cable menos").
    observaciones: str | None = Field(default=None, max_length=500)

    @field_validator("observaciones")
    @classmethod
    def validar_observaciones(cls, valor: str | None) -> str | None:
        return texto_opcional(valor)


RESTRICCIONES_UNICAS = {
    "usuarios_usuario_key": ("usuario", "El nombre de usuario ya existe"),
    "usuarios_email_key": ("email", "El correo electrónico ya está registrado"),
    "personas_ci_key": ("ci", "La cédula de identidad ya está registrada"),
    "recursos_inventario_key": (
        "codigo_inventario",
        "El código de inventario ya existe"
    ),
}


def restriccion_violada(error: IntegrityError):
    diagnostico = getattr(error.orig, "diag", None)
    nombre = getattr(diagnostico, "constraint_name", None)

    return RESTRICCIONES_UNICAS.get(nombre)


def validar_datos_alumno(datos):
    if datos.tipo_persona == TipoPersona.ALUMNO:
        if not datos.carrera:
            raise ErrorCampo("carrera", "Introduce la carrera.")

        if not datos.curso:
            raise ErrorCampo("curso", "Introduce el curso.")
    else:
        if datos.carrera or datos.curso:
            raise ErrorCampo(
                "tipo_persona",
                "Carrera y curso solo corresponden a alumnos"
            )


def validar_rol_segun_tipo(datos):
    # Un alumno no puede ser administrador del sistema.
    if (
        datos.tipo_persona == TipoPersona.ALUMNO
        and datos.rol == RolUsuario.ADMINISTRADOR
    ):
        raise ErrorCampo(
            "rol",
            "Un alumno no puede tener el rol Administrador."
        )


def validar_ci_unica(db: Session, ci: str, persona_id: int | None = None):
    consulta = db.query(Persona).filter(Persona.ci == ci)

    if persona_id is not None:
        consulta = consulta.filter(Persona.id != persona_id)

    if consulta.first():
        raise ErrorCampo("ci", "La cédula de identidad ya está registrada")


@app.get("/")
def inicio():
    return {
        "mensaje": "ReservaLab API funcionando correctamente"
    }


@app.post("/registro")
def registro(
    datos: RegistroRequest,
    db: Session = Depends(get_db),
    admin: Usuario = Depends(solo_admin)
):
    # Transaccion: Persona + Usuario se guardan juntos o no se guarda nada.
    # La transaccion se abre sola con la primera consulta de la peticion.
    print("[TRANSACCION] BEGIN registro:", datos.usuario)

    try:
        usuario_existente = db.query(Usuario).filter(
            Usuario.usuario == datos.usuario
        ).first()

        if usuario_existente:
            raise ErrorCampo("usuario", "El nombre de usuario ya existe")

        email_existente = db.query(Usuario).filter(
            Usuario.email == datos.email
        ).first()

        if email_existente:
            raise ErrorCampo(
                "email",
                "El correo electrónico ya está registrado"
            )

        validar_datos_alumno(datos)
        validar_rol_segun_tipo(datos)
        validar_ci_unica(db, datos.ci)

        persona = Persona(
            nombre_completo=datos.nombre_completo,
            ci=datos.ci,
            tipo_persona=datos.tipo_persona,
            carrera=datos.carrera,
            curso=datos.curso
        )

        db.add(persona)
        db.flush()
        print("[TRANSACCION] Persona insertada, id:", persona.id)

        usuario = Usuario(
            usuario=None if SIMULAR_FALLO_REGISTRO else datos.usuario,
            password=hash_password(datos.password),
            email=datos.email,
            persona_id=persona.id,
            rol=datos.rol,
            # Todo usuario nuevo se crea ACTIVO, sin importar lo que
            # envie el cliente.
            estado=EstadoUsuario.ACTIVO
        )

        db.add(usuario)
        db.flush()
        print(
            "[TRANSACCION] Usuario insertado, id:", usuario.id,
            "rol:", datos.rol.value, "estado:", usuario.estado.value
        )

        respuesta = {
            "mensaje": "Usuario registrado correctamente",
            "usuario": usuario.usuario,
            "rol": usuario.rol.value,
            "estado": usuario.estado.value,
            "persona": {
                "id": persona.id,
                "nombre_completo": persona.nombre_completo,
                "ci": persona.ci,
                "tipo_persona": persona.tipo_persona.value,
                "carrera": persona.carrera,
                "curso": persona.curso
            }
        }

        db.commit()
        print("[TRANSACCION] COMMIT")

    except Exception as error:
        db.rollback()
        print("[TRANSACCION] ROLLBACK:", type(error).__name__)

        if isinstance(error, ErrorCampo):
            raise

        if isinstance(error, IntegrityError):
            restriccion = restriccion_violada(error)

            if restriccion:
                campo, mensaje = restriccion
                raise ErrorCampo(campo, mensaje)

        raise HTTPException(
            status_code=500,
            detail=(
                "No se pudo completar el registro. "
                "La operación fue cancelada y no se guardó ningún dato."
            )
        )

    return respuesta


@app.get("/usuarios")
def listar_usuarios(
    db: Session = Depends(get_db),
    admin: Usuario = Depends(solo_admin)
):
    usuarios = db.query(Usuario).order_by(Usuario.id).all()

    resultado = []

    for usuario in usuarios:
        persona = usuario.persona

        resultado.append({
            "id": usuario.id,
            "usuario": usuario.usuario,
            "email": usuario.email,
            "nombre_completo": persona.nombre_completo,
            "ci": persona.ci,
            "tipo_persona": persona.tipo_persona.value,
            "carrera": persona.carrera,
            "curso": persona.curso,
            "rol": usuario.rol.value,
            "estado": usuario.estado.value
        })

    return resultado


@app.put("/usuarios/{usuario_id}")
def modificar_usuario(
    usuario_id: int,
    datos: ModificarUsuarioRequest,
    db: Session = Depends(get_db),
    admin: Usuario = Depends(solo_admin)
):
    usuario = db.query(Usuario).filter(
        Usuario.id == usuario_id
    ).first()

    if not usuario:
        raise HTTPException(
            status_code=404,
            detail="Usuario no encontrado"
        )

    usuario_existente = db.query(Usuario).filter(
        Usuario.usuario == datos.usuario,
        Usuario.id != usuario_id
    ).first()

    if usuario_existente:
        raise ErrorCampo("usuario", "El nombre de usuario ya existe")

    email_existente = db.query(Usuario).filter(
        Usuario.email == datos.email,
        Usuario.id != usuario_id
    ).first()

    if email_existente:
        raise ErrorCampo(
            "email",
            "El correo electrónico ya está registrado"
        )

    validar_datos_alumno(datos)

    # El rol que quedara guardado: el nuevo si se envio, o el actual.
    rol_final = datos.rol if datos.rol is not None else usuario.rol

    if (
        datos.tipo_persona == TipoPersona.ALUMNO
        and rol_final == RolUsuario.ADMINISTRADOR
    ):
        raise ErrorCampo(
            "rol",
            "Un alumno no puede tener el rol Administrador."
        )

    validar_ci_unica(db, datos.ci, usuario.persona_id)

    es_cuenta_propia = usuario.id == admin.id

    # Un administrador no puede quitarse a si mismo el acceso al sistema.
    if es_cuenta_propia:
        if datos.rol is not None and datos.rol != usuario.rol:
            raise HTTPException(
                status_code=400,
                detail="No puedes cambiar tu propio rol"
            )

        if datos.estado is not None and datos.estado != usuario.estado:
            raise HTTPException(
                status_code=400,
                detail="No puedes cambiar tu propio estado"
            )

    persona = usuario.persona

    usuario.usuario = datos.usuario
    usuario.email = datos.email

    persona.nombre_completo = datos.nombre_completo
    persona.ci = datos.ci
    persona.tipo_persona = datos.tipo_persona
    persona.carrera = datos.carrera
    persona.curso = datos.curso

    # Si cambia el rol o el estado, se cierran las sesiones abiertas de ese
    # usuario para que vuelva a iniciar sesion con los datos nuevos. Todo se
    # guarda junto en un unico COMMIT.
    cerrar_sesiones = False
    reservas_canceladas = 0

    if datos.rol is not None and datos.rol != usuario.rol:
        print(
            f"[ROL] {admin.usuario} cambio el rol de {usuario.usuario}: "
            f"{usuario.rol.value} -> {datos.rol.value}"
        )

        usuario.rol = datos.rol
        cerrar_sesiones = True

    if datos.estado is not None and datos.estado != usuario.estado:
        usuario.estado = datos.estado

        if datos.estado == EstadoUsuario.INACTIVO:
            print(f"[BAJA LOGICA] {admin.usuario} dio de baja a {usuario.usuario}")
            cerrar_sesiones = True
            reservas_canceladas = cancelar_pendientes_por_baja(
                db, usuario, admin
            )
        else:
            print(f"[BAJA LOGICA] {admin.usuario} reactivo a {usuario.usuario}")

    if cerrar_sesiones and not es_cuenta_propia:
        sesiones_cerradas = cerrar_sesiones_usuario(
            db,
            usuario.id,
            "baja"
            if usuario.estado == EstadoUsuario.INACTIVO
            else "cuenta_modificada"
        )

        print(f"[SESIONES] cerradas de {usuario.usuario}: {sesiones_cerradas}")

    db.commit()
    db.refresh(usuario)

    return {
        "mensaje": "Usuario modificado correctamente",
        "reservas_canceladas": reservas_canceladas,
        "usuario": usuario.usuario,
        "email": usuario.email,
        "rol": usuario.rol.value,
        "estado": usuario.estado.value,
        "persona": {
            "id": persona.id,
            "nombre_completo": persona.nombre_completo,
            "ci": persona.ci,
            "tipo_persona": persona.tipo_persona.value,
            "carrera": persona.carrera,
            "curso": persona.curso
        }
    }


@app.patch("/usuarios/{usuario_id}/estado")
def cambiar_estado_usuario(
    usuario_id: int,
    datos: CambiarEstadoRequest,
    db: Session = Depends(get_db),
    admin: Usuario = Depends(solo_admin)
):
    usuario = db.query(Usuario).filter(
        Usuario.id == usuario_id
    ).first()

    if not usuario:
        raise HTTPException(
            status_code=404,
            detail="Usuario no encontrado"
        )

    if usuario.id == admin.id and datos.estado != EstadoUsuario.ACTIVO:
        raise HTTPException(
            status_code=400,
            detail="No puedes inactivar tu propia cuenta"
        )

    if usuario.estado == datos.estado:
        situacion = (
            "activo"
            if datos.estado == EstadoUsuario.ACTIVO
            else "inactivo"
        )

        raise HTTPException(
            status_code=400,
            detail=f"El usuario ya se encuentra {situacion}"
        )

    # Baja logica: el usuario y su persona NO se borran, solo cambia el estado.
    # El cambio de estado y el cierre de sus sesiones se guardan juntos.
    usuario.estado = datos.estado

    if datos.estado == EstadoUsuario.INACTIVO:
        sesiones_cerradas = cerrar_sesiones_usuario(
            db, usuario.id, "baja"
        )

        print(
            f"[BAJA LOGICA] {admin.usuario} dio de baja a {usuario.usuario}; "
            f"sesiones cerradas: {sesiones_cerradas}"
        )

        cancelar_pendientes_por_baja(db, usuario, admin)

        mensaje = "Usuario dado de baja correctamente"
    else:
        print(f"[BAJA LOGICA] {admin.usuario} reactivo a {usuario.usuario}")

        mensaje = "Usuario reactivado correctamente"

    db.commit()
    db.refresh(usuario)

    return {
        "mensaje": mensaje,
        "usuario": usuario.usuario,
        "estado": usuario.estado.value
    }


@app.put("/usuarios/{usuario_id}/password")
def cambiar_password_usuario(
    usuario_id: int,
    datos: CambiarPasswordUsuarioRequest,
    db: Session = Depends(get_db),
    admin: Usuario = Depends(solo_admin)
):
    usuario = db.query(Usuario).filter(
        Usuario.id == usuario_id
    ).first()

    if not usuario:
        raise HTTPException(
            status_code=404,
            detail="Usuario no encontrado"
        )

    usuario.password = hash_password(datos.nueva_password)

    # La cuenta queda desbloqueada y sin codigos de recuperacion pendientes.
    usuario.intentos_fallidos = 0
    usuario.bloqueado_hasta = None
    usuario.reset_token = None
    usuario.reset_token_expira = None

    # Si cambia la clave de otra persona, se cierran sus sesiones abiertas
    # para que ingrese con la nueva. La sesion del propio administrador se
    # conserva.
    sesiones_cerradas = 0

    if usuario.id != admin.id:
        sesiones_cerradas = cerrar_sesiones_usuario(
            db, usuario.id, "password_admin"
        )

    db.commit()

    print(
        f"[PASSWORD] {admin.usuario} cambio la contrasena de "
        f"{usuario.usuario}; sesiones cerradas: {sesiones_cerradas}"
    )

    return {"mensaje": "Contraseña actualizada correctamente"}


@app.delete("/usuarios/{usuario_id}")
def eliminar_usuario(
    usuario_id: int,
    db: Session = Depends(get_db),
    admin: Usuario = Depends(solo_admin)
):
    # Eliminacion DEFINITIVA: solo si el usuario nunca hizo nada en el
    # sistema. Si ya tiene actividad, se debe usar la baja logica (INACTIVO).
    usuario = db.query(Usuario).filter(
        Usuario.id == usuario_id
    ).first()

    if not usuario:
        raise HTTPException(
            status_code=404,
            detail="Usuario no encontrado"
        )

    if usuario.id == admin.id:
        raise HTTPException(
            status_code=400,
            detail="No puedes eliminar tu propia cuenta"
        )

    reservas = db.query(Reserva).filter(
        Reserva.solicitante_id == usuario.id
    ).count()

    if reservas > 0:
        raise HTTPException(
            status_code=409,
            detail=(
                f"No se puede eliminar: el usuario tiene {reservas} "
                "reserva(s) registrada(s). Puedes inactivar su cuenta "
                "desde Editar para conservar su historial."
            )
        )

    # Un administrador que ya evaluo o canceló reservas tampoco se borra,
    # porque su nombre queda en el historial de esas reservas.
    actuaciones = db.query(Reserva).filter(
        Reserva.responsable_id == usuario.id
    ).count() + db.query(HistorialCambio).filter(
        HistorialCambio.usuario_id == usuario.id
    ).count()

    if actuaciones > 0:
        raise HTTPException(
            status_code=409,
            detail=(
                "No se puede eliminar: el usuario ya participo en el "
                "historial de reservas. Puedes inactivar su cuenta desde "
                "Editar."
            )
        )

    nombre_usuario = usuario.usuario
    persona = usuario.persona

    try:
        cerrar_sesiones_usuario(db, usuario.id, "eliminada")
        db.delete(usuario)
        db.flush()

        if persona is not None:
            db.delete(persona)

        db.commit()
    except IntegrityError:
        db.rollback()

        raise HTTPException(
            status_code=409,
            detail=(
                "No se puede eliminar: el usuario tiene datos asociados. "
                "Puedes inactivar su cuenta desde Editar."
            )
        )

    print(f"[ELIMINACION] {admin.usuario} elimino definitivamente a {nombre_usuario}")

    return {"mensaje": "Usuario eliminado definitivamente"}


def representar_recurso(recurso: Recurso) -> dict:
    return {
        "id": recurso.id,
        "codigo_inventario": recurso.codigo_inventario,
        "nombre": recurso.nombre,
        "tipo_recurso": recurso.tipo_recurso.value,
        "ubicacion": recurso.ubicacion,
        "descripcion": recurso.descripcion,
        "estado": recurso.estado.value
    }


@app.post("/recursos", status_code=201)
def crear_recurso(
    datos: CrearRecursoRequest,
    db: Session = Depends(get_db),
    admin: Usuario = Depends(solo_admin)
):
    codigo_existente = db.query(Recurso).filter(
        Recurso.codigo_inventario == datos.codigo_inventario
    ).first()

    if codigo_existente:
        raise ErrorCampo(
            "codigo_inventario",
            "El código de inventario ya existe"
        )

    recurso = Recurso(
        codigo_inventario=datos.codigo_inventario,
        nombre=datos.nombre,
        tipo_recurso=datos.tipo_recurso,
        ubicacion=datos.ubicacion,
        descripcion=datos.descripcion,
        estado=datos.estado
    )

    db.add(recurso)
    db.commit()
    db.refresh(recurso)

    print(
        f"[RECURSO] {admin.usuario} registro el recurso "
        f"{recurso.codigo_inventario} ({recurso.nombre})"
    )

    return {
        "mensaje": "Recurso registrado correctamente",
        **representar_recurso(recurso)
    }


@app.get("/recursos")
def listar_recursos(
    db: Session = Depends(get_db),
    admin: Usuario = Depends(solo_admin)
):
    recursos = db.query(Recurso).order_by(Recurso.id).all()

    return [representar_recurso(recurso) for recurso in recursos]


@app.get("/recursos/disponibles")
def listar_recursos_disponibles(
    db: Session = Depends(get_db),
    sesion: Sesion = Depends(sesion_valida)
):
    # A diferencia de GET /recursos (solo administradores, lista completa
    # para mantenimiento), este endpoint lo usa cualquier usuario autenticado
    # para elegir un recurso al solicitar una reserva: solo los disponibles.
    recursos = db.query(Recurso).filter(
        Recurso.estado == EstadoRecurso.DISPONIBLE
    ).order_by(Recurso.nombre).all()

    return [representar_recurso(recurso) for recurso in recursos]


@app.put("/recursos/{recurso_id}")
def modificar_recurso(
    recurso_id: int,
    datos: ModificarRecursoRequest,
    db: Session = Depends(get_db),
    admin: Usuario = Depends(solo_admin)
):
    recurso = db.query(Recurso).filter(
        Recurso.id == recurso_id
    ).first()

    if not recurso:
        raise HTTPException(
            status_code=404,
            detail="Recurso no encontrado"
        )

    recurso.nombre = datos.nombre
    recurso.tipo_recurso = datos.tipo_recurso
    recurso.ubicacion = datos.ubicacion
    recurso.descripcion = datos.descripcion

    if datos.estado != recurso.estado:
        print(
            f"[RECURSO] {admin.usuario} cambio el estado de "
            f"{recurso.codigo_inventario}: "
            f"{recurso.estado.value} -> {datos.estado.value}"
        )

    recurso.estado = datos.estado

    db.commit()
    db.refresh(recurso)

    return {
        "mensaje": "Recurso modificado correctamente",
        **representar_recurso(recurso)
    }


@app.patch("/recursos/{recurso_id}/estado")
def cambiar_estado_recurso(
    recurso_id: int,
    datos: CambiarEstadoRecursoRequest,
    db: Session = Depends(get_db),
    admin: Usuario = Depends(solo_admin)
):
    recurso = db.query(Recurso).filter(
        Recurso.id == recurso_id
    ).first()

    if not recurso:
        raise HTTPException(
            status_code=404,
            detail="Recurso no encontrado"
        )

    if recurso.estado == datos.estado:
        situacion = (
            "disponible"
            if datos.estado == EstadoRecurso.DISPONIBLE
            else "no disponible"
        )

        raise HTTPException(
            status_code=400,
            detail=f"El recurso ya se encuentra {situacion}"
        )

    # Baja logica: el recurso no se borra, solo cambia su estado. Asi
    # conserva el historial de reservas que se le asocien mas adelante.
    recurso.estado = datos.estado

    if datos.estado == EstadoRecurso.NO_DISPONIBLE:
        print(
            f"[BAJA LOGICA] {admin.usuario} dio de baja el recurso "
            f"{recurso.codigo_inventario}"
        )
        mensaje = "Recurso dado de baja correctamente"
    else:
        print(
            f"[BAJA LOGICA] {admin.usuario} reactivo el recurso "
            f"{recurso.codigo_inventario}"
        )
        mensaje = "Recurso reactivado correctamente"

    db.commit()
    db.refresh(recurso)

    return {
        "mensaje": mensaje,
        **representar_recurso(recurso)
    }


# Paraguay usa UTC-3 todo el año (sin horario de verano) desde octubre de
# 2024. Las fechas y horas de las reservas las escribe el usuario en hora
# de Paraguay, pero el servidor de Render corre en UTC: por eso la hora
# "actual" para comparar contra una reserva se calcula con esta funcion y
# no con datetime.now().
ZONA_PARAGUAY = timezone(timedelta(hours=-3))


def ahora_local() -> datetime:
    return datetime.now(ZONA_PARAGUAY).replace(tzinfo=None)


# Estados en los que una reserva ocupa el recurso en su horario (una reserva
# ya ENTREGADA sigue ocupandolo hasta que se devuelve).
ESTADOS_QUE_OCUPAN = (EstadoReserva.APROBADA, EstadoReserva.ENTREGADA)

# Plazo para que el SOLICITANTE cancele una reserva ya APROBADA (observacion
# del profesor: "poner un tiempo maximo para cancelar"):
#  - se puede cancelar hasta 2 horas antes de la hora de inicio, sin importar
#    con cuanta anticipacion o a que hora se hizo la reserva.
#  - si al crearla ya faltaba menos de 2 horas para el inicio, se puede
#    cancelar durante 10 minutos despues de haberla solicitado.
# Las solicitudes PENDIENTES no ocupan el recurso: se pueden cancelar sin plazo.
# El administrador no tiene este limite: puede corregir (rechazar) una
# aprobacion hasta la hora de inicio.
CANCELACION_HORAS_ANTES = 2
CANCELACION_GRACIA_MINUTOS = 10


def ventana_correccion_abierta(reserva: Reserva) -> bool:
    """
    Una aprobacion o un rechazo se puede corregir (revertir al estado
    contrario) solo mientras la reserva todavia no llego a su hora de
    inicio. Una vez que arranco el horario reservado ya no tiene sentido
    revertir la decision.
    """
    limite = datetime.combine(reserva.fecha, reserva.hora_inicio)
    return ahora_local() < limite


def solicitud_vencida(reserva: Reserva) -> bool:
    """
    Una solicitud PENDIENTE esta vencida cuando ya paso su hora de fin sin
    que un administrador la aprobara o rechazara. Sigue figurando como
    PENDIENTE, pero ya no es valida: hay que volver a solicitarla.
    """
    if reserva.estado != EstadoReserva.PENDIENTE:
        return False

    fin = datetime.combine(reserva.fecha, reserva.hora_fin)

    return ahora_local() >= fin


def fecha_solicitud_local(reserva: Reserva) -> datetime:
    """fecha_solicitud se guarda en UTC: se pasa a la hora de Paraguay."""
    return reserva.fecha_solicitud + ZONA_PARAGUAY.utcoffset(None)


def limite_cancelacion(reserva: Reserva) -> datetime:
    """
    Ultimo momento en que el solicitante puede cancelar una reserva
    APROBADA (ver CANCELACION_*). Nunca es posterior a la hora de inicio.
    """
    inicio = datetime.combine(reserva.fecha, reserva.hora_inicio)
    creada = fecha_solicitud_local(reserva)

    plazo = inicio - timedelta(hours=CANCELACION_HORAS_ANTES)
    gracia = min(
        creada + timedelta(minutes=CANCELACION_GRACIA_MINUTOS),
        inicio
    )

    return max(plazo, gracia)


def solicitante_puede_cancelar(reserva: Reserva) -> bool:
    if reserva.estado == EstadoReserva.PENDIENTE:
        return not solicitud_vencida(reserva)

    if reserva.estado == EstadoReserva.APROBADA:
        return ahora_local() <= limite_cancelacion(reserva)

    return False


def segundos_para_entrega(reserva: Reserva) -> int | None:
    """
    Si la reserva esta APROBADA, es de hoy y todavia no llego su hora de
    inicio, devuelve cuantos segundos faltan para poder entregar el recurso.
    En cualquier otro caso devuelve None.
    """
    if reserva.estado != EstadoReserva.APROBADA:
        return None

    ahora = ahora_local()

    if reserva.fecha != ahora.date():
        return None

    inicio = datetime.combine(reserva.fecha, reserva.hora_inicio)
    faltan = (inicio - ahora).total_seconds()

    return int(math.ceil(faltan)) if faltan > 0 else None


def representar_reserva(reserva: Reserva) -> dict:
    solicitante = reserva.solicitante
    persona = solicitante.persona

    return {
        "id": reserva.id,
        "solicitante_id": reserva.solicitante_id,
        "solicitante_usuario": solicitante.usuario,
        "solicitante_nombre": persona.nombre_completo,
        "solicitante_tipo_persona": persona.tipo_persona.value,
        "solicitante_email": solicitante.email,
        "recurso_id": reserva.recurso_id,
        "recurso_nombre": reserva.recurso.nombre,
        "recurso_codigo_inventario": reserva.recurso.codigo_inventario,
        "recurso_ubicacion": reserva.recurso.ubicacion,
        "recurso_estado": reserva.recurso.estado.value,
        "fecha": reserva.fecha.isoformat(),
        "hora_inicio": reserva.hora_inicio.strftime("%H:%M"),
        "hora_fin": reserva.hora_fin.strftime("%H:%M"),
        "motivo": reserva.motivo,
        "estado": reserva.estado.value,
        "fecha_solicitud": reserva.fecha_solicitud.isoformat() + "Z",
        "observacion_administrativa": reserva.observacion_administrativa,
        "responsable_usuario": (
            reserva.responsable.usuario if reserva.responsable else None
        ),
        "fecha_entrega": (
            reserva.fecha_entrega.isoformat() + "Z"
            if reserva.fecha_entrega else None
        ),
        "fecha_devolucion": (
            reserva.fecha_devolucion.isoformat() + "Z"
            if reserva.fecha_devolucion else None
        ),
        # El recurso solo se puede entregar el dia de la reserva, a partir de
        # la hora de inicio y mientras la reserva este aprobada; solo se
        # puede devolver lo entregado.
        "puede_entregar": (
            reserva.estado == EstadoReserva.APROBADA
            and reserva.fecha == ahora_local().date()
            and segundos_para_entrega(reserva) is None
        ),
        # Si es de hoy pero todavia no es la hora de retiro: segundos que
        # faltan (el frontend muestra el boton deshabilitado hasta entonces).
        "segundos_para_entrega": segundos_para_entrega(reserva),
        "puede_devolver": reserva.estado == EstadoReserva.ENTREGADA,
        # Cancelacion por parte del solicitante (ver CANCELACION_*).
        "puede_cancelar": solicitante_puede_cancelar(reserva),
        "cancelar_hasta": (
            limite_cancelacion(reserva).strftime("%d/%m/%Y %H:%M")
            if reserva.estado == EstadoReserva.APROBADA else None
        ),
        # True si es una solicitud PENDIENTE a la que ya le paso la hora de
        # fin sin que se evaluara: no se puede aprobar ni rechazar.
        "vencida": solicitud_vencida(reserva),
        # True si esta reserva ya fue aprobada o rechazada pero el
        # administrador todavia puede corregir esa decision (ver
        # ventana_correccion_abierta). El frontend usa este campo para
        # decidir si muestra el boton de "Corregir decision".
        "puede_corregir": (
            reserva.estado in (EstadoReserva.APROBADA, EstadoReserva.RECHAZADA)
            and ventana_correccion_abierta(reserva)
        )
    }


def registrar_historial(
    db: Session,
    reserva: Reserva,
    usuario_id: int,
    accion: AccionHistorial,
    estado_anterior: str | None,
    estado_nuevo: str,
    observaciones: str | None
) -> None:
    db.add(HistorialCambio(
        reserva_id=reserva.id,
        usuario_id=usuario_id,
        accion=accion,
        estado_anterior=estado_anterior,
        estado_nuevo=estado_nuevo,
        observaciones=observaciones,
        fecha_hora=ahora_utc()
    ))


def cancelar_pendientes_por_baja(
    db: Session,
    usuario: Usuario,
    admin: Usuario
) -> int:
    """
    Cuando un administrador inactiva a un solicitante, sus solicitudes
    PENDIENTES pasan a CANCELADA (nadie las va a usar) y cada una queda
    registrada en el historial. Las reservas APROBADAS no se tocan.
    """
    pendientes = db.query(Reserva).filter(
        Reserva.solicitante_id == usuario.id,
        Reserva.estado == EstadoReserva.PENDIENTE
    ).all()

    motivo = (
        "Cancelada automáticamente: la cuenta del solicitante fue "
        "inactivada por un administrador."
    )

    for reserva in pendientes:
        reserva.estado = EstadoReserva.CANCELADA
        reserva.responsable_id = admin.id
        reserva.observacion_administrativa = motivo

        registrar_historial(
            db,
            reserva,
            admin.id,
            AccionHistorial.CANCELACION,
            EstadoReserva.PENDIENTE.value,
            EstadoReserva.CANCELADA.value,
            motivo
        )

    if pendientes:
        print(
            f"[BAJA LOGICA] solicitudes pendientes canceladas de "
            f"{usuario.usuario}: {len(pendientes)}"
        )

    return len(pendientes)


MOTIVO_NO_RETIRADA = (
    "Cancelada automáticamente: la reserva no fue retirada en el horario "
    "reservado."
)


def finalizar_reservas_vencidas(db: Session) -> int:
    """
    Pasa a CANCELADA toda reserva APROBADA que nunca fue entregada y cuyo
    horario ya termino (la fecha es anterior a hoy, o es hoy y la hora de
    fin ya paso): nadie retiro el recurso. Deja una entrada VENCIMIENTO en
    el historial por cada una. Las reservas ENTREGADAS no se tocan: siguen
    abiertas hasta que se registre su devolucion.

    Las solicitudes PENDIENTES que nadie evaluo NO se cancelan: siguen
    PENDIENTES, pero cuando pasa su hora de fin quedan "vencidas" (ver
    solicitud_vencida()): ya no se pueden aprobar ni rechazar.

    Se llama al principio de los endpoints que listan reservas, historial
    y metricas, asi los datos siempre salen al dia sin necesitar un
    proceso programado (el servidor gratuito de Render se duerme).
    """
    ahora = ahora_local()

    vencidas = db.query(Reserva).filter(
        Reserva.estado == EstadoReserva.APROBADA,
        or_(
            Reserva.fecha < ahora.date(),
            and_(
                Reserva.fecha == ahora.date(),
                Reserva.hora_fin <= ahora.time()
            )
        )
    ).with_for_update(skip_locked=True).all()

    for reserva in vencidas:
        reserva.estado = EstadoReserva.CANCELADA
        reserva.observacion_administrativa = MOTIVO_NO_RETIRADA

        # Sin usuario real que ejecute la accion: se atribuye al
        # administrador que aprobo la reserva (o al solicitante si no
        # hubiera responsable).
        registrar_historial(
            db,
            reserva,
            reserva.responsable_id or reserva.solicitante_id,
            AccionHistorial.VENCIMIENTO,
            EstadoReserva.APROBADA.value,
            EstadoReserva.CANCELADA.value,
            "Cancelación automática: terminó el horario reservado "
            f"({reserva.hora_fin.strftime('%H:%M')}) y el recurso no fue "
            "retirado"
        )

    if vencidas:
        db.commit()

    return len(vencidas)


def representar_historial(item: HistorialCambio) -> dict:
    usuario = item.usuario
    persona = usuario.persona
    reserva = item.reserva

    return {
        "id": item.id,
        "reserva_id": item.reserva_id,
        "recurso_nombre": reserva.recurso.nombre if reserva else None,
        "usuario_usuario": usuario.usuario,
        "usuario_nombre": persona.nombre_completo,
        "usuario_tipo_persona": persona.tipo_persona.value,
        "accion": item.accion.value,
        "estado_anterior": item.estado_anterior,
        "estado_nuevo": item.estado_nuevo,
        "observaciones": item.observaciones,
        "fecha_hora": item.fecha_hora.isoformat() + "Z"
    }


@app.post("/reservas", status_code=201)
def crear_reserva(
    datos: CrearReservaRequest,
    db: Session = Depends(get_db),
    sesion: Sesion = Depends(sesion_valida)
):
    solicitante = sesion.usuario

    recurso = db.query(Recurso).filter(
        Recurso.id == datos.recurso_id
    ).first()

    if not recurso:
        raise ErrorCampo("recurso_id", "El recurso seleccionado no existe")

    if recurso.estado != EstadoRecurso.DISPONIBLE:
        raise ErrorCampo(
            "recurso_id",
            "El recurso seleccionado no está disponible"
        )

    ahora = ahora_local()

    if datos.fecha < ahora.date():
        raise ErrorCampo("fecha", "La fecha no puede ser anterior a hoy")

    # Si la reserva es para hoy, la hora de inicio tampoco puede ser una
    # hora que ya paso.
    if datos.fecha == ahora.date() and datos.hora_inicio < ahora.time():
        raise ErrorCampo(
            "hora_inicio",
            "La hora de inicio no puede ser anterior a la hora actual"
        )

    if datos.hora_fin <= datos.hora_inicio:
        raise ErrorCampo(
            "hora_fin",
            "La hora de fin debe ser posterior a la hora de inicio"
        )

    # Solo se bloquea contra reservas ya APROBADAS del mismo recurso y
    # fecha. Dos solicitudes PENDIENTES pueden superponerse: el
    # administrador decide cual aprobar en "Estado de reservas", que
    # vuelve a chequear la superposicion al momento de aprobar.
    superposicion = db.query(Reserva).filter(
        Reserva.recurso_id == datos.recurso_id,
        Reserva.fecha == datos.fecha,
        Reserva.estado.in_(ESTADOS_QUE_OCUPAN),
        Reserva.hora_inicio < datos.hora_fin,
        Reserva.hora_fin > datos.hora_inicio
    ).first()

    if superposicion:
        raise ErrorCampo(
            "hora_inicio",
            "El recurso ya tiene una reserva aprobada en ese horario"
        )

    reserva = Reserva(
        solicitante_id=solicitante.id,
        recurso_id=datos.recurso_id,
        fecha=datos.fecha,
        hora_inicio=datos.hora_inicio,
        hora_fin=datos.hora_fin,
        motivo=datos.motivo,
        estado=EstadoReserva.PENDIENTE,
        fecha_solicitud=ahora_utc()
    )

    db.add(reserva)
    # flush (sin commit todavia) para que reserva.id quede asignado y se
    # pueda usar como referencia en el historial, dentro de la misma
    # transaccion.
    db.flush()

    registrar_historial(
        db,
        reserva,
        solicitante.id,
        AccionHistorial.CREACION,
        None,
        EstadoReserva.PENDIENTE.value,
        datos.motivo
    )

    db.commit()
    db.refresh(reserva)

    print(
        f"[RESERVA] {solicitante.usuario} solicito la reserva de "
        f"{recurso.codigo_inventario} para el {reserva.fecha} "
        f"{reserva.hora_inicio}-{reserva.hora_fin}"
    )

    return {
        "mensaje": "Solicitud de reserva enviada correctamente",
        **representar_reserva(reserva)
    }


@app.get("/reservas")
def listar_reservas(
    db: Session = Depends(get_db),
    admin: Usuario = Depends(solo_admin)
):
    finalizar_reservas_vencidas(db)

    reservas = db.query(Reserva).order_by(Reserva.id).all()

    return [representar_reserva(reserva) for reserva in reservas]


@app.patch("/reservas/{reserva_id}/estado")
def evaluar_reserva(
    reserva_id: int,
    datos: EvaluarReservaRequest,
    db: Session = Depends(get_db),
    admin: Usuario = Depends(solo_admin)
):
    finalizar_reservas_vencidas(db)

    reserva = db.query(Reserva).filter(
        Reserva.id == reserva_id
    ).first()

    if not reserva:
        raise HTTPException(
            status_code=404,
            detail="Reserva no encontrada"
        )

    if solicitud_vencida(reserva):
        raise HTTPException(
            status_code=400,
            detail=(
                "No se puede evaluar: la solicitud no fue evaluada a "
                "tiempo y ya pasó su fecha y hora de fin. El solicitante "
                "debe volver a solicitarla."
            )
        )

    # Una reserva CANCELADA, ENTREGADA o DEVUELTA ya no se evalua ni se
    # puede tocar. PENDIENTE es la evaluacion normal. APROBADA/RECHAZADA
    # significa que ya fue evaluada antes: solo se permite seguir si es
    # para corregir esa decision (es_correccion).
    es_correccion = reserva.estado in (
        EstadoReserva.APROBADA, EstadoReserva.RECHAZADA
    )

    if reserva.estado not in (
        EstadoReserva.PENDIENTE,
        EstadoReserva.APROBADA,
        EstadoReserva.RECHAZADA
    ):
        raise HTTPException(
            status_code=400,
            detail="Esta solicitud no se puede evaluar ni corregir"
        )

    if es_correccion and not ventana_correccion_abierta(reserva):
        raise HTTPException(
            status_code=400,
            detail=(
                "No se puede corregir: la hora de inicio de la reserva "
                "ya pasó."
            )
        )

    if datos.estado not in (EstadoReserva.APROBADA, EstadoReserva.RECHAZADA):
        raise HTTPException(
            status_code=400,
            detail="El estado de la evaluación debe ser APROBADA o RECHAZADA"
        )

    if es_correccion and datos.estado == reserva.estado:
        raise HTTPException(
            status_code=400,
            detail="La solicitud ya se encuentra en ese estado"
        )

    if (
        datos.estado == EstadoReserva.RECHAZADA
        and not datos.observacion_administrativa
    ):
        raise ErrorCampo(
            "observacion_administrativa",
            "Indica el motivo del rechazo"
        )

    # Al corregir (en cualquiera de los dos sentidos) siempre hay que
    # explicar por que se revierte la decision anterior, aunque al
    # aprobar por primera vez la observacion sea opcional.
    if es_correccion and not datos.observacion_administrativa:
        raise ErrorCampo(
            "observacion_administrativa",
            "Indica el motivo de la corrección"
        )

    if datos.estado == EstadoReserva.APROBADA:
        # Vuelve a chequear la superposicion: puede haber otra solicitud
        # que se aprobo despues de que esta se creo (o mientras esta
        # estaba rechazada, si es una correccion).
        superposicion = db.query(Reserva).filter(
            Reserva.id != reserva.id,
            Reserva.recurso_id == reserva.recurso_id,
            Reserva.fecha == reserva.fecha,
            Reserva.estado.in_(ESTADOS_QUE_OCUPAN),
            Reserva.hora_inicio < reserva.hora_fin,
            Reserva.hora_fin > reserva.hora_inicio
        ).first()

        if superposicion:
            raise HTTPException(
                status_code=400,
                detail=(
                    "No se puede aprobar: el recurso ya tiene otra reserva "
                    "aprobada que se superpone con este horario."
                )
            )

    estado_anterior = reserva.estado.value

    reserva.estado = datos.estado
    reserva.observacion_administrativa = datos.observacion_administrativa
    reserva.responsable_id = admin.id

    if es_correccion:
        accion = AccionHistorial.CORRECCION
    elif datos.estado == EstadoReserva.APROBADA:
        accion = AccionHistorial.APROBACION
    else:
        accion = AccionHistorial.RECHAZO

    registrar_historial(
        db,
        reserva,
        admin.id,
        accion,
        estado_anterior,
        datos.estado.value,
        datos.observacion_administrativa
    )

    db.commit()
    db.refresh(reserva)

    print(
        f"[RESERVA] {admin.usuario} "
        f"{'corrigio la decision sobre' if es_correccion else 'evaluo'} "
        f"la reserva #{reserva.id} -> {datos.estado.value} "
        f"({reserva.recurso.codigo_inventario})"
    )

    if es_correccion:
        mensaje = (
            "Corrección registrada: la solicitud ahora está aprobada"
            if datos.estado == EstadoReserva.APROBADA
            else "Corrección registrada: la solicitud ahora está rechazada"
        )
    else:
        mensaje = (
            "Solicitud aprobada correctamente"
            if datos.estado == EstadoReserva.APROBADA
            else "Solicitud rechazada correctamente"
        )

    return {
        "mensaje": mensaje,
        **representar_reserva(reserva)
    }


@app.patch("/reservas/{reserva_id}/entregar")
def entregar_reserva(
    reserva_id: int,
    datos: RegistroEntregaRequest,
    db: Session = Depends(get_db),
    admin: Usuario = Depends(solo_admin)
):
    finalizar_reservas_vencidas(db)

    reserva = db.query(Reserva).filter(
        Reserva.id == reserva_id
    ).with_for_update().first()

    if not reserva:
        raise HTTPException(
            status_code=404,
            detail="Reserva no encontrada"
        )

    if reserva.estado != EstadoReserva.APROBADA:
        raise HTTPException(
            status_code=400,
            detail="Solo se puede entregar una reserva que esté aprobada"
        )

    ahora = ahora_local()
    hoy = ahora.date()

    if reserva.fecha != hoy:
        raise HTTPException(
            status_code=400,
            detail=(
                "La entrega solo se puede registrar el día de la reserva "
                f"({reserva.fecha.strftime('%d/%m/%Y')})."
            )
        )

    if ahora.time() < reserva.hora_inicio:
        raise HTTPException(
            status_code=400,
            detail=(
                "Todavía no es la hora de retiro: la entrega se puede "
                "registrar a partir de las "
                f"{reserva.hora_inicio.strftime('%H:%M')}."
            )
        )

    estado_anterior = reserva.estado.value

    reserva.estado = EstadoReserva.ENTREGADA
    reserva.fecha_entrega = ahora_utc()

    registrar_historial(
        db,
        reserva,
        admin.id,
        AccionHistorial.ENTREGA,
        estado_anterior,
        EstadoReserva.ENTREGADA.value,
        datos.observaciones
    )

    db.commit()
    db.refresh(reserva)

    print(
        f"[ENTREGA] {admin.usuario} entrego la reserva #{reserva.id} "
        f"({reserva.recurso.codigo_inventario})"
    )

    return {
        "mensaje": "Entrega registrada correctamente",
        **representar_reserva(reserva)
    }


@app.patch("/reservas/{reserva_id}/devolver")
def devolver_reserva(
    reserva_id: int,
    datos: RegistroEntregaRequest,
    db: Session = Depends(get_db),
    admin: Usuario = Depends(solo_admin)
):
    finalizar_reservas_vencidas(db)

    reserva = db.query(Reserva).filter(
        Reserva.id == reserva_id
    ).with_for_update().first()

    if not reserva:
        raise HTTPException(
            status_code=404,
            detail="Reserva no encontrada"
        )

    if reserva.estado != EstadoReserva.ENTREGADA:
        raise HTTPException(
            status_code=400,
            detail="Solo se puede registrar la devolución de una reserva entregada"
        )

    estado_anterior = reserva.estado.value

    reserva.estado = EstadoReserva.DEVUELTA
    reserva.fecha_devolucion = ahora_utc()

    registrar_historial(
        db,
        reserva,
        admin.id,
        AccionHistorial.DEVOLUCION,
        estado_anterior,
        EstadoReserva.DEVUELTA.value,
        datos.observaciones
    )

    db.commit()
    db.refresh(reserva)

    print(
        f"[DEVOLUCION] {admin.usuario} registro la devolucion de la "
        f"reserva #{reserva.id} ({reserva.recurso.codigo_inventario})"
    )

    return {
        "mensaje": "Devolución registrada correctamente",
        **representar_reserva(reserva)
    }


@app.get("/reservas/mias")
def listar_mis_reservas(
    db: Session = Depends(get_db),
    sesion: Sesion = Depends(sesion_valida)
):
    finalizar_reservas_vencidas(db)

    reservas = db.query(Reserva).filter(
        Reserva.solicitante_id == sesion.usuario.id
    ).order_by(Reserva.id).all()

    return [representar_reserva(reserva) for reserva in reservas]


@app.get("/dashboard/metricas")
def obtener_metricas_dashboard(
    db: Session = Depends(get_db),
    usuario: Usuario = Depends(usuario_actual)
):
    finalizar_reservas_vencidas(db)

    # Administrador: metricas de todas las reservas del sistema.
    # Solicitante: metricas solo de sus propias reservas.
    consulta = db.query(Reserva)

    if usuario.rol != RolUsuario.ADMINISTRADOR:
        consulta = consulta.filter(Reserva.solicitante_id == usuario.id)

    conteos_por_estado = dict(
        consulta.with_entities(
            Reserva.estado, func.count(Reserva.id)
        ).group_by(Reserva.estado).all()
    )

    def contar(estado: EstadoReserva) -> int:
        return conteos_por_estado.get(estado, 0)

    return {
        "total": sum(conteos_por_estado.values()),
        "pendientes": contar(EstadoReserva.PENDIENTE),
        "aprobadas": contar(EstadoReserva.APROBADA),
        "canceladas": contar(EstadoReserva.CANCELADA),
        "entregadas": contar(EstadoReserva.ENTREGADA),
        "devueltas": contar(EstadoReserva.DEVUELTA),
    }


@app.patch("/reservas/{reserva_id}/cancelar")
def cancelar_reserva(
    reserva_id: int,
    datos: CancelarReservaRequest,
    db: Session = Depends(get_db),
    sesion: Sesion = Depends(sesion_valida)
):
    reserva = db.query(Reserva).filter(
        Reserva.id == reserva_id
    ).first()

    if not reserva:
        raise HTTPException(
            status_code=404,
            detail="Reserva no encontrada"
        )

    if reserva.solicitante_id != sesion.usuario.id:
        raise HTTPException(
            status_code=403,
            detail="No puedes cancelar una reserva que no es tuya"
        )

    if reserva.estado not in (EstadoReserva.PENDIENTE, EstadoReserva.APROBADA):
        raise HTTPException(
            status_code=400,
            detail=(
                "Solo se pueden cancelar solicitudes pendientes o reservas "
                "aprobadas que todavía no fueron entregadas"
            )
        )

    if not solicitante_puede_cancelar(reserva):
        if reserva.estado == EstadoReserva.APROBADA:
            limite = limite_cancelacion(reserva)

            raise HTTPException(
                status_code=400,
                detail=(
                    "Ya no se puede cancelar esta reserva: el plazo venció el "
                    f"{limite.strftime('%d/%m/%Y a las %H:%M')}. Si necesitás "
                    "anularla, comunicate con un administrador."
                )
            )

        raise HTTPException(
            status_code=400,
            detail="Esta solicitud ya venció y no se puede cancelar"
        )

    # El solicitante cancela su propia solicitud: no interviene ningun
    # administrador, por eso no se toca responsable_id ni
    # observacion_administrativa.
    estado_anterior = reserva.estado.value

    reserva.estado = EstadoReserva.CANCELADA

    registrar_historial(
        db,
        reserva,
        sesion.usuario.id,
        AccionHistorial.CANCELACION,
        estado_anterior,
        EstadoReserva.CANCELADA.value,
        datos.motivo_cancelacion
    )

    db.commit()
    db.refresh(reserva)

    print(
        f"[RESERVA] {sesion.usuario.usuario} cancelo su reserva #{reserva.id} "
        f"({reserva.recurso.codigo_inventario})"
    )

    return {
        "mensaje": "Reserva cancelada correctamente",
        **representar_reserva(reserva)
    }


@app.get("/historial")
def listar_historial(
    db: Session = Depends(get_db),
    admin: Usuario = Depends(solo_admin)
):
    finalizar_reservas_vencidas(db)

    historial = db.query(HistorialCambio).order_by(
        HistorialCambio.id.desc()
    ).all()

    return [representar_historial(item) for item in historial]


def minutos_restantes(hasta: datetime) -> int:
    segundos = (hasta - ahora_utc()).total_seconds()

    return max(1, math.ceil(segundos / 60))


def comprobar_password(
    db: Session,
    usuario: Usuario,
    password: str,
    estado_error: int,
    mensaje_error: str
):
    if usuario.bloqueado_hasta is not None:
        if usuario.bloqueado_hasta > ahora_utc():
            minutos = minutos_restantes(usuario.bloqueado_hasta)

            print(f"[BLOQUEO] {usuario.usuario} bloqueado, faltan {minutos} min")

            raise HTTPException(
                status_code=423,
                detail=(
                    "Cuenta bloqueada temporalmente por demasiados "
                    "intentos fallidos. "
                    f"Intenta nuevamente en {minutos} minuto(s)."
                )
            )

        usuario.intentos_fallidos = 0
        usuario.bloqueado_hasta = None

    if verify_password(password, usuario.password):
        return

    usuario.intentos_fallidos += 1
    intentos = usuario.intentos_fallidos

    print(
        f"[BLOQUEO] intento fallido {intentos}/{MAX_INTENTOS_LOGIN} "
        f"de {usuario.usuario}"
    )

    if intentos >= MAX_INTENTOS_LOGIN:
        usuario.bloqueado_hasta = (
            ahora_utc() + timedelta(minutes=MINUTOS_BLOQUEO)
        )
        db.commit()

        print(f"[BLOQUEO] {usuario.usuario} bloqueado {MINUTOS_BLOQUEO} min")

        raise HTTPException(
            status_code=423,
            detail=(
                f"Superaste el máximo de {MAX_INTENTOS_LOGIN} intentos. "
                f"Tu cuenta quedó bloqueada por {MINUTOS_BLOQUEO} minutos."
            )
        )

    db.commit()

    restantes = MAX_INTENTOS_LOGIN - intentos

    raise HTTPException(
        status_code=estado_error,
        detail=f"{mensaje_error}. Te quedan {restantes} intento(s)."
    )


@app.post("/login")
def login(
    datos: LoginRequest,
    db: Session = Depends(get_db)
):
    usuario = db.query(Usuario).filter(
        Usuario.usuario == datos.usuario
    ).first()

    if not usuario:
        raise HTTPException(
            status_code=401,
            detail="Usuario o contraseña incorrectos"
        )

    comprobar_password(
        db,
        usuario,
        datos.password,
        401,
        "Usuario o contraseña incorrectos"
    )

    if usuario.estado != EstadoUsuario.ACTIVO:
        raise HTTPException(
            status_code=403,
            detail="El usuario se encuentra inactivo"
        )

    usuario.intentos_fallidos = 0
    usuario.bloqueado_hasta = None

    persona = usuario.persona

    cerrar_sesiones_usuario(
        db, usuario.id, "expirada", solo_vencidas=True
    )

    token, sesion = crear_sesion(db, usuario)

    respuesta = {
        "mensaje": "Login exitoso",
        "usuario": usuario.usuario,
        "rol": usuario.rol.value,
        "estado": usuario.estado.value,
        "persona": {
            "id": persona.id,
            "nombre_completo": persona.nombre_completo,
            "ci": persona.ci,
            "tipo_persona": persona.tipo_persona.value,
            "carrera": persona.carrera,
            "curso": persona.curso
        },
        "token": token,
        "expira_en": sesion.expira_en.isoformat() + "Z",
        "inactividad_minutos": INACTIVIDAD_MINUTOS
    }

    db.commit()

    return respuesta


@app.post("/logout")
def logout(
    sesion: Sesion = Depends(sesion_valida),
    db: Session = Depends(get_db)
):
    # Cada navegador o aplicacion tiene su propia sesion: se cierra solo esta
    # (la comparten las pestanas del mismo navegador, que se enteran).
    registrar_cierre(sesion, "otra_ventana")
    db.delete(sesion)
    db.commit()

    return {
        "mensaje": "Sesión cerrada correctamente"
    }


@app.post("/sesion/bloquear")
def bloquear_sesion(
    sesion: Sesion = Depends(sesion_valida),
    db: Session = Depends(get_db)
):
    sesion.bloqueada = True
    db.commit()

    print(f"[SESION] bloqueada: {sesion.usuario.usuario}")

    return {
        "mensaje": "Sesión bloqueada"
    }


@app.post("/sesion/desbloquear")
def desbloquear_sesion(
    datos: DesbloquearRequest,
    sesion: Sesion = Depends(sesion_valida),
    db: Session = Depends(get_db)
):
    if not sesion.bloqueada:
        return {
            "mensaje": "La sesión no estaba bloqueada"
        }

    usuario = sesion.usuario

    comprobar_password(
        db,
        usuario,
        datos.password,
        400,
        "Contraseña incorrecta"
    )

    usuario.intentos_fallidos = 0
    usuario.bloqueado_hasta = None
    sesion.bloqueada = False
    db.commit()

    print(f"[SESION] desbloqueada: {usuario.usuario}")

    return {
        "mensaje": "Sesión desbloqueada correctamente"
    }


@app.get("/sesion")
def consultar_sesion(
    sesion: Sesion = Depends(sesion_actual)
):
    usuario = sesion.usuario

    return {
        "usuario": usuario.usuario,
        "rol": usuario.rol.value,
        "estado": usuario.estado.value,
        "expira_en": sesion.expira_en.isoformat() + "Z"
    }


@app.post("/recuperar-password")
async def recuperar_password(
    datos: RecuperarPasswordRequest,
    db: Session = Depends(get_db)
):
    usuario = db.query(Usuario).filter(
        Usuario.email == datos.email
    ).first()

    if not usuario:
        raise HTTPException(
            status_code=404,
            detail="No existe un usuario asociado a ese correo"
        )

    token = secrets.token_urlsafe(32)

    usuario.reset_token = token
    usuario.reset_token_expira = datetime.utcnow() + timedelta(minutes=15)

    db.commit()

    texto_correo = f"""Hola {usuario.usuario},

Se solicitó un cambio de contraseña para tu cuenta de ReservaLab.

Tu código de recuperación es:

{token}

Este código tiene una validez de 15 minutos.

Si no solicitaste este cambio, podés ignorar este correo.

Saludos,
Equipo ReservaLab
"""

    await enviar_correo(
        usuario.email,
        "Recuperación de contraseña - ReservaLab",
        texto_correo,
    )

    return {
        "mensaje": "Se ha enviado un código de recuperación al correo asociado a la cuenta."
    }


@app.post("/verificar-codigo-recuperacion")
def verificar_codigo_recuperacion(
    datos: VerificarCodigoRequest,
    db: Session = Depends(get_db)
):
    usuario = db.query(Usuario).filter(
        Usuario.reset_token == datos.token
    ).first()

    if not usuario:
        raise ErrorCampo("token", "Token de recuperación inválido")

    if (
        not usuario.reset_token_expira
        or usuario.reset_token_expira < datetime.utcnow()
    ):
        raise ErrorCampo("token", "El token de recuperación ha expirado")

    return {"mensaje": "Código verificado correctamente"}


@app.post("/restablecer-password")
def restablecer_password(
    datos: RestablecerPasswordRequest,
    db: Session = Depends(get_db)
):
    usuario = db.query(Usuario).filter(
        Usuario.reset_token == datos.token
    ).first()

    if not usuario:
        raise ErrorCampo("token", "Token de recuperación inválido")

    if (
        not usuario.reset_token_expira
        or usuario.reset_token_expira < datetime.utcnow()
    ):
        raise ErrorCampo("token", "El token de recuperación ha expirado")

    usuario.password = hash_password(datos.nueva_password)
    usuario.reset_token = None
    usuario.reset_token_expira = None

    cerrar_sesiones_usuario(db, usuario.id, "password_restablecida")

    db.commit()

    return {
        "mensaje": "Contraseña restablecida correctamente"
    }