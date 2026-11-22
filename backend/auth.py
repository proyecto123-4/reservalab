import hashlib
import os
import secrets
from datetime import datetime, timedelta, timezone

from dotenv import load_dotenv
from fastapi import Depends, HTTPException
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from sqlalchemy.orm import Session

from database import SessionLocal
from models.sesion import Sesion
from models.usuario import Usuario, EstadoUsuario, RolUsuario

load_dotenv()

SESION_HORAS = int(os.getenv("SESION_HORAS", 8))

esquema_bearer = HTTPBearer(auto_error=False)


def ahora_utc() -> datetime:
    return datetime.now(timezone.utc).replace(tzinfo=None)


def hash_token(token: str) -> str:
    return hashlib.sha256(token.encode("utf-8")).hexdigest()


# Motivo por el que se cerro cada sesion (por huella del token). Permite
# decirle al usuario exactamente que paso cuando su sesion deja de valer.
# Vive en memoria: si el servidor se reinicia se muestra el mensaje general.
MOTIVOS_CIERRE: dict[str, tuple[datetime, str]] = {}

MENSAJES_CIERRE = {
    "otra_ventana": (
        "Se cerró la sesión en otra ventana. "
        "Inicia sesión nuevamente."
    ),
    "baja": (
        "Tu cuenta fue dada de baja por un administrador. "
        "Comunícate con un administrador si crees que es un error."
    ),
    "cuenta_modificada": (
        "Un administrador modificó tu cuenta. "
        "Inicia sesión nuevamente."
    ),
    "password_admin": (
        "Un administrador cambió tu contraseña. "
        "Inicia sesión con la nueva."
    ),
    "password_restablecida": (
        "Tu contraseña fue restablecida. "
        "Inicia sesión con la nueva."
    ),
    "eliminada": "Tu cuenta fue eliminada por un administrador.",
    "expirada": "Tu sesión ha expirado. Inicia sesión nuevamente.",
}

MENSAJE_SESION_INVALIDA = (
    "Tu sesión ya no es válida. Inicia sesión nuevamente."
)


def registrar_cierre(sesion: Sesion, motivo: str) -> None:
    """Recuerda por que se cerro una sesion (para el mensaje al usuario)."""
    MOTIVOS_CIERRE[sesion.token_hash] = (ahora_utc(), motivo)


def cerrar_sesiones_usuario(
    db: Session,
    usuario_id: int,
    motivo: str,
    solo_vencidas: bool = False
) -> int:
    """Borra las sesiones del usuario y recuerda por que se cerraron."""
    ahora = ahora_utc()

    consulta = db.query(Sesion).filter(Sesion.usuario_id == usuario_id)

    if solo_vencidas:
        consulta = consulta.filter(Sesion.expira_en < ahora)

    sesiones = consulta.all()

    # Se olvidan los motivos viejos para que el diccionario no crezca.
    limite = ahora - timedelta(hours=SESION_HORAS)

    for clave in [
        c for c, (cuando, _) in MOTIVOS_CIERRE.items() if cuando < limite
    ]:
        MOTIVOS_CIERRE.pop(clave, None)

    for sesion in sesiones:
        MOTIVOS_CIERRE[sesion.token_hash] = (ahora, motivo)
        db.delete(sesion)

    return len(sesiones)


def get_db():
    db = SessionLocal()
    try:
        yield db
    finally:
        db.close()


def crear_sesion(db: Session, usuario: Usuario):
    token = secrets.token_urlsafe(32)
    ahora = ahora_utc()

    sesion = Sesion(
        token_hash=hash_token(token),
        usuario_id=usuario.id,
        creada_en=ahora,
        expira_en=ahora + timedelta(hours=SESION_HORAS)
    )

    db.add(sesion)

    return token, sesion


def sesion_valida(
    credenciales: HTTPAuthorizationCredentials | None = Depends(
        esquema_bearer
    ),
    db: Session = Depends(get_db)
) -> Sesion:
    if credenciales is None:
        raise HTTPException(
            status_code=401,
            detail="No has iniciado sesión",
            headers={"WWW-Authenticate": "Bearer"}
        )

    huella = hash_token(credenciales.credentials)

    sesion = db.query(Sesion).filter(
        Sesion.token_hash == huella
    ).first()

    if sesion is None:
        cierre = MOTIVOS_CIERRE.get(huella)

        raise HTTPException(
            status_code=401,
            detail=MENSAJES_CIERRE.get(
                cierre[1] if cierre else "",
                MENSAJE_SESION_INVALIDA
            ),
            headers={"WWW-Authenticate": "Bearer"}
        )

    if sesion.expira_en < ahora_utc():
        db.delete(sesion)
        db.commit()

        raise HTTPException(
            status_code=401,
            detail="La sesión ha expirado. Inicia sesión nuevamente.",
            headers={"WWW-Authenticate": "Bearer"}
        )

    if sesion.usuario.estado != EstadoUsuario.ACTIVO:
        raise HTTPException(
            status_code=401,
            detail="Tu cuenta se encuentra inactiva. Comunícate con un administrador.",
            headers={"WWW-Authenticate": "Bearer"}
        )

    return sesion


def sesion_actual(
    sesion: Sesion = Depends(sesion_valida)
) -> Sesion:
    if sesion.bloqueada:
        raise HTTPException(
            status_code=423,
            detail="La sesión está bloqueada. Ingresa tu contraseña para continuar."
        )

    return sesion


def usuario_actual(
    sesion: Sesion = Depends(sesion_actual)
) -> Usuario:
    return sesion.usuario


def solo_admin(
    usuario: Usuario = Depends(usuario_actual)
) -> Usuario:
    if usuario.rol != RolUsuario.ADMINISTRADOR:
        raise HTTPException(
            status_code=403,
            detail="No tienes permisos para realizar esta acción"
        )

    return usuario