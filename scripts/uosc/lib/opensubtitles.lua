-- Adapted from the uosc 5.13.0 subtitle downloader (LGPL 2.1).
-- Modified by vyragosa on 2026-12-30 for the Windows profile.
local M = {}
local menu_type = 'download-subtitles'

local function message(text)
	return {title = text, align = 'center', selectable = false, muted = true}
end

-- Load the application settings shipped alongside uosc's Windows helper as data.
local function provider()
	local dir = mp.command_native({'expand-path', '~~/tools/uosc'})
	local exe = utils.join_path(dir, 'ziggy-windows.exe')
	if not utils.file_info(exe) then return end
	local file = io.open(utils.join_path(dir, 'main.lua'), 'r')
	if not file then return end
	local key = file:read('*a'):match("open_subtitles_api_key%s*=%s*'([^']+)'")
	file:close()
	if key then return exe, key end
end

function M.open()
	if Menu:is_open(menu_type) then return Menu:close() end
	local exe, key = provider()
	if not exe then
		return Menu:open({type = menu_type, title = 'OpenSubtitles', search_style = 'disabled',
			items = {message('Установите модуль поиска'), message('install.ps1 -WithOpenSubtitles')}})
	end

	local menu, request
	local path = mp.get_property('path')
	local title = path and not is_protocol(path) and mp.get_property('filename/no-ext', '') or ''
	title = title:gsub('[._]+', ' '):gsub('%s+', ' ')

	local function cancel()
		if request then mp.abort_async_command(request); request = nil end
	end

	local function run(command, args, done)
		cancel()
		menu:update_items({{icon = 'spinner', align = 'center', selectable = false}})
		local handle
		handle = mp.command_native_async({
			name = 'subprocess', capture_stdout = true, capture_stderr = true, playback_only = true,
			args = itable_join({exe, command, '--api-key', key, '--agent', 'uosc v' .. config.version}, args),
		}, function(ok, result)
			if handle ~= request or not menu:is_alive() then return end
			request = nil
			if path ~= mp.get_property('path') then return menu:close() end
			local data = ok and result and result.status == 0 and utils.parse_json(result.stdout or '')
			if type(data) ~= 'table' then
				local error_text = command == 'download-subtitles' and 'Не удалось загрузить субтитры' or 'OpenSubtitles недоступен'
				return menu:update_items({message(error_text), message('Enter — повторить поиск')})
			end
			done(data)
		end)
		request = handle
	end

	local function download(item)
		if not tonumber(item.id) or path ~= mp.get_property('path') then return menu:close() end
		-- Keep each release in its own local folder and reuse it without spending another download.
		local directory = mp.command_native({'expand-path', '~~/subtitles/OpenSubtitles/' .. tostring(item.id)})
		local function attach()
			for _, name in ipairs(utils.readdir(directory, 'files') or {}) do
				local file = utils.join_path(directory, name)
				local info = utils.file_info(file)
				if info and info.size > 0 and itable_index_of(config.types.subtitle, (name:match('%.([^.]+)$') or ''):lower()) then
					local selected
					for _, track in ipairs(mp.get_property_native('track-list', {})) do
						if track.type == 'sub' and normalize_path(track['external-filename']) == normalize_path(file) then
							selected = mp.set_property_number('sid', track.id)
							break
						end
					end
					if not selected and not mp.commandv('sub-add', file, 'select', item.release, item.lang) then
						menu:update_items({message('mpv не смог открыть субтитры')})
						return true
					end
					mp.set_property_bool('sub-visibility', true)
					menu:close()
					show_feedback('Субтитры подключены · ' .. item.lang:upper())
					return true
				end
			end
		end
		if attach() then return end
		run('download-subtitles', {'--file-id', tostring(item.id), '--destination', directory}, function()
			if not attach() then menu:update_items({message('Не удалось загрузить субтитры')}) end
		end)
	end

	local function search(query, page)
		if not query:find('%S') then
			cancel()
			return menu:update_items({message('Введите название и нажмите Enter')})
		end
		run('search-subtitles', {'--languages', options.subtitle_languages, '--page', tostring(page),
			'--query', query}, function(data)
			local items = {}
			for _, result in ipairs(data.data or {}) do
				local sub = result.attributes
				local file = sub and sub.files and sub.files[1]
				if file and file.file_id and sub.release and sub.language then
					local lang = sub.language:upper()
					if sub.hearing_impaired then lang = lang .. ' · SDH' end
					if sub.foreign_parts_only then lang = lang .. ' · частичные' end
					items[#items + 1] = {title = sub.release, hint = lang, keep_open = true,
						value = {id = file.file_id, lang = sub.language, release = sub.release}}
				end
			end
			if #items == 0 then items[1] = message('Нет результатов. Измените название') end
			local function page_item(name, number)
				items[#items + 1] = {title = name, align = 'center', keep_open = true,
					value = {page = number, query = query}}
			end
			if page > 1 then page_item('Предыдущая страница', page - 1) end
			if page < (data.total_pages or 1) then page_item('Следующая страница', page + 1) end
			menu:update_items(items)
		end)
	end

	menu = Menu:open({
		type = menu_type, title = 'OpenSubtitles', items = {message('Введите название и нажмите Enter')},
		search_style = 'palette', on_search = 'callback', search_debounce = 'submit',
		search_suggestion = title, search_submit = #title > 0,
	}, function(event)
		if event.type == 'close' then cancel()
		elseif event.type == 'search' then search(event.query, 1)
		elseif event.type == 'activate' and not request and event.value then
			if event.value.page then search(event.value.query, event.value.page)
			else download(event.value) end
		end
	end)
end

return M
