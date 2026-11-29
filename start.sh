#!/bin/bash
# start.sh — arranca JD2 + puente (es lo que corre Replit, ver .replit).
set -e
cd "$(dirname "$0")"

# 1) Setup (idempotente: si ya está, no hace nada)
bash setup.sh

# 2) Arrancar JD2 en segundo plano (headless, con límite de RAM para el plan gratis).
#    stdin en /dev/null para que nunca se quede esperando teclas.
echo "[start] Arrancando JDownloader 2..."
nohup java -Djava.awt.headless=true -Xmx512m -jar "$PWD/JDownloader.jar" > jd2.log 2>&1 < /dev/null &
JD2_PID=$!
echo "[start] JD2 PID $JD2_PID (log en jd2.log)"

# 3) Esperar a que el API de JD2 responda en 127.0.0.1:3129 (hasta 10 min;
#    el primer arranque real también puede tardar si quedó actualización pendiente).
#    Se usa el código de salida de curl (0 = JD2 respondió, distinto de 0 = no hay
#    nada). NO se usa -w "%{http_code}" con "|| echo 000": curl ya imprime "000"
#    cuando falla y el echo lo duplicaba a "000000", con lo que el chequeo
#    [ "$CODE" != "000" ] siempre daba verdadero y el arranque no esperaba nada.
echo "[start] Esperando al API de JD2 en 127.0.0.1:3129 (hasta 10 min)..."
UP=0
for i in $(seq 1 120); do
  if curl -s -o /dev/null --max-time 5 "http://127.0.0.1:3129/" 2>/dev/null; then
    echo "[start] JD2 responde."
    UP=1
    break
  fi
  sleep 5
done
if [ "$UP" -eq 0 ]; then
  echo "[start] AVISO: JD2 no respondió en 10 min. Revisa jd2.log. El puente arranca igual y reporta el estado en /health."
fi

# 4) Arrancar el puente en primer plano (Replit mantiene vivo este proceso)
echo "[start] Arrancando el puente..."
exec node bridge.js
