#!/bin/bash
# start.sh — arranca JD2 + puente (es lo que corre Replit, ver .replit).
set -e
cd "$(dirname "$0")"

# 1) Setup (idempotente: si ya está, no hace nada)
bash setup.sh

# 2) Arrancar JD2 en segundo plano (headless, con límite de RAM para el plan gratis)
echo "[start] Arrancando JDownloader 2..."
nohup java -Djava.awt.headless=true -Xmx512m -jar "$PWD/JDownloader.jar" > jd2.log 2>&1 &
JD2_PID=$!
echo "[start] JD2 PID $JD2_PID (log en jd2.log)"

# 3) Esperar a que el API de JD2 responda en 127.0.0.1:3129 (hasta 5 min)
echo "[start] Esperando al API de JD2 en 127.0.0.1:3129 (hasta 5 min)..."
UP=0
for i in $(seq 1 60); do
  CODE=$(curl -s -o /dev/null -w "%{http_code}" --max-time 5 "http://127.0.0.1:3129/" 2>/dev/null || echo "000")
  if [ "$CODE" != "000" ]; then
    echo "[start] JD2 responde (HTTP $CODE)."
    UP=1
    break
  fi
  sleep 5
done
if [ "$UP" -eq 0 ]; then
  echo "[start] AVISO: JD2 no respondió en 5 min. Revisa jd2.log. El puente arranca igual y reporta el estado en /health."
fi

# 4) Arrancar el puente en primer plano (Replit mantiene vivo este proceso)
echo "[start] Arrancando el puente..."
exec node bridge.js
