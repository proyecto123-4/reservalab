from fastapi import FastAPI, Depends, HTTPException
from fastapi.middleware.cors import CORSMiddleware
from sqlalchemy.orm import Session
from pydantic import BaseModel

from database import engine, Base, SessionLocal
from models.usuario import Usuario
from security import verify_password


app = FastAPI(
    title="ReservaLab API",
    description="API para la gestion de reservas de laboratorios y recursos academicos",
    version="1.0.0"
)


app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)


Base.metadata.create_all(bind=engine)


class LoginRequest(BaseModel):
    usuario: str
    password: str


def get_db():
    db = SessionLocal()

    try:
        yield db
    finally:
        db.close()


@app.get("/")
def inicio():
    return {
        "mensaje": "ReservaLab API funcionando correctamente"
    }


@app.post("/login")
def login(datos: LoginRequest, db: Session = Depends(get_db)):

    usuario = db.query(Usuario).filter(
        Usuario.usuario == datos.usuario
    ).first()

    if not usuario:
        raise HTTPException(
            status_code=401,
            detail="Usuario o contraseña incorrectos"
        )

    if not verify_password(datos.password, usuario.password):
        raise HTTPException(
            status_code=401,
            detail="Usuario o contraseña incorrectos"
        )

    return {
        "mensaje": "Login exitoso",
        "usuario": usuario.usuario
    }