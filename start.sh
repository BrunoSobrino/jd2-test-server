#!/bin/bash
# start.sh — arranca el puente + JD2 (es lo que corre Replit, ver .replit).
#
# ORDEN IMPORTANTE: el puente se arranca PRIMERO (en segundo plano) para que
# el puerto $PORT responda al healthcheck de Replit desde el primer segundo.
# JD2 tarda ~20 min en su primera actualización; si el puente no está arriba
# en ese rato, Replit marca el deployment como fallido y lo detiene.
set -e
cd "$(dirname "$0")"

# Aviso de etapa: una línea bien visible para seguir en qué parte va el
# arranque (el usuario lo ve en los Logs de Replit).
stage() {
  echo "[start] ===== $1 ====="
}

# Asegurar las carpetas que usa el puente (por si el setup aún no corrió)
mkdir -p downloads cfg

stage "PASO 1/4: Arrancando el puente..."

# 1) Puente PRIMERO (segundo plano) — responde al healthcheck desde ya.
#    /health reporta jd2:false mientras JD2 no está arriba, pero "/" siempre
#    devuelve 200, así que el deployment se mantiene vivo.
echo "[start] Arrancando el puente (responde al healthcheck)..."
node bridge.js &
BRIDGE_PID=$!
echo "[start] Puente PID $BRIDGE_PID (ya responde al healthcheck)."

stage "PASO 2/4: Configurando JD2 (setup)..."

# 2) Setup (idempotente: la primera actualización tarda ~20 min)
bash setup.sh

# Revisión antes de arrancar JD2: si no hay cuenta de MyJDownloader, JD2
# se va a atorar pidiéndola en la consola (no hay consola en el deployment)
# y nunca va a levantar el API. Se avisa AQUÍ, antes de arrancar, para que
# el error se vea claro y no haya que buscarlo entre los logs de JD2.
if [ -z "$MYJD_EMAIL" ] || [ -z "$MYJD_PASSWORD" ]; then
  echo "[start] ¡ERROR DETECTADO! No hay cuenta de MyJDownloader en los Secrets (MYJD_EMAIL/MYJD_PASSWORD). JD2 va a fallar pidiendo la cuenta en la consola. Pon las dos variables en los Secrets de Replit y vuelve a publicar. Sigo de todos modos por si JD2 arranca, pero lo más probable es que no responda."
else
  echo "[start] Cuenta de MyJDownloader configurada en Secrets. JD2 debe entrar solo."
fi

stage "PASO 3/4: Iniciando JD2..."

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
  echo "[start] Ahora se está iniciando JD2..."
  nohup java -Djava.awt.headless=true -Xmx256m -jar "$PWD/JDownloader.jar" -norestart < /dev/null &
  JD2_PID=$!
  echo "[start] JD2 PID $JD2_PID (salida en la consola)"
  sleep 10
  if kill -0 $JD2_PID 2>/dev/null; then
    echo "[start] JD2 sigue vivo a los 10 s (PID $JD2_PID)."
  else
    echo "[start] ¡ERROR DETECTADO! JD2 ya NO está vivo a los 10 s (PID $JD2_PID murió). Revisa la consola: busca 'No Console Available' (falta la cuenta de MyJDownloader en Secrets) o un error de Java."
  fi
  free -m 2>/dev/null | head -2 || true
}

stage "PASO 4/4: Supervisando JD2 (relanzamiento sin límite)..."

# 4) Supervisión INDEFINIDA de JD2, en segundo plano. Antes este paso
#    esperaba como máximo 30 min y solo relanzaba JD2 3 veces; si JD2 no
#    respondía en ese rato (la primera actualización tarda ~20 min) o salía
#    después, se quedaba abajo para siempre y solo un Redeploy lo revivía
#    (eso pasó el 2026-12-01: /health en jd2:false indefinido). Ahora el
#    bucle no termina nunca: mientras el contenedor viva, JD2 se relanza
#    cada vez que sale, sin límite de intentos, y se sigue vigilando aun
#    después de que responde por primera vez. El API deprecated escucha en
#    127.0.0.1:3129 o 3128 según la versión (el puente también prueba los
#    dos). Se usa /dev/tcp (solo abre la conexión, no manda datos). NO se
#    usa curl con "GET /": JD2 no entiende ese request y tira
#    NumberFormatException.
echo "[start] Supervisando JD2 (relanzamiento sin límite) en segundo plano..."
(
  set +e
  UP=0
  RESTARTS=0
  DUMPED=0
  WAIT_ITERS=0
  start_jd2
  while true; do
    if (exec 3<>/dev/tcp/127.0.0.1/3129) 2>/dev/null || (exec 3<>/dev/tcp/127.0.0.1/3128) 2>/dev/null; then
      if [ "$UP" -eq 0 ]; then
        echo "[start] ¡JD2 responde! El API está arriba. Todo listo."
        UP=1
      fi
      WAIT_ITERS=0
      DUMPED=0
    elif ! kill -0 $JD2_PID 2>/dev/null; then
      # El API no responde y el proceso murió: relanzar sin límite.
      RESTARTS=$((RESTARTS + 1))
      echo "[start] ¡ERROR DETECTADO! JD2 salió (PID $JD2_PID). Reinicio #$RESTARTS (sin límite)..."
      UP=0
      DUMPED=0
      WAIT_ITERS=0
      sleep 5
      start_jd2
    else
      # JD2 vivo pero sin responder: sigue arrancando/actualizando.
      WAIT_ITERS=$((WAIT_ITERS + 1))
      # A los 5 min sin respuesta, pedirle a Java un volcado de hilos
      # (SIGQUIT): no mata el proceso, solo escribe en la consola en
      # qué está atorado JD2. Una sola vez por cada arranque.
      if [ "$WAIT_ITERS" -eq 30 ] && [ "$DUMPED" -eq 0 ]; then
        DUMPED=1
        echo "[start] JD2 lleva 5 min sin responder; pidiendo volcado de hilos (kill -3)..."
        kill -3 $JD2_PID 2>/dev/null || true
        sleep 10
        echo "[start] Volcado pedido. Revisa la consola (líneas con 'Thread' y 'at ...')."
      fi
      # Cada 5 min, avisar que se sigue esperando (para que se vea el avance).
      if [ $((WAIT_ITERS % 30)) -eq 0 ]; then
        echo "[start] Sigo esperando al API de JD2... van $((WAIT_ITERS / 6)) min. JD2 sigue vivo, solo tarda en arrancar."
      fi
    fi
    sleep 10
  done
) &
SUPERVISOR_PID=$!
echo "[start] Supervisor de JD2 PID $SUPERVISOR_PID."

# 5) Mantener el proceso vivo esperando al puente (si el puente muere, el
#    deployment se detiene, que es lo correcto).
echo "[start] Todo arriba. Esperando al puente (PID $BRIDGE_PID)..."
wait $BRIDGE_PID
