from sqlalchemy import Column, Integer, String
from database import Base


class Usuario(Base):
    __tablename__= "usuarios"

    id = Column(Integer, primary_key=True, index=True)
    usuario = Column(String(50), unique=True, nullable=False)
    password = Column(String(255), nullable=False)