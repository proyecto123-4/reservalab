import enum

from sqlalchemy import Column, Integer, String
from sqlalchemy import Enum as EnumColumna

from database import Base


class TipoRecurso(str, enum.Enum):
    LABORATORIO = "LABORATORIO"
    EQUIPO = "EQUIPO"


class EstadoRecurso(str, enum.Enum):
    DISPONIBLE = "DISPONIBLE"
    NO_DISPONIBLE = "NO_DISPONIBLE"


class Recurso(Base):
    __tablename__ = "recursos"

    id = Column(Integer, primary_key=True, index=True)

    # Codigo de inventario patrimonial asignado por la institucion
    # (por ejemplo "LAB-001"). Identifica unicamente al bien fisico y
    # no se modifica luego de crear el recurso.
    codigo_inventario = Column(String(50), unique=True, nullable=False)

    nombre = Column(String(150), nullable=False)

    tipo_recurso = Column(
        EnumColumna(TipoRecurso, name="tipo_recurso"),
        nullable=False
    )

    descripcion = Column(String(500), nullable=True)

    ubicacion = Column(String(150), nullable=False)

    # Baja logica: DISPONIBLE / NO_DISPONIBLE. Un recurso NO_DISPONIBLE
    # no se borra, solo deja de poder recibir nuevas solicitudes de
    # reserva y conserva su historial previo.
    estado = Column(
        EnumColumna(EstadoRecurso, name="estado_recurso"),
        nullable=False,
        default=EstadoRecurso.DISPONIBLE
    )