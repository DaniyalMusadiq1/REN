const express = require('express');
const { WebSocketServer } = require('ws');
const app = express();
app.disable('x-powered-by');
app.use(express.json({ limit: '64kb' }));
app.get('/', (_req, res) => res.type('html').send('<!doctype html><html lang="en"><meta name="viewport" content="width=device-width,initial-scale=1"><title>REN Remote SIM</title><style>body{font:16px system-ui;margin:12vh auto;max-width:680px;padding:24px;color:#17244d;background:#f5f6fa}main{background:white;padding:32px;border-radius:20px}h1{margin-bottom:8px}</style><main><h1>REN Remote SIM</h1><p>REN service is running. Account and device pairing are not yet enabled.</p><p><a href="/health">Service health</a></p></main></html>'));
app.get('/health', (_req, res) => res.json({ ok: true, service: 'ren-api', apiReady: false }));
// All sensitive API routes are deliberately unavailable until identity, device authorization,
// encrypted message handling, and abuse controls have been implemented and reviewed.
app.all('/v1/*', (_req, res) => res.status(503).json({ error: 'api_not_ready', message: 'Remote SMS API is not enabled on this build.' }));
const server = app.listen(process.env.PORT || 8080);
const wss = new WebSocketServer({ noServer: true });
server.on('upgrade', (_req, socket) => { socket.write('HTTP/1.1 503 Service Unavailable\r\nConnection: close\r\n\r\n'); socket.destroy(); });
process.on('SIGTERM', () => { wss.close(); server.close(() => process.exit(0)); });
