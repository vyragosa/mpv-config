-- Local adaptation of autosubsync-mpv. Menus use the same UI as track selection.
local mp = require('mp')
local utils = require('mp.utils')
local config = {
    ffmpeg_path = 'ffmpeg',
    ffsubsync_path = 'ffsubsync',
    unload_old_sub = false,
    new_sub_directory = '',
}
require('mp.options').read_options(config, 'autosubsync')
for _, key in ipairs({'ffmpeg_path', 'ffsubsync_path', 'new_sub_directory'}) do
    if config[key]:sub(1, 1) == '~' then
        config[key] = mp.command_native({'expand-path', config[key]})
    end
end

local function file_exists(path)
    local info = utils.file_info(path)
    return info and info.is_file
end

local is_windows = package.config:sub(1, 1) == "\\"
local function os_temp()
    return os.getenv('TEMP') or os.getenv('TMP') or '/tmp/'
end
local temporary_files = {}
local temporary_counter = 0
local temporary_session = tostring({}):gsub('[^%w]', '') .. tostring(os.time())

local function notify(message, level, duration)
    mp.msg[level or 'info'](message)
    mp.osd_message(message, duration or 1)
end

-- The script must stay responsive during extraction and alignment. A new
-- file invalidates the old job even if its completion is already queued.
local worker, pending
local function resume_worker(result)
    local ok, err = coroutine.resume(worker, result)
    if not ok then
        mp.msg.error(tostring(err))
        mp.osd_message('Ошибка синхронизации субтитров', 3)
    end
    if coroutine.status(worker) == 'dead' then worker = nil end
end

local function subprocess(args, env)
    local current = worker
    pending = mp.command_native_async({
        name = 'subprocess', playback_only = true,
        capture_stdout = true, capture_stderr = true, args = args, env = env,
    }, function(ok, result)
        if worker ~= current then return end
        pending = nil
        resume_worker(ok and result or nil)
    end)
    return coroutine.yield()
end

-- The Windows bundle extracts itself before running. Terminating its launcher
-- during a file change would otherwise leave a partial copy in the system TEMP.
local scratch
local function environment(changes)
    local env = {}
    -- mpv includes explicit command arguments in verbose logs.
    for _, key in ipairs({'SystemRoot', 'SystemDrive', 'USERPROFILE', 'APPDATA',
            'LOCALAPPDATA', 'ProgramData', 'ProgramFiles', 'TEMP', 'TMP'}) do
        changes[key] = changes[key] or os.getenv(key)
    end
    changes.PATH = changes.SystemRoot .. '\\System32;' .. changes.SystemRoot
    for key, value in pairs(changes) do env[#env + 1] = key .. '=' .. value end
    return env
end

local function powershell(command)
    return {utils.join_path(os.getenv('SystemRoot'), 'System32/WindowsPowerShell/v1.0/powershell.exe'),
        '-NoProfile', '-NonInteractive', '-WindowStyle', 'Hidden', '-Command', command}
end

local function clear_scratch()
    if not scratch then return end
    -- Only the unique subdirectory created for this job can be removed.
    -- A detached cleanup can finish after mpv exits and releases file locks.
    local args = powershell([[
        $ErrorActionPreference = 'Stop'
        if ($env:MPV_JOB -notmatch '^mpv-sync-[0-9a-f]{32}$') { exit 1 }
        $root = (Resolve-Path -LiteralPath $env:MPV_TOOLS).Path
        $path = Join-Path $root $env:MPV_JOB
        for ($attempt = 0; $attempt -lt 12; $attempt++) {
            if (!(Test-Path -LiteralPath $path)) { break }
            $dir = Get-Item -LiteralPath $path
            if ($dir.Parent.FullName -ne $root.TrimEnd('\') -or $dir.LinkType) { exit 1 }
            if (Get-ChildItem -LiteralPath $path -Force -Recurse -Attributes ReparsePoint) { exit 1 }
            try { Remove-Item -LiteralPath $path -Recurse -Force; break }
            catch { Start-Sleep -Milliseconds 500 }
        }
    ]])
    mp.command_native({name = 'subprocess', playback_only = false, detach = true,
        args = args, env = environment(scratch)})
    scratch = nil
end

local function run_alignment(args)
    local root = utils.split_path(config.ffsubsync_path)
    if not is_windows or root == '' then return subprocess(args) end
    local created = subprocess(powershell([[
        $ErrorActionPreference = 'Stop'
        $id = 'mpv-sync-' + [guid]::NewGuid().ToString('N')
        New-Item -ItemType Directory -Path (Join-Path $env:MPV_TOOLS $id) | Out-Null
        [Console]::Write($id)
    ]]), environment({MPV_TOOLS = root}))
    local id = created and created.status == 0 and created.stdout
    if not id or not id:match('^mpv%-sync%-%x+$') or #id ~= 41 then return subprocess(args) end
    scratch = {MPV_TOOLS = root, MPV_JOB = id}
    local dir = utils.join_path(root, id)
    local result = subprocess(args, environment({TEMP = dir, TMP = dir}))
    clear_scratch()
    return result
end

local function is_http(path)
    return type(path) == 'string' and path:lower():match('^https?://') ~= nil
end

local function local_path(path)
    -- HTTP URLs (including signed query strings) and plain filenames are opaque.
    if type(path) ~= 'string' or not path:match('^file://') then return path end
    path = path:gsub('^file://localhost/', 'file:///'):sub(8)
    if is_windows then
        if path:match('^/%a:') then path = path:sub(2)
        elseif not path:match('^/') then path = '//' .. path end
    end
    return (path:gsub('%%(%x%x)', function(hex) return string.char(tonumber(hex, 16)) end))
end

local function get_loaded_tracks(track_type)
    local result = {}
    for _, track in ipairs(mp.get_property_native('track-list') or {}) do
        if track.type == track_type then
            if track.external then track['external-filename'] = local_path(track['external-filename']) end
            table.insert(result, track)
        end
    end
    return result
end

local function get_active_track(track_type)
    for num, track in ipairs(mp.get_property_native('track-list') or {}) do
        if track.type == track_type and track.selected == true
                and not (track_type == 'sub' and track.id == mp.get_property_native('secondary-sid')) then
            if track.external then track['external-filename'] = local_path(track['external-filename']) end
            return num, track
        end
    end
    notify(string.format("Не выбрана дорожка «%s»", track_type), 'error', 3)
end

local function remove_extension(filename)
    return filename:gsub('%.%w+$', '')
end

local function get_extension(filename)
    return type(filename) == 'string' and filename:gsub('[?#].*$', ''):match('(%.[%w]+)$') or nil
end

local function subtitle_extension(track)
    if not track then return nil end
    local ext = ({ subrip = 'srt', srt = 'srt', ass = 'ass', ssa = 'ass' })[track.codec]
    if ext then return ext end
    if not track.codec then
        local suffix = get_extension(track['external-filename'])
        if suffix == '.srt' then return 'srt' end
        if suffix == '.ass' or suffix == '.ssa' then return 'ass' end
    end
end

local function clean_identity(path)
    return (tostring(path or ''):gsub('[?#].*$', ''))
end

local function identity_hash(value)
    local hash = 5381
    for i = 1, #value do hash = (hash * 33 + value:byte(i)) % 4294967296 end
    return string.format('%08x', hash)
end

local function temp_path(ext)
    temporary_counter = temporary_counter + 1
    local path = utils.join_path(os_temp(), 'autosubsync_' .. temporary_session .. '_' .. temporary_counter .. '.' .. ext)
    temporary_files[path] = true
    return path
end

local function cleanup(path)
    if path and temporary_files[path] then
        os.remove(path)
        temporary_files[path] = nil
    end
end

local function output_path(sub_path, suffix, track)
    local video_path = mp.get_property('path') or ''
    local video_dir, video_name = utils.split_path(clean_identity(video_path))
    local sub_dir, sub_name = utils.split_path(sub_path)
    local directory = config.new_sub_directory
    if directory == '' then
        directory = temporary_files[sub_path] and (is_http(video_path) and os_temp() or video_dir) or sub_dir
    end
    if temporary_files[sub_path] or config.new_sub_directory ~= '' then
        local identity = table.concat({clean_identity(video_path), clean_identity(track['external-filename']),
            tostring(track.id), tostring(track['ff-index']), tostring(track.lang or '')}, '|')
        local name = remove_extension(video_name):gsub('[%c<>:"/\\|?*]', '_'):gsub('[ .]+$', '')
        -- Keep non-Latin names intact and truncate at a UTF-8 character boundary.
        if #name > 96 then name = name:sub(1, 97):gsub('[^\128-\191][\128-\191]*$', '') end
        if name == '' then name = 'subtitle' end
        sub_name = name .. '_t' .. tostring(track.id):gsub('[^%w]', '_') .. '_' .. identity_hash(identity)
            .. suffix .. '.' .. subtitle_extension(track)
    else
        sub_name = remove_extension(sub_name) .. suffix .. (get_extension(sub_name) or '.srt')
    end
    -- Keep earlier attempts available when comparing two timings for one track.
    local path = utils.join_path(directory, sub_name)
    local version = 1
    while file_exists(path) do
        version = version + 1
        path = utils.join_path(directory, remove_extension(sub_name) .. '_' .. version .. get_extension(sub_name))
    end
    return path
end

local function append_http_options(args, path)
    if not is_http(path) then return end
    local headers = mp.get_property_native('http-header-fields') or {}
    if type(headers) == 'string' then headers = {headers} end
    if #headers > 0 then
        table.insert(args, '-headers')
        table.insert(args, table.concat(headers, '\r\n') .. '\r\n')
    end
    for _, option in ipairs({{'user-agent', '-user_agent'}, {'referrer', '-referer'}}) do
        local value = mp.get_property(option[1])
        if value and value ~= '' then
            table.insert(args, option[2]); table.insert(args, value)
        end
    end
end

local function ffmpeg_args(path)
    local args = {config.ffmpeg_path, '-hide_banner', '-nostdin', '-y', '-loglevel', 'quiet'}
    append_http_options(args, path)
    table.insert(args, '-i'); table.insert(args, path)
    return args
end

local function materialize_subtitle(track)
    if not track then return notify('Выберите субтитры', 'error', 3) end
    local ext = subtitle_extension(track)
    if not ext then return notify('Нужны текстовые субтитры SRT или ASS. Выбрано ' .. tostring(track.codec), 'error', 3) end
    local source = track.external and local_path(track['external-filename']) or mp.get_property('path')
    if not source then return notify('Субтитры недоступны', 'error', 3) end
    if track.external and not is_http(source) then
        if file_exists(source) then return source end
        return notify("Файл субтитров не найден", 'error', 3)
    end
    if not track.external and track['ff-index'] == nil then
        return notify("Не удалось определить дорожку субтитров", 'error', 3)
    end
    local path = temp_path(ext)
    local args = ffmpeg_args(source)
    for _, arg in ipairs({'-map', track.external and '0:s:0' or '0:' .. track['ff-index'],
            '-an', '-vn', '-c:s', ext, '-f', ext, path}) do table.insert(args, arg) end
    notify(track.external and 'Загрузка субтитров…' or 'Извлечение субтитров…', nil, 3)
    local ret = subprocess(args)
    if not ret or ret.status ~= 0 or not file_exists(path) then
        cleanup(path)
        return notify("Не удалось извлечь субтитры SRT или ASS", 'error', 7)
    end
    return path
end

local function audio_reference()
    local _, track = get_active_track('audio')
    if not track then return end
    local source = track.external and local_path(track['external-filename']) or mp.get_property('path')
    if not source then return notify('Звуковая дорожка недоступна', 'error', 3) end
    local stream = track['ff-index'] ~= nil and '0:' .. track['ff-index'] or (track.external and '0:a:0' or nil)
    if not stream then return notify("Не удалось определить аудиодорожку", 'error', 3) end
    -- Decode exactly the selected stream for both local and remote media.
    -- This also supplies mpv HTTP headers and avoids backend stream-map quirks.
    local path = temp_path('wav')
    local args = ffmpeg_args(source)
    for _, arg in ipairs({'-map', stream, '-vn', '-sn', '-ac', '1', '-ar', '16000',
            '-c:a', 'pcm_s16le', '-f', 'wav', path}) do table.insert(args, arg) end
    notify('Подготовка звука…', nil, 3)
    local ret = subprocess(args)
    if not ret or ret.status ~= 0 or not file_exists(path) then
        cleanup(path)
        return notify("Не удалось извлечь звук", 'error', 7)
    end
    return path, '0:a:0'
end

local function load_result(ret, destination, track)
    if ret and ret.status == 0 and file_exists(destination) then
        if mp.get_property_number('sid') ~= track.id then
            return notify('Готово. Дорожка сменилась, результат сохранён отдельно.', nil, 4)
        end
        local old_sid = mp.get_property('sid')
        if mp.commandv('sub-add', destination, 'select') then
            mp.set_property('sub-delay', 0)
            if config.unload_old_sub then mp.commandv('sub-remove', old_sid) end
            notify('Субтитры синхронизированы', nil, 3)
        else
            notify("Не удалось открыть синхронизированные субтитры", 'error', 3)
        end
    else
        notify('Не удалось синхронизировать субтитры', 'error', 5)
    end
end

local function sync_subtitles(ref_sub_path)
    local _, track = get_active_track('sub')
    if not track then return end
    local source = materialize_subtitle(track)
    if not source then return end
    local reference, stream = ref_sub_path, nil
    if not reference then reference, stream = audio_reference() end
    if not reference then cleanup(source); return end
    local destination = output_path(source, '_retimed', track)
    local args = {config.ffsubsync_path, reference, '-i', source, '-o', destination}
    if stream then
        for _, arg in ipairs({'--reference-stream', stream, '--vad', 'webrtc'}) do
            table.insert(args, arg)
        end
    end
    local ffmpeg_dir = utils.split_path(config.ffmpeg_path)
    if ffmpeg_dir ~= '' then
        table.insert(args, '--ffmpeg-path')
        table.insert(args, ffmpeg_dir)
    end
    notify('Синхронизация субтитров…', nil, 2)
    local ret = run_alignment(args)
    if not ref_sub_path then cleanup(reference) end
    cleanup(source)
    load_result(ret, destination, track)
end

local function sync_to_manual_offset()
    local _, track = get_active_track('sub')
    if not track then return end
    local delay = mp.get_property_number('sub-delay', 0)
    if delay == 0 then return notify('Сначала задайте задержку субтитров клавишами Z и X', 'warn', 4) end
    local source = materialize_subtitle(track)
    if not source then return end
    -- Shift stream timestamps without parsing, reformatting or re-encoding subtitle text.
    local destination = output_path(source, '_manual_timing', track)
    local ret = subprocess({config.ffmpeg_path, '-nostdin', '-n', '-loglevel', 'error',
        '-itsoffset', tostring(delay), '-i', source, '-map', '0:s:0', '-c:s', 'copy', destination})
    cleanup(source)
    load_result(ret, destination, track)
end

local function show_menu(title, items)
    mp.commandv('script-message-to', 'uosc', 'open-menu', utils.format_json({
        type = 'autosubsync', title = title, items = items,
    }))
end

local function action(title, mode)
    return {title = title, value = {'script-message-to', 'autosubsync', 'sync', mode}}
end

mp.add_key_binding(nil, 'autosubsync-menu', function()
    show_menu('Синхронизация субтитров', {
        action('По выбранной аудиодорожке', 'audio'),
        action('По другим субтитрам', 'reference'),
        action('Сохранить текущую задержку', 'manual'),
    })
end)

local function select_reference()
    local items = {}
    for _, track in ipairs(get_loaded_tracks('sub')) do
        if track.id ~= mp.get_property_number('sid') and subtitle_extension(track) then
            local label = string.format('%s · %s', track.id, track.title or track.lang or track.codec)
            table.insert(items, action(label, tostring(track.id)))
        end
    end
    if #items == 0 then return notify('Добавьте вторую дорожку SRT или ASS', 'warn', 3) end
    show_menu('Образец для синхронизации', items)
end

mp.register_script_message('sync', function(mode)
    if worker then return notify('Синхронизация уже идёт') end
    if not mp.get_property_number('sid') then return notify('Сначала выберите субтитры', 'warn', 3) end
    if mode == 'reference' then return select_reference() end
    local tools = {config.ffmpeg_path}
    if mode ~= 'manual' then tools[2] = config.ffsubsync_path end
    for _, path in ipairs(tools) do
        if path:find('[/\\]') and not file_exists(path) then
            return notify('Установите инструменты командой install.ps1 -WithSubtitleSync', 'warn', 5)
        end
    end
    worker = coroutine.create(function()
        if mode == 'manual' then return sync_to_manual_offset() end
        if mode == 'audio' then return sync_subtitles() end
        for _, track in ipairs(get_loaded_tracks('sub')) do
            if track.id == tonumber(mode) then
                local source = materialize_subtitle(track)
                if source then sync_subtitles(source); cleanup(source) end
                return
            end
        end
    end)
    resume_worker()
end)

mp.register_event('end-file', function()
    worker = nil
    if pending then mp.abort_async_command(pending); pending = nil end
    clear_scratch()
    for path in pairs(temporary_files) do cleanup(path) end
    mp.commandv('script-message-to', 'uosc', 'close-menu', 'autosubsync')
end)
