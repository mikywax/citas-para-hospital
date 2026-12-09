@echo off
chcp 65001 >nul
title Servidor de citas - Clinica Lindavista
cd /d "%~dp0"
where javac >nul 2>nul
if errorlevel 1 (
  echo No se encontro Java JDK. Instala JDK 17 o superior desde https://adoptium.net
  pause
  exit /b 1
)
echo Preparando el servidor, un momento...
javac -encoding UTF-8 -cp sqlite-jdbc.jar -d out ServidorCitas.java
if errorlevel 1 (
  echo Hubo un error al compilar.
  pause
  exit /b 1
)
echo El navegador se abrira solo. Si no, entra a http://localhost:7070
echo Para detener el servidor cierra esta ventana.
java -Dfile.encoding=UTF-8 -cp out;sqlite-jdbc.jar ServidorCitas lindavista.db
pause
