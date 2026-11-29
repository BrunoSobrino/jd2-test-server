#!/bin/bash
# start.sh — arranca el puente + JD2 (es lo que corre Replit, ver .replit).
#
# ORDEN IMPORTANTE: el puente se arranca PRIMERO (en segundo plano) para que
# el puerto $PORT responda al healthcheck de Replit desde el primer segundo.
# JD2 tarda ~20 min en su primera actualización; si el puente no está arriba
# en ese rato, Replit marca el deployment como fallido y lo detiene.
set -e
cd "$(dirname "$0")"

# Asegurar las carpetas que usa el puente (por si el setup aún no corrió)
mkdir -p downloads cfg

# 1) Puente PRIMERO (segundo plano) — responde al healthcheck desde ya.
#    /health reporta jd2:false mientras JD2 no está arriba, pero "/" siempre
#    devuelve 200, así que el deployment se mantiene vivo.
echo "[start] Arrancando el puente (responde al healthcheck)..."
node bridge.js &
BRIDGE_PID=$!
echo "[start] Puente PID $BRIDGE_PID"

# 2) Setup (idempotente: la primera actualización tarda ~20 min)
bash setup.sh

# 3) Arrancar JD2 en segundo plano (headless, con límite de RAM para el plan gratis).
#    stdin en /dev/null para que nunca se quede esperando teclas.
echo "[start] Arrancando JDownloader 2..."
nohup java -Djava.awt.headless=true -Xmx512m -jar "$PWD/JDownloader.jar" > jd2.log 2>&1 < /dev/null &
JD2_PID=$!
echo "[start] JD2 PID $JD2_PID (log en jd2.log)"

# 4) Esperar a que el API de JD2 responda en 127.0.0.1:3129 (hasta 10 min).
#    Solo informativo: el puente ya está arriba.
#    Se usa /dev/tcp (solo abre la conexión, no manda datos). NO se usa curl
#    con "GET /": JD2 no entiende ese request y tira NumberFormatException.
echo "[start] Esperando al API de JD2 en 127.0.0.1:3129 (hasta 10 min)..."
UP=0
for i in $(seq 1 120); do
  if (exec 3<>/dev/tcp/127.0.0.1/3129) 2>/dev/null; then
    echo "[start] JD2 responde."
    UP=1
    break
  fi
  sleep 5
done
if [ "$UP" -eq 0 ]; then
  echo "[start] AVISO: JD2 no respondió en 10 min. Revisa jd2.log. El puente sigue arriba y reporta el estado en /health."
fi

# 5) Mantener el proceso vivo esperando al puente (si el puente muere, el
#    deployment se detiene, que es lo correcto).
echo "[start] Todo arriba. Esperando al puente (PID $BRIDGE_PID)..."
wait $BRIDGE_PID
