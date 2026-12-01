// bridge.js — Puente entre el bot (.jd) y JDownloader 2.
// Sin dependencias (solo módulos nativos de Node.js).
//
// Endpoints:
//   GET  /                 -> página de estado (sin auth)
//   GET  /health           -> {"ok":true,"jd2":true|false,"port":3129|3128|null} (sin auth)
//   /api/*                 -> proxy al API local de JD2 en 127.0.0.1:3129 o 3128 (Basic auth)
//   GET  /files/<nombre>   -> descarga el archivo de la carpeta de descargas (Basic auth)
//
// El API local de JD2 (deprecated) puede escuchar en 3129 o en 3128 según la
// versión/configuración, así que el puente prueba los dos puertos y usa el
// que responda. El puerto de JD_API_PORT se prueba primero.
//
// Variables de entorno:
//   PORT            puerto del puente (lo pone Replit; por defecto 8080)
//   JD_API_USER     usuario para el Basic auth (obligatorio)
//   JD_API_PASSWORD contraseña para el Basic auth (obligatorio)
//   JD_DOWNLOAD_DIR carpeta de descargas de JD2 (por defecto ./downloads)
//   JD_API_HOST     host del API de JD2 (por defecto 127.0.0.1)
//   JD_API_PORT     puerto preferido del API de JD2 (por defecto 3129)

const http = require('http');
const net = require('net');
const fs = require('fs');
const path = require('path');

const PORT = parseInt(process.env.PORT || '8080', 10);
const JD_USER = process.env.JD_API_USER || '';
const JD_PASS = process.env.JD_API_PASSWORD || '';
const DOWNLOAD_DIR = path.resolve(process.env.JD_DOWNLOAD_DIR || './downloads');
const JD_HOST = process.env.JD_API_HOST || '127.0.0.1';
const JD_PORT = parseInt(process.env.JD_API_PORT || '3129', 10);
const MAX_BODY = 10 * 1024 * 1024; // 10 MB
// Puertos a probar para el API de JD2: el configurado primero, luego el otro
// (3129 <-> 3128). El API deprecated escucha en uno de los dos según versión.
const JD_PORTS = JD_PORT === 3129 ? [3129, 3128] : JD_PORT === 3128 ? [3128, 3129] : [JD_PORT, 3129, 3128];

if (!JD_USER || !JD_PASS) {
  console.error('[puente] ERROR: faltan JD_API_USER y/o JD_API_PASSWORD. Ponlas en los Secrets de Replit y vuelve a correr.');
  process.exit(1);
}

function checkAuth(req) {
  const h = req.headers.authorization || '';
  if (!h.startsWith('Basic ')) return false;
  let decoded = '';
  try {
    decoded = Buffer.from(h.slice(6), 'base64').toString('utf8');
  } catch {
    return false;
  }
  const idx = decoded.indexOf(':');
  if (idx < 0) return false;
  const user = decoded.slice(0, idx);
  const pass = decoded.slice(idx + 1);
  return user === JD_USER && pass === JD_PASS;
}

function sendJson(res, status, obj) {
  if (res.headersSent) return;
  const body = JSON.stringify(obj);
  res.writeHead(status, { 'Content-Type': 'application/json', 'Content-Length': Buffer.byteLength(body) });
  res.end(body);
}

function unauthorized(res) {
  res.writeHead(401, { 'WWW-Authenticate': 'Basic realm="jd2"', 'Content-Type': 'application/json' });
  res.end(JSON.stringify({ error: 'auth' }));
}

function tryPort(port) {
  // Solo se abre la conexión TCP y se cierra, sin mandar ningún dato.
  // Antes se hacía un http.get a "/" y JD2 recibía un "GET / HTTP/1.1" que
  // su servidor no entiende: lo intentaba leer como tamaño de chunk
  // hexadecimal y tiraba NumberFormatException en el log.
  return new Promise((resolve) => {
    const socket = net.connect(port, JD_HOST);
    socket.setTimeout(2000);
    socket.on('connect', () => {
      socket.destroy();
      resolve(true);
    });
    socket.on('timeout', () => {
      socket.destroy();
      resolve(false);
    });
    socket.on('error', () => resolve(false));
  });
}

// Puerto del API de JD2 detectado (caché breve para no probar en cada llamada).
let apiPort = null;
let apiPortCheckedAt = 0;
const API_PORT_CACHE_MS = 30000;

async function findApiPort() {
  const now = Date.now();
  if (apiPort !== null && now - apiPortCheckedAt < API_PORT_CACHE_MS) return apiPort;
  for (const port of JD_PORTS) {
    // eslint-disable-next-line no-await-in-loop
    if (await tryPort(port)) {
      apiPort = port;
      apiPortCheckedAt = now;
      return port;
    }
  }
  apiPort = null;
  apiPortCheckedAt = now;
  return null;
}

function logQuerySummary(jdPath, status, bodyBuf) {
  // Resume la respuesta de queryPackages/queryLinks para el log: cuántos
  // paquetes/enlaces devolvió JD2 y con qué nombres. Así se ve en la
  // consola si el .jd llegó, si se creó el paquete y si hay formatos.
  let text = '';
  try {
    text = bodyBuf.toString('utf8');
  } catch {
    console.log(`[api] ${jdPath} -> ${status} (${bodyBuf.length} bytes, no es texto)`);
    return;
  }
  let data = null;
  try {
    data = JSON.parse(text);
  } catch {
    console.log(`[api] ${jdPath} -> ${status} (${bodyBuf.length} bytes): ${text.slice(0, 200)}`);
    return;
  }
  const list = Array.isArray(data) ? data : (data && Array.isArray(data.data) ? data.data : []);
  if (jdPath.includes('/queryPackages')) {
    const names = list.map((p) => `${p.name || '?'} (${(p.links || []).length || 0} enlaces)`).slice(0, 5);
    console.log(`[api] ${jdPath} -> ${status}, ${list.length} paquete(s): ${names.join(' | ') || '(ninguno)'}`);
  } else {
    const names = list.map((l) => `${l.name || l.url || '?'} (${l.bytesTotal || l.size || 0} bytes)`).slice(0, 5);
    console.log(`[api] ${jdPath} -> ${status}, ${list.length} enlace(s): ${names.join(' | ') || '(ninguno)'}`);
  }
}

function jd2Alive() {
  return findApiPort().then((port) => ({ alive: port !== null, port }));
}

// Busca un archivo por su nombre base dentro de un directorio y sus
// subcarpetas (hasta maxDepth niveles). Devuelve la ruta completa o null.
// JD2 a veces guarda el archivo en ./downloads/<paquete>/archivo.
function findFileRecursive(dir, base, maxDepth) {
  if (maxDepth < 0) return null;
  let entries;
  try {
    entries = fs.readdirSync(dir, { withFileTypes: true });
  } catch {
    return null;
  }
  for (const entry of entries) {
    const full = path.join(dir, entry.name);
    if (entry.isFile() && entry.name === base) return full;
  }
  for (const entry of entries) {
    if (!entry.isDirectory()) continue;
    const sub = path.join(dir, entry.name);
    // Log de búsqueda: se ve en la consola de Replit qué carpetas revisa.
    console.log('[files] buscando en: ' + sub);
    const found = findFileRecursive(sub, base, maxDepth - 1);
    if (found) return found;
  }
  return null;
}

const server = http.createServer((req, res) => {
  const u = new URL(req.url, 'http://localhost');
  const pathname = u.pathname;

  if (req.method === 'GET' && pathname === '/') {
    const body = '<h1>Puente JD2</h1><p>JD2 + puente corriendo. Revisa <a href="/health">/health</a>.</p>';
    res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8', 'Content-Length': Buffer.byteLength(body) });
    res.end(body);
    return;
  }

  if (req.method === 'GET' && pathname === '/health') {
    jd2Alive().then(({ alive, port }) => {
      sendJson(res, 200, { ok: true, jd2: alive, port: port || null, time: new Date().toISOString() });
    });
    return;
  }

  if (pathname === '/api' || pathname.startsWith('/api/')) {
    if (!checkAuth(req)) {
      console.log(`[api] 401 (auth fallida) ${req.method} ${pathname}`);
      unauthorized(res);
      return;
    }
    // Proxy al API de JD2: /api/linkgrabberv2/addLinks -> /linkgrabberv2/addLinks
    const jdPath = pathname === '/api' ? '/' : pathname.slice(4) + (u.search || '');
    const chunks = [];
    let size = 0;
    let tooBig = false;
    req.on('data', (c) => {
      size += c.length;
      if (size > MAX_BODY) {
        tooBig = true;
        sendJson(res, 413, { error: 'body muy grande' });
        req.destroy();
        return;
      }
      chunks.push(c);
    });
    req.on('end', () => {
      if (tooBig || res.headersSent) return;
      const body = Buffer.concat(chunks);
      // Log de cada solicitud (para ver en la consola si el .jd llega):
      // método, endpoint y un resumen del body (URL y packageName en
      // addLinks; packageUUIDs en queryLinks). Sin mostrar credenciales.
      let preview = '';
      if (body.length) {
        try {
          const j = JSON.parse(body.toString('utf8'));
          if (j.links) preview = ` links=${String(j.links).slice(0, 120)}`;
          if (j.packageName) preview += ` paquete="${j.packageName}"`;
          if (j.packageUUIDs) preview += ` uuids=${JSON.stringify(j.packageUUIDs).slice(0, 80)}`;
          if (j.linkIds) preview += ` linkIds=${JSON.stringify(j.linkIds).slice(0, 80)}`;
        } catch {
          preview = ` body=${body.toString('utf8').slice(0, 120)}`;
        }
      }
      console.log(`[api] ${req.method} ${jdPath}${preview}`);
      const headers = { ...req.headers };
      delete headers.host;
      delete headers.connection;
      delete headers['content-length'];
      // El body ya viene completo en un Buffer: se reenvía con Content-Length
      // fijo, así que hay que quitar Transfer-Encoding (si no, JD2 recibe un
      // body ambiguo y la respuesta sale vacía).
      delete headers['transfer-encoding'];
      if (body.length) headers['content-length'] = String(body.length);
      findApiPort().then((port) => {
        if (port === null || res.headersSent) {
          if (!res.headersSent) sendJson(res, 502, { error: 'jd2 no responde' });
          return;
        }
        const proxy = http.request(
          { host: JD_HOST, port, path: jdPath, method: req.method, headers, timeout: 60000 },
          (jdRes) => {
            // queryPackages/queryLinks: se guarda la respuesta para resumirla
            // en el log (cuántos paquetes/enlaces y sus nombres) y luego se
            // reenvía tal cual al bot.
            const isQuery = jdPath.includes('/queryPackages') || jdPath.includes('/queryLinks');
            if (isQuery) {
              const out = [];
              jdRes.on('data', (c) => out.push(c));
              jdRes.on('end', () => {
                const respBody = Buffer.concat(out);
                logQuerySummary(jdPath, jdRes.statusCode, respBody);
                if (res.headersSent) return;
                const rh = { ...jdRes.headers };
                delete rh['transfer-encoding'];
                rh['content-length'] = String(respBody.length);
                res.writeHead(jdRes.statusCode, rh);
                res.end(respBody);
              });
            } else {
              console.log(`[api] ${req.method} ${jdPath} -> ${jdRes.statusCode}`);
              res.writeHead(jdRes.statusCode, jdRes.headers);
              jdRes.pipe(res);
            }
          }
        );
        proxy.on('timeout', () => {
          proxy.destroy();
          sendJson(res, 502, { error: 'jd2 timeout' });
        });
        proxy.on('error', () => {
          // El puerto detectado ya no responde: limpiar el caché para que la
          // próxima llamada vuelva a detectar (3129 <-> 3128).
          apiPort = null;
          apiPortCheckedAt = 0;
          sendJson(res, 502, { error: 'jd2 no responde' });
        });
        proxy.end(body);
      });
    });
    req.on('error', () => {
      sendJson(res, 400, { error: 'bad request' });
    });
    return;
  }

  if (req.method === 'GET' && pathname.startsWith('/files/')) {
    if (!checkAuth(req)) {
      unauthorized(res);
      return;
    }
    let name = '';
    try {
      name = decodeURIComponent(pathname.slice('/files/'.length));
    } catch {
      sendJson(res, 400, { error: 'bad name' });
      return;
    }
    const base = path.basename(name);
    if (!base || base !== name || name.includes('/') || name.includes('\\') || name.includes('..')) {
      sendJson(res, 400, { error: 'bad name' });
      return;
    }
    // JD2 guarda el archivo a veces en una subcarpeta del paquete
    // (./downloads/<nombre del paquete>/menu.png) y no directo en
    // ./downloads. Se busca primero arriba y luego en subcarpetas.
    const serveFile = (filePath) => {
      fs.stat(filePath, (err, st) => {
        if (err || !st.isFile()) {
          // No está: se registra qué hay en la carpeta de descargas para
          // diagnosticar dónde lo puso JD2.
          try {
            const entries = fs.readdirSync(DOWNLOAD_DIR, { withFileTypes: true }).map((e) => e.isDirectory() ? e.name + '/' : e.name);
            console.log('[files] "' + base + '" no existe. En ' + DOWNLOAD_DIR + ': ' + (entries.join(', ') || '(vacío)'));
          } catch (e) {
            console.log('[files] "' + base + '" no existe. No se pudo listar ' + DOWNLOAD_DIR + ': ' + e.message);
          }
          sendJson(res, 404, { error: 'no existe', file: base });
          return;
        }
        res.writeHead(200, {
          'Content-Type': 'application/octet-stream',
          'Content-Length': st.size,
          'Content-Disposition': 'attachment; filename="' + base.replace(/"/g, '') + '"',
        });
        fs.createReadStream(filePath).pipe(res);
      });
    };
    const topPath = path.join(DOWNLOAD_DIR, base);
    fs.stat(topPath, (err, st) => {
      if (!err && st.isFile()) {
        serveFile(topPath);
        return;
      }
      // No está en la raíz: se busca en subcarpetas (loading en los logs).
      console.log('[files] "' + base + '" no está en la raíz, buscando en subcarpetas de ' + DOWNLOAD_DIR + '...');
      const found = findFileRecursive(DOWNLOAD_DIR, base, 3);
      if (found) {
        console.log('[files] "' + base + '" encontrado en subcarpeta: ' + found);
        serveFile(found);
      } else {
        serveFile(topPath); // dará el 404 con el listado de diagnóstico
      }
    });
    return;
  }

  sendJson(res, 404, { error: 'no existe' });
});

server.listen(PORT, '0.0.0.0', () => {
  console.log('[puente] Escuchando en 0.0.0.0:' + PORT + ' | JD2 en ' + JD_HOST + ':' + JD_PORTS.join('/') + ' | descargas en ' + DOWNLOAD_DIR);
});
