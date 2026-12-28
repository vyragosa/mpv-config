# Источники и локальные изменения

Проверено 28 декабря 2026 года на отдельном mpv `v0.42.0-269-gafd386480` для Windows x64.
[Сам mpv](https://mpv.io/installation/) устанавливается отдельно. При обновлении дополнений
сохраняйте локальные правки и сверяйте снимок через `sync_config.py --check`.

## Обновление плеера

Использована [сборка shinchiro от 10 декабря 2026 года](https://github.com/shinchiro/mpv-winbuild-cmake/releases/tag/20261210).
SHA-256 архива `mpv-x86_64-20261210-git-afd386480c.7z` равен
`f91b579ecbbf620c7dcd4de100e5a79589fb5ea224e9d2e95c78c792d5eea63a`.

[player-update.lua](scripts/player-update.lua) проверяет срок обновления при выходе.
Параметр установщика `-PlayerDir` добавляет [сценарий обновления](windows/update-mpv.ps1),
[ручной запуск](windows/updater.bat) и [начальные настройки](windows/settings.xml).
Существующий файл настроек сохраняется. Сценарий сверяет архивы с опубликованными
хешами релиза и заменяет только файлы плеера, документацию и выбранный FFmpeg.

## uosc

Исходный [релиз 5.13.0](https://github.com/tomasklaen/uosc/releases/tag/5.13.0),
[лицензия LGPL 2.1](licenses/uosc-LGPL-2.1.txt).
SHA-256 архива `uosc.zip` равен
`4be9da3289285300fa374496c3f1bfd7bb20ac08e890d25bd5a06b28eebe4882`.

Взяты модули Lua, русский словарь и два шрифта из релиза. Дополнены русские
подписи. Используется буфер обмена mpv 0.42. Из набора исключены бинарные
помощники ziggy, загрузчик сетевых субтитров, самообновление и команды удаления
медиафайлов. В `main.lua` и `elements/Timeline.lua` учтено место для текстовых
субтитров при появлении панели и миниатюры. Меню формируется из `input.conf`.
В `main.lua` добавлена памятка по F8. Частота перерисовки панели ограничена
60 Гц на дисплеях с высокой частотой обновления.

Локальный модуль [bookmarks.lua](scripts/uosc/lib/bookmarks.lua) сохраняет
время и текст реплик, формирует меню закладок. В `main.lua` подключены
клавиши F6 и F7, в `elements/Timeline.lua` добавлены метки и подсказки.

## thumbfast

[Ревизия 330d25f](https://github.com/po5/thumbfast/tree/330d25ff55c749046051370a2afe5cd045e8f9fe),
[лицензия MPL 2.0](licenses/thumbfast-MPL-2.0.txt). Исходный Lua-файл без изменений.
SHA-256 равен `ff7ce48f324044af84d3e351bdba3b26507260d0057368e532175db142b99d99`.

Сценарий использует установленный mpv. Размер миниатюры ограничен 240×135
до масштабирования Windows. Подробности в [параметрах](script-opts/thumbfast.conf).

## Синхронизация субтитров

В основе [autosubsync-mpv](https://github.com/joaquintorres/autosubsync-mpv/tree/a6dc1bbf86d82d001b34c6b223d1f82ee3d7b2cc),
[лицензия MIT](scripts/autosubsync/LICENSE). Русское меню открывается через uosc.
Пути раскрываются относительно папки конфигурации. Извлечение выбранных дорожек
и выравнивание выполняются асинхронно. При смене файла активная задача отменяется.
Ручной сдвиг меняет временные метки через FFmpeg с копированием текста субтитров.
Для распаковки ffsubsync Windows PowerShell создаёт отдельный временный каталог
в `tools` и убирает его при завершении или отмене задачи. Если PowerShell
недоступен, ffsubsync использует системную временную папку.

Параметр `-WithSubtitleSync` в [install.ps1](install.ps1) загружает
[FFmpeg N-129782-ga08586ab6](https://github.com/shinchiro/mpv-winbuild-cmake/releases/tag/20261210)
и [ffsubsync 0.5.1 для Windows x64](https://github.com/smacke/ffsubsync/releases/tag/0.5.1).
Контрольные суммы зафиксированы в установщике. Сами программы в Git не входят.

## Управление и перевод

- [UndoRedo 2.2](https://github.com/Eisa01/mpv-scripts/tree/b9e63743a858766c9cc7a801d77313b0cecdb049),
  [BSD 2-Clause](licenses/UndoRedo-BSD-2-Clause.txt). История ограничена 64 переходами.
  Расчёт использует события воспроизведения, паузы и скорости. Серии перемоток
  с интервалом до 0,6 с объединяются в один шаг.
- [sub-pause](https://github.com/Ben-Kerman/mpv-sub-scripts/tree/73ed44c879a75020da39d1d24368f448085186ae).
  Указание автора и разрешение на изменение сохранены в заголовке файла.
  Автопауза и скрытие выключены. Без выбранной дорожки повтор не снимает паузу.
- [hold-to-speedup](https://github.com/iiiGerardoiii/mpv-hold-to-speedup/tree/3e6d012183f10ae1e2ba6c30ee7ebdcc12c8e6c1).
  Сохранена ссылка на источник. Отдельная лицензия автором не указана.
  Скрипт учитывает открытие меню uosc, двойной щелчок, смену файла и потерю фокуса.
- [native-subtitle-hover](scripts/native-subtitle-hover.lua) написан для этого проекта.
  Геометрия слов рассчитывается при включённом переводе. Подсказки используют
  Google Translate через системный curl, локальный кэш ограничен 512 словами.
