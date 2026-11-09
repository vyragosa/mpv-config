-- Usage:
--  Bind the named menu in input.conf (for example Ctrl+F6).
--  add the following to your input.conf to change the default keybinding:
--  keyname script_binding autosubsync-menu

local mp = require('mp')
local utils = require('mp.utils')
local mpopt = require('mp.options')
local menu = require('menu')
local sub = require('subtitle')
local h = require('helpers')
local ref_selector
local engine_selector
local track_selector

-- Config
-- Options can be changed here or in a separate config file.
-- Config path: ~/.config/mpv/script-opts/autosubsync.conf
local config = {
    -- Change the following lines if the locations of executables differ from the defaults
    -- If set to empty, the path will be guessed.
    ffmpeg_path = "",
    ffsubsync_path = "",
    alass_path = "",

    -- Choose what tool to use. Allowed options: ffsubsync, alass, ask.
    -- If set to ask, the add-on will ask to choose the tool every time.
    audio_subsync_tool = "ask",
    altsub_subsync_tool = "ask",

    -- After retiming, tell mpv to forget the original subtitle track.
    unload_old_sub = true,

    -- Overwrite the original subtitle file
    overwrite_old_sub = false,

    -- Directory to write the new subtitle file to.
    -- If set to empty, the directory of the original subtitle will be used.
    new_sub_directory = "",
}
mpopt.read_options(config, 'autosubsync')

-- Local compatibility changes for Jellyfin MPV Shim; upstream UI is retained.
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

local function subprocess(args)
    return mp.command_native {
        name = "subprocess", playback_only = false,
        capture_stdout = true, capture_stderr = true, args = args
    }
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
    notify(string.format("Error: no track of type '%s' selected", track_type), 'error', 3)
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
    if config.overwrite_old_sub and not temporary_files[sub_path] then return sub_path end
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
        local name = remove_extension(video_name):gsub('[^%w_.-]', '_'):gsub('[ .]+$', ''):sub(1, 64)
        if name == '' then name = 'subtitle' end
        sub_name = name .. '_t' .. tostring(track.id):gsub('[^%w]', '_') .. '_' .. identity_hash(identity)
            .. suffix .. '.' .. subtitle_extension(track)
    else
        sub_name = remove_extension(sub_name) .. suffix .. (get_extension(sub_name) or '.srt')
    end
    return utils.join_path(directory, sub_name)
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
    if not track then return notify('Error: no subtitle track selected.', 'error', 3) end
    local ext = subtitle_extension(track)
    if not ext then return notify('Error: unsupported subtitle codec: ' .. tostring(track.codec), 'error', 3) end
    local source = track.external and local_path(track['external-filename']) or mp.get_property('path')
    if not source then return notify('Error: subtitle source is unavailable.', 'error', 3) end
    if track.external and not is_http(source) then
        if h.file_exists(source) then return source end
        return notify("Couldn't find external subtitle file.", 'error', 3)
    end
    if not track.external and track['ff-index'] == nil then
        return notify("Couldn't identify internal subtitle stream.", 'error', 3)
    end
    local path = temp_path(ext)
    local args = ffmpeg_args(source)
    for _, arg in ipairs({'-map', track.external and '0:s:0' or '0:' .. track['ff-index'],
            '-an', '-vn', '-c:s', ext, '-f', ext, path}) do table.insert(args, arg) end
    notify(track.external and 'Loading external subtitles...' or 'Extracting internal subtitles...', nil, 3)
    local ret = subprocess(args)
    if not ret or ret.status ~= 0 or not h.file_exists(path) then
        cleanup(path)
        return notify("Couldn't extract subtitles. The selected track must contain SRT/ASS text.", 'error', 7)
    end
    return path
end

local function audio_reference()
    local _, track = get_active_track('audio')
    if not track then return end
    local source = track.external and local_path(track['external-filename']) or mp.get_property('path')
    if not source then return notify('Error: audio source is unavailable.', 'error', 3) end
    local stream = track['ff-index'] ~= nil and '0:' .. track['ff-index'] or (track.external and '0:a:0' or nil)
    if not stream then return notify("Couldn't identify the selected audio stream.", 'error', 3) end
    -- Decode exactly the selected stream for both local and remote media.
    -- This also supplies mpv HTTP headers and avoids backend stream-map quirks.
    local path = temp_path('wav')
    local args = ffmpeg_args(source)
    for _, arg in ipairs({'-map', stream, '-vn', '-sn', '-ac', '1', '-ar', '16000',
            '-c:a', 'pcm_s16le', '-f', 'wav', path}) do table.insert(args, arg) end
    notify('Preparing audio reference...', nil, 3)
    local ret = subprocess(args)
    if not ret or ret.status ~= 0 or not h.file_exists(path) then
        cleanup(path)
        return notify("Couldn't extract the selected audio stream.", 'error', 7)
    end
    return path, '0:a:0'
end

local function engine_is_set()
    local tool = ref_selector:get_subsync_tool()
    return not h.is_empty(tool) and tool ~= 'ask'
end

local function sync_subtitles(ref_sub_path)
    local _, track = get_active_track('sub')
    if not track then return end
    local engine_name = engine_selector:get_engine_name()
    local engine_path = config[engine_name .. '_path']
    if not engine_path or (h.is_path(engine_path) and not h.file_exists(engine_path)) then
        return notify("Can't find " .. tostring(engine_name) .. ' executable. Check autosubsync.conf.', 'error', 5)
    end
    local source = materialize_subtitle(track)
    if not source then return end
    local reference, stream = ref_sub_path, nil
    if not reference then reference, stream = audio_reference() end
    if not reference then cleanup(source); return end
    local destination = output_path(source, '_retimed', track)
    local args = {engine_path, reference}
    if engine_name == 'ffsubsync' then
        for _, arg in ipairs({'-i', source, '-o', destination}) do table.insert(args, arg) end
        if stream then
            table.insert(args, '--reference-stream'); table.insert(args, stream)
            table.insert(args, '--vad'); table.insert(args, 'webrtc')
        end
        if h.is_path(config.ffmpeg_path) then
            local ffmpeg_dir = utils.split_path(config.ffmpeg_path)
            table.insert(args, '--ffmpeg-path'); table.insert(args, ffmpeg_dir)
        end
    else
        table.insert(args, source); table.insert(args, destination)
    end
    notify('Starting ' .. engine_name .. '...', nil, 2)
    local ret = subprocess(args)
    if not ref_sub_path then cleanup(reference) end
    cleanup(source)
    if ret and ret.status == 0 and h.file_exists(destination) then
        local old_sid = mp.get_property('sid')
        if mp.commandv('sub-add', destination, 'select') then
            mp.set_property('sub-delay', 0)
            if config.unload_old_sub then mp.commandv('sub-remove', old_sid) end
            notify('Subtitle synchronized.', nil, 3)
        else
            notify("Couldn't load synchronized subtitles.", 'error', 3)
        end
    else
        notify('Subtitle synchronization failed.', 'error', 5)
    end
end

local function sync_to_subtitle()
    local track = track_selector:get_selected_track()
    if not track then return notify('Error: no reference subtitle selected.', 'error', 3) end
    local source = materialize_subtitle(track)
    if source then sync_subtitles(source); cleanup(source) end
end

local function sync_to_manual_offset()
    local _, track = get_active_track('sub')
    if not track then return end
    local delay = tonumber(mp.get_property('sub-delay')) or 0
    if delay == 0 then return notify('There were no manual timings set, nothing to do!', 'error', 5) end
    local source = materialize_subtitle(track)
    if not source then return end
    local parser = subtitle_extension(track) == 'ass' and sub.ASS or sub.SRT
    local subtitles = parser:populate(source)
    subtitles:shift_timing(delay)
    subtitles.filename = output_path(source, '_manual_timing', track)
    subtitles:save()
    cleanup(source)
    if mp.commandv('sub-add', subtitles.filename, 'select') then
        if config.unload_old_sub then mp.commandv('sub-remove', track.id) end
        mp.set_property('sub-delay', 0)
        notify('Manual timings saved.', nil, 3)
    else
        notify("Couldn't load saved subtitles.", 'error', 3)
    end
end

------------------------------------------------------------
-- Menu actions & bindings

ref_selector = menu:new {
    items = { 'Sync to audio', 'Sync to another subtitle', 'Save current timings', 'Cancel' },
    last_choice = 'audio',
    pos_x = 50,
    pos_y = 50,
    text_color = 'fff5da',
    border_color = '2f1728',
    active_color = 'ff6b71',
    inactive_color = 'fff5da',
}

function ref_selector:get_keybindings()
    return {
        { key = 'h', fn = function() self:close() end },
        { key = 'j', fn = function() self:down() end },
        { key = 'k', fn = function() self:up() end },
        { key = 'l', fn = function() self:act() end },
        { key = 'down', fn = function() self:down() end },
        { key = 'up', fn = function() self:up() end },
        { key = 'Enter', fn = function() self:act() end },
        { key = 'ESC', fn = function() self:close() end },
        { key = 'n', fn = function() self:close() end },
        { key = 'WHEEL_DOWN', fn = function() self:down() end },
        { key = 'WHEEL_UP', fn = function() self:up() end },
        { key = 'MBTN_LEFT', fn = function() self:act() end },
        { key = 'MBTN_RIGHT', fn = function() self:close() end },
    }
end

function ref_selector:new(o)
    self.__index = self
    o = o or {}
    return setmetatable(o, self)
end

function ref_selector:get_ref()
    if self.selected == 1 then
        return 'audio'
    elseif self.selected == 2 then
        return 'sub'
    else
        return nil
    end
end

function ref_selector:get_subsync_tool()
    if self.selected == 1 then
        return config.audio_subsync_tool
    elseif self.selected == 2 then
        return config.altsub_subsync_tool
    end
end

function ref_selector:act()
    self:close()

    if self.selected == 3 then
        return sync_to_manual_offset()
    end
    if self.selected == 4 then
        return
    end

    engine_selector:init()
end

function ref_selector:call_subsync()
    if self.selected == 1 then
        sync_subtitles()
    elseif self.selected == 2 then
        sync_to_subtitle()
    elseif self.selected == 3 then
        sync_to_manual_offset()
    end
end

function ref_selector:open()
    self.selected = 1
    for _, val in pairs(self:get_keybindings()) do
        mp.add_forced_key_binding(val.key, val.key, val.fn)
    end
    self:draw()
end

function ref_selector:close()
    for _, val in pairs(self:get_keybindings()) do
        mp.remove_key_binding(val.key)
    end
    self:erase()
end


------------------------------------------------------------
-- Engine selector

engine_selector = ref_selector:new {
    items = { 'ffsubsync', 'alass', 'Cancel' },
    last_choice = 'ffsubsync',
}

function engine_selector:init()
    if not engine_is_set() then
        engine_selector:open()
    else
        track_selector:init()
    end
end

function engine_selector:get_engine_name()
    return engine_is_set() and ref_selector:get_subsync_tool() or self.last_choice
end

function engine_selector:act()
    self:close()

    if self.selected == 1 then
        self.last_choice = 'ffsubsync'
    elseif self.selected == 2 then
        self.last_choice = 'alass'
    elseif self.selected == 3 then
        return
    end

    track_selector:init()
end

------------------------------------------------------------
-- Track selector

track_selector = ref_selector:new { }

local function is_supported_format(track)
    return subtitle_extension(track) ~= nil
end

function track_selector:init()
    self.selected = 0

    if ref_selector:get_ref() == 'audio' then
        return ref_selector:call_subsync()
    end

    self.all_sub_tracks = get_loaded_tracks(ref_selector:get_ref())
    self.secondary_sid = mp.get_property_native('secondary-sid')
    self.tracks = {}
    self.items = {}

    for _, track in ipairs(self.all_sub_tracks) do
        if (not track.selected or track.id == self.secondary_sid) and is_supported_format(track) then
            table.insert(self.tracks, track)
            table.insert(
                    self.items,
                    string.format(
                            "%s #%s - %s%s",
                            (track.external and 'External' or 'Internal'),
                            track['id'],
                            (track.lang or (track.title and track.title:gsub('^.*%.', '') or 'unknown')),
                            (track.selected and ' (active)' or '')
                    )
            )
        end
    end

    if #self.items == 0 then
        notify("No supported subtitle tracks found.", "warn", 5)
        return
    end

    table.insert(self.items, "Cancel")
    self:open()
end

function track_selector:get_selected_track()
    if self.selected < 1 then
        return nil
    end
    return self.tracks[self.selected]
end

function track_selector:act()
    self:close()

    if self.selected == #self.items then
        return
    end

    ref_selector:call_subsync()
end

------------------------------------------------------------
-- Initialize the addon

local function init()
    for _, executable in pairs { 'ffmpeg', 'ffsubsync', 'alass' } do
        local config_key = executable .. '_path'
        config[config_key] = h.is_empty(config[config_key]) and h.find_executable(executable) or config[config_key]
    end
end

------------------------------------------------------------
-- Entry point

init()
mp.add_key_binding(nil, "autosubsync-menu", function() ref_selector:open() end)
