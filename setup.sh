#!/bin/bash
# setup.sh — instala/actualiza JDownloader 2 (una sola vez; es idempotente).
# Lo corre start.sh en cada arranque; si ya está todo, no hace nada.
#
# Dos cosas importantes que se aprendieron a la mala:
# - La primera actualización de JD2 tarda ~20 min (no 5). Por eso el timeout
#   es de 25 min y el arranque espera hasta 10 min al API.
# - En un JD2 nuevo, el primer arranque PIDE la cuenta de MyJDownloader por
#   teclado y se queda esperando. Para que no pregunte, se pre-crean los
#   archivos de config ANTES del primer arranque, y JD2 se corre siempre
#   con stdin en /dev/null.
set -e
cd "$(dirname "$0")"
JD_DIR="$PWD"
DOWNLOADS_DIR="$JD_DIR/downloads"
CFG_DIR="$JD_DIR/cfg"
mkdir -p "$DOWNLOADS_DIR" "$CFG_DIR"

# 1) JDownloader.jar
if [ ! -f "$JD_DIR/JDownloader.jar" ]; then
  echo "[setup] Descargando JDownloader.jar..."
  curl -L --fail -o "$JD_DIR/JDownloader.jar" "http://installer.jdownloader.org/JDownloader.jar"
  echo "[setup] JDownloader.jar descargado."
else
  echo "[setup] JDownloader.jar ya existe."
fi

# 2) Pre-crear la config ANTES del primer arranque (así JD2 no pregunta nada).
#    MyJDownloader: SIN cuenta y autoconnect en FALSE. Con autoconnect en true
#    y la cuenta vacía, JD2 se quedaba colgado en silencio esperando el login
#    de MyJDownloader (vivo pero sin log y sin API). El API local en 3129 NO
#    necesita cuenta ni MyJDownloader, así que no se pierde nada.
MYJD="$CFG_DIR/org.jdownloader.api.myjdownloader.MyJDownloaderSettings.json"
cat > "$MYJD" <<'JSON'
{
  "autoconnectenabledv2" : false,
  "email" : "",
  "password" : "",
  "devicename" : "JD2-Replit"
}
JSON
echo "[setup] MyJDownloaderSettings.json listo (sin cuenta, autoconnect off, solo API local)."

#    API local (RemoteAPI, puerto 3129): el API "deprecated" que usa RE-JD y
#    el bot viene APAGADO por defecto en los JD2 nuevos. Sin esto JD2 corre
#    (hace sus chequeos de actualización cada hora) pero nada escucha en el
#    3129 y /health siempre dice jd2:false. Se enciende con
#    "deprecatedapienabled": true (el puerto por defecto ya es 3129).
REMOTEAPI="$CFG_DIR/org.jdownloader.api.RemoteAPIConfig.json"
cat > "$REMOTEAPI" <<'JSON'
{
  "deprecatedapienabled" : true
}
JSON
echo "[setup] RemoteAPIConfig.json listo (deprecated API en 3129 activado)."

#    Carpeta de descargas -> ./downloads
#    La clave en cfg/org.jdownloader.settings.GeneralSettings.json es
#    "defaultdownloadfolder" (así, en minúsculas).
GENERAL="$CFG_DIR/org.jdownloader.settings.GeneralSettings.json"
node -e '
  const fs = require("fs");
  const file = process.argv[1];
  const dir = process.argv[2];
  let data = {};
  try { data = JSON.parse(fs.readFileSync(file, "utf8")); } catch (e) { /* no existe aún */ }
  data.defaultdownloadfolder = dir;
  fs.writeFileSync(file, JSON.stringify(data, null, 2) + "\n");
  console.log("[setup] defaultdownloadfolder = " + dir);
' "$GENERAL" "$DOWNLOADS_DIR"

# 3) Primera actualización (descarga el núcleo de JD2).
#    Se hace solo si falta Core.jar (si un intento anterior se cortó a la
#    mitad, se vuelve a correr y la completa). Tarda ~20 min la primera vez.
#    stdin en /dev/null para que JD2 no se quede esperando teclas.
if [ ! -f "$JD_DIR/Core.jar" ]; then
  echo "[setup] Primera actualización de JD2 (tarda ~20 min, es normal)..."
  timeout 1500 java -Djava.awt.headless=true -jar "$JD_DIR/JDownloader.jar" -norestart < /dev/null || true
  echo "[setup] Primera actualización terminada."
  # JD2 pudo reescribir la config durante la actualización; se reponen la
  # carpeta de descargas y el API local por si acaso.
  node -e '
    const fs = require("fs");
    const file = process.argv[1];
    const dir = process.argv[2];
    let data = {};
    try { data = JSON.parse(fs.readFileSync(file, "utf8")); } catch (e) { /* no existe */ }
    data.defaultdownloadfolder = dir;
    fs.writeFileSync(file, JSON.stringify(data, null, 2) + "\n");
  ' "$GENERAL" "$DOWNLOADS_DIR"
  cat > "$REMOTEAPI" <<'JSON'
{
  "deprecatedapienabled" : true
}
JSON
  echo "[setup] RemoteAPIConfig.json repuesto (deprecated API en 3129 activado)."
else
  echo "[setup] Core.jar ya existe, no hace falta la primera actualización."
fi

echo "[setup] Listo."
