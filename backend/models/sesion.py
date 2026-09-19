from sqlalchemy import Column, Integer, String, DateTime, ForeignKey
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

    usuario = relationship("Usuario")