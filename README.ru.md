<p align="center"><a href="README.md">English</a> | <b>Русский</b> | <a href="README.zh-TW.md">繁體中文</a> | <a href="README.ja.md">日本語</a></p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/banner-dark.png">
    <img src="docs/assets/banner-light.png" alt="lightroom-agent: ваш ИИ-агент обрабатывает фото в Lightroom Classic и проверяет результат" width="100%">
  </picture>
</p>

<p align="center">Доверьте ИИ-агенту отбор, обработку, маски и экспорт ваших фотографий в Adobe Lightroom Classic — каждое изменение он проверяет на рендере самого Lightroom.</p>

<div align="center">

[![npm](https://img.shields.io/npm/v/lightroom-agent?logo=npm&label=npm)](https://www.npmjs.com/package/lightroom-agent)
[![npm downloads](https://img.shields.io/npm/dm/lightroom-agent?logo=npm&label=downloads)](https://www.npmjs.com/package/lightroom-agent)
[![CI](https://img.shields.io/github/actions/workflow/status/fadedDexofan/lightroom-agent/ci.yml?branch=main&logo=github&label=CI)](https://github.com/fadedDexofan/lightroom-agent/actions/workflows/ci.yml)
[![License](https://img.shields.io/github/license/fadedDexofan/lightroom-agent)](LICENSE)
[![Lightroom Classic 15+](https://img.shields.io/badge/Lightroom_Classic-15%2B-31A8FF)](#quick-start)
[![macOS](https://img.shields.io/badge/macOS-tested-000000?logo=apple&logoColor=white)](#when-not-to-use-it)

**[Быстрый старт](#quick-start)** · **[Что умеет агент](#what-your-agent-can-do)** · **[Установка](docs/installation.ru.md)** · **[Справочник](docs/reference.md)** · **[Решение проблем](#troubleshooting)**

</div>

lightroom-agent — это сервер MCP и плагин Lightroom Classic. Claude Code, Codex или любой другой клиент MCP получает инструменты для каталога, модуля «Обработка» (Develop), масок и экспорта. Скилл в комплекте учит агента отбирать и обрабатывать фотографии с их помощью и проверять каждую правку на рендере самого Lightroom.

<p align="center">
  <img src="docs/assets/demo-before.jpg" alt="Лувр и Сена в исходном виде" width="49%">
  <img src="docs/assets/demo-after.jpg" alt="Та же фотография после обработки агентом" width="49%">
</p>
<p align="center"><sub>Слева — raw-файл Sony под лицензией CC0 в исходном виде. Справа — после обработки агентом, сделанной двумя вызовами ниже.</sub></p>

| Что вызвал агент | Что изменилось |
| --- | --- |
| `set_develop_settings` | Весь кадр, десять ползунков; среди них «Света» (Highlights) −45, «Тени» (Shadows) +30, «Контраст» (Contrast) +12 и «Красочность» (Vibrance) +18 |
| `create_mask` (`sky`) | Только небо: «Экспозиция» (Exposure) −0,35, «Света» −25, «Удаление дымки» (Dehaze) +12, «Насыщенность» (Saturation) +12, «Чёткость» (Clarity) +6 |

> Здесь «плагин Lightroom» — плагин, который работает внутри самого Lightroom Classic, а «плагин для агента» — расширение Claude Code или Codex, которое устанавливает lightroom-agent в агента.

> **Работает с:** Claude Code, Codex CLI, Claude Desktop и любым другим клиентом MCP через stdio.<br>
> **Нужно:** Lightroom Classic 15.0 или новее на macOS (Windows не тестировалась) и Node.js 20 или новее.

<a id="quick-start"></a>

## Быстрый старт

1. Установите в Claude Code плагин для агента:

   ```text
   /plugin marketplace add fadedDexofan/lightroom-agent
   /plugin install lightroom-agent@lightroom-agent
   ```

2. Закройте Claude Code и запустите его снова. Его сервер lightroom-agent запускается вместе с сессией и устанавливает плагин Lightroom: появляется папка `~/Library/Application Support/Adobe/Lightroom/Modules/LightroomAgent.lrplugin`.
3. Закройте Lightroom Classic, если он запущен, откройте его и выведите его окно на передний план. В **Файл → Диспетчер плагинов** (File → Plug-in Manager) выберите **Lightroom Agent**: его статус — `Running: true`. Если там `false`, нажмите **Start Server**.
4. Попросите Claude: *Покажи мои коллекции Lightroom.* Он ответит названиями ваших коллекций или сообщит, что в каталоге их нет.

О Codex, Claude Desktop и других клиентах, а также об обновлении и удалении читайте на странице [Установка](docs/installation.ru.md).

<a id="something-not-working"></a>

### Что-то не работает?

1. Один раз выведите окно Lightroom на передний план: только тогда Lightroom запускает плагины.
2. В **Диспетчере плагинов** нажмите **Show Status** для Lightroom Agent. Если `Running` — `false`, закройте окно и нажмите **Start Server**. Когда сервер агента подключится, `Request socket connected` и `Response socket connected` покажут `true`. Окно показывает состояние на момент открытия; чтобы увидеть свежие данные, откройте его снова. Если одна из строк остаётся `false`, проверьте, что клиент запустил свой сервер lightroom-agent и что его порты совпадают с портами в Диспетчере плагинов.
3. Найдите сообщение об ошибке агента в разделе [Устранение неполадок](#troubleshooting).

<a id="what-your-agent-can-do"></a>

## Что умеет агент

| | Что делают инструменты | Что можно попросить |
| --- | --- | --- |
| **Отбор** | Ищут в каталоге, ранжируют каждую серию фотографий птиц по размытию глаза (необязательный компонент, [устанавливается отдельно](docs/installation.ru.md#the-focus-component)), сравнивают кадры по превью и помогают оценить резкость на фрагментах 1:1 из рендера в полном разрешении | *Отбери вчерашние фотографии птиц. Отклони те, что нерезки при ширине 1080 px, и объясни почему.* |
| **Обработка** | Двигают ползунки, кадрируют, поворачивают, выравнивают перспективу по направляющим, убирают пятна инструментами Remove и Heal, убирают отвлекающих людей и отражения, добавляют детали и разрешение функциями Raw Details и Super Resolution, выбирают среди профилей, которые Lightroom предлагает для фотографии, применяют и сохраняют стили (вместе с масками), переносят обработку одной фотографии на другие; прежняя обработка остаётся в снимках и виртуальных копиях | *Обработай DSC_0412 в спокойной тёплой гамме, но сначала сделай снимок текущей обработки.* |
| **Маски** | Создают ИИ-маски, градиенты, кисти и диапазоны; у каждой маски свои ползунки, кривые и «Точечный цвет» ([нужна подготовка](docs/reference.md#mask-construction-and-certification)) | *Затемни небо на выбранных фотографиях маской «Небо» и покажи до и после.* |
| **Организация** | Ставят рейтинги, флажки, метки, ключевые слова, коллекции, метаданные и GPS, а также приватные оценку и причину для каждой фотографии | *Добавь к фотографиям из Исландии ключевые слова с местами, а пятизвёздочные собери в коллекцию.* |
| **Экспорт** | Экспортируют в папку или через стиль экспорта; резкость, цветовое пространство, метаданные и имена файлов задаются в самом вызове | *Подготовь мои пятизвёздочные фотографии за эту неделю для ленты Instagram в формате 4:5.* |

Подробности и ограничения — в разделе справочника [What the tools do](docs/reference.md#what-the-tools-do) (на английском).

<a id="when-not-to-use-it"></a>

## Когда не стоит его использовать

- **Lightroom (облачное приложение) или Lightroom Classic ниже 15.0.** Плагин Lightroom запускается только в Lightroom Classic 15.0 и новее.
- **Windows, если нужна проверенная работа.** Сервер собирается и проходит CI на Windows, но с Lightroom там его никто не запускал.
- **Построение масок без Mac.** Сертификация запускает тесты на живом Lightroom, а им нужна macOS.
- **Каталог, который должен остаться без изменений.** Инструменты пишут в открытый каталог, поэтому перед подключением откройте в Lightroom его копию. `LIGHTROOM_AGENT_READ_ONLY=true` отключает инструменты записи для просмотра, но каждый вызов, включая чтение (кроме превью и `get_catalog_info`), сохраняет правку ползунка, которую вы не завершили в модуле «Обработка».

<a id="the-bundled-skill"></a>

## Скилл в комплекте

[`skills/lightroom-agent`](skills/lightroom-agent/SKILL.md) учит агента работать с этими инструментами на фотографиях. Отбор идёт в два прохода (сначала технический, затем редакторский), на каждую ситуацию освещения сначала обрабатывается один репрезентативный кадр и только потом обработка копируется на остальные, края масок осматриваются, а каждый экспортированный файл проверяется.

Его загружают плагины для агентов Claude Code и Codex, а сервер предлагает его любому клиенту как промпт MCP `lightroom-agent`. Для других агентов `npx skills add fadedDexofan/lightroom-agent -g` устанавливает скилл и спрашивает, для каких агентов; запись сервера MCP всё равно нужна отдельно, см. [Любой другой клиент MCP](docs/installation.ru.md#any-other-mcp-client). Для ручной установки скопируйте папку или создайте на неё символическую ссылку в `~/.claude/skills/` для Claude Code или в `~/.codex/skills/` для Codex; `agents/openai.yaml` содержит метаданные для Codex. Скилл описывает инструменты того сервера, с которым поставляется, поэтому заменяйте скопированную папку при каждом обновлении сервера.

## Настройка и справочник

При запуске сервер читает `LIGHTROOM_AGENT_TOOLSETS`, `LIGHTROOM_AGENT_READ_ONLY`, `LIGHTROOM_AGENT_ALLOWED_CATALOGS`, две переменные портов и `LIGHTROOM_AGENT_TOKEN_PATH`. В [docs/reference.md](docs/reference.md) они перечислены со значениями по умолчанию; там же описаны наборы инструментов, режим только для чтения, разрешённые каталоги, командная строка и сертификация масок.

## Безопасность

При запуске сервер плагина Lightroom записывает случайный токен в `~/.config/lightroom-agent/token`. Сервер MCP отправляет его с каждым запросом, а плагин Lightroom слушает только localhost, поэтому остаётся риск со стороны другого пользователя или процесса на той же машине. Песочница плагинов Lightroom не умеет задавать права доступа к файлам; на общей машине выполните `chmod 700 ~/.config/lightroom-agent`. Как сообщить об уязвимости, описано в [SECURITY.md](SECURITY.md).

<a id="troubleshooting"></a>

## Устранение неполадок

Сервер пишет диагностику в stderr, который клиенты MCP сохраняют в журнале сервера. **Диспетчер плагинов → Show Status** показывает оба сокета, последнее событие, число обработанных запросов и путь к журналу плагина Lightroom (по умолчанию `~/Documents/LrClassicLogs/LightroomAgent.log`).

| Что вы видите | Причина и решение |
| --- | --- |
| Инструменты отвечают "Lightroom plugin not connected" | У сервера нет соединения с одним или обоими сокетами плагина Lightroom. Lightroom запускает плагины только после того, как его окно выйдет на передний план, поэтому у Lightroom, запущенного в фоне, их ещё нет: переключитесь на него или нажмите **Start Server**. Иначе пройдите проверки из раздела [Что-то не работает?](#something-not-working) |
| `ECONNREFUSED` в журнале сервера или `failed to open localhost:58763` в журнале плагина Lightroom после «Перезагрузить плагин» (Reload Plug-in) | Старая задача плагина Lightroom всё ещё держит порты. Закройте Lightroom и откройте снова. |
| "Lightroom Agent token file not found" | **Start Server** ещё не запускался, или `LIGHTROOM_AGENT_TOKEN_PATH` указывает туда, куда плагин Lightroom никогда не пишет. |
| "The Lightroom Agent token does not match the running plug-in" | Сервер перечитывает файл токена при каждом подключении, поэтому так бывает, когда `LIGHTROOM_AGENT_TOKEN_PATH` указывает на старую копию. Нажмите **Stop Server**, затем **Start Server** и проверьте переменную. |
| "Lightroom has loaded a different plug-in build" | Загруженный плагин Lightroom — не той сборки, что этот сервер; сообщение называет обе. Если нужная сборка была установлена или восстановлена, перезапустите Lightroom. Иначе закройте подключённые клиенты, выполните `install-plugin` этой сборки, проверьте результат, перезапустите Lightroom и подключитесь заново. Одна из возможных причин — другой клиент с другой сборкой: используйте одну сборку во всех клиентах. |
| "Lightroom's installed plug-in is version …, newer than this server's" | В этом клиенте lightroom-agent старее установленного плагина Lightroom, поэтому его сервер не трогает плагин и не подключается. Обновите lightroom-agent в этом клиенте или удалите устаревшую запись сервера, затем перезапустите клиент. |
| "Lightroom's installed plug-in is another build" | Версии сервера и установленного плагина Lightroom совпадают, но сборки различаются. Например, сервер собран из исходного кода, а плагин установлен из опубликованного пакета. Эта же ошибка возникает, если сборки различаются и сервер не может сравнить их версии. В сообщении указаны версия и сборка каждой стороны. Чтобы установить сборку сервера, закройте остальные клиенты, выполните `install-plugin` из сборки сервера, перезапустите Lightroom и только затем запустите клиенты. |
| "This server and the server that owns the Lightroom connection differ in …" | Два клиента запускают разные сборки lightroom-agent, и соединение держит тот, что запустился первым. Используйте одну сборку во всех клиентах, затем перезапустите их. |
| "This server's build does not match its plug-in folder" | Рабочую копию обновили через `git pull` или изменили без пересборки. Выполните `npm --prefix server run build` в рабочей копии, затем перезапустите клиент. |
| "This server's installation is damaged" | Установка через npm или Claude Desktop, в которой плагин Lightroom больше не соответствует серверу. Переустановите lightroom-agent, затем перезапустите клиент. |
| "This server has no bundled Lightroom plug-in" | Установка неполная. Переустановите lightroom-agent. |
| Вызов завершается по тайм-ауту | Lightroom не ответил вовремя. Запись могла уже примениться или ещё выполняться. Диалог в Lightroom (например, предложение обновить ИИ-модели во время экспорта) блокирует работу, пока его не закрыть. Проверьте **Last event** в Show Status и журнал плагина Lightroom, а перед повтором записи прочитайте настройки или файлы заново. |

## Чем отличается от других MCP-серверов для Lightroom

Ни один другой сервер для Lightroom Classic не добавляет пятна Remove, Heal или Generative Remove, не убирает отвлекающих людей и отражения и не запускает Raw Details и Super Resolution. lightroom-agent делает всё это и сообщает о каждой записи по тому, что сохранил Lightroom: `done`, `partial`, `failed` или `unknown`, где `failed` означает, что ничего не изменилось.

| | lightroom-agent | [lightroom-mcp](https://github.com/Automaat/lightroom-mcp) | [LrC-AVG](https://github.com/jimjohnbeebe-jpg/LrC_Autonomous_Gateway) | [ToneRelay](https://github.com/ReefRuan/tonerelay-lightroom-mcp) |
| --- | --- | --- | --- | --- |
| Пятна | Добавляет пятна Remove (в том числе Generative Remove) и Heal, меняет непрозрачность Heal, удаляет | Показывает список, меняет непрозрачность Heal, удаляет; не добавляет | Нет | Нет |
| Distracting People, Reflection Removal | Оба | Ни одного | Ни одного | Ни одного |
| Denoise, Raw Details, Super Resolution | Все три | Denoise | Denoise | Ничего |
| Построение масок | AI-маски, градиенты, кисти и маски диапазона — когда тесты на живом Lightroom прошли на этой машине для этой сборки Lightroom и версии процесса фотографии | AI-маски, градиенты, кисти и маски диапазона, только в Lightroom 15.6 и 16.0 | AI-маски, градиенты, кисти и маски диапазона; маски из двух частей — только в сочетаниях, проверенных в Lightroom | Subject, Sky и Background — собственным вызовом Lightroom; остальные маски — через XMP, на оригиналах, которые вы разрешили |
| Правка масок | По id маски в сохранённых настройках фотографии, с обратным чтением | Выбирает маску в модуле «Обработка» и меняет выбранное | Выбирает маску в модуле «Обработка» и выбирает её снова, если выбор перешёл к другой маске | В сохранённых настройках; отказ, если они изменились после последнего чтения агентом |
| Результат записи | Единый конверт: `done`, `partial`, `failed`, `unknown` — по тому, что было записано; `failed` означает, что ничего не изменилось | Текст ошибки; неудачная запись и запись с неизвестным результатом выглядят одинаково | Именованные коды ошибок; `WRITE_NOT_TAKEN`, когда ключ читается обратно с другим значением | Записи «до», «после» и обратного чтения для каждой фотографии |
| Ползунки обработки | Значения вне диапазона отклоняются до записи; возвращаются сохранённые значения, прочитанные обратно | `set_develop_settings` возвращает `success` и id фотографии, без обратного чтения | В сеансе из проходов: каждый проход читается обратно, сдвиг ползунков ограничен, пересветы и провалы держатся в пределах, измеренных на свежем рендере | По умолчанию пишутся в виртуальную копию; читаются обратно, расхождения называются |
| Проверка результата | Превью, рендеры всего кадра, фрагменты 1:1 из рендера в полном разрешении, по желанию — ранжирование серий фотографий птиц по размытию глаза | Превью до 2048 px с вырезкой областей, статистика превью | Свежий рендер и его измерения перед каждым проходом | Рендеры в полном разрешении, численные измерения и сравнение рендеров |
| Ограничения записи | Режим только для чтения; запись только в перечисленные вами каталоги | Режим только для чтения | Снимок перед каждым сеансом, восстанавливается по Abort; по желанию — одобрение каждого прохода | Безопасный режим, привязанный к одному зарегистрированному каталогу; работа в модуле «Обработка» на виртуальных копиях |
| Проверен с Lightroom на | macOS | macOS (своим набором тестов на живом Lightroom); Windows заявлена как поддерживаемая | Только Windows 11 | macOS; Windows частично |
| Лицензия | MIT | MIT | MIT | AGPL-3.0 |

Сравнение проведено на lightroom-mcp `01b22d3`, LrC-AVG `9ce6a4f` и ToneRelay `9713a98`. Решения, стоящие за строками о результате, правке и построении масок, описаны в [docs/adr](docs/adr/). [Набор тестов на живом Lightroom](tests/e2e/live/README.md) создаёт одноразовый каталог из фиксированных изображений и проверяет инструменты по рендерам Lightroom.

## Что дальше

Следующее в очереди, у каждого пункта своя задача:

- HDR: [экспорт файлов HDR](https://github.com/fadedDexofan/lightroom-agent/issues/82) и [HDR-обработка одной фотографии](https://github.com/fadedDexofan/lightroom-agent/issues/21)
- [Публикация через службы публикации Lightroom](https://github.com/fadedDexofan/lightroom-agent/issues/83)
- [Глобальный Point Color](https://github.com/fadedDexofan/lightroom-agent/issues/15) и [дисторсия и виньетирование по профилю объектива](https://github.com/fadedDexofan/lightroom-agent/issues/40)
- [Переключение модуля и режима просмотра Lightroom](https://github.com/fadedDexofan/lightroom-agent/issues/84) и [выход из инструмента кадрирования в модуле «Обработка»](https://github.com/fadedDexofan/lightroom-agent/issues/85)
- Правка масок и пятен без выбора в модуле «Обработка» ([#11](https://github.com/fadedDexofan/lightroom-agent/issues/11), [#12](https://github.com/fadedDexofan/lightroom-agent/issues/12))
- [Проверка на живом Lightroom под Windows](https://github.com/fadedDexofan/lightroom-agent/issues/23)

[Трекер покрытия](https://github.com/fadedDexofan/lightroom-agent/issues/81) перечисляет, что охватывает каждый релиз, и все известные пробелы; [milestones](https://github.com/fadedDexofan/lightroom-agent/milestones) группируют запланированную работу.

## Разработка

Подготовка окружения, проверки и pull request описаны в [CONTRIBUTING.md](CONTRIBUTING.md). Запланированная работа — в [issues](https://github.com/fadedDexofan/lightroom-agent/issues), сгруппированных по [milestones](https://github.com/fadedDexofan/lightroom-agent/milestones). [GLOSSARY.md](GLOSSARY.md) определяет термины, которые используют код и документы, а [CLAUDE.md](CLAUDE.md) (он же `AGENTS.md`) содержит инструкции для агентов, пишущих код.

## Лицензия

MIT. lightroom-agent — это сервер MCP на TypeScript, который общается через локальные сокеты с плагином на Lua внутри Lightroom. Проект не связан с Adobe и не одобрен ею. Необязательный [компонент фокуса](docs/installation.ru.md#the-focus-component) выпускается отдельно под собственными лицензиями: его исполняемый файл компонуется с rawler по LGPL-2.1, а модели распространяются по AGPL-3.0.
