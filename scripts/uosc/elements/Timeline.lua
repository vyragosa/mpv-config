-- Based on uosc 5.13.0 (https://github.com/tomasklaen/uosc), LGPL 2.1.
-- Modified by vyragosa on 2026-12-30 for bookmarks, previews and fixed subtitle positions.
local Element = require('elements/Element')

---@class Timeline : Element
local Timeline = class(Element)

function Timeline:new() return Class.new(self) --[[@as Timeline]] end
function Timeline:init()
	Element.init(self, 'timeline', {render_order = 5})
	---@type false|{pause: boolean, distance: number, last: {x: number, y: number}}
	self.pressed = false
	self.obstructed = false
	self.size = 0
	self.progress_size = 0
	self.min_progress_size = 0 -- used for `flash-progress`
	self.font_size = 0
	self.top_border = 0
	self.line_width = 0
	self.progress_line_width = 0
	self.is_hovered = false
	self.has_thumbnail = false
	self.heatmap = nil

	-- Invalidate on cue/style changes. Measure only when a preview needs it.
	local function invalidate()
		self.preview_bounds = nil
		if self.is_hovered or self.pressed then request_render() end
	end
	for _, name in ipairs({
		'sub-text', 'sub-visibility', 'sub-font', 'sub-font-size', 'sub-scale', 'sub-pos',
		'sub-margin-x', 'sub-margin-y', 'sub-margin-y-offset', 'sub-align-x', 'sub-align-y',
		'sub-bold', 'sub-italic', 'sub-spacing', 'sub-outline-size', 'sub-line-spacing',
		'sub-scale-by-window', 'sub-scale-with-window', 'sub-use-margins',
		'user-data/native-hover/geometry/caption_rect', 'user-data/native-hover/geometry/tooltip_rect',
	}) do self:observe_mp_property(name, invalidate) end
	self:register_disposer(function()
		self:clear_thumbnail()
		if self.measure then self.measure:remove() end
	end)

	self:decide_progress_size()
	self:update_dimensions()

	-- Load Youtube heatmap data if available
	self:register_mp_event('file-loaded', function()
		self.heatmap = load_youtube_heatmap()
	end)
	-- Release any dragging and clear heatmap when file gets unloaded
	self:register_mp_event('end-file', function()
		self.pressed = false
		self.heatmap = nil
	end)
end

function Timeline:get_visibility()
	return math.max(Elements:maybe('controls', 'get_visibility') or 0, Element.get_visibility(self))
end

function Timeline:decide_enabled()
	local previous = self.enabled
	self.enabled = not self.obstructed and state.duration ~= nil and state.duration > 0 and state.time ~= nil
	if self.enabled ~= previous then
		if not self.enabled then self:clear_thumbnail() end
		Elements:trigger('timeline_enabled', self.enabled)
	end
end

function Timeline:get_effective_size()
	if Elements:v('speed', 'dragging') then return self.size end
	local progress_size = math.max(self.min_progress_size, self.progress_size)
	return progress_size + math.ceil((self.size - self.progress_size) * self:get_visibility())
end

function Timeline:get_is_hovered() return self.enabled and self.is_hovered end

function Timeline:update_dimensions()
	self.preview_bounds = nil
	self.size = math.min(round(options.timeline_size * state.scale), state.footer and state.footer.timeline or math.huge)
	self.top_border = round(options.timeline_border * state.scale)
	self.line_width = round(options.timeline_line_width * state.scale)
	self.progress_line_width = round(options.progress_line_width * state.scale)
	self.font_size = math.floor(math.min((self.size + 60 * state.scale) * 0.2, self.size * 0.78) * options.font_scale)
	local window_border_size = Elements:v('window_border', 'size', 0)
	self.ax = window_border_size
	self.ay = display.height - window_border_size - self.size - self.top_border
	self.bx = display.width - window_border_size
	self.by = display.height - window_border_size
	self.width = self.bx - self.ax
	self.chapter_size = math.max((self.by - self.ay) / 10, 3)
	self.chapter_size_hover = self.chapter_size * 2

	-- Disable if not enough space
	local available_space = display.height - window_border_size * 2 - Elements:v('top_bar', 'size', 0)
	self.obstructed = available_space < self.size + 10
	self:decide_enabled()
end

function Timeline:decide_progress_size()
	local show = options.progress == 'always'
		or (options.progress == 'fullscreen' and state.fullormaxed)
		or (options.progress == 'windowed' and not state.fullormaxed)
	self.progress_size = show and options.progress_size or 0
end

function Timeline:toggle_progress()
	local current = self.progress_size
	self:tween_property('progress_size', current, current > 0 and 0 or options.progress_size)
	request_render()
end

function Timeline:flash_progress()
	if self.enabled and options.flash_duration > 0 then
		if not self._flash_progress_timer then
			self._flash_progress_timer = mp.add_timeout(options.flash_duration / 1000, function()
				self:tween_property('min_progress_size', options.progress_size, 0)
			end)
			self._flash_progress_timer:kill()
		end

		self:tween_stop()
		self.min_progress_size = options.progress_size
		request_render()
		self._flash_progress_timer.timeout = options.flash_duration / 1000
		self._flash_progress_timer:kill()
		self._flash_progress_timer:resume()
	end
end

function Timeline:get_time_at_x(x)
	local line_width = (options.timeline_style == 'line' and self.line_width - 1 or 0)
	local time_width = self.width - line_width - 1
	local fax = (time_width) * state.time / state.duration
	local fbx = fax + line_width
	-- time starts 0.5 pixels in
	x = x - self.ax - 0.5
	if x > fbx then
		x = x - line_width
	elseif x > fax then
		x = fax
	end
	local progress = clamp(0, x / time_width, 1)
	return state.duration * progress
end

---@param fast? boolean
function Timeline:set_from_cursor(fast)
	if state.time and state.duration then
		mp.commandv('seek', self:get_time_at_x(cursor.x), fast and 'absolute+keyframes' or 'absolute+exact')
	end
end

function Timeline:caption_bounds()
	if not mp.get_property_bool('sub-visibility') then return end
	local text = mp.get_property('sub-text', '')
	if text == '' then return end
	local rect = mp.get_property_native('user-data/native-hover/geometry/caption_rect')
	if rect then return rect end

	-- Without the translator, ask libass for the visible text's ink bounds.
	local dim = mp.get_property_native('osd-dimensions')
	local w, h = display.width, display.height
	local video_h = math.max(1, h - dim.mt - dim.mb)
	local margins = mp.get_property_bool('sub-use-margins', true)
	local unit = (state.sub_scale or 1) * h / 720
	if not mp.get_property_bool('sub-scale-with-window', true) then
		local video_w = math.max(1, w - dim.ml - dim.mr)
		unit = unit * (margins and math.min(h, w * video_h / video_w) or video_h) / h
	end
	if not mp.get_property_bool('sub-scale-by-window', true) then unit = unit * 720 / h end
	local mx = mp.get_property_number('sub-margin-x', 19) * unit
	local my = ((state.sub_margin or 0) + (state.sub_offset or 0)) * unit
	local left, right = margins and 0 or dim.ml, margins and w or w - dim.mr
	local top, bottom = margins and 0 or dim.mt, margins and h or h - dim.mb
	local ax, ay = mp.get_property('sub-align-x'), state.sub_alignment
	local x = ax == 'left' and left + mx or ax == 'right' and right - mx or (left + right) / 2
	local y = ay == 'top' and top + my or ay == 'center' and (top + bottom) / 2 or bottom - my
	y = y - (100 - mp.get_property_number('sub-pos', 100)) * video_h / 100
	local align = (ay == 'top' and 6 or ay == 'center' and 3 or 0) + (ax == 'left' and 1 or ax == 'right' and 3 or 2)
	if not self.measure then
		self.measure = mp.create_osd_overlay('ass-events')
		self.measure.hidden, self.measure.compute_bounds = true, true
	end
	local font = mp.get_property('sub-font', 'sans-serif'):gsub('[{}\\\r\n]', '')
	self.measure.res_x, self.measure.res_y = w, h
	self.measure.data = string.format(
		'{\\an%d\\pos(%.2f,%.2f)\\fn%s\\fs%.2f\\b%d\\i%d\\fsp%.2f\\bord%.2f\\shad0\\blur0\\q0}',
		align, x, y, font, mp.get_property_number('sub-font-size', 38) * unit,
		mp.get_property_bool('sub-bold') and 1 or 0, mp.get_property_bool('sub-italic') and 1 or 0,
		mp.get_property_number('sub-spacing', 0) * unit, mp.get_property_number('sub-outline-size', 2) * unit
	) .. ass_escape(text)
	local bounds = self.measure:update()
	local spacing = mp.get_property_number('sub-line-spacing', 0)
	if bounds and spacing > 0 then
		local _, breaks = text:gsub('\n', '')
		bounds.y0 = bounds.y0 - spacing * unit * breaks
	end
	return bounds
end

function Timeline:preview_bottom(center, width, height, bottom)
	if not self.preview_bounds then
		self.preview_bounds = {
			caption = self:caption_bounds(),
			translation = mp.get_property_native('user-data/native-hover/geometry/tooltip_rect'),
		}
	end
	local pad = round(7 * state.scale)
	center = clamp(width / 2, center, display.width - width / 2)
	local function avoid(rect)
		if rect and rect.x0 and center + width / 2 + pad > rect.x0 and center - width / 2 - pad < rect.x1
			and bottom > rect.y0 - pad and bottom - height < rect.y1 + pad then
			bottom = math.floor(rect.y0 - pad)
		end
	end
	avoid(self.preview_bounds.caption)
	avoid(self.preview_bounds.translation)
	return bottom
end

local function preview_title(seconds, bookmark, size, gap, max_height)
	if bookmark then
		local marks = require('lib/bookmarks')
		return marks.preview(marks.label(bookmark), size, gap, max_height)
	end
	if config.opacity.chapters <= 0 or #state.chapters == 0 then return end
	local _, chapter = itable_find(state.chapters, function(c) return seconds >= c.time end, #state.chapters, 1)
	if not chapter or chapter.is_end_only or chapter.is_clock then return end
	return chapter.title_wrapped, {
		size = size, offset = gap, margin = gap, responsive = false, bold = true,
		width_overwrite = chapter.title_wrapped_width * size, lines = chapter.title_lines,
	}
end

function Timeline:render_preview(ass, cursor_x, seconds, bookmark, bottom, gap)
	local size, margin = self.font_size, self.ax + gap
	local time = format_time(seconds, state.duration)
	local opts = {size = size, offset = 0, margin = gap, responsive = false, timestamp = options.time_precision > 0}
	opts.width_overwrite = timestamp_width(time, opts)
	local footer = size + 2 * round(size / 6)
	local time_width = opts.width_overwrite + 2 * round(size / 3)
	local title, label = preview_title(seconds, bookmark, size, gap, bottom - footer - margin - gap)
	local title_width = title and label.width_overwrite + 2 * round(label.size / 3) or 0
	local title_height = title and label.lines * label.size + 2 * round(label.size / 6) + gap or 0

	local border = math.ceil(math.max(2, state.radius / 2) * state.scale)
	local w, h = thumbnail.width, thumbnail.height
	local frame_width = w + 2 * border
	if not thumbnail.disabled and w >= time_width and h > 0 and frame_width + 2 * margin <= display.width
		and (not self.pressed or self.pressed.distance < 5) then
		local inline = title and label.lines == 1 and title_width + time_width + size <= w
		local extra = inline and 0 or title_height
		local x = round(clamp(margin + border, cursor_x - w / 2, display.width - w - margin - border))
		local center = x + w / 2
		local base = self:preview_bottom(center, math.max(frame_width, title_width), h + border + footer + extra, bottom)
		local y = base - footer - h
		if y - border - extra >= margin and title_width <= display.width - 2 * margin then
			-- The picture and its time move as one, including at the edges.
			ass:rect(x - border, y - border, x + w + border, base, {
				color = bg, border = 1, border_color = fg, radius = state.radius,
				opacity = {main = config.opacity.thumbnail, border = 0.08 * config.opacity.thumbnail},
			})
			local cy = base - footer / 2
			local draw = opts.timestamp and ass.timestamp or ass.txt
			draw(ass, inline and x + w - 2 * gap or center, cy, inline and 6 or 5, time, {size = size, color = fg})
			if inline then
				ass:txt(x + 2 * gap, cy, 4, title, {size = label.size, color = fg, bold = label.bold})
			elseif title then
				ass:tooltip({ax = x, bx = x + w, ay = y - border}, title, label)
			end
			local pts = state.rebase_start_time == false and state.start_time and seconds - state.start_time or seconds
			mp.commandv('script-message-to', 'thumbfast', 'thumb', pts, x, y)
			self.has_thumbnail = true
			return true
		end
	end

	-- In a short window keep the seek target readable. The complete title
	-- stays available in the chapter or bookmark menu.
	local base = self:preview_bottom(cursor_x, math.max(time_width, title_width), footer + title_height, bottom)
	if title and (base < footer + title_height + margin or title_width > display.width - 2 * margin) then
		title = nil
		base = self:preview_bottom(cursor_x, time_width, footer, bottom)
	end
	if base < footer + margin then base = bottom end
	local anchor = ass:tooltip({ax = cursor_x, bx = cursor_x, ay = base}, time, opts)
	if title then ass:tooltip(anchor, title, label) end
	return false
end

function Timeline:clear_thumbnail()
	if self.has_thumbnail then
		mp.commandv('script-message-to', 'thumbfast', 'clear')
		self.has_thumbnail = false
	end
end

function Timeline:handle_cursor_down()
	self.pressed = {pause = state.pause, distance = 0, last = {x = cursor.x, y = cursor.y}}
	mp.set_property_native('pause', true)
	self:set_from_cursor()
end
function Timeline:on_prop_duration() self:decide_enabled() end
function Timeline:on_prop_time() self:decide_enabled() end
function Timeline:on_prop_border() self:update_dimensions() end
function Timeline:on_prop_title_bar() self:update_dimensions() end
function Timeline:on_prop_fullormaxed()
	self:decide_progress_size()
	self:update_dimensions()
end
function Timeline:on_display() self:update_dimensions() end
function Timeline:on_options()
	self:decide_progress_size()
	self:update_dimensions()
end
function Timeline:handle_cursor_up()
	if self.pressed then
		mp.set_property_native('pause', self.pressed.pause)
		self.pressed = false
	end
end
function Timeline:on_global_mouse_leave()
	self.pressed = false
	self:clear_thumbnail()
end

function Timeline:on_global_mouse_move()
	if self.pressed then
		self.pressed.distance = self.pressed.distance + get_point_to_point_proximity(self.pressed.last, cursor)
		self.pressed.last.x, self.pressed.last.y = cursor.x, cursor.y
		if state.is_video and math.abs(cursor:get_velocity().x) / self.width * state.duration > 30 then
			self:set_from_cursor(true)
		else
			self:set_from_cursor()
		end
	end
end

function Timeline:cursor_command(command)
	if type(command) == 'string' and #command > 0 and state.time and state.duration then
		local expanded_command = command:gsub("{time}", self:get_time_at_x(cursor.x))
		mp.command(expanded_command)
	end
end

function Timeline:render()
	if self.size == 0 then
		self:clear_thumbnail()
		return
	end

	local size = self:get_effective_size()
	local visibility = self:get_visibility()
	self.is_hovered = false

	if size < 1 then
		self:clear_thumbnail()
		return
	end

	if self.proximity_raw <= 0 then
		self.is_hovered = true
	end
	if visibility > 0 then
		cursor:zone('primary_down', self, function()
			self:handle_cursor_down()
			cursor:once('primary_up', function() self:handle_cursor_up() end)
		end)
		if #options.timeline_mbtn_right > 0 then
			cursor:zone('secondary_down', self, function()
				self:cursor_command(options.timeline_mbtn_right)
			end)
		end
		if config.timeline_step ~= 0 then
			cursor:zone('wheel_down', self, function()
				mp.commandv('seek', -config.timeline_step, config.timeline_step_flag)
			end)
			cursor:zone('wheel_up', self, function()
				mp.commandv('seek', config.timeline_step, config.timeline_step_flag)
			end)
		end
	end

	local ass = assdraw.ass_new()
	local progress_size = math.max(self.min_progress_size, self.progress_size)

	-- Text opacity rapidly drops to 0 just before it starts overflowing, or before it reaches progress_size
	local hide_text_below = math.max(self.font_size * 0.8, progress_size * 2)
	local hide_text_ramp = hide_text_below / 2
	local text_opacity = clamp(0, size - hide_text_below, hide_text_ramp) / hide_text_ramp

	local tooltip_gap = round(2 * state.scale)
	local timestamp_gap = tooltip_gap

	local spacing = math.max(math.floor((self.size - self.font_size) / 2.5), 4)
	local progress = state.time / state.duration
	local is_line = options.timeline_style == 'line'

	-- Foreground & Background bar coordinates
	local bax, bay, bbx, bby = self.ax, self.by - size - self.top_border, self.bx, self.by
	local fax, fay, fbx, fby = 0, bay + self.top_border, 0, bby
	local fcy = fay + (size / 2)

	local line_width = 0

	if is_line then
		local minimized_fraction = 1 - math.min((size - progress_size) / ((self.size - progress_size) / 8), 1)
		local progress_delta = progress_size > 0 and self.progress_line_width - self.line_width or 0
		line_width = self.line_width + (progress_delta * minimized_fraction)
		fax = bax + (self.width - line_width) * progress
		fbx = fax + line_width
		line_width = line_width - 1
	else
		fax, fbx = bax, bax + self.width * progress
	end

	local foreground_size = fby - fay
	local foreground_coordinates = round(fax) .. ',' .. fay .. ',' .. round(fbx) .. ',' .. fby -- for clipping

	-- time starts 0.5 pixels in
	local time_ax = bax + 0.5
	local time_width = self.width - line_width - 1

	-- time to x: calculates x coordinate so that it never lies inside of the line
	local function t2x(time)
		local x = time_ax + time_width * time / state.duration
		return time <= state.time and x or x + line_width
	end

	-- Background
	ass:new_event()
	ass:pos(0, 0)
	ass:append('{\\rDefault\\an7\\blur0\\bord0\\1c&H' .. bg .. '}')
	ass:opacity(config.opacity.timeline)
	ass:draw_start()
	ass:rect_cw(bax, bay, fax, bby) --left of progress
	ass:rect_cw(fbx, bay, bbx, bby) --right of progress
	ass:rect_cw(fax, bay, fbx, fay) --above progress
	ass:draw_stop()

	-- Keep the ends of the scale legible when the playhead, cursor or
	-- bookmarks enter a time label. The time-to-pixel mapping stays exact.
	local time_opts = {size = self.font_size, opacity = text_opacity, border = options.text_border * state.scale}
	local left_edge = bax + spacing * 2 + (state.time_human and timestamp_width(state.time_human, time_opts) or 0)
	local right_edge = bbx - spacing * 2 - (state.destination_time_human and timestamp_width(state.destination_time_human, time_opts) or 0)
	local function near_time(ax, bx)
		return text_opacity > 0 and (ax < left_edge or bx > right_edge)
	end
	local function draw_line(ax, bx, opts)
		if near_time(ax, bx) then
			local notch = math.max(1, round(size * 0.16))
			ass:rect(ax, fay, bx, fay + notch, opts)
			ass:rect(ax, fby - notch, bx, fby, opts)
		else
			ass:rect(ax, fay, bx, fby, opts)
		end
	end
	local function draw_progress()
		local opts = {opacity = config.opacity.position}
		if is_line then draw_line(fax, fbx, opts) else ass:rect(fax, fay, fbx, fby, opts) end
	end

	-- Youtube heatmap
	local function draw_heatmap()
		if options.timeline_heatmap ~= 'no' and self.heatmap and config.opacity.heatmap > 0 and visibility > 0 then
			local is_above = options.timeline_heatmap == 'above'
			local height = math.min(40, size / self.size * 40)
			local ax, ay = bax, is_above and (bay - height) or (bay + self.top_border)
			local bx, by = bbx, is_above and bay or bby
			local opts = {color = config.color.heatmap, opacity = config.opacity.heatmap * visibility}
			local clip_ay = is_above and (ay - 10) or ay
			opts.clip = string.format('\\clip(%d,%d,%d,%d)', ax, clip_ay, bx, by)
			ass:smooth_curve(ax, ay, bx, by, self.heatmap, opts)
		end
	end

	-- Change draw order based on 'timeline_style' to keep the heatmap visible
	if is_line then
		draw_heatmap()
		draw_progress()
	else
		draw_progress()
		draw_heatmap()
	end

	-- Uncached ranges
	if state.uncached_ranges then
		local opts = {size = 80, anchor_y = fby}
		local texture_char = visibility > 0 and 'b' or 'a'
		local offset = opts.size / (visibility > 0 and 24 or 28)
		for _, range in ipairs(state.uncached_ranges) do
			if options.timeline_cache then
				local ax = range[1] < 0.5 and bax or math.floor(t2x(range[1]))
				local bx = range[2] > state.duration - 0.5 and bbx or math.ceil(t2x(range[2]))
				opts.color, opts.opacity, opts.anchor_x = 'ffffff', 0.4 - (0.2 * visibility), bax
				ass:texture(ax, fay, bx, fby, texture_char, opts)
				opts.color, opts.opacity, opts.anchor_x = '000000', 0.6 - (0.2 * visibility), bax + offset
				ass:texture(ax, fay, bx, fby, texture_char, opts)
			end
		end
	end

	-- Custom ranges
	for _, chapter_range in ipairs(state.chapter_ranges) do
		local rax = chapter_range.start < 0.1 and bax or t2x(chapter_range.start)
		local rbx = chapter_range['end'] > state.duration - 0.1 and bbx
			or t2x(math.min(chapter_range['end'], state.duration))
		ass:rect(rax, fay, rbx, fby, {color = chapter_range.color, opacity = chapter_range.opacity})
	end

	-- Chapters
	local hovered_chapter = nil
	if (config.opacity.chapters > 0 and (#state.chapters > 0 or state.ab_loop_a or state.ab_loop_b)) then
		local diamond_radius = math.min(math.max(1, foreground_size * 0.8), self.chapter_size)
		local diamond_radius_hovered = diamond_radius * 2
		local diamond_border = options.timeline_border and math.max(options.timeline_border, 1) or 1

		if diamond_radius > 0 then
			local function draw_chapter(time, radius)
				local chapter_x, chapter_y = t2x(time), fay - 1
				ass:new_event()
				ass:append(string.format(
					'{\\pos(0,0)\\rDefault\\an7\\blur0\\yshad0.01\\bord%f\\1c&H%s\\3c&H%s\\4c&H%s\\1a&H%X&\\3a&H00&\\4a&H00&}',
					diamond_border, fg, bg, bg, opacity_to_alpha(config.opacity.chapters)
				))
				ass:draw_start()
				ass:move_to(chapter_x - radius, chapter_y)
				ass:line_to(chapter_x, chapter_y - radius)
				ass:line_to(chapter_x + radius, chapter_y)
				ass:line_to(chapter_x, chapter_y + radius)
				ass:draw_stop()
			end

			if #state.chapters > 0 then
				-- Find hovered chapter indicator
				local closest_delta = math.huge

				if self.proximity_raw < diamond_radius_hovered then
					for i, chapter in ipairs(state.chapters) do
						local chapter_x, chapter_y = t2x(chapter.time), fay - 1
						local cursor_chapter_delta = math.sqrt((cursor.x - chapter_x) ^ 2 + (cursor.y - chapter_y) ^ 2)
						if cursor_chapter_delta <= diamond_radius_hovered and cursor_chapter_delta < closest_delta then
							hovered_chapter, closest_delta = chapter, cursor_chapter_delta
							self.is_hovered = true
						end
					end
				end

				for i, chapter in ipairs(state.chapters) do
					if chapter ~= hovered_chapter then draw_chapter(chapter.time, diamond_radius) end
					local circle = {point = {x = t2x(chapter.time), y = fay - 1}, r = diamond_radius_hovered}
					if visibility > 0 and chapter == hovered_chapter then
						cursor:zone('primary_down', circle, function()
							mp.commandv('seek', chapter.time, 'absolute+exact')
						end)
					end
				end

				-- Render hovered chapter above others
				if hovered_chapter then
					draw_chapter(hovered_chapter.time, diamond_radius_hovered)
					timestamp_gap = tooltip_gap + round(diamond_radius_hovered)
				else
					timestamp_gap = tooltip_gap + round(diamond_radius)
				end
			end

			-- A-B loop indicators
			local has_a, has_b = state.ab_loop_a and state.ab_loop_a >= 0, state.ab_loop_b and state.ab_loop_b > 0
			local ab_radius = round(math.min(math.max(8, foreground_size * 0.25), foreground_size))

			---@param time number
			---@param kind 'a'|'b'
			local function draw_ab_indicator(time, kind)
				local x = t2x(time)
				ass:new_event()
				ass:append(string.format(
					'{\\pos(0,0)\\rDefault\\an7\\blur0\\yshad0.01\\bord%f\\1c&H%s\\3c&H%s\\4c&H%s\\1a&H%X&\\3a&H00&\\4a&H00&}',
					diamond_border, fg, bg, bg, opacity_to_alpha(config.opacity.chapters)
				))
				ass:draw_start()
				ass:move_to(x, fby - ab_radius)
				if kind == 'b' then ass:line_to(x + 3, fby - ab_radius) end
				ass:line_to(x + (kind == 'a' and 0 or ab_radius), fby)
				ass:line_to(x - (kind == 'b' and 0 or ab_radius), fby)
				if kind == 'a' then ass:line_to(x - 3, fby - ab_radius) end
				ass:draw_stop()
			end

			if has_a then draw_ab_indicator(state.ab_loop_a, 'a') end
			if has_b then draw_ab_indicator(state.ab_loop_b, 'b') end
		end
	end

	local function draw_timeline_timestamp(x, y, align, timestamp, opts)
		local func = options.time_precision > 0 and ass.timestamp or ass.txt
		if is_line then
			opts.color, opts.border_color = bgt, bg
			return func(ass, x, y, align, timestamp, opts)
		end
		opts.color, opts.border_color = fgt, fg
		opts.clip = '\\clip(' .. foreground_coordinates .. ')'
		func(ass, x, y, align, timestamp, opts)
		opts.color, opts.border_color = bgt, bg
		opts.clip = '\\iclip(' .. foreground_coordinates .. ')'
		func(ass, x, y, align, timestamp, opts)
	end

	-- Time values
	if text_opacity > 0 then
		-- Upcoming cache time
		local cache_duration = state.cache_duration and state.cache_duration / state.speed or nil
		if cache_duration and options.buffered_time_threshold > 0
			and cache_duration < options.buffered_time_threshold then
			local margin = 5 * state.scale
			local x, align = fbx + margin, 4
			local cache_opts = {
				size = self.font_size * 0.8, opacity = text_opacity * 0.6, border = options.text_border * state.scale,
			}
			local human = round(cache_duration) .. 's'
			local width = text_width(human, cache_opts)
			local time_width = timestamp_width(state.time_human, time_opts)
			local time_width_end = timestamp_width(state.destination_time_human, time_opts)
			local min_x, max_x = bax + spacing + margin + time_width, bbx - spacing - margin - time_width_end
			if x < min_x then x = min_x elseif x + width > max_x then x, align = max_x, 6 end
			draw_timeline_timestamp(x, fcy, align, human, cache_opts)
		end

		-- Elapsed time
		if state.time_human then
			draw_timeline_timestamp(bax + spacing, fcy, 4, state.time_human, time_opts)
		end

		-- End time
		if state.destination_time_human then
			draw_timeline_timestamp(bbx - spacing, fcy, 6, state.destination_time_human, time_opts)
		end
	end

	-- Bookmarks sit below the chapter diamonds and share their preview.
	local hovered_bookmark
	if visibility > 0 and state.bookmarks and #state.bookmarks > 0 then
		local radius = math.min(size / 3, 10 * state.scale)
		-- The icon shrinks with the bar. Keep the target easy to hit inside the bar.
		local hit_radius = math.max(radius, 8 * state.scale)
		local y, nearest = fby - radius, hit_radius * hit_radius
		for _, entry in ipairs(state.bookmarks) do
			if entry.time <= state.duration then
				local x = clamp(bax + radius, t2x(entry.time), bbx - radius)
				-- A tick is drawn along the bottom edge. Keep its full width
				-- clickable all the way down rather than narrowing to a point.
				local tick = near_time(x - radius, x + radius)
				local dy = tick and math.min(0, cursor.y - y) or cursor.y - y
				local d = (cursor.x - x)^2 + dy^2
				if not self.pressed and cursor.y >= fay and cursor.y <= fby and d <= nearest then
					nearest, hovered_bookmark = d, entry
				end
				if tick then
					local half = math.max(2, round(radius * 0.5))
					ass:rect(x - half, fby - round(radius * 0.45), x + half, fby, {
						color = config.color.match, opacity = visibility, radius = 1,
					})
				else
					ass:icon(x, y, radius * 1.8, 'bookmark', {
						color = config.color.match, border = 1, border_color = bg, opacity = visibility,
					})
				end
			end
		end
		if hovered_bookmark then
			self.is_hovered = true
			hovered_chapter = hovered_bookmark
			cursor:zone('primary_down', self, function()
				mp.commandv('seek', hovered_bookmark.time, 'absolute+exact')
			end)
		end
	end

	-- Hovered time and chapter
	local rendered_thumbnail = false
	if (self.proximity_raw <= 0 or self.pressed or hovered_chapter) and not Elements:v('speed', 'dragging') then
		local cursor_x = hovered_chapter and t2x(hovered_chapter.time) or cursor.x
		local hovered_seconds = hovered_chapter and hovered_chapter.time or self:get_time_at_x(cursor.x)

		-- Cursor line
		-- 0.5 to switch when the pixel is half filled in
		local color = ((fax - 0.5) < cursor_x and cursor_x < (fbx + 0.5)) and bg or fg
		draw_line(cursor_x - 0.5, cursor_x + 0.5, {color = color, opacity = 0.33})
		rendered_thumbnail = self:render_preview(ass, cursor_x, hovered_seconds, hovered_bookmark,
			bay - timestamp_gap, tooltip_gap)
	end

	-- Clear thumbnail
	if not rendered_thumbnail then self:clear_thumbnail() end

	return ass
end

return Timeline
