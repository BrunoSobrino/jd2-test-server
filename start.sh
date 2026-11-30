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

# 3) Arrancar JD2 en segundo plano (headless), con reinicio controlado por
#    start.sh (NO por el restarter propio de JD2).
#    JD2, tras instalar una actualización, se apaga para reiniciarse solo con
#    su LinuxRestarter — pero en Replit ese reinicio NO funciona: JD2 se apaga
#    (ShutdownController, visto 2026-11-30 08:24) y nunca vuelve, sin dejar
#    carpeta nueva en logs/. Por eso se usa -norestart (JD2 sale tras
#    actualizar, sin intentar reiniciarse) y start.sh lo vuelve a lanzar.
#    Su salida va a la CONSOLA (no a jd2.log): jd2.log quedaba vacío siempre.
#    Se quita stdbuf: no afecta a Java. stdin en /dev/null.
echo "[start] Java version:"
java -version 2>&1 || echo "[start] AVISO: java -version falló."

start_jd2() {
  echo "[start] Arrancando JDownloader 2..."
  nohup java -Djava.awt.headless=true -Xmx256m -jar "$PWD/JDownloader.jar" -norestart < /dev/null &
  JD2_PID=$!
  echo "[start] JD2 PID $JD2_PID (salida en la consola)"
  sleep 10
  if kill -0 $JD2_PID 2>/dev/null; then
    echo "[start] JD2 sigue vivo a los 10 s (PID $JD2_PID)."
  else
    echo "[start] AVISO: JD2 ya NO está vivo a los 10 s (PID $JD2_PID murió). Revisa la consola y la carpeta logs/."
  fi
  free -m 2>/dev/null | head -2 || true
}

# 4) Esperar a que el API de JD2 responda en 127.0.0.1:3129 o 3128 (hasta
#    30 min). El API deprecated escucha en uno de los dos según la versión
#    (el puente también prueba los dos). Si JD2 sale durante la espera
#    (p. ej. tras instalar una actualización), se vuelve a lanzar (hasta 3
#    reinicios) y se sigue esperando. Solo informativo: el puente ya está
#    arriba. Se usa /dev/tcp (solo abre la conexión, no manda datos). NO se
#    usa curl con "GET /": JD2 no entiende ese request y tira
#    NumberFormatException.
echo "[start] Esperando al API de JD2 en 127.0.0.1:3129/3128 (hasta 30 min)..."
UP=0
RESTARTS=0
DUMPED=0
start_jd2
for i in $(seq 1 360); do
  if (exec 3<>/dev/tcp/127.0.0.1/3129) 2>/dev/null || (exec 3<>/dev/tcp/127.0.0.1/3128) 2>/dev/null; then
    echo "[start] JD2 responde."
    UP=1
    break
  fi
  if ! kill -0 $JD2_PID 2>/dev/null; then
    if [ "$RESTARTS" -lt 3 ]; then
      RESTARTS=$((RESTARTS + 1))
      echo "[start] JD2 salió (PID $JD2_PID). Reinicio $RESTARTS/3..."
      sleep 5
      start_jd2
    else
      echo "[start] JD2 salió y ya no quedan reinicios."
      break
    fi
  fi
  # A los 5 min sin respuesta, pedirle a Java un volcado de hilos (SIGQUIT):
  # no mata el proceso, solo escribe en la consola en qué está atorado JD2.
  if [ "$i" -eq 60 ] && [ "$DUMPED" -eq 0 ]; then
    DUMPED=1
    echo "[start] JD2 lleva 5 min sin responder; pidiendo volcado de hilos (kill -3)..."
    kill -3 $JD2_PID 2>/dev/null || true
    sleep 10
    echo "[start] Volcado pedido. Revisa la consola (líneas con 'Thread' y 'at ...')."
  fi
  sleep 5
done
if [ "$UP" -eq 0 ]; then
  echo "[start] AVISO: JD2 no respondió en 30 min. Revisa la consola. El puente sigue arriba y reporta el estado en /health."
fi

# 5) Mantener el proceso vivo esperando al puente (si el puente muere, el
#    deployment se detiene, que es lo correcto).
echo "[start] Todo arriba. Esperando al puente (PID $BRIDGE_PID)..."
wait $BRIDGE_PID
