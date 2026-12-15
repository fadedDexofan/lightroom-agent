# Установка

Установите lightroom-agent в каждый агент, которым пользуетесь; любой путь заканчивается одним и тем же [шагом в Lightroom](#finish-in-lightroom).

## Claude Code

Установите плагин для агента, как описано в разделе [Быстрый старт](../README.ru.md#quick-start). Плагин включает сервер со всеми наборами инструментов и [скилл](../README.ru.md#the-bundled-skill) в комплекте. Для обновления выполните `claude plugin marketplace update lightroom-agent`, затем `claude plugin update lightroom-agent@lightroom-agent`; для удаления — `claude plugin uninstall lightroom-agent@lightroom-agent`. После установки или обновления перезапустите Claude Code.

<a id="codex-cli"></a>

## Codex CLI

```sh
codex plugin marketplace add fadedDexofan/lightroom-agent
codex plugin add lightroom-agent@lightroom-agent
```

Для обновления выполните `codex plugin marketplace upgrade lightroom-agent`, начните новую сессию и один раз перезапустите Lightroom; если в сессии нет инструментов Lightroom, удалите плагин и добавьте его заново. Для удаления — `codex plugin remove lightroom-agent@lightroom-agent`. `codex exec` начинает первый ход, не дожидаясь серверов MCP, поэтому инструменты Lightroom могут появиться лишь через несколько секунд после начала сессии. В Codex CLI 0.170.0 при `approval_policy = "never"` `codex exec` не предлагал ни одного инструмента MCP.

Если инструменты плагина не появляются, объявите сервер в `~/.codex/config.toml`, заменив `<version>` на свой релиз (его показывает `codex plugin list`). Эта запись заменяет сервер плагина; при обновлении держите её версию равной версии плагина.

```toml
[mcp_servers.lightroom]
command = "npx"
args = ["-y", "lightroom-agent@<version>"]
env = { LIGHTROOM_AGENT_TOOLSETS = "all", LIGHTROOM_AGENT_SERVE_SKILL = "false" }
env_vars = ["LIGHTROOM_AGENT_REQUEST_PORT", "LIGHTROOM_AGENT_RESPONSE_PORT", "LIGHTROOM_AGENT_READ_ONLY"]
```

<a id="claude-desktop"></a>

## Claude Desktop

Скачайте `lightroom-agent-<version>.mcpb` из [последнего релиза](https://github.com/fadedDexofan/lightroom-agent/releases) и откройте его; Claude Desktop установит его как расширение. В настройках расширения задаются наборы инструментов, режим только для чтения и порты запросов и ответов плагина. Для обновления откройте `.mcpb` более нового релиза; для удаления удалите расширение в настройках Claude Desktop.

<a id="any-other-mcp-client"></a>

## Любой другой клиент MCP

Задайте команду, аргументы и переменные окружения из примера ниже в настройках MCP вашего клиента. Пример подходит для клиентов, которые принимают объект `mcpServers`. Замените `<version>` на версию [последнего релиза](https://github.com/fadedDexofan/lightroom-agent/releases).

```json
{
  "mcpServers": {
    "lightroom": {
      "command": "npx",
      "args": ["-y", "lightroom-agent@<version>"],
      "env": { "LIGHTROOM_AGENT_TOOLSETS": "all" }
    }
  }
}
```

`all` добавляет инструменты модуля «Обработка» и масок к набору `core` по умолчанию. Не снимайте закрепление версии: сервер отказывается работать с плагином Lightroom другой сборки, поэтому все клиенты должны запускать одну и ту же. Для обновления смените версию во всех клиентах. Клиентам, которые загружают скиллы с серверов MCP, сервер отдаёт скилл как скилл, а любому клиенту предлагает его как промпт MCP `guide`.

<a id="release-zip"></a>

## Плагин Lightroom из zip-архива релиза

Сервер устанавливает плагин Lightroom, когда его запускает клиент MCP. Команда `call` из командной строки этого не делает, поэтому если вы пользуетесь только `call`, сначала установите плагин Lightroom:

1. Закройте Lightroom Classic.
2. Из релиза, версия которого совпадает с версией вашего сервера, скачайте `LightroomAgent.lrplugin-<version>.zip` и распакуйте его.
3. Если `LightroomAgent.lrplugin` уже есть в папке Modules или Plugins Lightroom, обновите его на месте командой `npx -y lightroom-agent@<version> install-plugin` (см. [Завершение в Lightroom](#finish-in-lightroom)). Иначе переместите распакованную папку в папку Modules: `~/Library/Application Support/Adobe/Lightroom/Modules/` на macOS, `%APPDATA%\Adobe\Lightroom\Modules\` на Windows. Если папки `Modules` нет, создайте её. Если установлен `LightroomMCP.lrplugin`, удалите его: оба плагина используют одни и те же порты.
4. Откройте Lightroom и проверьте статус, как в шагах 2 и 3 раздела [Завершение в Lightroom](#finish-in-lightroom). Затем выполните `npx -y lightroom-agent@<version> call list_collections` с версией из шага 2. Команда выводит результат в JSON и при успешном вызове завершается с кодом 0.

Zip-архив и npm-пакет одного релиза содержат одну и ту же сборку плагина Lightroom, поэтому сервер этого релиза принимает такую копию и не трогает её.

<a id="from-source"></a>

## Из исходного кода

Для сборки нужны Node.js и [rustup](https://rustup.rs/): при первой сборке он устанавливает закреплённый тулчейн Rust с целью `wasm32-wasip1` для кодека изображений сервера: он измеряет изображения, а также масштабирует, обрезает или пережимает JPEG, которые отправляет сервер; превью, которое уже подходит по размеру, передаётся без изменений.

```sh
git clone https://github.com/fadedDexofan/lightroom-agent.git
cd lightroom-agent
npm --prefix server ci
npm --prefix server run build

# Claude Code, только в этой папке (добавьте --scope user для всех проектов)
claude mcp add lightroom -e LIGHTROOM_AGENT_TOOLSETS=all -- node "$PWD/server/dist/index.js"
# Codex
codex mcp add lightroom --env LIGHTROOM_AGENT_TOOLSETS=all --env LIGHTROOM_AGENT_REQUEST_PORT=58763 --env LIGHTROOM_AGENT_RESPONSE_PORT=58764 --env LIGHTROOM_AGENT_READ_ONLY=false -- node "$PWD/server/dist/index.js"
```

Перед запуском команды Codex укажите те же порты, что и в Диспетчере плагинов, а для доступа только на чтение замените `LIGHTROOM_AGENT_READ_ONLY=false` на `LIGHTROOM_AGENT_READ_ONLY=true`.

Для обновления выполните `git pull` и `npm --prefix server run build`, закройте все клиенты, выполните `node server/dist/index.js install-plugin`, перезапустите Lightroom, затем запустите клиенты. Сервер автоматически обновляет плагин Lightroom до более новой версии. Если номер версии остался прежним, а сборка изменилась, установите её вручную командой `install-plugin`, как описано выше. Работа с кодом описана в [CONTRIBUTING.md](../CONTRIBUTING.md).

<a id="finish-in-lightroom"></a>

## Завершение в Lightroom

1. Запустите агента. Его сервер lightroom-agent устанавливает плагин Lightroom, обновляет более старый или восстанавливает свою сборку.
2. Закройте Lightroom Classic, если он запущен, откройте его и выведите его окно на передний план. Только тогда Lightroom запускает плагины.
3. В **Файл → Диспетчер плагинов** (File → Plug-in Manager) выберите **Lightroom Agent**: его статус — `Running: true`. Если там `false`, нажмите **Start Server**.
4. Попросите агента: *Покажи мои коллекции Lightroom.* Он ответит названиями ваших коллекций или сообщит, что в каталоге их нет. Если ответа нет, см. [Что-то не работает?](../README.ru.md#something-not-working)

После любого обновления сначала перезапустите все клиенты, затем Lightroom, чтобы он загрузил установленный плагин Lightroom. До этого вызовы инструментов завершаются ошибкой "Lightroom has loaded a different plug-in build". Если клиент отказывается работать с плагином, установленным на диске, найдите его сообщение в разделе [Устранение неполадок](../README.ru.md#troubleshooting).

<a id="the-focus-component"></a>

## Компонент фокуса

`assess_focus` ранжирует фотографии птиц и людей в серии по размытию глаза. Если глаз измерить не удалось, кадры ранжируются отдельно по размытию в пределах всей птицы или лица. Оценку получают только области с различимыми контурами. Координаты объекта и глаза, по которому измерено размытие, доступны для любой камеры, если размеры проявленного кадра совпадают с размерами, которые хранит Lightroom. Для этого нужен focus worker с тремя моделями. Этот компонент устанавливается отдельно от MIT-пакетов. Без него вызов завершается ошибкой и называет команду ниже; все остальные инструменты работают и без него. `npx -y lightroom-agent@<version> install-focus` (или `node server/dist/index.js install-focus` в папке исходного кода) загружает из релиза GitHub той же версии, что и сервер, исполняемый файл для этого компьютера (macOS на Apple silicon или Windows x64), три модели, тексты их лицензий и файл со ссылками на исходный код, сверяет каждый файл с `focus-SHA256SUMS` релиза и только после этого заменяет ими `~/.config/lightroom-agent/focus`. Прежний компонент остаётся на месте, пока новый не установлен, а прерванную установку исправляет следующая. Последняя строка вывода называет лицензии: собственный код исполняемого файла распространяется по MIT и компонуется с rawler по LGPL-2.1, модели для птиц распространяются по AGPL-3.0, а YuNet по MIT. Версия исполняемого файла должна совпадать с версией сервера, поэтому после обновления lightroom-agent выполните команду снова. Для папки исходного кода между релизами нет релиза её версии, из которого можно загрузить компонент.

<a id="install-plugin"></a>

## install-plugin и удаление

`node server/dist/index.js install-plugin` (или `npx -y lightroom-agent@<version> install-plugin`) копирует плагин Lightroom этого сервера поверх уже установленной копии в папке Modules или Plugins Lightroom, а если её нет — в папку Modules. Команда заменяет установленную копию, если её Lua-файлы отличаются от файлов этой сборки, — неважно, старше эта копия или новее. Если при этом версия понижается, команда сообщает об этом. Если файлы совпадают, команда оставляет копию на месте. Команда отказывается работать, пока плагином Lightroom владеет запущенный сервер lightroom-agent на тех же портах, поэтому сначала закройте клиенты; о нестандартных портах см. [reference.md](reference.md#configuration). Если установлен `LightroomMCP.lrplugin`, команда тоже отказывается работать, поскольку оба плагина используют одни и те же порты: закройте Lightroom и сначала удалите эту папку.

Для удаления уберите плагин для агента или запись сервера, затем удалите установленную папку `LightroomAgent.lrplugin` (её расположение показывает Диспетчер плагинов) и `~/.config/lightroom-agent`.
