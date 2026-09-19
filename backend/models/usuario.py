from sqlalchemy import Column, Integer, String, DateTime, ForeignKey, Enum
from sqlalchemy.orm import relationship
from database import Base
import enum


class RolUsuario(enum.Enum):
    ADMINISTRADOR = "ADMINISTRADOR"
    SOLICITANTE = "SOLICITANTE"


class EstadoUsuario(enum.Enum):
    ACTIVO = "ACTIVO"
    INACTIVO = "INACTIVO"


class Usuario(Base):
    __tablename__ = "usuarios"

    id = Column(Integer, primary_key=True, index=True)

    usuario = Column(String(50), unique=True, nullable=False)

    password = Column(String(255), nullable=False)

    email = Column(String(255), nullable=True, unique=True)

    reset_token = Column(String(255), nullable=True)

    reset_token_expira = Column(DateTime, nullable=True)

    intentos_fallidos = Column(
        Integer,
        nullable=False,
        default=0,
        server_default="0"
    )

    bloqueado_hasta = Column(DateTime, nullable=True)

    persona_id = Column(
        Integer,
        ForeignKey("personas.id"),
        nullable=False
    )

    rol = Column(
        Enum(RolUsuario, name="rol_usuario"),
        nullable=False
    )

    estado = Column(
        Enum(EstadoUsuario, name="estado_usuario"),
        nullable=False,
        default=EstadoUsuario.ACTIVO
    )

    persona = relationship(
        "Persona",
        back_populates="usuario"
    )
