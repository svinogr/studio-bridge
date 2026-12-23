import http from 'node:http';

const PORT = 8484;
const pending = []; // команды, ожидающие pickup плагином
const log = [];     // подтверждения/ошибки от Studio

function pushLog(entry) {
  log.push({ time: new Date().toISOString(), ...entry });
  if (log.length > 200) log.shift();
}

const server = http.createServer((req, res) => {
  const url = new URL(req.url, `http://localhost:${PORT}`);
  res.setHeader('Content-Type', 'application/json');

  const readBody = () =>
    new Promise((resolve) => {
      let data = '';
      req.on('data', (c) => (data += c));
      req.on('end', () => {
        try { resolve(JSON.parse(data || '{}')); } catch { resolve(null); }
      });
    });

  if (req.method === 'GET' && url.pathname === '/health') {
    res.end(JSON.stringify({ ok: true, pending: pending.length, logSize: log.length }));
    return;
  }

  if (req.method === 'GET' && url.pathname === '/poll') {
    // Плагин Studio забирает накопленные команды
    res.end(JSON.stringify({ commands: pending.splice(0, pending.length) }));
    return;
  }

  if (req.method === 'POST' && url.pathname === '/command') {
    readBody().then((body) => {
      if (!body || !body.action) {
        res.statusCode = 400;
        res.end(JSON.stringify({ ok: false, error: 'missing action' }));
        return;
      }
      const id = `${Date.now()}-${pending.length}`;
      pending.push({ id, ...body });
      pushLog({ kind: 'queued', id, action: body.action, path: body.path });
      res.end(JSON.stringify({ ok: true, id }));
    });
    return;
  }

  if (req.method === 'POST' && url.pathname === '/script') {
    // Большой скрипт: кладём в очередь кусками, плагин соберёт и применит.
    readBody().then((body) => {
      if (!body || !body.path || typeof body.source !== 'string') {
        res.statusCode = 400;
        res.end(JSON.stringify({ ok: false, error: 'missing path/source' }));
        return;
      }
      const CHUNK = 800; // лимит HttpService ~1кБ, берём с запасом
      const total = Math.max(1, Math.ceil(body.source.length / CHUNK));
      const makeId = () => `${Date.now()}-${pending.length}`;
      const firstId = makeId();
      pending.push({ id: firstId, action: 'scriptBegin', path: body.path, args: { total, create: !!body.create, className: body.className || 'Script' } });
      for (let i = 0; i < total; i++) {
        pending.push({
          id: makeId(),
          action: 'scriptChunk',
          path: body.path,
          args: { index: i, data: body.source.slice(i * CHUNK, (i + 1) * CHUNK) },
        });
      }
      const lastId = makeId();
      pending.push({ id: lastId, action: 'scriptEnd', path: body.path });
      pushLog({ kind: 'queued', id: firstId, action: 'script', path: body.path, chunks: total });
      res.end(JSON.stringify({ ok: true, id: firstId, chunks: total }));
    });
    return;
  }

  if (req.method === 'POST' && url.pathname === '/report') {
    readBody().then((body) => {
      if (body) pushLog({ kind: 'studio', ...body });
      res.end(JSON.stringify({ ok: true }));
    });
    return;
  }

  if (req.method === 'GET' && url.pathname === '/log') {
    const since = Number(url.searchParams.get('since') || 0);
    res.end(JSON.stringify({ entries: log.slice(since) }));
    return;
  }

  res.statusCode = 404;
  res.end(JSON.stringify({ ok: false }));
});

server.listen(PORT, () => console.log(`live-server listening on http://localhost:${PORT}`));
