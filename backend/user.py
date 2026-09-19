from database import SessionLocal
from models.usuario import Usuario, RolUsuario, EstadoUsuario
from models.persona import Persona, TipoPersona
from security import hash_password


db = SessionLocal()

try:
    # Buscar si ya existe el usuario admin
    usuario_existente = db.query(Usuario).filter(
        Usuario.usuario == "admin"
    ).first()

    if usuario_existente:
        print("El usuario admin ya existe.")

    else:
        # Buscar la persona asociada al administrador
        persona = db.query(Persona).filter(
            Persona.nombre_completo == "Administrador del sistema"
        ).first()

        # Si no existe, crearla
        if not persona:
            persona = Persona(
                nombre_completo="Administrador del sistema",
                tipo_persona=TipoPersona.FUNCIONARIO,
                carrera=None,
                curso=None
            )

            db.add(persona)
            db.flush()

        # Crear usuario administrador
        usuario = Usuario(
            usuario="admin",
            password=hash_password("12345678"),
            email="ingenieriap181@gmail.com",
            persona_id=persona.id,
            rol=RolUsuario.ADMINISTRADOR,
            estado=EstadoUsuario.ACTIVO
        )

        db.add(usuario)
        db.commit()

        print("Usuario admin creado correctamente.")

finally:
    db.close()