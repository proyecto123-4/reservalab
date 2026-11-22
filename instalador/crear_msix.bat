@echo off
setlocal
rem ============================================================
rem  Crea el paquete MSIX de ReservaLab para subirlo a Microsoft Store.
rem  Uso: doble clic en este archivo (o ejecutarlo desde PowerShell).
rem  Resultado: instalador\salida\ReservaLab.msix
rem ============================================================
set "API_URL=https://reservalab-backend-a23w.onrender.com"
set "REL=build\windows\x64\runner\Release"

cd /d "%~dp0.."

echo.
echo [1/3] Compilando la aplicacion de Windows (apunta a %API_URL%) ...
call flutter build windows --release --dart-define=API_URL=%API_URL%
if errorlevel 1 goto error

echo.
echo [2/3] Copiando las librerias de Visual C++ ...
for %%F in (msvcp140.dll vcruntime140.dll vcruntime140_1.dll) do copy /y "%SystemRoot%\System32\%%F" "%REL%\" >nul

echo.
echo [3/3] Creando el paquete MSIX para la Store ...
call dart run msix:create --build-windows false
if errorlevel 1 goto error

if not exist "instalador\salida" mkdir "instalador\salida"
copy /y "%REL%\reservalab.msix" "instalador\salida\ReservaLab.msix" >nul

echo.
echo ============================================================
echo  LISTO. Paquete para la Store:
echo    instalador\salida\ReservaLab.msix
echo ============================================================
goto fin

:error
echo.
echo *** Hubo un error. Revise el mensaje de arriba. ***

:fin
echo.
pause
endlocal
