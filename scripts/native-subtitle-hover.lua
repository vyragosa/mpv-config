-- Keep mpv's native subtitles intact; draw only hover highlighting and a tooltip.
local mp = require 'mp'
local utils = require 'mp.utils'
local options = {
    enabled = false,
    compact_panel_always = false,
    source_lang = 'auto',
    target_lang = 'ru',
    curl_bin = 'curl',
    debounce = 0.18, -- accepted for older configs; prefetch/cache hits do not wait
    prefetch_concurrency = 2,
    tooltip_font_size = 26,
    tooltip_max_width = 560,
    highlight_enabled = true,
    highlight_color = '#40FFD54F', -- AARRGGBB; a light translucent yellow tint
    diagnostics_file = '', -- optional local diagnostics; never enables remote control
    diagnostics_seconds = 120,
}
require 'mp.options'.read_options(options, 'native-subtitle-hover')

local enabled = options.enabled
local caption = ''
local lines = {}
local geometry = {}
local hovered = nil
local translation = ''
local status = enabled and 'ready' or 'disabled'
local cache = {}
local cache_entries = 0
local cache_hits = 0
local request_count = 0
local job_queue = {}
local jobs = {}
local active_jobs = 0
local caption_keys = {}
local failed_jobs = {}
local file_ended = false
local measurements = {}
local osc_suppressed = false
local panel_compact = false
local panel_hover_height = 0
local panel_mode = nil
local panel_saved_options = nil
local panel_saved_mode = nil
local panel_last_sent = nil
local panel_epoch = 0
local panel_restore_timer = nil
local panel_overrides = {
    ['osc-scalewindowed'] = '0.65',
    ['osc-scalefullscreen'] = '0.65',
    ['osc-scaleforcedwindow'] = '0.65',
    ['osc-vidscale'] = 'yes',
    ['osc-deadzonesize'] = '1',
    ['osc-hidetimeout'] = '100',
    ['osc-fadeduration'] = '60',
}
local diagnostic_started = mp.get_time()
local diagnostic_written = -1
local measure = mp.create_osd_overlay('ass-events')
measure.hidden = true
measure.compute_bounds = true
local tooltip = mp.create_osd_overlay('ass-events')
tooltip.z = 2000
local highlight = mp.create_osd_overlay('ass-events')
highlight.z = 1000
local highlight_rect = nil

local function finite(value)
    return type(value) == 'number' and value == value and math.abs(value) < 1e8
end

local function number(name, fallback)
    local value = mp.get_property_number(name, fallback)
    return finite(value) and value or fallback
end

local function escape(text)
    return (text or ''):gsub('\\', '\\\\'):gsub('{', '\\{'):gsub('}', '\\}')
end

local function font_name()
    return mp.get_property('sub-font', 'sans-serif'):gsub('[{}\\\r\n]', '')
end

local function contains(rect, x, y)
    return rect and x >= rect.x0 and x <= rect.x1 and y >= rect.y0 and y <= rect.y1
end

local function publish()
    local queued = 0
    for _, job in ipairs(job_queue) do
        if job.state == 'queued' then queued = queued+1 end
    end
    local state = {
        enabled = enabled,
        status = status,
        word = hovered and hovered.text or '',
        lookup_word = hovered and hovered.lookup or '',
        word_rect = hovered and hovered.rect or {},
        line_rect = hovered and hovered.line_rect or {},
        translation = translation,
        tooltip_rect = geometry.tooltip_rect or {},
        highlight_rect = highlight_rect or {},
        highlight_active = highlight_rect ~= nil,
        geometry = geometry,
        line_count = #lines,
        osc_suppressed = osc_suppressed,
        panel_compact = panel_compact,
        panel_hover_height = panel_hover_height,
        panel_mode = panel_mode or '',
        prefetch_queued = queued,
        prefetch_active = active_jobs,
        cache_entries = cache_entries,
        request_count = request_count,
        cache_hits = cache_hits,
    }
    if options.diagnostics_file ~= '' then
        state.source_text = caption
        state.native_style = {
            font=mp.get_property('sub-font'), font_size=mp.get_property_number('sub-font-size'),
            scale=mp.get_property_number('sub-scale'), pos=mp.get_property_number('sub-pos'),
            margin_y=mp.get_property_number('sub-margin-y'),
        }
        state.osc_actual = mp.get_property_native('user-data/osc-visibility')
        state.osc_builtin = mp.get_property_bool('osc')
        state.osc_saved = panel_saved_mode
        state.osc_options = {}
        for key, value in pairs(mp.get_property_native('options/script-opts', {})) do
            if key:match('^osc%-') and not key:match('title') then state.osc_options[key]=value end
        end
    end
    mp.set_property_native('user-data/native-hover', state)
    local now = mp.get_time()
    if options.diagnostics_file ~= '' and now-diagnostic_started <= options.diagnostics_seconds
        and now-diagnostic_written >= 0.1 then
        local file = io.open(options.diagnostics_file, 'w')
        if file then file:write(utils.format_json(state)); file:close(); diagnostic_written=now end
    end
end

local function clear_tooltip()
    tooltip:remove()
    translation = ''
    geometry.tooltip_rect = nil
end

local function clear_highlight()
    highlight:remove()
    highlight_rect = nil
end

local function draw_highlight()
    clear_highlight()
    if not options.highlight_enabled or not hovered then return end
    local value = options.highlight_color:gsub('^#', '')
    if #value == 6 then value = '40' .. value end
    if #value ~= 8 or not value:match('^%x+$') then value = '40FFD54F' end
    local alpha = 255 - tonumber(value:sub(1,2),16)
    -- Custom overlays are above native subtitles, so keep the fill translucent.
    alpha = math.max(176, alpha)
    local color = value:sub(7,8) .. value:sub(5,6) .. value:sub(3,4)
    local rect = hovered.rect
    local x0, y0 = math.max(0,rect.x0), math.max(0,rect.y0)
    local x1, y1 = math.min(geometry.width,rect.x1), math.min(geometry.height,rect.y1)
    if x1 <= x0 or y1 <= y0 then return end
    highlight.res_x, highlight.res_y = geometry.width, geometry.height
    highlight.data = string.format('{\\an7\\pos(0,0)\\bord0\\shad0\\1c&H%s&\\1a&H%02X&\\p1}' ..
        'm %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f{\\p0}',
        color,alpha,x0,y0,x1,y0,x1,y1,x0,y1)
    highlight:update()
    highlight_rect = {x0=x0,y0=y0,x1=x1,y1=y1}
end

local function osc_visibility()
    for _, property in ipairs({'user-data/osc-visibility', 'user-data/osc/visibility'}) do
        local value = mp.get_property_native(property)
        if type(value) == 'string' then
            if value:sub(1,1) == '"' then value = utils.parse_json(value) end
            if value == 'auto' or value == 'always' or value == 'never' then return value end
        end
    end
    return nil
end

local function current_script_options()
    local result = {}
    for key, value in pairs(mp.get_property_native('options/script-opts', {})) do
        result[key] = value
    end
    return result
end

local function update_panel(mouse)
    if not panel_compact or (not enabled and not options.compact_panel_always) then return end
    local dim = mp.get_property_native('osd-dimensions', {})
    local height = dim.h or 0
    panel_hover_height = math.ceil(56*height/720*0.65)+2
    mouse = mouse or mp.get_property_native('mouse-pos', {})
    local on_caption = false
    if finite(mouse.x) and finite(mouse.y) then
        for _, row in ipairs(lines) do
            if contains(row.rect, mouse.x, mouse.y) then on_caption=true; break end
        end
    end
    local over_panel = mouse.hover and finite(mouse.y) and height > 0 and
        mouse.y >= height-panel_hover_height and mouse.y <= height and not on_caption
    local desired = over_panel and 'always' or 'never'
    osc_suppressed = mouse.hover and on_caption and desired == 'never' or false
    if panel_mode ~= desired then panel_last_sent = nil end
    panel_mode = desired
    if osc_visibility() ~= desired and panel_last_sent ~= desired then
        panel_last_sent = desired
        if desired == 'never' then mp.commandv('script-message-to', 'thumbfast', 'clear') end
        mp.commandv('script-message', 'osc-visibility', desired, 'yes')
    end
end

local function activate_panel()
    if panel_compact then return end
    panel_epoch = panel_epoch+1
    if panel_restore_timer then panel_restore_timer:kill(); panel_restore_timer=nil end
    panel_saved_mode = osc_visibility() or 'auto'
    local live = current_script_options()
    panel_saved_options = {}
    for key, value in pairs(panel_overrides) do
        -- A missing entry is restored by removing our temporary override.
        panel_saved_options[key] = {present=live[key] ~= nil, value=live[key]}
        live[key] = value
    end
    panel_compact = true
    panel_mode, panel_last_sent = nil, nil
    mp.set_property_native('options/script-opts', live)
    update_panel()
end

local function deactivate_panel(shutdown)
    if not panel_compact then return end
    panel_epoch = panel_epoch+1
    local epoch, restore_mode = panel_epoch, panel_saved_mode or 'auto'
    panel_compact, osc_suppressed = false, false
    panel_mode, panel_last_sent, panel_hover_height = nil, nil, 0
    local live = current_script_options()
    for key, saved in pairs(panel_saved_options or {}) do
        live[key] = saved.present and saved.value or nil
    end
    panel_saved_options, panel_saved_mode = nil, nil
    mp.set_property_native('options/script-opts', live)
    mp.commandv('script-message', 'osc-visibility', restore_mode, 'yes')
    if not shutdown then
        -- options.lua callbacks can reset visibility after restoring their options.
        panel_restore_timer = mp.add_timeout(0.05, function()
            panel_restore_timer=nil
            if not enabled and not panel_compact and panel_epoch==epoch then
                mp.commandv('script-message', 'osc-visibility', restore_mode, 'yes')
            end
        end)
    end
end

local function leave_caption()
    hovered = nil
    clear_tooltip()
    clear_highlight()
    osc_suppressed = false
    update_panel()
    status = enabled and 'ready' or 'disabled'
    publish()
end

local function bounds(text, tags)
    local key = tags .. '\n' .. text
    if measurements[key] then return measurements[key] end
    measure.res_x, measure.res_y = geometry.width, geometry.height
    measure.data = tags .. text
    local result = measure:update()
    if type(result) ~= 'table' or not finite(result.x0) or not finite(result.x1)
        or not finite(result.y0) or not finite(result.y1) then return nil end
    local rect = {x0=result.x0, y0=result.y0, x1=result.x1, y1=result.y1}
    measurements[key] = rect
    return rect
end

local function style_tags(size, alignment, x, y, outline)
    return string.format('{\\an%d\\pos(%.3f,%.3f)\\fn%s\\fs%.3f\\fscx100\\fscy100' ..
        '\\b%d\\i%d\\fsp%.3f\\bord%.3f\\shad0\\blur0\\q2}',
        alignment, x, y, font_name(), size,
        mp.get_property_bool('sub-bold', false) and 1 or 0,
        mp.get_property_bool('sub-italic', false) and 1 or 0,
        number('sub-spacing', 0) * geometry.scale, outline or 0)
end

local function advance(text, tags)
    -- A visible sentinel lets libass include trailing spaces in the advance.
    local full, sentinel = bounds(escape(text) .. '|', tags), bounds('|', tags)
    if full and sentinel then return math.max(0, full.x1 - sentinel.x1) end
    return #text * geometry.font_size * 0.5
end

local edge_punctuation = {'«', '»', '“', '”', '‘', '’', '…', '—', '–'}
local function lookup_word(word)
    word = word:gsub('^%p+', ''):gsub('%p+$', '')
    local changed = true
    while changed do
        changed = false
        for _, punctuation in ipairs(edge_punctuation) do
            if word:sub(1, #punctuation) == punctuation then
                word = word:sub(#punctuation + 1); changed = true
            end
            if word:sub(-#punctuation) == punctuation then
                word = word:sub(1, -#punctuation - 1); changed = true
            end
        end
    end
    return word:gsub('^%p+', ''):gsub('%p+$', '')
end

local function rebuild_geometry()
    measurements, lines = {}, {}
    local dim = mp.get_property_native('osd-dimensions', {})
    local width, height = dim.w or 0, dim.h or 0
    geometry = {width=width, height=height}
    if width < 1 or height < 1 or caption == '' then return end
    local left, top = dim.ml or 0, dim.mt or 0
    local right, bottom = width - (dim.mr or 0), height - (dim.mb or 0)
    local video_width, video_height = math.max(1, right-left), math.max(1, bottom-top)
    local use_margins = mp.get_property_bool('sub-use-margins', true)
    local render_height = use_margins and math.min(height, width/video_width*video_height) or video_height
    local font_scale = number('sub-scale', 1)
    if mp.get_property_bool('sub-scale-with-window', true) then
        font_scale = font_scale * height/math.max(1, render_height)
    end
    if not mp.get_property_bool('sub-scale-by-window', true) then
        font_scale = font_scale / (height/720)
    end
    local scale = render_height/720*font_scale
    local font_size = number('sub-font-size', 38)*scale
    geometry.scale, geometry.font_size = scale, font_size
    geometry.video_rect = {x0=left, y0=top, x1=right, y1=bottom}
    if not finite(font_size) or font_size < 1 then return end
    local margin_x = number('sub-margin-x', 19)*scale
    local margin_y = number('sub-margin-y', 34)*scale
    local align_x = mp.get_property('sub-align-x', 'center')
    local align_y = mp.get_property('sub-align-y', 'bottom')
    local area_left, area_right = use_margins and 0 or left, use_margins and width or right
    local area_top, area_bottom = use_margins and 0 or top, use_margins and height or bottom
    local available = math.max(font_size, area_right-area_left-2*margin_x)
    local tags = style_tags(font_size, 7, 0, 0)
    local raw_lines = {}
    for source_line in (caption:gsub('\r\n', '\n') .. '\n'):gmatch('(.-)\n') do
        local line = ''
        for word in source_line:gmatch('%S+') do
            local candidate = line == '' and word or line .. ' ' .. word
            if line ~= '' and advance(candidate, tags) > available then
                raw_lines[#raw_lines+1] = line
                line = word
            else line = candidate end
        end
        if line ~= '' then raw_lines[#raw_lines+1] = line end
    end
    if #raw_lines == 0 then return end
    local one, two = bounds('Ag', tags), bounds('Ag\\NAg', tags)
    local line_height = one and two and (two.y1-two.y0)-(one.y1-one.y0) or font_size*1.2
    if line_height < 1 then line_height = font_size*1.2 end
    local total_height = line_height*#raw_lines
    local shift = (100-number('sub-pos', 100))/100*video_height
    local block_bottom = area_bottom-margin_y-shift
    if align_y == 'top' then block_bottom = area_top+margin_y+total_height-shift
    elseif align_y == 'center' then block_bottom = (area_top+area_bottom+total_height)/2-shift end
    local max_width = 0
    for _, line in ipairs(raw_lines) do max_width = math.max(max_width, advance(line, tags)) end
    local justify = mp.get_property('sub-justify', 'auto')
    for index, text in ipairs(raw_lines) do
        local line_width = advance(text, tags)
        local x = (area_left+area_right-line_width)/2
        if align_x == 'left' then x = area_left+margin_x
        elseif align_x == 'right' then x = area_right-margin_x-line_width end
        if justify == 'left' then
            x = (area_left+area_right-max_width)/2
        elseif justify == 'right' then
            x = (area_left+area_right+max_width)/2-line_width
        end
        local anchor_y = block_bottom-(#raw_lines-index)*line_height
        local line_tags = style_tags(font_size, 1, x, anchor_y)
        local line_rect = bounds(escape(text), line_tags)
        if line_rect then
            local row = {rect=line_rect, words={}}
            local search = 1
            for start_byte, word, end_byte in text:gmatch('()(%S+)()') do
                local from = advance(text:sub(1,start_byte-1), tags)
                local to = advance(text:sub(1,end_byte-1), tags)
                local word_rect = {x0=x+from-3, x1=x+to+3, y0=line_rect.y0-4, y1=line_rect.y1+4}
                row.words[#row.words+1] = {
                    text=word, lookup=lookup_word(word), rect=word_rect, line_rect=line_rect,
                    id=tostring(index) .. ':' .. tostring(search),
                }
                search = search+1
            end
            row.rect = {x0=line_rect.x0-5, x1=line_rect.x1+5, y0=line_rect.y0-5, y1=line_rect.y1+5}
            lines[#lines+1] = row
        end
    end
    geometry.line_height = line_height
    geometry.line_rects = {}
    geometry.words = {}
    for _, row in ipairs(lines) do
        geometry.line_rects[#geometry.line_rects+1] = row.rect
        for _, word in ipairs(row.words) do
            geometry.words[#geometry.words+1] = {text=word.text, lookup=word.lookup, rect=word.rect}
        end
    end
end

local function draw_tooltip(text)
    if not hovered or text == '' then clear_tooltip(); return end
    local width, height = geometry.width, geometry.height
    local size = math.max(16, options.tooltip_font_size*height/720)
    local tag = string.format('{\\an7\\pos(0,0)\\fn%s\\fs%.2f\\b0\\i0\\fsp0\\bord0\\shad0\\q2}', font_name(), size)
    local limit = math.min(options.tooltip_max_width*height/720, width-32)
    local rows, line = {}, ''
    for word in text:gsub('[\r\n]+', ' '):gmatch('%S+') do
        local candidate = line == '' and word or line .. ' ' .. word
        local rect = bounds(escape(candidate), tag)
        if line ~= '' and rect and rect.x1-rect.x0 > limit then rows[#rows+1]=line; line=word
        else line=candidate end
    end
    if line ~= '' then rows[#rows+1]=line end
    local content = escape(table.concat(rows, '\n')):gsub('\n', '\\N')
    local rect = bounds(content, tag)
    if not rect then return end
    local box_width, box_height = rect.x1-rect.x0+20, rect.y1-rect.y0+14
    local x = (hovered.rect.x0+hovered.rect.x1-box_width)/2
    x = math.max(8, math.min(x, width-box_width-8))
    local y = hovered.line_rect.y0-box_height-12
    if y < 8 then y = hovered.line_rect.y1+12 end
    y = math.max(8, math.min(y, height-box_height-8))
    tooltip.res_x, tooltip.res_y = width, height
    tooltip.data = string.format('{\\an7\\pos(0,0)\\bord0\\shad0\\1c&H161616&\\1a&H18&\\p1}' ..
        'm %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f{\\p0}\n',
        x,y,x+box_width,y,x+box_width,y+box_height,x,y+box_height) ..
        string.format('{\\an7\\pos(%.2f,%.2f)\\fn%s\\fs%.2f\\b0\\i0\\fsp0' ..
            '\\bord0\\shad0\\1c&HFFFFFF&\\1a&H00&\\q2}', x+10-rect.x0,y+7-rect.y0,font_name(),size) .. content
    tooltip:update()
    translation = text
    geometry.tooltip_rect = {x0=x,y0=y,x1=x+box_width,y1=y+box_height}
end

local function uri_encode(text)
    return (text:gsub('[^A-Za-z0-9%-%._~]', function(byte) return string.format('%%%02X', byte:byte()) end))
end

local function translation_key(word)
    return options.source_lang .. ':' .. options.target_lang .. ':' .. word
end

local function cancel_job(job)
    if job.state == 'cancelled' or job.state == 'done' then return end
    if job.state == 'active' then active_jobs = math.max(0,active_jobs-1) end
    job.state = 'cancelled'
    if jobs[job.key] == job then jobs[job.key] = nil end
    if job.handle then mp.abort_async_command(job.handle); job.handle = nil end
end

local function cancel_all_jobs()
    local pending = {}
    for _, job in pairs(jobs) do pending[#pending+1] = job end
    for _, job in ipairs(pending) do cancel_job(job) end
    job_queue, jobs, caption_keys, failed_jobs = {}, {}, {}, {}
    active_jobs = 0
end

local function queue_job(word, priority)
    local key = translation_key(word)
    if cache[key] then return end
    local job = jobs[key]
    if job then
        if priority and job.state == 'queued' then
            for index, candidate in ipairs(job_queue) do
                if candidate == job then table.remove(job_queue,index); break end
            end
            table.insert(job_queue,1,job)
        end
        return
    end
    job = {key=key,word=word,state='queued'}
    jobs[key] = job
    if priority then table.insert(job_queue,1,job)
    else job_queue[#job_queue+1] = job end
end

local pump_jobs
local function start_job(job)
    job.state = 'active'
    active_jobs, request_count = active_jobs+1, request_count+1
    if hovered and translation_key(hovered.lookup) == job.key then status='translating' end
    local url = 'https://translate.googleapis.com/translate_a/single?client=gtx&sl=' ..
        uri_encode(options.source_lang) .. '&tl=' .. uri_encode(options.target_lang) .. '&dt=t&q=' .. uri_encode(job.word)
    job.handle = mp.command_native_async({
        name='subprocess', playback_only=false, capture_stdout=true, capture_stderr=true,
        args={options.curl_bin, '--silent', '--show-error', '--fail', '--location',
            '--connect-timeout', '5', '--max-time', '12', url},
    }, function(success, result)
        -- An aborted job may report after its replacement has already started.
        if job.state ~= 'active' or jobs[job.key] ~= job then return end
        job.state, job.handle = 'done', nil
        jobs[job.key] = nil
        active_jobs = math.max(0,active_jobs-1)
        local pieces = {}
        if success and result and result.status == 0 then
            local data = utils.parse_json(result.stdout or '')
            if type(data)=='table' and type(data[1])=='table' then
                for _, piece in ipairs(data[1]) do
                    if type(piece)=='table' and type(piece[1])=='string' then pieces[#pieces+1]=piece[1] end
                end
            end
        end
        local translated = table.concat(pieces)
        if translated ~= '' then
            if not cache[job.key] then cache_entries = cache_entries+1 end
            cache[job.key] = translated
        else failed_jobs[job.key] = true end
        -- Prefetch remains useful after the pointer moves; only display a result
        -- if this same word is still under the pointer in the current caption.
        if enabled and not file_ended and hovered and caption_keys[job.key] and
            translation_key(hovered.lookup) == job.key then
            if translated ~= '' then status='translated'; draw_tooltip(translated)
            else status='translation unavailable' end
        end
        pump_jobs()
        publish()
    end)
end

pump_jobs = function()
    if not enabled or file_ended then return end
    local limit = math.max(1,math.min(8,math.floor(tonumber(options.prefetch_concurrency) or 2)))
    while active_jobs < limit and #job_queue > 0 do
        local job = table.remove(job_queue,1)
        if job.state == 'queued' and jobs[job.key] == job and caption_keys[job.key] then
            start_job(job)
        end
    end
end

local function sync_caption_jobs()
    if not enabled or file_ended then cancel_all_jobs(); return end
    local keys, words = {}, {}
    for _, row in ipairs(lines) do
        for _, word in ipairs(row.words) do
            if word.lookup ~= '' then
                local key = translation_key(word.lookup)
                if not keys[key] then keys[key]=true; words[#words+1]=word.lookup end
            end
        end
    end
    caption_keys = keys
    local obsolete = {}
    for key, job in pairs(jobs) do
        if not keys[key] then obsolete[#obsolete+1]=job end
    end
    for _, job in ipairs(obsolete) do cancel_job(job) end
    local retained = {}
    for _, job in ipairs(job_queue) do
        if job.state == 'queued' and keys[job.key] then retained[#retained+1]=job end
    end
    job_queue = retained
    for _, word in ipairs(words) do
        if not failed_jobs[translation_key(word)] then queue_job(word,false) end
    end
end

local function mouse_changed(_, mouse)
    mouse = mouse or mp.get_property_native('mouse-pos', {})
    update_panel(mouse)
    if not enabled then
        if panel_compact then publish() end
        return
    end
    if file_ended then leave_caption(); return end
    if not mouse.hover or not finite(mouse.x) or not finite(mouse.y) then leave_caption(); return end
    local word, on_caption = nil, false
    for _, row in ipairs(lines) do
        if contains(row.rect,mouse.x,mouse.y) then
            on_caption=true
            for _, candidate in ipairs(row.words) do
                if candidate.lookup ~= '' and contains(candidate.rect,mouse.x,mouse.y) then word=candidate; break end
            end
            if word then break end
        end
    end
    osc_suppressed = on_caption and panel_mode == 'never'
    if not word then
        hovered=nil; clear_tooltip(); clear_highlight(); status='ready'; publish(); return
    end
    if hovered and hovered.id==word.id then return end
    clear_tooltip(); hovered=word; status='waiting'
    draw_highlight()
    local key = translation_key(word.lookup)
    if cache[key] then
        cache_hits = cache_hits+1
        status='translated'; draw_tooltip(cache[key])
    else
        -- Promote an existing queued prefetch rather than make a duplicate.
        queue_job(word.lookup,true)
        pump_jobs()
        if jobs[key] and jobs[key].state == 'active' then status='translating' end
    end
    publish()
end

local function refresh()
    if not enabled and not options.compact_panel_always then return end
    hovered=nil; clear_tooltip(); clear_highlight()
    local next_caption = file_ended and '' or mp.get_property('sub-text','')
    if next_caption ~= caption then failed_jobs = {} end
    caption=next_caption
    rebuild_geometry()
    if enabled then sync_caption_jobs() end
    status=enabled and 'ready' or 'disabled'
    mouse_changed()
    if enabled then pump_jobs() end
    publish()
end

local function toggle()
    enabled=not enabled
    if enabled then activate_panel(); refresh()
    else
        cancel_all_jobs(); leave_caption()
        if not options.compact_panel_always then deactivate_panel() end
    end
    mp.osd_message('Hover translation: ' .. (enabled and 'on' or 'off'),1)
    publish()
end

mp.register_script_message('native-hover-toggle',toggle)
mp.register_script_message('native-hover-diagnostics',publish)
mp.observe_property('mouse-pos','native',mouse_changed)
local function osc_visibility_changed()
    if not panel_compact or (not enabled and not options.compact_panel_always) then return end
    panel_last_sent=nil
    update_panel()
    publish()
end
mp.observe_property('user-data/osc-visibility','string',osc_visibility_changed)
mp.observe_property('user-data/osc/visibility','string',osc_visibility_changed)
for _, property in ipairs({
    'sub-text','osd-dimensions','sid','sub-font','sub-font-size','sub-scale','sub-pos',
    'sub-margin-x','sub-margin-y','sub-align-x','sub-align-y','sub-justify',
    'sub-scale-by-window','sub-scale-with-window','sub-use-margins','sub-bold',
    'sub-italic','sub-spacing','sub-visibility',
}) do mp.observe_property(property,'native',refresh) end
mp.register_event('start-file',function() file_ended=false end)
mp.register_event('end-file',function()
    file_ended=true
    cancel_all_jobs()
    caption, lines, geometry = '', {}, {}
    leave_caption()
end)
mp.register_event('shutdown',function()
    enabled=false
    cancel_all_jobs()
    if panel_restore_timer then panel_restore_timer:kill(); panel_restore_timer=nil end
    deactivate_panel(true)
    tooltip:remove(); highlight:remove(); measure:remove()
end)
if enabled or options.compact_panel_always then activate_panel(); refresh() end
publish()
