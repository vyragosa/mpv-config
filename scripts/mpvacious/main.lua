-- mpvacious, Windows profile for native-subtitle-hover, 2026-12-28.
-- Adapted from Ajatt-Tools/mpvacious v26.12.11.1. GPL-3.0-or-later.
local mp = require 'mp'
local utils = require 'mp.utils'
local options = {port=8765, deck='mpv', audio_padding=0.12}
require 'mp.options'.read_options(options, 'mpvacious')

local busy, client, config, model, provider
local function show(status, message, running)
    busy = running
    mp.set_property_native('user-data/mpvacious', {
        status=status, port=options.port, deck=options.deck, busy=not not busy,
    })
    if not message then return end
    local duration = running and 1 or 2.5
    if mp.get_property_bool('user-data/uosc/profile-feedback') then
        mp.commandv('script-message-to', 'uosc', 'profile-feedback', message, tostring(duration))
    else
        mp.osd_message(message, duration)
    end
end

-- No requests, background processes, clipboard watcher or extra bindings on startup.
local function init()
    if client then return end
    model = require 'config.card'
    config = require 'config.defaults'.get_default()
    config.deck_name, config.model_name = options.deck, model.modelName
    config.ankiconnect_url = ('http://127.0.0.1:%d/'):format(options.port)
    config.allow_duplicates = false
    config.ankiconnect_api_key = os.getenv('ANKICONNECT_API_KEY') or ''
    provider = {config=function() return config end, fail_if_not_ready=function() assert(config) end}
    client = require 'anki.ankiconnect'.new().init(provider)
end

local function unavailable(err)
    if err == "Ankiconnect isn't running" then
        return show('offline', 'Откройте Anki   ·   Ctrl+F9')
    end
    mp.msg.warn('AnkiConnect: ' .. tostring(err))
    show('error', 'Проверьте AnkiConnect и открытую коллекцию')
end

local function contains(items, value)
    if type(items) ~= 'table' then return false end
    for _, item in ipairs(items) do if item == value then return true end end
end

local function prepare(ready, failed)
    -- AnkiConnect resolves the currently open collection on each action.
    local function ensure_deck(names)
        if contains(names, config.deck_name) then return ready() end
        client.call('createDeck', {deck=config.deck_name}, function(_, err)
            if err then return failed(err) end
            ready()
        end)
    end
    local actions = {{action='deckNames', version=6}, {action='modelNames', version=6}}
    client.call('multi', {actions=actions}, function(results, err)
        if err then return failed(err) end
        if type(results) ~= 'table' or #results ~= 2 then return failed('Invalid AnkiConnect response') end
        local decks, models = results[1], results[2]
        if type(decks) ~= 'table' or type(models) ~= 'table' then return failed('Invalid collection data') end
        if decks.error or models.error then return failed(decks.error or models.error) end
        if not decks.result or not models.result then return failed('Missing AnkiConnect result') end
        if not contains(models.result, model.modelName) then
            return client.call('createModel', model, function(_, error)
                if error then return failed(error) end
                ensure_deck(decks.result)
            end)
        end
        client.call('modelFieldNames', {modelName=model.modelName}, function(fields, error)
            if error then return failed(error) end
            for i, name in ipairs(model.inOrderFields) do
                if not contains(fields, name) or (i == 1 and fields[1] ~= name) then
                    return show('model-error', 'Проверьте поля типа «' .. model.modelName .. '» в Anki')
                end
            end
            ensure_deck(decks.result)
        end)
    end)
end

local function open_deck()
    if busy then return end
    init()
    show('opening', 'Открываю Anki…', true)
    local function open()
        client.call('guiDeckOverview', {name=config.deck_name}, function(ok, err)
            if err or not ok then return unavailable(err) end
            show('opened', 'Anki   ·   Колода «' .. config.deck_name .. '»')
        end)
    end
    local started
    local function launch(err)
        if err ~= "Ankiconnect isn't running" or options.port ~= 8765 then return unavailable(err) end
        if not started then
            local path = utils.join_path(os.getenv('LOCALAPPDATA') or '', 'Programs/Anki/Anki.exe')
            if not utils.file_info(path) then return show('offline', 'Откройте Anki с AnkiConnect') end
            started = mp.get_time()
            mp.command_native_async({name='subprocess', args={path}, detach=true, playback_only=false}, function() end)
        end
        if mp.get_time() - started > 12 then
            return show('offline', 'Откройте профиль Anki и проверьте AnkiConnect')
        end
        mp.add_timeout(0.65, function() prepare(open, launch) end)
    end
    prepare(open, launch)
end

local function complete(id, err, reason, audio, video)
    if reason == 'media-error' then
        return show(reason, 'Не удалось извлечь кадр или звук. Карточка не создана')
    end
    if err and tostring(err):lower():find('duplicate', 1, true) then
        return show('duplicate', 'Такая карточка уже есть в Anki')
    end
    if err or not id then return unavailable(err) end
    local media = audio and (video and 'кадр и звук' or 'со звуком') or (video and 'с кадром' or 'только текст')
    show('added', 'Карточка в Anki   ·   ' .. media)
end

local function add()
    if busy then return end
    local target = mp.get_property_native('user-data/native-hover')
    if not target or not target.enabled then return show('disabled', 'Включите перевод   ·   Ctrl+I') end
    if target.status == 'waiting' or target.status == 'translating' then
        return show('waiting', 'Дождитесь перевода и нажмите F9 ещё раз')
    end
    if target.status == 'unavailable' then
        return show('unavailable', 'Нет перевода   ·   F6 сохранит оригинал')
    end
    if target.status ~= 'translated' or target.translation == '' then
        return show('no-selection', 'Наведите на слово или нажмите F5 для реплики')
    end
    init()
    local request = require 'capture'.capture(target, provider, client, options.audio_padding, complete)
    if not request then return show('no-selection', 'Реплика сменилась. Выберите перевод ещё раз') end
    show('saving', 'Сохраняю в Anki…', true)
    prepare(function() require 'anki.note_update_context'.export_note(request) end, unavailable)
end

mp.add_key_binding(nil, 'add', add)
mp.add_key_binding(nil, 'open', open_deck)
show('idle')
