#!/bin/bash
# setup.sh — instala/actualiza JDownloader 2 (una sola vez; es idempotente).
# Lo corre start.sh en cada arranque; si ya está todo, no hace nada.
set -e
cd "$(dirname "$0")"
JD_DIR="$PWD"
DOWNLOADS_DIR="$JD_DIR/downloads"
mkdir -p "$DOWNLOADS_DIR"

# 1) JDownloader.jar
if [ ! -f "$JD_DIR/JDownloader.jar" ]; then
  echo "[setup] Descargando JDownloader.jar..."
  curl -L --fail -o "$JD_DIR/JDownloader.jar" "http://installer.jdownloader.org/JDownloader.jar"
  echo "[setup] JDownloader.jar descargado."
else
  echo "[setup] JDownloader.jar ya existe."
fi

# 2) Primera actualización (crea cfg/ y descarga el núcleo de JD2).
#    Con -norestart JD2 actualiza y sale; sin esto el primer arranque tarda mucho.
if [ ! -d "$JD_DIR/cfg" ]; then
  echo "[setup] Primera actualización de JD2 (puede tardar varios minutos, es normal)..."
  timeout 600 java -Djava.awt.headless=true -jar "$JD_DIR/JDownloader.jar" -norestart || true
  echo "[setup] Primera actualización terminada."
else
  echo "[setup] cfg/ ya existe, no hace falta la primera actualización."
fi

# 3) Carpeta de descargas -> ./downloads
#    La clave en cfg/org.jdownloader.settings.GeneralSettings.json es
#    "defaultdownloadfolder" (así, en minúsculas).
CFG="$JD_DIR/cfg/org.jdownloader.settings.GeneralSettings.json"
if [ -f "$CFG" ]; then
  echo "[setup] Poniendo la carpeta de descargas en $DOWNLOADS_DIR ..."
  node -e '
    const fs = require("fs");
    const file = process.argv[1];
    const dir = process.argv[2];
    const data = JSON.parse(fs.readFileSync(file, "utf8"));
    data.defaultdownloadfolder = dir;
    fs.writeFileSync(file, JSON.stringify(data, null, 2) + "\n");
    console.log("[setup] defaultdownloadfolder = " + dir);
  ' "$CFG" "$DOWNLOADS_DIR"
else
  echo "[setup] AVISO: no existe $CFG (JD2 no creó su config). JD2 usará su carpeta por defecto; revisa /health y jd2.log."
fi

echo "[setup] Listo."
