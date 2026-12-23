# StudioBridge — плагин моста между Roblox Studio и локальными скриптами

Универсальный комплект для удалённой работы с **открытой** Roblox Studio из
командной строки/агента: правка сцены, загрузка и выполнение скриптов,
заливка террейна, запуск Lua-кода и юнит-тестов. Проектонезависим — ничего
не завязано на конкретную игру, свободно копируйте в другие проекты.

Состав:
- `StudioBridgePlugin.lua` — плагин Studio (копия в папку плагинов Roblox);
- `live-server.mjs` — локальный HTTP-сервер-очередь команд (порт 8484);
- `push-script.mjs` — загрузка .lua-файла в Studio;
- `run-lua.mjs` — выполнение Lua-кода в Studio и печать результата;
- `README.md` — этот файл.

Архитектура: скрипты кладут команды в очередь сервера, плагин Studio раз в
0.3 c забирает их (`GET /poll`), применяет и отправляет результат в лог
сервера (`POST /report`). Studio при этом может оставаться открытой.

## 0. Получение

```bash
git clone https://github.com/svinogr/studio-bridge.git
```

Или скачайте архив с https://github.com/svinogr/studio-bridge и распакуйте.

## 1. Установка в новый проект (один раз на машину)

1. Скопируйте `StudioBridgePlugin.lua` в папку плагинов Roblox:
   `%LOCALAPPDATA%/Roblox/Plugins/user_StudioBridgePlugin.lua`
   (Windows). Studio загружает плагины только при старте.
2. Запустите Roblox Studio, откройте проект. На панели инструментов
   появится тулбар **StudioBridge** с кнопкой **Bridge** — включите её
   (должна остаться «залипшей»). Без включённой кнопки команды не принимаются.
3. В настройках Studio включите **Studio Access to API Services**
   (HttpEnabled), иначе плагин не сможет ходить на localhost.
4. Запустите сервер в фоне из папки комплекта:
   `node live-server.mjs` (Node.js 18+, фон, без таймаута).
5. Проверка связи: `GET http://localhost:8484/health` должен вернуть
   `{"ok":true,...}`. Если `ok` есть, а команды не применяются — плагин не
   опрашивает сервер: выключите и включите кнопку Bridge.

## 2. Протокол HTTP (порт 8484)

| Метод | Путь | Назначение |
|---|---|---|
| GET | `/health` | Живость сервера: `{ok, pending, logSize}` |
| GET | `/poll` | Забрать команды (делает только плагин, самому не вызывать) |
| POST | `/command` | Поставить команду: `{action, path, args}` |
| POST | `/script` | Загрузить скрипт целиком: `{path, source, create?, className?}` (сам режет source на чанки по 800 символов) |
| GET | `/log` | Лог: `{entries:[{time,kind,id,ok?,message?}]}`; `?since=N` — с позиции |
| POST | `/report` | Отправить результат (делает только плагин) |

Ответ на POST — всегда `{"ok":true, "id":...}` = «в очереди». Реальный
результат приходит в лог как запись `kind:"studio"` с тем же `id` — после
каждой команды читайте `/log` и проверяйте `ok`.

## 3. Пути (path)

Путь строится **со слешами** от корня `game`, НЕ через точки:

- `Workspace/Levels/Level_01/Ground`
- `ReplicatedStorage/Modules/MyModule`
- `ServerScriptService/GameService`
- `StarterPlayer/StarterPlayerScripts/ClientController`
  (клиентские скрипты — строго через сервис `StarterPlayer/...`,
  короткое `StarterPlayerScripts/...` не найдётся)

## 4. Действия (actions) для `/command`

Формат: `{action, path, args}`. Координаты/размеры — массивы `[x,y,z]`,
цвета — `[r,g,b]` 0..255, углы — градусы.

| action | args | Примечание |
|---|---|---|
| `setSize` | `size:[x,y,z]` | BasePart |
| `setCFrame` | `position:[x,y,z]` | BasePart |
| `setColor` | `color:[r,g,b]` | BasePart |
| `setName` | `newName` | |
| `setMaterial` | `material:"Grass"` | имя Enum |
| `setTransparency` | `transparency:0..1` | |
| `setAnchored` | `anchored:true` | |
| `setCanCollide` | `canCollide:true` | |
| `setProperty` | `prop, value` | value = число/строка/булево или `[r,g,b]`; Enum — строка имени |
| `moveBy` | `offset:[x,y,z]` | BasePart и Model |
| `scaleModel` | `scale:1.5` | Model (ScaleTo) |
| `setPivot` | `position`, опц. `rotation:[rx,ry,rz]` | PivotTo — ДВИГАЕТ модель |
| `setWorldPivot` | `position`, опц. `rotation` | только пивот, без движения деталей |
| `reparent` | `parent:"Workspace/..."` | |
| `createPart` | `parent`, `name?`, `size?`, `position?`, `rotation?`, `shape?` ("Cylinder"/"Ball"), `color?` | |
| `createFolder` | `parent`, `name` | не дублирует |
| `createModel` | `parent`, `name` | не дублирует |
| `createValue` | `parent`, `className?` (NumberValue и др.), `name?`, `value?`, `color?` | |
| `spawnTemplate` | `template:"ReplicatedStorage/Assets/..."`, `parent`, `name?`, `position?` | клон + PivotTo |
| `delete` | — | Destroy |
| `terrainFill` | `center:[x,y,z]`, `size:[x,y,z]`, `material?` (по умолчанию Water) | Terrain:FillBlock |
| `setWaterProps` | `color?`, `transparency?`, `waveSize?`, `waveSpeed?`, `reflectance?` | |
| `list` | path | JSON дочерних: `Name [ClassName]` |
| `snapshot` | path | JSON {name, className, size, position, pivot, material, shape, color} |
| `runLua` | `code:"..."` | выполнить Lua в edit-режиме, результат JSON в лог |
| `runTests` | path модуля | `require(path).runAll()`, отчёт JSON в лог |

Скрипты через `/command` тоже возможны действиями `scriptBegin` /
`scriptChunk` / `scriptEnd`, но проще использовать `/script`.

## 5. Железные правила и подводные камни

1. **Плагин НЕ опрашивает сервер во время Play!** Команды, отправленные
   во время плейтеста, копятся в очереди и применятся пачкой ПОСЛЕ
   остановки теста. Если после остановки Studio «молчит» >10 сек —
   выключите и включите кнопку Bridge (перезапускает цикл опроса).
2. **Только слеши в путях.** `ServerScriptService.MyScript` не найдётся.
3. В `StarterPlayerScripts/StarterGui` создавать скрипты только с
   `className:"LocalScript"` — обычный Script там молча не исполняется.
   `className` учитывается только при create; если скрипт уже создан
   неправильным классом — `delete` + create заново.
4. **Ctrl+Z в Studio откатывает правки плагина** (они идут через те же
   механизмы, что ручные). После отмены проверяйте целостность созданного.
5. Изменения живут в сессии Studio до **Ctrl+S**. Любой push — предлагать
   пользователю сохраниться.
6. `require()` в edit-режиме кэширует ModuleScript'ы и не видит новый
   Source из пушей — для проверки свежих модулей грузите через
   `loadstring(module.Source)()`.
7. Внутри кода `runLua` глобальный `script` — от плагина, а не от
   вашего скрипта; результат вернётся только один и должен
   сериализоваться в JSON (строка/число/таблица).
8. Большие Source (>1кБ) через `/script` — сервер сам режет на чанки;
   через `runLua` не шлите длинный код.
9. Два плагина моста одновременно конфликтуют (общий порт 8484) — в
   Plugins должен лежать ровно один файл моста, дубли удалять.
10. После замены файла плагина в `%LOCALAPPDATA%/Roblox/Plugins` нужен
    перезапуск Studio (Studio перезаписывает файл из памяти при выходе —
    править файл только при закрытой Studio).

## 6. Типовой рабочий цикл для агента

```bash
# 0) сервер в фоне, без таймаута
node live-server.mjs

# 1) проверка связи (Studio открыта, кнопка Bridge включена)
curl -s http://localhost:8484/health

# 2) правка сцены
curl -s -X POST http://localhost:8484/command -H "Content-Type: application/json" \
  -d '{"action":"setSize","path":"Workspace/Part1","args":{"size":[8,2,8]}}'
sleep 3 && curl -s http://localhost:8484/log   # в последней studio-записи ok=true

# 3) загрузка/создание скрипта
node push-script.mjs ServerScriptService/GameService ./src/GameService.lua create Script
node push-script.mjs StarterPlayer/StarterPlayerScripts/Hud ./src/Hud.lua create LocalScript
node push-script.mjs ReplicatedStorage/Modules/MathLib ./src/MathLib.lua create ModuleScript

# 4) произвольный Lua (инспекция, тестовые спавны и т.п.)
node run-lua.mjs ./tmp/check.lua

# 5) юнит-тесты (модуль возвращает {runAll() -> отчёт})
curl -s -X POST http://localhost:8484/command -H "Content-Type: application/json" \
  -d '{"action":"runTests","path":"ReplicatedStorage/Modules/tests/loader"}'
```

## 7. Расширение плагина

Новое действие = запись в таблицу `ACTIONS` в `StudioBridgePlugin.lua`
плюс строка в список действий без `path` в `applyCommand`, если оно
само резолвит свои пути. Помните про правило: файл плагина править только
при закрытой Studio, иначе Studio затирает правки при выходе.
