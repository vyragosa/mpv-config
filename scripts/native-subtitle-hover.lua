-- Keep mpv's native subtitles intact; draw only hover highlighting and a tooltip.
local mp = require 'mp'
local utils = require 'mp.utils'
local options = {
    enabled = false,
    source_lang = 'auto',
    target_lang = 'ru',
    curl_bin = 'curl.exe',
    debounce = 0.18,
    tooltip_font_size = 26,
    tooltip_max_width = 560,
    highlight_enabled = true,
    highlight_color = '#40FFD54F', -- AARRGGBB; a light translucent yellow tint
}
require 'mp.options'.read_options(options, 'native-subtitle-hover')

local enabled = false
local lines, geometry, measurements = {}, {}, {}
local caption, translation = '', ''
local hovered, pending, request
local cache, cache_entries, request_count = {}, 0, 0
local status = 'disabled'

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
    mp.set_property_native('user-data/native-hover', {
        enabled = enabled, status = status, request_count = request_count,
        geometry = geometry, word = hovered and hovered.text or '',
        translation = translation, highlight_rect = highlight_rect or {},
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

local function leave_caption()
    if pending then pending:kill(); pending = nil end
    if request then mp.abort_async_command(request); request = nil end
    hovered = nil
    clear_tooltip()
    clear_highlight()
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

-- Only the word the pointer settles on is sent to the translation service.
local function translate(word)
    pending = nil
    status = 'translating'
    request_count = request_count + 1
    local url = 'https://translate.googleapis.com/translate_a/single?client=gtx&sl=' ..
        uri_encode(options.source_lang) .. '&tl=' .. uri_encode(options.target_lang) .. '&dt=t&dt=bd&q=' .. uri_encode(word.lookup)
    local handle
    handle = mp.command_native_async({
        name='subprocess', playback_only=true, capture_stdout=true, capture_stderr=true,
        args={options.curl_bin, '--disable', '--silent', '--fail', '--connect-timeout', '4', '--max-time', '8', url},
    }, function(success, result)
        if handle ~= request or hovered ~= word then return end
        request = nil
        local pieces = {}
        if success and result and result.status == 0 then
            local data = utils.parse_json(result.stdout or '')
            if type(data)=='table' and type(data[1])=='table' then
                for _, piece in ipairs(data[1]) do
                    if type(piece)=='table' and type(piece[1])=='string' then pieces[#pieces+1]=piece[1] end
                end
                -- Include common alternatives for ambiguous words, without sending the sentence.
                local primary = table.concat(pieces)
                local seen = {[primary] = true}
                if primary ~= '' and type(data[2]) == 'table' then
                    for _, group in ipairs(data[2]) do
                        local alternative = type(group) == 'table' and type(group[2]) == 'table' and group[2][1]
                        if type(alternative) == 'string' and not seen[alternative] then
                            seen[alternative] = true
                            pieces[#pieces+1] = ' · ' .. alternative
                            if #pieces >= 3 then break end
                        end
                    end
                end
            end
        end
        local text = table.concat(pieces)
        if text ~= '' then
            if cache_entries >= 512 then cache, cache_entries = {}, 0 end
            cache[word.lookup] = text
            cache_entries = cache_entries + 1
            status = 'translated'
            draw_tooltip(text)
        else
            status = 'unavailable'
            draw_tooltip('Перевод недоступен')
        end
        publish()
    end)
    request = handle
    publish()
end

local function word_at(mouse)
    if not mouse or not mouse.hover or not finite(mouse.x) or not finite(mouse.y) then return end
    for _, row in ipairs(lines) do
        if contains(row.rect, mouse.x, mouse.y) then
            for _, word in ipairs(row.words) do
                if word.lookup ~= '' and contains(word.rect, mouse.x, mouse.y) then return word end
            end
        end
    end
end

local function mouse_changed(_, mouse)
    if not enabled then return end
    local word = word_at(mouse)
    if word and mp.get_property_native('user-data/uosc/menu/type') then word = nil end
    if hovered == word then return end
    leave_caption()
    if not word then return end
    hovered = word
    draw_highlight()
    if cache[word.lookup] then
        status = 'translated'
        draw_tooltip(cache[word.lookup])
    else
        status = 'waiting'
        pending = mp.add_timeout(options.debounce, function() translate(word) end)
    end
    publish()
end

local refresh_pending = false
local function refresh()
    refresh_pending = false
    if not enabled then return end
    leave_caption()
    caption = mp.get_property_bool('sub-visibility') and mp.get_property('sub-text', '') or ''
    rebuild_geometry()
    mouse_changed(nil, mp.get_property_native('mouse-pos'))
    publish()
end

local function schedule_refresh()
    if not refresh_pending then
        refresh_pending = true
        mp.add_timeout(0, refresh)
    end
end

local function set_enabled(value)
    enabled = value
    if enabled then
        mp.observe_property('mouse-pos', 'native', mouse_changed)
        for _, property in ipairs({
            'sub-text','osd-dimensions','sid','sub-font','sub-font-size','sub-scale','sub-pos',
            'sub-margin-x','sub-margin-y','sub-margin-y-offset','sub-align-x','sub-align-y','sub-justify',
            'sub-scale-by-window','sub-scale-with-window','sub-use-margins','sub-bold',
            'sub-italic','sub-spacing','sub-visibility','user-data/uosc/menu/type',
        }) do mp.observe_property(property, 'native', schedule_refresh) end
    else
        mp.unobserve_property(mouse_changed)
        mp.unobserve_property(schedule_refresh)
        caption, lines, geometry, measurements = '', {}, {}, {}
        leave_caption()
        measure:remove()
    end
end

mp.register_script_message('native-hover-toggle', function()
    set_enabled(not enabled)
    mp.osd_message(enabled and 'Перевод по наведению включён' or 'Перевод по наведению выключен', 1)
end)
mp.register_event('end-file', function()
    if enabled then
        caption, lines, geometry, measurements = '', {}, {}, {}
        leave_caption()
    end
end)
if options.enabled then set_enabled(true) end
publish()
