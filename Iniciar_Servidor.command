#!/bin/bash
cd "$(dirname "$0")"
if ! command -v javac >/dev/null 2>&1; then echo 'No se encontro Java JDK. Instala JDK 17 o superior desde https://adoptium.net'; read -p 'Enter para cerrar...' _; exit 1; fi
echo "Preparando el servidor, un momento..."
javac -encoding UTF-8 -cp sqlite-jdbc.jar -d out ServidorCitas.java || { read -p 'Error al compilar. Enter...' _; exit 1; }
echo "El navegador se abrira solo. Si no, entra a http://localhost:7070  (Ctrl+C para detener)"
java -Dfile.encoding=UTF-8 -cp out:sqlite-jdbc.jar ServidorCitas lindavista.db
read -p 'Enter para cerrar...' _
