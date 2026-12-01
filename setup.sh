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

# Aviso de etapa: una línea bien visible para seguir en qué parte va el
# arranque (el usuario lo ve en los Logs de Replit).
stage() {
  echo "[setup] ===== $1 ====="
}

stage "PASO 1/3: Revisando JDownloader.jar..."

# 1) JDownloader.jar
if [ ! -f "$JD_DIR/JDownloader.jar" ]; then
  echo "[setup] Descargando JDownloader.jar..."
  curl -L --fail -o "$JD_DIR/JDownloader.jar" "http://installer.jdownloader.org/JDownloader.jar"
  echo "[setup] JDownloader.jar descargado."
else
  echo "[setup] JDownloader.jar ya existe."
fi

stage "PASO 2/3: Creando la configuración (cuenta, API local, descargas)..."

# 2) Pre-crear la config ANTES del primer arranque (así JD2 no pregunta nada).
#    MyJDownloader: JD2 PIDE la cuenta en la consola en su primer arranque
#    (oficial: hay que entrar el email y la contraseña; sin cuenta no
#    termina de arrancar y el API nunca se levanta). Por eso la cuenta se
#    pone en los Secrets de Replit como MYJD_EMAIL y MYJD_PASSWORD (cuenta
#    gratis en https://my.jdownloader.org) y setup.sh la escribe en la
#    config. Sin esas dos variables JD2 se queda en el prompt y tira
#    "askLoginsOnConsole" (visto 2026-11-30 16:41). El API local NO
#    necesita cuenta ni MyJDownloader, pero JD2 sí la pide para arrancar.
MYJD="$CFG_DIR/org.jdownloader.api.myjdownloader.MyJDownloaderSettings.json"
write_myjd_config() {
  node -e '
    const fs = require("fs");
    const file = process.argv[1];
    const email = process.env.MYJD_EMAIL || "";
    const password = process.env.MYJD_PASSWORD || "";
    const data = (email && password)
      ? { autoconnectenabledv2: true, email, password, devicename: "JD2-Replit" }
      : { autoconnectenabledv2: false, email: "", password: "", devicename: "JD2-Replit" };
    fs.writeFileSync(file, JSON.stringify(data, null, 2) + "\n");
    if (email && password) console.log("[setup] MyJDownloaderSettings.json listo (con cuenta, autoconnect on).");
    else console.log("[setup] AVISO: sin MYJD_EMAIL/MYJD_PASSWORD en Secrets, JD2 pedirá la cuenta de MyJDownloader en la consola y no arrancará. Crea una cuenta gratis en my.jdownloader.org y pon el email en MYJD_EMAIL y la contraseña en MYJD_PASSWORD.");
  ' "$MYJD"
  # Verificación: leer el archivo de vuelta y confirmar que quedó con la
  # cuenta (sin mostrar el email ni la contraseña en el log).
  node -e '
    const fs = require("fs");
    const file = process.argv[1];
    let ok = false, hasEmail = false, auto = false;
    try {
      const d = JSON.parse(fs.readFileSync(file, "utf8"));
      hasEmail = typeof d.email === "string" && d.email.length > 0;
      auto = d.autoconnectenabledv2 === true;
      ok = hasEmail && auto;
    } catch (e) { ok = false; }
    console.log("[setup] Verificación MyJDownloader: archivo existe=" + fs.existsSync(file) + ", email configurado=" + (hasEmail ? "SÍ" : "NO") + ", autoconnect=" + (auto ? "on" : "off") + " -> " + (ok ? "OK, JD2 debe entrar solo." : "FALTA LA CUENTA: revisa los Secrets MYJD_EMAIL/MYJD_PASSWORD."));
  ' "$MYJD"
}
write_myjd_config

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

stage "PASO 3/3: Primera actualización de JD2..."

# 3) Primera actualización (descarga el núcleo de JD2).
#    Se hace solo si falta Core.jar (si un intento anterior se cortó a la
#    mitad, se vuelve a correr y la completa). Tarda ~20 min la primera vez.
#    stdin en /dev/null para que JD2 no se quede esperando teclas.
if [ ! -f "$JD_DIR/Core.jar" ]; then
  echo "[setup] Ahorita está actualizando JD2 (tarda ~20 min, es normal, no lo detengas)..."
  START_TS=$(date +%s)
  timeout 1500 java -Djava.awt.headless=true -jar "$JD_DIR/JDownloader.jar" -norestart < /dev/null || true
  ELAPSED=$(( $(date +%s) - START_TS ))
  echo "[setup] Primera actualización terminada (tardó ${ELAPSED}s)."
  # JD2 pudo reescribir la config durante la actualización; se reponen la
  # cuenta de MyJDownloader, la carpeta de descargas y el API local.
  write_myjd_config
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

stage "Configuración lista. Ahora se está iniciando JD2..."
