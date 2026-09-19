from sqlalchemy import (
    Column,
    Integer,
    String,
    DateTime,
    Boolean,
    ForeignKey,
    text
)
from sqlalchemy.orm import relationship
from database import Base


class Sesion(Base):
    __tablename__ = "sesiones"

    id = Column(Integer, primary_key=True, index=True)

    token_hash = Column(String(64), unique=True, nullable=False)

    usuario_id = Column(
        Integer,
        ForeignKey("usuarios.id", ondelete="CASCADE"),
        nullable=False,
        index=True
    )

    creada_en = Column(DateTime, nullable=False)

    expira_en = Column(DateTime, nullable=False)

    bloqueada = Column(
        Boolean,
        nullable=False,
        default=False,
        server_default=text("false")
    )

    usuario = relationship("Usuario")