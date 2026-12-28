-- Only explicit bookmarks for local files are saved. No polling while playing.
local bookmarks = {}
local database = mp.command_native({'expand-path', '~~home/bookmarks.json'})
local previous = database .. '.previous'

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
			or entry.time >= math.huge or type(entry.text) ~= 'string' then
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

function bookmarks.add()
	local data, entries = read()
	local time = mp.get_property_number('time-pos')
	if not data or not time then return end
	local text = mp.get_property_bool('sub-visibility') and mp.get_property('sub-text', '') or ''
	local start = mp.get_property_number('sub-start')
	if start and text ~= '' then time = math.max(0, start + mp.get_property_number('sub-delay', 0)) end
	for _, entry in ipairs(entries) do
		if math.abs(entry.time - time) < 0.25 then
			mp.osd_message('Закладка уже есть   ·   F7 — список')
			return
		end
	end
	entries[#entries + 1] = {time = time, text = text:gsub('%s+', ' ')}
	table.sort(entries, function(a, b) return a.time < b.time end)
	if save(data) then
		state.bookmarks = entries
		request_render()
		mp.osd_message('Закладка ' .. mp.format_time(time) .. '   ·   F7 — список')
	end
end

local function items_for(entries)
	local items = {}
	for i, entry in ipairs(entries) do
		items[i] = {title = entry.text ~= '' and entry.text or 'Момент',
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
			menu:close()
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
