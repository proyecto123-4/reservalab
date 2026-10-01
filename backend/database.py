import os

from dotenv import load_dotenv
from sqlalchemy import create_engine
from sqlalchemy.orm import declarative_base, sessionmaker

load_dotenv()

DB_USER = os.getenv("DB_USER")
DB_PASSWORD = os.getenv("DB_PASSWORD")
DB_HOST = os.getenv("DB_HOST")
DB_PORT = os.getenv("DB_PORT")
DB_NAME = os.getenv("DB_NAME")

DATABASE_URL = (
    f"postgresql+psycopg://{DB_USER}:{DB_PASSWORD}"
    f"@{DB_HOST}:{DB_PORT}/{DB_NAME}"
)

# En Windows, psycopg busca libpq.dll (que instala PostgreSQL) leyendo
# el PATH del propio proceso de Python, no el de Windows. Por eso no
# alcanza con tenerlo en el PATH del sistema: si esta terminal se abrio
# antes de guardar ese cambio, el proceso no lo ve. Para no depender de
# eso, se agrega aqui mismo, en el proceso actual, antes de conectar.
# En Mac/Linux esto no aplica y se omite solo.
POSTGRES_BIN_DIR = os.getenv(
    "POSTGRES_BIN_DIR", r"C:\Program Files\PostgreSQL\18\bin"
)

if os.name == "nt" and os.path.isdir(POSTGRES_BIN_DIR):
    if POSTGRES_BIN_DIR not in os.environ.get("PATH", ""):
        os.environ["PATH"] = (
            POSTGRES_BIN_DIR + os.pathsep + os.environ.get("PATH", "")
        )

    # Las dependencias de libpq.dll (openssl, etc.) si se cargan a traves
    # del cargador de Windows, que si respeta esta carpeta adicional.
    os.add_dll_directory(POSTGRES_BIN_DIR)

engine = create_engine(DATABASE_URL)

SessionLocal = sessionmaker(
    autocommit=False,
    autoflush=False,
    bind=engine
)

Base = declarative_base()