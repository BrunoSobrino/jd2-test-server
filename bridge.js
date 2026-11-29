// bridge.js — Puente entre el bot (.jd) y JDownloader 2.
// Sin dependencias (solo módulos nativos de Node.js).
//
// Endpoints:
//   GET  /                 -> página de estado (sin auth)
//   GET  /health           -> {"ok":true,"jd2":true|false} (sin auth)
//   /api/*                 -> proxy al API local de JD2 en 127.0.0.1:3129 (Basic auth)
//   GET  /files/<nombre>   -> descarga el archivo de la carpeta de descargas (Basic auth)
//
// Variables de entorno:
//   PORT            puerto del puente (lo pone Replit; por defecto 8080)
//   JD_API_USER     usuario para el Basic auth (obligatorio)
//   JD_API_PASSWORD contraseña para el Basic auth (obligatorio)
//   JD_DOWNLOAD_DIR carpeta de descargas de JD2 (por defecto ./downloads)
//   JD_API_HOST     host del API de JD2 (por defecto 127.0.0.1)
//   JD_API_PORT     puerto del API de JD2 (por defecto 3129)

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

function jd2Alive() {
  // Solo se abre la conexión TCP y se cierra, sin mandar ningún dato.
  // Antes se hacía un http.get a "/" y JD2 recibía un "GET / HTTP/1.1" que
  // su servidor no entiende: lo intentaba leer como tamaño de chunk
  // hexadecimal y tiraba NumberFormatException en el log.
  return new Promise((resolve) => {
    const socket = net.connect(JD_PORT, JD_HOST);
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
    jd2Alive().then((alive) => {
      sendJson(res, 200, { ok: true, jd2: alive, time: new Date().toISOString() });
    });
    return;
  }

  if (pathname === '/api' || pathname.startsWith('/api/')) {
    if (!checkAuth(req)) {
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
      const headers = { ...req.headers };
      delete headers.host;
      delete headers.connection;
      delete headers['content-length'];
      // El body ya viene completo en un Buffer: se reenvía con Content-Length
      // fijo, así que hay que quitar Transfer-Encoding (si no, JD2 recibe un
      // body ambiguo y la respuesta sale vacía).
      delete headers['transfer-encoding'];
      if (body.length) headers['content-length'] = String(body.length);
      const proxy = http.request(
        { host: JD_HOST, port: JD_PORT, path: jdPath, method: req.method, headers, timeout: 60000 },
        (jdRes) => {
          res.writeHead(jdRes.statusCode, jdRes.headers);
          jdRes.pipe(res);
        }
      );
      proxy.on('timeout', () => {
        proxy.destroy();
        sendJson(res, 502, { error: 'jd2 timeout' });
      });
      proxy.on('error', () => {
        sendJson(res, 502, { error: 'jd2 no responde' });
      });
      proxy.end(body);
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
    const filePath = path.join(DOWNLOAD_DIR, base);
    fs.stat(filePath, (err, st) => {
      if (err || !st.isFile()) {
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
    return;
  }

  sendJson(res, 404, { error: 'no existe' });
});

server.listen(PORT, '0.0.0.0', () => {
  console.log('[puente] Escuchando en 0.0.0.0:' + PORT + ' | JD2 en ' + JD_HOST + ':' + JD_PORT + ' | descargas en ' + DOWNLOAD_DIR);
});
