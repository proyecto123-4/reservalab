import enum

from sqlalchemy import Column, Integer, String, Date, Time, DateTime, ForeignKey
from sqlalchemy import Enum as EnumColumna
from sqlalchemy.orm import relationship

from database import Base


class EstadoReserva(str, enum.Enum):
    PENDIENTE = "PENDIENTE"
    APROBADA = "APROBADA"
    RECHAZADA = "RECHAZADA"
    CANCELADA = "CANCELADA"
    FINALIZADA = "FINALIZADA"


class Reserva(Base):
    __tablename__ = "reservas"

    id = Column(Integer, primary_key=True, index=True)

    solicitante_id = Column(
        Integer,
        ForeignKey("usuarios.id"),
        nullable=False,
        index=True
    )

    recurso_id = Column(
        Integer,
        ForeignKey("recursos.id"),
        nullable=False,
        index=True
    )

    fecha = Column(Date, nullable=False)

    hora_inicio = Column(Time, nullable=False)

    hora_fin = Column(Time, nullable=False)

    motivo = Column(String(500), nullable=False)

    # Flujo: PENDIENTE al crearla -> APROBADA/RECHAZADA por un administrador
    # (modulo "Estado de reservas", todavia no implementado) -> CANCELADA o
    # FINALIZADA mas adelante.
    estado = Column(
        EnumColumna(EstadoReserva, name="estado_reserva"),
        nullable=False,
        default=EstadoReserva.PENDIENTE
    )

    fecha_solicitud = Column(DateTime, nullable=False)

    # Administrador que aprobo, rechazo o cancelo la reserva. Queda NULL
    # mientras este PENDIENTE.
    responsable_id = Column(
        Integer,
        ForeignKey("usuarios.id"),
        nullable=True
    )

    # Comentario del administrador al aprobar o rechazar (obligatorio al
    # rechazar, opcional al aprobar). Queda NULL mientras este PENDIENTE.
    observacion_administrativa = Column(String(500), nullable=True)

    solicitante = relationship("Usuario", foreign_keys=[solicitante_id])
    responsable = relationship("Usuario", foreign_keys=[responsable_id])
    recurso = relationship("Recurso")