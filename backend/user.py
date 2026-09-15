from database import SessionLocal
from models.usuario import Usuario
from security import hash_password


db = SessionLocal()

try:
    usuario_existente = db.query(Usuario).filter(
        Usuario.usuario == "admin"
    ).first()

    if usuario_existente:
        print("El usuario admin ya existe.")
    else:
        usuario = Usuario(
            usuario="admin",
            password=hash_password("12345678")
        )

        db.add(usuario)
        db.commit()

        print("Usuario admin creado correctamente.")

finally:
    db.close()