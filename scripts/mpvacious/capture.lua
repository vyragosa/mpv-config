-- mpvacious integration, 2026-12-28. GPL-3.0-or-later.
local mp = require 'mp'
local utils = require 'mp.utils'
local h = require 'helpers'
local subtitle = require 'subtitles.subtitle'
local encoder = require 'encoder.encoder'
local exec = require 'encoder.executables'
local pending = {}

local function clean(files)
    for _, file in ipairs(files) do
        os.remove(file)
        pending[file] = nil
    end
end
mp.register_event('shutdown', function()
    for file in pairs(pending) do os.remove(file) end
end)

-- Escape plain subtitle text before embedding it in a card. Anki treats
-- [sound:...] as media even in ordinary text fields.
local function escape(text)
    return (h.escape_special_characters(text):gsub('%[', '&#91;'))
end

local function fields(target, sub)
    local sentence = ''
    local text = sub.text:gsub('%s+', ' '):gsub('^ ', ''):gsub(' $', '')
    if target.mode == 'line' and text ~= target.source then return end
    if target.mode == 'word' then
        local first = target.first
        if not first then return end
        local last = first + #target.source - 1
        if text:sub(first, last) ~= target.source then return end
        sentence = escape(text:sub(1, first - 1)) .. '<b>' .. escape(target.source) .. '</b>' .. escape(text:sub(last + 1))
    end
    local second = math.max(0, math.floor(sub.start + mp.get_property_number('sub-delay', 0)))
    local label = mp.get_property_bool('demuxer-via-network') and 'Видео' or mp.get_property('filename/no-ext', '')
    return {
        Expression=escape(target.source), Translation=escape(target.translation), Sentence=sentence,
        Source=('%s · %02d:%02d:%02d'):format(escape(label), math.floor(second / 3600), math.floor(second / 60) % 60, second % 60),
    }
end

-- Freeze the selected file, stream and cue before the first async request.
-- Playback, a seek or a file change cannot mix a new frame into the old card.
local function capture(target, provider, client, padding, finish)
    local sub = subtitle.make_current()
    if not sub or not mp.get_property_bool('sub-visibility') or target.cue_start ~= sub.start
        or mp.get_property('sid') ~= target.cue_track then return end
    local data = fields(target, sub)
    if not data then return end
    local path = mp.get_property('path', '')
    local duration = mp.get_property_number('duration')
    local local_file = not mp.get_property_bool('demuxer-via-network') and utils.file_info(path)
    if local_file then path = mp.command_native({'normalize-path', path}) end
    local function selected(kind)
        local track = local_file and h.get_active_track(kind)
        if track and track.external then
            local external = track['external-filename']
            if not external or not utils.file_info(external) then return end
            track['external-filename'] = mp.command_native({'normalize-path', external})
        end
        return track
    end
    local audio, video = selected('audio'), selected('video')
    sub:delay()
    if sub:duration() > 60 or sub['end'] <= 0 or (duration and sub.start >= duration) then audio = nil end
    sub.start = math.max(0, sub.start)

    local dir, files = os.getenv('TEMP'), {}
    local prefix = ('mpv-%d-%d-%d'):format(os.time(), utils.getpid(), math.floor(mp.get_time() * 1000000))
    local function filename(_, extension, audio_extension)
        local name = prefix .. '.' .. (audio_extension or extension)
        local file = utils.join_path(dir, name)
        files[#files+1], pending[file] = file, true
        return name
    end

    local cfg = provider.config()
    -- FFmpeg's input seek can select a keyframe from the default video
    -- stream. Let mpv seek by track when the viewer chose another angle.
    cfg.use_ffmpeg = (not video or video.id == 1) and utils.file_info(exec.ffmpeg) ~= nil
    cfg.audio_format, cfg.audio_extension, cfg.audio_codec, cfg.audio_bitrate = 'mp3', 'mp3', 'libmp3lame', '80k'
    cfg.snapshot_format, cfg.snapshot_extension, cfg.snapshot_codec = 'jpg', 'jpg', 'mjpeg'
    cfg.snapshot_width, cfg.snapshot_height, cfg.snapshot_quality = 640, -2, 85
    cfg.loudnorm, cfg.image_field, cfg.audio_field = false, 'Image', 'Audio'
    local media = encoder.new({
        filename_factory={make_filename=filename},
        has_video_track=function() return video end,
        has_audio_track=function() return audio end,
        get_active_track=function(kind) if kind == 'audio' then return audio else return video end end,
        mp={
            get_property=function(key)
                if key == 'path' then return path end
                if key == 'aid' and audio then return tostring(audio.id) end
                return mp.get_property(key)
            end,
            get_property_number=function(key)
                if key == 'duration' then return duration end
                return mp.get_property_number(key)
            end,
        },
    }).init(provider)
    return {
        fields=data, tag='mpv', subtitle=sub, timestamp=mp.get_property_number('time-pos'),
        padding=duration and math.max(0, math.min(padding, 2)) or 0,
        dir=dir, encoder=media, ankiconnect=client,
        finish=function(id, err, reason)
            clean(files)
            finish(id, err, reason, audio, video)
        end,
    }
end

return {capture=capture}
