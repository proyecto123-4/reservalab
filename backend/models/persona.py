from sqlalchemy import Column, Integer, String, Enum, CheckConstraint
from sqlalchemy.orm import relationship
from database import Base
import enum


class TipoPersona(enum.Enum):
    ALUMNO = "ALUMNO"
    PROFESOR = "PROFESOR"
    FUNCIONARIO = "FUNCIONARIO"


class Persona(Base):
    __tablename__ = "personas"

    id = Column(Integer, primary_key=True, index=True)

    nombre_completo = Column(
        String(100),
        nullable=False
    )

    tipo_persona = Column(
        Enum(TipoPersona, name="tipo_persona"),
        nullable=False
    )

    # Cedula de identidad: solo digitos, unica por persona. Es nullable
    # porque las personas creadas antes de este campo todavia no la tienen.
    ci = Column(
        String(15),
        nullable=True,
        unique=True
    )

    carrera = Column(
        String(150),
        nullable=True
    )

    curso = Column(
        String(30),
        nullable=True
    )

    usuario = relationship(
        "Usuario",
        back_populates="persona",
        uselist=False
    )

    __table_args__ = (
        CheckConstraint(
            """
            (
                tipo_persona = 'ALUMNO'
                AND carrera IS NOT NULL
                AND curso IS NOT NULL
            )
            OR
            (
                tipo_persona IN ('PROFESOR', 'FUNCIONARIO')
                AND carrera IS NULL
                AND curso IS NULL
            )
            """,
            name="chk_datos_persona"
        ),
    )