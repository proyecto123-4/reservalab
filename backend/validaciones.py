import string

MIN_PASSWORD = 8
MAX_PASSWORD = 128

ETIQUETAS = {
    "usuario": "el usuario",
    "password": "la contraseña",
    "nueva_password": "la nueva contraseña",
    "email": "el correo electrónico",
    "nombre_completo": "el nombre completo",
    "ci": "la cédula de identidad",
    "tipo_persona": "el tipo de persona",
    "carrera": "la carrera",
    "curso": "el curso",
    "token": "el código de recuperación",
    "estado": "el estado",
}


class ErrorCampo(Exception):
    def __init__(self, campo: str, mensaje: str, status_code: int = 400):
        self.campo = campo
        self.mensaje = mensaje
        self.status_code = status_code


def requisitos_faltantes_password(password: str) -> list[str]:
    faltantes = []

    if len(password) < MIN_PASSWORD:
        faltantes.append(f"al menos {MIN_PASSWORD} caracteres")

    if not any(c.isupper() for c in password):
        faltantes.append("una letra mayúscula")

    if not any(c.islower() for c in password):
        faltantes.append("una letra minúscula")

    if not any(c in string.digits for c in password):
        faltantes.append("un número")

    if not any(not c.isalnum() and not c.isspace() for c in password):
        faltantes.append("un carácter especial (por ejemplo ! @ # $ %)")

    return faltantes


def validar_password(password: str) -> str:
    if len(password) > MAX_PASSWORD:
        raise ValueError(
            f"La contraseña no puede superar {MAX_PASSWORD} caracteres."
        )

    faltantes = requisitos_faltantes_password(password)

    if faltantes:
        raise ValueError(
            "La contraseña debe incluir: " + ", ".join(faltantes) + "."
        )

    return password


def texto_obligatorio(valor: str) -> str:
    valor = valor.strip()

    if not valor:
        raise ValueError("Campo obligatorio")

    return valor


def validar_ci(valor: str) -> str:
    valor = valor.strip()

    if not valor:
        raise ValueError("Introduce la cédula de identidad.")

    if not valor.isdigit() or not valor.isascii():
        raise ValueError("La cédula solo puede contener números.")

    if not 5 <= len(valor) <= 10:
        raise ValueError("La cédula debe tener entre 5 y 10 dígitos.")

    return valor


def texto_opcional(valor: str | None) -> str | None:
    if valor is None:
        return None

    valor = valor.strip()

    return valor or None


def _mensaje(campo: str, error: dict) -> str:
    etiqueta = ETIQUETAS.get(campo)

    if etiqueta is None:
        return "Los datos enviados no son válidos."

    tipo = error.get("type", "")
    entrada = error.get("input")

    if tipo == "missing" or (
        isinstance(entrada, str) and not entrada.strip()
    ):
        return f"Introduce {etiqueta}."

    if tipo == "string_too_long":
        maximo = (error.get("ctx") or {}).get("max_length")
        return f"{etiqueta.capitalize()} no puede superar {maximo} caracteres."

    if campo == "email":
        return "El correo electrónico no es válido."

    if tipo == "value_error":
        return error.get("msg", "").removeprefix("Value error, ")

    return f"Revisa {etiqueta}."


def traducir_errores(errores: list[dict]) -> dict[str, str]:
    resultado = {}

    for error in errores:
        loc = error.get("loc") or ()
        campo = str(loc[-1]) if loc else "body"

        if campo not in resultado:
            resultado[campo] = _mensaje(campo, error)

    return resultado