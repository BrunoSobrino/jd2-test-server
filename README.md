# JD2 Server — JDownloader 2 + puente para el bot (.jd)

Servidor de JDownloader 2 para el comando `.jd` de TheMystic-Bot-MD.
Se importa a Replit **desde GitHub** (sin usar la IA de Replit).

## Qué hace

- **JDownloader 2** corre headless en el Replit, con su API local en el puerto `3129`.
- **`bridge.js`** (Node.js, sin dependencias) expone el API de JD2 al bot:
  - `GET /health` → `{"ok": true, "jd2": true|false}` (sin auth, para revisar si está vivo)
  - `/api/*` → proxy al API local de JD2 (con Basic auth)
  - `GET /files/<nombre>` → descarga el archivo de la carpeta `downloads/` (con Basic auth)
- **`setup.sh`** descarga `JDownloader.jar`, hace la primera actualización y pone la
  carpeta de descargas en `./downloads`.
- **`start.sh`** arranca JD2, espera a que su API responda y luego arranca el puente.

## Cómo ponerlo en Replit (sin la IA)

1. En Replit: **Create Repl → Import from GitHub** y pega la URL de este repo.
   Replit instala Java 21 y Node.js 20 solo (ver `replit.nix`) y corre `bash start.sh`.
2. En el Replit, abre **Secrets** (Tools → Secrets) y pon:
   - `JD_API_USER` → el usuario que tú elijas (por ejemplo `mystic`)
   - `JD_API_PASSWORD` → la contraseña que tú elijas (que no sea `1234`)
3. Dale **Run**. La primera vez tarda varios minutos (JD2 descarga su núcleo).
   Revisa que `/health` responda `{"ok": true, "jd2": true}`.
4. **Deploy** (publicar) el Replit y copia su URL pública, por ejemplo
   `https://jd2-test-server.tu-usuario.repl.co`.

## Conectar el bot (panel)

En las variables del panel pon las **mismas** credenciales que en los Secrets de Replit:

- `JD_API_URL=https://<url-publica>/api`
- `JD_FILE_URL=https://<url-publica>/files`
- `JD_API_USER=<el mismo usuario>`
- `JD_API_PASSWORD=<la misma contraseña>`

Reinicia el bot y prueba `.jd <enlace de MediaFire>`.

## Límites del plan gratis de Replit

- El Replit se duerme a los 15 min sin uso (hay que abrirlo para despertarlo).
- Disco y RAM chicos: solo para test, archivos pequeños.
- El sistema de archivos publicado no es persistente.
