@echo off
setlocal
rem ============================================================
rem  Crea el instalador de ReservaLab para Windows.
rem  Uso: doble clic en este archivo (o ejecutarlo desde PowerShell).
rem  Requisitos: Flutter en el PATH e Inno Setup 6 (gratis):
rem     https://jrsoftware.org/isdl.php
rem ============================================================
set "API_URL=https://reservalab-backend-a23w.onrender.com"
set "REL=build\windows\x64\runner\Release"

cd /d "%~dp0.."

echo.
echo [1/4] Compilando la aplicacion de Windows (apunta a %API_URL%) ...
call flutter build windows --release --dart-define=API_URL=%API_URL%
if errorlevel 1 goto error

echo.
echo [2/4] Copiando las librerias de Visual C++ (para PCs sin ellas) ...
for %%F in (msvcp140.dll vcruntime140.dll vcruntime140_1.dll) do copy /y "%SystemRoot%\System32\%%F" "%REL%\" >nul

echo.
echo [3/4] Creando la version portable (ZIP) ...
if not exist "instalador\salida" mkdir "instalador\salida"
if exist "instalador\salida\ReservaLab_Windows_portable.zip" del "instalador\salida\ReservaLab_Windows_portable.zip"
powershell -NoProfile -Command "Compress-Archive -Path '%REL%\*' -DestinationPath 'instalador\salida\ReservaLab_Windows_portable.zip'"
if not exist "web\descargas" mkdir "web\descargas"
copy /y "instalador\salida\ReservaLab_Windows_portable.zip" "web\descargas\ReservaLab_Windows_portable.zip" >nul

echo.
echo [4/4] Buscando Inno Setup para crear el instalador ...
set "ISCC="
if exist "%ProgramFiles(x86)%\Inno Setup 6\ISCC.exe" set "ISCC=%ProgramFiles(x86)%\Inno Setup 6\ISCC.exe"
if exist "%ProgramFiles%\Inno Setup 6\ISCC.exe" set "ISCC=%ProgramFiles%\Inno Setup 6\ISCC.exe"
if exist "%LocalAppData%\Programs\Inno Setup 6\ISCC.exe" set "ISCC=%LocalAppData%\Programs\Inno Setup 6\ISCC.exe"
if "%ISCC%"=="" goto sininno

"%ISCC%" "instalador\ReservaLab.iss"
if errorlevel 1 goto error

echo.
echo [5/5] Copiando el instalador a web\descargas (boton de la web) ...
if not exist "web\descargas" mkdir "web\descargas"
copy /y "instalador\salida\ReservaLab_Setup.exe" "web\descargas\ReservaLab_Setup.exe" >nul

echo.
echo ============================================================
echo  LISTO. Archivos en instalador\salida\ :
echo    - ReservaLab_Setup.exe            (instalador; copia en web\descargas)
echo    - ReservaLab_Windows_portable.zip (sin instalar)
echo ============================================================
goto fin

:sininno
echo.
echo No se encontro Inno Setup 6. Se creo solo la version portable (ZIP).
echo Para generar el instalador .exe instale Inno Setup desde
echo https://jrsoftware.org/isdl.php y vuelva a ejecutar este archivo.
goto fin

:error
echo.
echo *** Hubo un error. Revise el mensaje de arriba. ***

:fin
echo.
pause
endlocal
