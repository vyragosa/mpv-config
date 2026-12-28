# Лёгкая конфигурация mpv для Windows

Для локального видео рекомендую [mpv 0.42.0](https://github.com/mpv-player/mpv/releases/tag/v0.42.0)
с [uosc 5.13.0](https://github.com/tomasklaen/uosc/releases/tag/5.13.0).
Для миниатюр достаточно [thumbfast, ревизия 330d25f](https://github.com/po5/thumbfast/commit/330d25ff55c749046051370a2afe5cd045e8f9fe).
У проекта [нет нумерованных релизов](https://github.com/po5/thumbfast/releases).
Критерии выбора — удобство, скорость запуска и число дополнительных компонентов.

## Выбор интерфейса

- [Штатный mpv](https://github.com/mpv-player/mpv/releases/tag/v0.42.0) уже предлагает плавающую панель и контекстное меню.
  [Встроенный поиск](https://mpv.io/manual/stable/#select) работает в списках выбора.
- [ModernZ](https://github.com/Samillion/ModernZ#features) поддерживает меню дорожек и миниатюры.
  В [uosc](https://github.com/tomasklaen/uosc/blob/5.13.0/README.md#open-file) удобны встроенный обзор папок и команды
  `next` и `prev`. Без плейлиста они открывают соседний файл. Отдельный скрипт для навигации не нужен.
- Готовые [mpv-lazy](https://github.com/hooke007/mpv_PlayKit) и [mpv-settings](https://github.com/Tsubajashi/mpv-settings)
  включают дополнительные средства обработки видео. В mpv-settings также есть экспорт WebM и отдельный менеджер плейлистов.
  Для обычного просмотра я бы пропустил эти компоненты.

## Настройки и ограничения

- В **Windows** конфигурация по умолчанию лежит в `%APPDATA%\mpv`. Если рядом с `mpv.exe` есть
  [`portable_config`](https://mpv.io/manual/stable/#files-on-windows), mpv читает настройки только оттуда.
- Для [русского меню](https://github.com/tomasklaen/uosc/blob/5.13.0/src/uosc/intl/ru.json) подойдёт
  [`languages=ru,en`](https://github.com/tomasklaen/uosc/blob/5.13.0/src/uosc.conf#L231-L236) в `script-opts/uosc.conf`.
  В [`input.conf`](https://github.com/tomasklaen/uosc/blob/5.13.0/README.md#menu-1) строка `MBTN_RIGHT script-binding uosc/menu`
  открывает меню правой кнопкой мыши. Подписи собственных пунктов задаются после `#!`.
- Для **предпросмотра по запросу** в [`thumbfast.conf`](https://github.com/po5/thumbfast/blob/330d25ff55c749046051370a2afe5cd045e8f9fe/thumbfast.conf#L22-L41)
  подойдут `spawn_first=no`, `network=no`, `audio=no`. Рекомендую `quit_after_inactivity=15`, чтобы
  [второй процесс mpv](https://github.com/po5/thumbfast/blob/330d25ff55c749046051370a2afe5cd045e8f9fe/thumbfast.lua#L445-L471)
  завершался после 15 секунд простоя. При штатном значении `0` таймер выключен.
- Для **аппаратного декодирования** [`hwdec=auto`](https://github.com/mpv-player/mpv/blob/v0.42.0/DOCS/man/options.rst?plain=1#L1364-L1408)
  равнозначен `auto-safe`. [Сохранение позиции](https://mpv.io/manual/stable/#resuming-playback)
  при закрытии окна включается через `save-position-on-quit=yes`.
  [Команды mpv](https://github.com/mpv-player/mpv/blob/v0.42.0/DOCS/man/input.rst?plain=1#L328-L367)
  позволяют отменить последнюю перемотку в текущем файле (`revert-seek`) и вернуться в начало
  текущей реплики (`sub-seek 0`). Для встроенных субтитров доступны уже показанные реплики и те,
  которые плеер успел прочитать наперёд.

## Проверка на этом ПК

Замеры ниже сделаны до обновления плеера, на mpv `v0.42.0-38-gbcde6b93c`
под Windows с GeForce RTX 4070 Ti, выводом gpu-next и D3D11VA.
Для сравнения использовался один локальный тестовый MKV с H.264 720p, двумя
аудиодорожками и двумя дорожками SRT. Окно 960×540, пауза при запуске, вывод
аудио отключён. Первый запуск исключён из каждой серии. Время взято из журнала
mpv до показа первого кадра, память измерялась по рабочему набору процесса
примерно через 300 мс после инициализации видеовывода.

| Медиана шести повторов | Прежние настройки | Новый профиль |
|---|---:|---:|
| Первый кадр | 189 мс | 265 мс |
| Рабочий набор процесса | 127,5 МиБ | 118 МиБ |

Старый профиль использовал программное декодирование. Новый на этом ролике
стартовал немного дольше и занимал меньше оперативной памяти. Это измерение
конкретных конфигураций на одном ПК.

28 декабря 2026 года в [еженедельном канале](https://sourceforge.net/projects/mpv-player-windows/files/64bit/)
последняя доступная на этом ПК сборка была старше уже установленной.
Для проверки раз в семь дней выбран [GitHub того же автора](https://github.com/shinchiro/mpv-winbuild-cmake/releases).
На mpv `v0.42.0-269-gafd386480` повторно проверен вывод gpu-next с D3D11VA.
За 2,83 с тестового HEVC 3840×2160 10 бит счётчики пропусков декодера
и видеовывода остались на нуле. Аудиовыход WASAPI открылся в режиме 48 кГц,
стерео. Во время проверки звук был выключен.
