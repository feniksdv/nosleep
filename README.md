# nosleep

Не даёт MacBook уйти в сон: ни система, ни диск, ни экран не засыпают, заставка
и автоблокировка не срабатывают. Состоит из CLI-скрипта и нативного приложения
для строки меню (Swift + AppKit, без Xcode).

## Что внутри

* `nosleep` — CLI-демон: держит `caffeinate -dims -w <pid>` и раз в 45 секунд
  сдвигает курсор на 1 px и обратно (сбрасывает idle-таймер заставки).
* `app/` — приложение **Nosleep.app**: окно управления + значок в строке меню.
* `app/build.sh` — сборка бандла в `/Applications/Nosleep.app` (нужны только
  Command Line Tools: `swiftc`).

## Установка

```bash
git clone https://github.com/feniksdv/nosleep.git
cd nosleep

# CLI в PATH
mkdir -p ~/.local/bin
ln -sf "$PWD/nosleep" ~/.local/bin/nosleep

# приложение
./app/build.sh                 # соберёт /Applications/Nosleep.app

# автозапуск при входе (можно вместо этого галочкой в окне приложения)
nosleep install
```

## Приложение

Открывается из Spotlight / Launchpad / Finder (или `open -a Nosleep`). В окне:

* **«Держать бодрым»** — без ограничения по времени;
* **«Авто»** — держит, пока на переднем плане браузер (Chrome, Safari, Firefox,
  Edge, Arc, Brave) или Hermes, и ещё 3 минуты после;
* **«30 минут» / «1 час» / «2 часа»** — на время;
* **«Выключить»** — обычные настройки сна/экрана/заставки;
* галочка **«Запускать при входе»**, кнопка **«Журнал»**.

Если приложение запущено вручную и демон ещё не работает, оно само включает «Авто».
При автозапуске (`--login`) окно не показывается — только значок в строке меню.

Значок в строке меню (клик — то же меню):

| Значок | Что значит |
|---|---|
| 🌙 контурная луна | выключено |
| ○ контурное солнце | авто, ждёт браузер/Hermes |
| голубое солнце | авто, сейчас держим |
| оранжевое солнце (+ «29м») | держим (без ограничения или до конца таймера) |

Логи: `~/Library/Application Support/nosleep/nosleep.log` (демон),
`ui.log` (приложение).

## Команды CLI

```
nosleep status            что происходит сейчас
nosleep on                держать до команды off
nosleep on 40             40 минут
nosleep on 1h30m          1 час 30 минут
nosleep on --until 19:30  до 19:30 (если время прошло — до завтрашнего)
nosleep auto              держать, пока на переднем плане браузер или Hermes +3 мин после
nosleep off               выключить
nosleep install           автозапуск приложения при входе
nosleep uninstall         убрать автозапуск
```

## Как это работает

* `caffeinate -dims -w <pid>` — запрет сна системы/диска и гашения экрана;
  `-w` привязывает caffeinate к демону, чтобы тот не остался висеть сиротой.
* Заставка и автоблокировка отменяются только сбросом idle-таймера: раз в 45 с
  курсор сдвигается на 1 px и возвращается (`Quartz.CGEventPost(kCGHIDEventTap)`).
* Состояние — в `~/Library/Application Support/nosleep/state.json` + `pid`;
  приложение и CLI читают/меняют одно и то же состояние.
* Автозапуск — LaunchAgent `~/Library/LaunchAgents/com.feniksdv.nosleep-ui.plist`
  (`/Applications/Nosleep.app/Contents/MacOS/Nosleep --login`).

## Грабли (собрано на практике)

* `caffeinate -s` и `-i` **не** мешают заставке — нужен реальный сброс idle.
* Без `-w <pid>` после `kill -9` демона остаётся вечный caffeinate.
* `spec_from_file_location` не грузит файл без расширения — в тестах
  `importlib.machinery.SourceFileLoader`.
* `NSButton` не имеет `representedObject` (он у `NSMenuItem`) — значение кнопке
  передаётся через `tag`. Если один action обслуживает и кнопки, и пункты меню,
  `tag` надо ставить обоим.
* `NSStatusBarButton.contentTintColor` на macOS 26 рисует значок и title чёрными —
  цвет задаётся через `NSImage.SymbolConfiguration(paletteColors:)` + `isTemplate = false`.
* Новый статус-айтем macOS ставит левее всех, где его прячут утилиты сворачивания
  меню-бара. Лечится записью `NSStatusItem Preferred Position <autosaveName>` в свои
  defaults **до** создания `NSStatusItem`.
* Дублирование экземпляров приложения режется на старте
  (`NSRunningApplication.runningApplications(withBundleIdentifier:)`), иначе
  `launchctl bootstrap` при включении автозапуска запускает вторую копию.
