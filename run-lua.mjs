// usage: node run-lua.mjs <file.lua> — выполняет код в Studio через
// StudioBridgePlugin (runLua) и печатает результат из лога сервера.
import { readFileSync } from 'fs';
const [file] = process.argv.slice(2);
const code = readFileSync(file, 'utf8');
const resp = await fetch('http://localhost:8484/command', {
  method: 'POST',
  headers: { 'Content-Type': 'application/json' },
  body: JSON.stringify({ action: 'runLua', args: { code } }),
});
console.log('queued:', JSON.stringify(await resp.json()));
await new Promise(r => setTimeout(r, 3000));
const log = await (await fetch('http://localhost:8484/log')).json();
const results = log.entries.filter(e => e.kind === 'studio' && /runLua|\\"ok\\"/.test(e.message || ''));
const last = results[results.length - 1];
if (last) {
  console.log(last.ok ? 'OK' : 'FAIL', last.message);
} else {
  console.log('NO runLua result in log');
}
