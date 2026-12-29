-- Only explicit bookmarks for local files are saved. No polling while playing.
local bookmarks = {}
local database = mp.command_native({'expand-path', '~~home/bookmarks.json'})
local previous = database .. '.previous'

local function valid_notes(notes)
	if notes == nil then return true end
	if type(notes) ~= 'table' then return false end
	for _, note in ipairs(notes) do
		if type(note) ~= 'string' then return false end
	end
	return true
end

local function read(current)
	local path = current or normalize_path(mp.get_property('path'))
	if not path or is_protocol(path) or (not current and not mp.get_property_bool('seekable')) then
		if current then return end
		mp.osd_message('Откройте локальный файл с возможностью перемотки')
		return
	end
	local data = {}
	if not utils.file_info(database) and utils.file_info(previous) then
		if not os.rename(previous, database) then
			mp.osd_message('Не удалось восстановить закладки')
			return
		end
	end
	if utils.file_info(database) then
		local file = io.open(database, 'rb')
		if not file then mp.osd_message('Не удалось открыть закладки'); return end
		data = utils.parse_json(file:read('*a'))
		file:close()
		if type(data) ~= 'table' or (data[path] and type(data[path]) ~= 'table') then
			mp.osd_message('Не удалось прочитать bookmarks.json. Файл не изменён.')
			return
		end
	end
	data[path] = data[path] or {}
	for _, entry in ipairs(data[path]) do
		if type(entry) ~= 'table' or type(entry.time) ~= 'number' or entry.time < 0
			or entry.time >= math.huge or type(entry.text) ~= 'string' or not valid_notes(entry.notes) then
			mp.osd_message('Неверный формат закладки. Файл не изменён.')
			return
		end
	end
	return data, data[path], path
end

function bookmarks.load(path)
	local _, entries = read(path)
	state.bookmarks = entries
end

local function save(data)
	local json = utils.format_json(data)
	local temp = database .. '.' .. utils.getpid() .. '.tmp'
	local file = json and io.open(temp, 'wb')
	if file then
		local written = file:write(json)
		if file:close() and written then
			-- Windows Lua refuses to rename over an existing file.
			if os.rename(temp, database) then return true end
			if os.rename(database, previous) then
				if os.rename(temp, database) then
					os.remove(previous)
					return true
				end
				os.rename(previous, database)
			end
		end
		os.remove(temp)
	end
	mp.osd_message('Не удалось сохранить закладки')
end

function bookmarks.label(entry)
	local title = entry.text ~= '' and entry.text or 'Момент'
	if entry.notes and #entry.notes > 0 then
		return table.concat(entry.notes, '\n') .. '\n' .. title
	end
	return title
end

function bookmarks.preview(text, size, gap, max_height)
	local opts = {size = size, offset = gap, margin = gap, responsive = false}
	local width = math.max(size, display.width - 4 * gap - size)
	local wrapped, lines = wrap_text(text, opts, clamp(12, math.floor(width * 1.6 / size), 52))
	-- Measure actual lines before ASS escapes their newlines.
	local measured = text_width(wrapped, opts)
	local scale = math.min(1, width / math.max(1, measured), math.max(1, max_height) / (size * (lines + 0.5)))
	opts.size, opts.lines, opts.width_overwrite = size * scale, lines, measured * scale
	return ass_escape(wrapped), opts
end

function bookmarks.add(path, position, cue, delay, visible, caption, track, translation, seeking)
	-- F6 freezes these values in the input command. Commands invoked from
	-- the menu take their snapshot here, before opening the database.
	if not path then
		path, seeking = mp.get_property('path'), mp.get_property('seeking')
		position, cue = mp.get_property('time-pos'), mp.get_property('sub-start')
		delay, visible = mp.get_property('sub-delay'), mp.get_property('sub-visibility')
		caption, track = mp.get_property('sub-text', ''), mp.get_property('sid')
		translation = mp.get_property_native('user-data/native-hover/note')
	elseif path ~= mp.get_property('path') then
		return
	end
	local time, start = tonumber(position), tonumber(cue)
	if not time then return end
	-- During a seek mpv reports the destination before its subtitles. Only
	-- use a decoded cue if it covers the original keypress on the same track.
	if seeking == 'yes' and visible == 'yes' and track and track ~= 'no' and track ~= '' then
		local function resolved(_, busy)
			if busy then return end
			mp.unobserve_property(resolved)
			local first = mp.get_property_number('sub-start')
			local last = mp.get_property_number('sub-end')
			local pts = time - (tonumber(delay) or 0)
			local covers = first and last and first <= pts and pts < last and track == mp.get_property('sid')
			bookmarks.add(path, time, covers and first, delay, visible,
				covers and mp.get_property('sub-text', '') or '', track, translation)
		end
		mp.observe_property('seeking', 'bool', resolved)
		return
	end
	local data, entries = read()
	if not data then return end
	local text = visible == 'yes' and caption or ''
	local note
	if start and text ~= '' then
		time = math.max(0, start + (tonumber(delay) or 0))
		local result = translation and translation ~= '' and utils.parse_json(translation)
		if type(result) == 'table' and result.start == start and result.track == track then note = result.text end
	end
	local target
	for _, entry in ipairs(entries) do
		if math.abs(entry.time - time) < 0.25 then target = entry; break end
	end
	if target and (not note or itable_index_of(target.notes or {}, note)) then
		show_feedback('Закладка уже есть')
		return
	end
	if not target then
		target = {time = time, text = text:gsub('%s+', ' ')}
		entries[#entries + 1] = target
		table.sort(entries, function(a, b) return a.time < b.time end)
	end
	if note then
		target.notes = target.notes or {}
		table.insert(target.notes, 1, note)
	end
	if save(data) then
		state.bookmarks = entries
		request_render()
		local action = note and 'Перевод сохранён' or 'Закладка ' .. mp.format_time(time)
		show_feedback(action)
	end
end

local function items_for(entries)
	local items = {}
	for i, entry in ipairs(entries) do
		local notes = entry.notes and #entry.notes > 0 and table.concat(entry.notes, '\n') or nil
		items[i] = {title = entry.text ~= '' and entry.text or 'Момент', translations = notes,
			hint = mp.format_time(entry.time), value = entry.time,
			actions = {{name = 'remove', icon = 'delete', label = 'Удалить закладку (Del)'}}}
	end
	if #items == 0 then
		items[1] = {title = 'Добавить закладку', hint = 'F6', value = 'add'}
	end
	return items
end

function bookmarks.open()
	if Menu:is_open('bookmarks') then return Menu:close() end
	local _, entries, path = read()
	if not entries then return end
	state.bookmarks = entries
	local menu
	menu = Menu:open({type = 'bookmarks', title = 'Мои закладки', items = items_for(entries),
		item_actions_place = 'outside'}, function(event)
		if event.action == 'remove' or (event.type == 'key' and event.key == 'del') then
			local time = event.value or (event.selected_item and event.selected_item.value)
			if type(time) ~= 'number' then return end
			local data, current, file = read()
			if file ~= path then return menu:close() end
			for i, entry in ipairs(current) do
				if entry.time == time then table.remove(current, i); break end
			end
			if #current == 0 then data[path] = nil end
			if save(data) then
				state.bookmarks = current
				menu:update_items(items_for(current))
			end
		elseif event.type == 'activate' then
			-- Release navigation keys before the seek even with uosc animations enabled.
			menu:close(true)
			if event.value == 'add' then bookmarks.add()
			else mp.commandv('seek', event.value, 'absolute+exact') end
		end
	end)
end

mp.register_event('end-file', function()
	state.bookmarks = nil
	if Menu:is_open('bookmarks') then Menu:close(true) end
end)

return bookmarks
