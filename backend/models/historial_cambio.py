import enum

from sqlalchemy import Column, Integer, String, DateTime, ForeignKey
from sqlalchemy import Enum as EnumColumna
from sqlalchemy.orm import relationship

from database import Base


class AccionHistorial(str, enum.Enum):
    CREACION = "CREACION"
    APROBACION = "APROBACION"
    RECHAZO = "RECHAZO"
    CANCELACION = "CANCELACION"
    # El administrador revierte una aprobacion/rechazo ya tomado (por
    # ejemplo, aprobo por error y corrige a rechazada, o al reves).
    # Solo es posible mientras la reserva todavia no llego a su hora de
    # inicio; ver ventana_correccion_abierta() en main.py.
    CORRECCION = "CORRECCION"
    # El sistema pasa una reserva APROBADA a FINALIZADA cuando termina su
    # horario reservado (ver finalizar_reservas_vencidas() en main.py).
    FINALIZACION = "FINALIZACION"
    # Una solicitud PENDIENTE que nadie evaluo llego a su hora de inicio:
    # el sistema la pasa a CANCELADA (ver finalizar_reservas_vencidas()).
    VENCIMIENTO = "VENCIMIENTO"


class HistorialCambio(Base):
    __tablename__ = "historial_cambios"

    id = Column(Integer, primary_key=True, index=True)

    reserva_id = Column(
        Integer,
        ForeignKey("reservas.id"),
        nullable=False,
        index=True
    )

    # Usuario que ejecuto la accion: el solicitante en Creacion y
    # Cancelacion, el administrador en Aprobacion y Rechazo.
    usuario_id = Column(
        Integer,
        ForeignKey("usuarios.id"),
        nullable=False
    )

    accion = Column(
        EnumColumna(AccionHistorial, name="accion_historial"),
        nullable=False
    )

    # Nulo unicamente en la Creacion, que no tiene estado anterior.
    estado_anterior = Column(String(20), nullable=True)

    estado_nuevo = Column(String(20), nullable=False)

    observaciones = Column(String(500), nullable=True)

    fecha_hora = Column(DateTime, nullable=False)

    reserva = relationship("Reserva")
    usuario = relationship("Usuario")