-- Keep mpv's native subtitles intact; draw only hover highlighting and a tooltip.
local mp = require 'mp'
local utils = require 'mp.utils'
local options = {
    enabled = false,
    pause_on_hover = false,
    prefetch = true,
    prefetch_concurrency = 3,
    source_lang = 'auto',
    target_lang = 'ru',
    curl_bin = 'curl.exe',
    debounce = 0.18,
    tooltip_font_size = 26,
    tooltip_max_width = 560,
    highlight_enabled = true,
    highlight_color = '#5082D8CC', -- AARRGGBB
    show_shortcuts = false,
}
require 'mp.options'.read_options(options, 'native-subtitle-hover')

local enabled = false
local lines, geometry, measurements = {}, {}, {}
local caption, translation = '', ''
local cue_start, cue_track
local hovered, pending, request
local menu_open, pinned = false, false
local cache, cache_keys, next_slot = {}, {}, 1
local request_count = 0
local status = 'disabled'
local queue, fetching, running = {}, {}, 0
local retry_after = 0
local concurrency = math.max(1, math.min(3, math.floor(options.prefetch_concurrency)))

if options.curl_bin == 'curl.exe' and os.getenv('SystemRoot') then
    options.curl_bin = utils.join_path(os.getenv('SystemRoot'), 'System32/curl.exe')
end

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
    local note
    if status == 'translated' and hovered and translation ~= '' then
        note = utils.format_json({start=cue_start, track=cue_track,
            text=hovered.line and translation or hovered.lookup .. ' — ' .. translation})
    end
    mp.set_property_native('user-data/native-hover', {
        enabled = enabled, pause_on_hover = options.pause_on_hover,
        status = status, request_count = request_count, note = note,
        prefetch_pending = #queue + running,
        mode = hovered and (hovered.line and 'line' or 'word') or '',
        source = hovered and hovered.lookup or '',
        cue_start = hovered and cue_start, cue_track = hovered and cue_track,
        first = hovered and hovered.first,
        geometry = geometry, word = hovered and hovered.text or '',
        translation = status == 'translated' and translation or '', highlight_rect = highlight_rect or {},
    })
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

local function rounded_box(x0, y0, x1, y1, radius, color, alpha)
    local draw = require('mp.assdraw').ass_new()
    draw:append(string.format('{\\an7\\pos(0,0)\\bord0\\shad0\\1c&H%s&\\1a&H%02X&}', color, alpha))
    draw:draw_start()
    draw:round_rect_cw(x0, y0, x1, y1, math.min(radius, (x1-x0)/2, (y1-y0)/2))
    draw:draw_stop()
    return draw.text
end

local function draw_highlight()
    clear_highlight()
    if menu_open or not options.highlight_enabled or not hovered or hovered.line then return end
    local value = options.highlight_color:gsub('^#', '')
    if #value == 6 then value = '40' .. value end
    if #value ~= 8 or not value:match('^%x+$') then value = '5082D8CC' end
    local alpha = 255 - tonumber(value:sub(1,2),16)
    -- Custom overlays are above native subtitles, so keep the fill translucent.
    alpha = math.max(176, alpha)
    local color = value:sub(7,8) .. value:sub(5,6) .. value:sub(3,4)
    local rect = hovered.rect
    local x0, y0 = math.max(0,rect.x0), math.max(0,rect.y0)
    local x1, y1 = math.min(geometry.width,rect.x1), math.min(geometry.height,rect.y1)
    if x1 <= x0 or y1 <= y0 then return end
    highlight.res_x, highlight.res_y = geometry.width, geometry.height
    highlight.data = rounded_box(x0, y0, x1, y1, geometry.font_size * 0.16, color, alpha)
    highlight:update()
    highlight_rect = {x0=x0,y0=y0,x1=x1,y1=y1}
end

local dismiss_bound = false
local function release_escape()
    if dismiss_bound then
        mp.remove_key_binding('dismiss')
        dismiss_bound = false
    end
end

local function leave_caption()
    release_escape()
    if pending then pending:kill(); pending = nil end
    if request then mp.abort_async_command(request); request = nil end
    hovered, pinned = nil, false
    clear_tooltip()
    clear_highlight()
    status = enabled and 'ready' or 'disabled'
    publish()
end

local function enable_escape()
    if not menu_open and not dismiss_bound then
        mp.add_forced_key_binding('ESC', 'dismiss', leave_caption)
        dismiss_bound = true
    end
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

local separators = {'—', '–', '…', '«', '»', '“', '”', '‘', '。', '，', '、', '？', '！', ' ', ' '}
local function word_spans(text)
    -- Preserve byte offsets into the original line for libass. Apostrophes
    -- and hyphens inside a word belong to the word.
    local scan = text:gsub('[,!?;:"/|(){}%[%]]', ' ')
    for _, mark in ipairs(separators) do
        scan = scan:gsub(mark, string.rep(' ', #mark))
    end
    return scan:gmatch('()(%S+)')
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
    local margin_y = (number('sub-margin-y', 34) + number('sub-margin-y-offset', 0))*scale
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
    local offset, count = 0, 0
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
        -- libass ink bounds include padding. Adjacent lines share a boundary,
        -- so hit testing and highlighting must use the line advance instead.
        local y0, y1 = block_bottom-(#raw_lines-index+1)*line_height, block_bottom-(#raw_lines-index)*line_height
        local row = {rect={x0=x-3, x1=x+line_width+3, y0=y0, y1=y1}, words={}}
        for start_byte, token in word_spans(text) do
            local word = token:gsub('^%p+', ''):gsub('%p+$', ''):gsub('^’', ''):gsub('’$', '')
            if word ~= '' then
                local first, last = text:find(word, start_byte, true)
                local from = advance(text:sub(1, first-1), tags)
                local to = advance(text:sub(1, last), tags)
                local rect = {x0=x+from-3, x1=x+to+3, y0=y0, y1=y1}
                count = count + 1
                row.words[#row.words+1] = {text=word, lookup=word, rect=rect, index=count, first=offset+first}
            end
        end
        lines[#lines+1] = row
        offset = offset + #text + 1
    end
    geometry.line_height = line_height
    geometry.line_rects = {}
    geometry.words = {}
    geometry.caption_rect = {x0=width, x1=0, y0=lines[1].rect.y0, y1=lines[#lines].rect.y1}
    for _, row in ipairs(lines) do
        geometry.caption_rect.x0 = math.min(geometry.caption_rect.x0, row.rect.x0)
        geometry.caption_rect.x1 = math.max(geometry.caption_rect.x1, row.rect.x1)
        geometry.line_rects[#geometry.line_rects+1] = row.rect
        for _, word in ipairs(row.words) do
            geometry.words[#geometry.words+1] = word
        end
    end
end

local function draw_tooltip(text)
    if not hovered or text == '' then clear_tooltip(); return end
    translation = text
    if menu_open then return end
    local width, height = geometry.width, geometry.height
    local size = math.max(height < 240 and 17 or 19, options.tooltip_font_size * height / 720)
    local pad, gap = size * 0.64, math.min(size * 0.42, height * 0.021)
    local margins = mp.get_property_native('user-data/osc/margins', {})
    local top, bottom = height * (margins.t or 0), height * (1 - (margins.b or 0))
    -- uosc gives the right-hand volume bar's left edge as a fraction of the window.
    local left, right = width * (margins.l or 0), width * ((margins.r or 0) > 0 and margins.r or 1)
    local block = geometry.caption_rect
    -- A compact player can put its controls above the subtitle.
    local ceiling = math.min(block.y0, bottom)
    local above, below = ceiling - top - 2*gap, bottom - block.y1 - 2*gap
    local room = math.max(above, below)
    local limit = math.min(math.max(360, options.tooltip_max_width * height / 720), right-left-2*(pad+gap))
    if room < size or limit < 1 then
        tooltip:remove()
        geometry.tooltip_rect = nil
        return
    end
    local font = mp.get_property('osd-font', 'Segoe UI'):gsub('[{}\\\r\n]', '')
    local rows, content_width, content_height = {}, 0, 0
    local function add(text_value, scale, color, bold, hint)
        local fs = size * scale
        local style = string.format('\\fn%s\\fs%.2f\\b%d\\i0\\fsp0\\bord0\\shad0\\q2', font, fs, bold and 1 or 0)
        local tag = '{\\an7\\pos(0,0)' .. style .. '}'
        local function push(line, line_width)
            if hint and line_width > limit then return end
            local value = escape(line)
            if hint then value = value:gsub('(F[569])', '{\\1c&HCCD882&}%1{\\1c&H' .. color .. '&}') end
            local h = fs * 1.12
            content_height = content_height + (hint and size * 0.23 or 0)
            rows[#rows+1] = {style=style, color=color, value=value, y=content_height + h/2, width=line_width}
            content_width = math.max(content_width, math.min(line_width, limit))
            content_height = content_height + h
        end
        local full = advance(text_value, tag)
        if hint or full <= limit then return push(text_value, full) end
        -- Balance a long translation across lines instead of stranding its last word.
        local target = math.min(limit, 1.25 * full / math.ceil(full / limit))
        local line, line_width = '', 0
        for word in text_value:gmatch('%S+') do
            local candidate = line == '' and word or line .. ' ' .. word
            local w = advance(candidate, tag)
            if line ~= '' and w > target then
                push(line, line_width)
                line, line_width = word, advance(word, tag)
            else
                line, line_width = candidate, w
            end
        end
        if line ~= '' then push(line, line_width) end
    end

    local primary, alternatives = text:match('^(.-) · (.+)$')
    local success = status == 'translated'
    if hovered.line or not success then primary, alternatives = nil, nil end
    add(primary or text, 1, 'F8F6F4', success and not hovered.line)
    if alternatives then add(alternatives, 0.88, 'DFD7CE') end
    if success and options.show_shortcuts and content_height + 2*gap + size*1.16 <= room then
        local action = hovered.line and 'F5  Скрыть' or 'F5  Реплика'
        local anki = mp.get_property_native('user-data/mpvacious/port') and '     F9  Anki' or ''
        add(action .. '     F6  Закладка' .. anki, 0.82, 'D7CFC5', false, true)
    end

    local scale = math.min(1, room / (content_height + 2*gap))
    local box_width, box_height = (content_width + 2*pad)*scale, (content_height + 2*gap)*scale
    local x = (hovered.rect.x0 + hovered.rect.x1 - box_width)/2
    x = math.max(left + gap, math.min(x, right - box_width - gap))
    local y = (above >= box_height or above >= below) and ceiling-gap-box_height or block.y1+gap
    local events = {rounded_box(x, y, x+box_width, y+box_height, size*0.44, '211B17', 10)}
    for _, row in ipairs(rows) do
        events[#events+1] = string.format(
            '{\\an5\\pos(%.2f,%.2f)%s\\fscx%.2f\\fscy%.2f\\1c&H%s&}%s',
            x+box_width/2, y+(gap+row.y)*scale, row.style,
            100*scale*math.min(1, limit/math.max(1, row.width)), 100*scale, row.color, row.value)
    end
    tooltip.res_x, tooltip.res_y = width, height
    tooltip.data = table.concat(events, '\n')
    tooltip:update()
    geometry.tooltip_rect = {x0=x, y0=y, x1=x+box_width, y1=y+box_height}
end

local function uri_encode(text)
    return (text:gsub('[^A-Za-z0-9%-%._~]', function(byte) return string.format('%%%02X', byte:byte()) end))
end

local function cache_key(target)
    return (target.line and 'line:' or 'word:') .. target.lookup
end

-- Keep dictionary results independent of the current occurrence. Use only
-- local context to order already returned meanings of an ambiguous word.
local english_hint = {a='noun', an='noun', the='noun', i='verb', we='verb', they='verb', you='verb'}

local function meaning(entry, target)
    local preferred
    if target.first and entry.noun and entry.verb then
        local text = caption:gsub('%s+', ' '):gsub('^ ', '')
        local previous = text:sub(1, target.first - 1):match('(%a+) $')
        if previous then preferred = entry[english_hint[previous:lower()]] end
    end
    local values, seen = {}, {}
    local function add(value)
        if value and value ~= '' and not seen[value] and #values < 3 then
            values[#values+1], seen[value] = value, true
        end
    end
    add(preferred)
    add(entry.primary)
    for _, value in ipairs(entry.alternatives) do add(value) end
    return table.concat(values, ' · ')
end

local function parse_translation(json, target)
    local data = utils.parse_json(json)
    if type(data) ~= 'table' or type(data[1]) ~= 'table' then return end
    local pieces = {}
    for _, piece in ipairs(data[1]) do
        if type(piece) == 'table' and type(piece[1]) == 'string' then pieces[#pieces+1] = piece[1] end
    end
    local entry = {primary=table.concat(pieces), alternatives={}}
    -- English articles can have an empty, successful Russian translation.
    -- Explain their role instead of reporting a network failure.
    if entry.primary == '' and not target.line and data[3] == 'en' and options.target_lang == 'ru' then
        local word = target.lookup:lower()
        if word == 'the' then entry.primary = 'определённый артикль' end
        if word == 'a' or word == 'an' then entry.primary = 'неопределённый артикль' end
    end
    if not target.line and type(data[2]) == 'table' then
        for _, group in ipairs(data[2]) do
            local value = type(group) == 'table' and type(group[2]) == 'table' and group[2][1]
            if type(value) == 'string' then
                entry.alternatives[#entry.alternatives+1] = value
                if data[3] == 'en' and (group[1] == 'noun' or group[1] == 'verb') then
                    entry[group[1]] = value
                end
            end
        end
    end
    if entry.primary == '' and #entry.alternatives == 0 then return end
    return entry
end

local function fetch(target, done)
    request_count = request_count + 1
    local url = 'https://translate.googleapis.com/translate_a/single?client=gtx&sl=' ..
        uri_encode(options.source_lang) .. '&tl=' .. uri_encode(options.target_lang) ..
        '&dt=t' .. (target.line and '' or '&dt=bd') .. '&q=' .. uri_encode(target.lookup)
    local handle
    handle = mp.command_native_async({
        name='subprocess', playback_only=true, capture_stdout=true, capture_stderr=true,
        args={options.curl_bin, '--disable', '--silent', '--fail', '--connect-timeout', '4', '--max-time', '8', url},
    }, function(success, result)
        local entry = success and result and result.status == 0 and parse_translation(result.stdout or '', target)
        done(handle, entry)
    end)
    return handle
end

local function remember(target, entry)
    local key = cache_key(target)
    if cache[key] then return end
    -- Evict one old result at a time so a long video keeps its recently seen words.
    local oldest = cache_keys[next_slot]
    if oldest then cache[oldest] = nil end
    cache[key], cache_keys[next_slot] = entry, key
    next_slot = next_slot % 512 + 1
end

local function show_result(entry)
    if pending then pending:kill(); pending = nil end
    if entry then
        status = 'translated'
        draw_tooltip(meaning(entry, hovered))
    else
        status = 'unavailable'
        local message = 'Перевод недоступен'
        if options.show_shortcuts then
            message = message .. (hovered.line and '. F5 для повтора' or '. Выберите слово ещё раз')
        end
        draw_tooltip(message)
    end
end

local function pump()
    while running < concurrency and #queue > 0 do
        local target = table.remove(queue, 1)
        local key = cache_key(target)
        running = running + 1
        fetching[key] = fetch(target, function(handle, entry)
            if fetching[key] ~= handle then return end
            fetching[key] = nil
            running = running - 1
            if entry then
                remember(target, entry)
            else
                queue = {}
                retry_after = mp.get_time() + 30
            end
            if hovered and cache_key(hovered) == key then show_result(entry) end
            pump()
        end)
    end
    publish()
end

local function cancel_prefetch()
    for _, handle in pairs(fetching) do mp.abort_async_command(handle) end
    queue, fetching, running = {}, {}, 0
end

local function prefetch_words()
    if not options.prefetch or mp.get_time() < retry_after then return end
    local seen, short = {}, {}
    for _, target in ipairs(geometry.words or {}) do
        local key = cache_key(target)
        if not seen[key] and not cache[key] and target.lookup:find('[%a\128-\255]') then
            seen[key] = true
            -- Give longer words a head start over short articles and prepositions.
            local group = #target.lookup <= 3 and short or queue
            group[#group + 1] = target
        end
    end
    for _, word in ipairs(short) do queue[#queue + 1] = word end
    pump()
end

local function translate(target)
    pending = nil
    status = 'translating'
    local key = cache_key(target)
    if not fetching[key] then
        -- A word selected ahead of the queue takes priority. Never fetch it twice.
        for i, word in ipairs(queue) do
            if cache_key(word) == key then table.remove(queue, i); break end
        end
        request = fetch(target, function(id, entry)
            if id ~= request or hovered ~= target then return end
            request = nil
            if entry then remember(target, entry) end
            show_result(entry)
            publish()
        end)
    end
    pending = mp.add_timeout(0.35, function()
        pending = nil
        if hovered ~= target or status ~= 'translating' then return end
        draw_tooltip('⋯')
        publish()
    end)
    publish()
end

local function hit_test(mouse)
    if not mouse or not mouse.hover or not finite(mouse.x) or not finite(mouse.y) then return end
    for _, row in ipairs(lines) do
        if contains(row.rect, mouse.x, mouse.y) then
            for _, word in ipairs(row.words) do
                if word.lookup ~= '' and contains(word.rect, mouse.x, mouse.y) then return word, row end
            end
            return nil, row
        end
    end
end

local help_until = 0
local function select_target(target, keyboard)
    leave_caption()
    if not target then return end
    if mp.get_time() < help_until then
        mp.osd_message('', 0)
        help_until = 0
    end
    hovered, pinned = target, keyboard
    enable_escape()
    draw_highlight()
    local saved = cache[cache_key(target)]
    if saved then
        status = 'translated'
        draw_tooltip(meaning(saved, target))
    elseif target.line or options.prefetch then
        return translate(target)
    else
        status = 'waiting'
        pending = mp.add_timeout(options.debounce, function() translate(target) end)
    end
    publish()
end

-- A manual resume wins until the pointer leaves and re-enters the subtitle.
local inside_caption, paused_by_hover = false, false
local function pause_changed(_, paused)
    if not paused then paused_by_hover = false end
end

local function update_pause(inside)
    if inside == inside_caption then return end
    inside_caption = inside
    if inside then
        if mp.get_property_bool('pause') == false then
            paused_by_hover = mp.set_property_bool('pause', true)
        end
    elseif paused_by_hover then
        paused_by_hover = false
        mp.set_property_bool('pause', false)
    end
end

local function mouse_changed(_, mouse)
    if not enabled or menu_open or mp.get_property_native('user-data/uosc/menu/type') then return end
    local word, row = hit_test(mouse)
    update_pause(options.pause_on_hover and row ~= nil)
    if (hovered and hovered.line) or (pinned and not word) then return end
    pinned = false
    if hovered == word or (hovered and word and hovered.rect == word.rect) then return end
    select_target(word)
end

local refresh_pending = false
local function refresh()
    refresh_pending = false
    if not enabled then return end
    local text = mp.get_property_bool('sub-visibility') and mp.get_property('sub-text', '') or ''
    local start, track = mp.get_property_number('sub-start'), mp.get_property('sid')
    local same_cue = text == caption and start == cue_start and track == cue_track
    if not same_cue then cancel_prefetch() end
    caption, cue_start, cue_track = text, start, track
    menu_open = not not mp.get_property_native('user-data/uosc/menu/type')
    rebuild_geometry()
    -- Layout changes can end an existing hover, but a new cue under a
    -- parked pointer must never select a word or pause playback.
    local word, row
    if same_cue and not menu_open and (inside_caption or hovered) then
        word, row = hit_test(mp.get_property_native('mouse-pos'))
    end
    if not row then update_pause(false) end
    if same_cue and hovered then
        -- A menu hides the overlay but keeps the selection for its bookmark
        -- and Anki commands. Never follow the pointer through menu rows.
        if menu_open then
            pinned = true
            release_escape()
            tooltip:remove()
            geometry.tooltip_rect = nil
            clear_highlight()
            return publish()
        end
        if pinned then word = (geometry.words or {})[hovered.index] end
        local rect = hovered.line and geometry.caption_rect or (word and word.index == hovered.index and word.rect)
        if rect then
            hovered.rect = rect
            enable_escape()
            draw_highlight()
            if translation ~= '' then draw_tooltip(translation) end
            publish()
            return
        end
    end
    leave_caption()
    if not same_cue then prefetch_words() end
end

local function schedule_refresh()
    if not refresh_pending then
        refresh_pending = true
        mp.add_timeout(0, refresh)
    end
end

local function reset_caption()
    cancel_prefetch()
    update_pause(false)
    caption, lines, geometry, measurements = '', {}, {}, {}
    leave_caption()
end

local function set_enabled(value)
    enabled = value
    menu_open = false
    if enabled then
        mp.observe_property('pause', 'bool', pause_changed)
        mp.observe_property('mouse-pos', 'native', mouse_changed)
        for _, property in ipairs({
            'sub-text','sub-start','osd-dimensions','sid','sub-font','sub-font-size','sub-scale','sub-pos',
            'sub-margin-x','sub-margin-y','sub-margin-y-offset','sub-align-x','sub-align-y','sub-justify',
            'sub-scale-by-window','sub-scale-with-window','sub-use-margins','sub-bold',
            'sub-italic','sub-spacing','sub-visibility','user-data/uosc/menu/type','user-data/osc/margins',
        }) do mp.observe_property(property, 'native', schedule_refresh) end
    else
        mp.unobserve_property(pause_changed)
        mp.unobserve_property(mouse_changed)
        mp.unobserve_property(schedule_refresh)
        reset_caption()
        measure:remove()
    end
end

mp.register_script_message('native-hover-toggle-pause', function()
    options.pause_on_hover = not options.pause_on_hover
    if options.pause_on_hover and enabled and not menu_open then
        local _, row = hit_test(mp.get_property_native('mouse-pos'))
        update_pause(row ~= nil)
    else
        update_pause(false)
    end
    publish()
    local message = options.pause_on_hover and 'Автопауза включена' or 'Автопауза выключена'
    if options.pause_on_hover and not enabled then message = message .. '   ·   Ctrl+I для перевода' end
    mp.osd_message(message, 1.5)
end)

mp.register_script_message('native-hover-toggle', function()
    set_enabled(not enabled)
    help_until = enabled and mp.get_time() + 1.8 or 0
    local compact = select(1, mp.get_osd_size()) < 360
    local hint = compact and 'Навести на слово · F5 реплика · F8 помощь' or 'Наведите на слово   ·   F5 реплика   ·   F8 помощь'
    mp.osd_message(enabled and hint or 'Перевод выключен', 1.8)
end)
mp.register_script_message('native-hover-word', function(direction)
    if not enabled then return mp.osd_message('Сначала включите перевод   ·   Ctrl+I', 2) end
    refresh()
    local words = geometry.words or {}
    if #words == 0 then return mp.osd_message('Нет видимой текстовой реплики', 2) end
    local step = direction == 'previous' and -1 or 1
    local index = hovered and hovered.index or (step == 1 and 0 or 1)
    select_target(words[(index + step - 1) % #words + 1], true)
end)

mp.register_script_message('native-hover-line', function()
    if not enabled then return mp.osd_message('Сначала включите перевод   ·   Ctrl+I', 2) end
    if hovered and hovered.line and status ~= 'unavailable' then return leave_caption() end
    refresh()
    local text = caption:gsub('%s+', ' '):gsub('^ ', ''):gsub(' $', '')
    if text == '' or not geometry.caption_rect then
        return mp.osd_message('Нет видимой текстовой реплики', 2)
    end
    select_target({line=true, lookup=text, rect=geometry.caption_rect})
end)
mp.register_event('seek', function() update_pause(false) end)
mp.register_event('end-file', function()
    if enabled then reset_caption() end
end)
if options.enabled then set_enabled(true) end
publish()
