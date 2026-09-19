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

    sesion = db.query(Sesion).filter(
        Sesion.token_hash == hash_token(credenciales.credentials)
    ).first()

    if sesion is None:
        raise HTTPException(
            status_code=401,
            detail="La sesión no es válida. Inicia sesión nuevamente.",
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
            detail="El usuario se encuentra inactivo",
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