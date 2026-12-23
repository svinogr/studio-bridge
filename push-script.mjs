// usage: node push-script.mjs <studio-path> <file> [create] [className]
// Отправляет файл со скриптом в открытую Studio (через live-server) и
// ждёт подтверждения применения. Пути — со слешами от корня game:
//   ReplicatedStorage/Modules/MyModule (модуль уже должен существовать)
//   ServerScriptService/MyScript ../src/MyScript.lua create Script
//   StarterPlayer/StarterPlayerScripts/MyClient ../src/MyClient.lua create LocalScript
import { readFileSync } from 'fs';
const [studioPath, file, create, className] = process.argv.slice(2);
const source = readFileSync(file, 'utf8');
const body = { path: studioPath, source };
if (create) body.create = true;
if (className) body.className = className;
const resp = await fetch('http://localhost:8484/script', {
  method: 'POST',
  headers: { 'Content-Type': 'application/json' },
  body: JSON.stringify(body),
});
console.log('script:', JSON.stringify(await resp.json()));
await new Promise(r => setTimeout(r, 2500));
const log = await (await fetch('http://localhost:8484/log')).json();
const updates = log.entries.filter(e => e.kind === 'studio' && /source updated/.test(e.message || ''));
console.log(updates.length ? updates.map(e => e.message).join('\n') : 'NO source updated confirmation');
