-- The installer opts in a specific mpv directory. No polling during playback.
local utils = require('mp.utils')
local directory = mp.command_native({'expand-path', '~~exe_dir/'})
local updater = directory and directory ~= '' and utils.join_path(directory, 'update-mpv.ps1')
local played, requested = false, false

local function enabled()
    return updater and os.getenv('SystemRoot') and utils.file_info(updater)
end

mp.register_event('file-loaded', function() played = true end)
mp.add_key_binding(nil, 'check', function()
    if not enabled() then
        mp.osd_message('Для обновлений укажите папку плеера в install.ps1 -PlayerDir', 4)
        return
    end
    requested = not requested
    mp.osd_message(requested and 'Проверю обновления mpv при выходе' or 'Внеплановая проверка отменена', 2)
end)

mp.register_event('shutdown', function()
    if not (played or requested) or not enabled() then return end
    if not requested then
        local file = io.open(utils.join_path(directory, '.mpv-update-status'), 'r')
        if file then
            local next_check = file:read('*n')
            file:close()
            if next_check and next_check > os.time() then return end
        end
    end
    local powershell = utils.join_path(os.getenv('SystemRoot'), 'System32/WindowsPowerShell/v1.0/powershell.exe')
    mp.command_native({name = 'subprocess', detach = true, playback_only = false, args = {
        powershell, '-NoLogo', '-NoProfile', '-NonInteractive', '-WindowStyle', 'Hidden',
        '-ExecutionPolicy', 'RemoteSigned', '-File', updater, '-AfterExit',
        '-ToolsDir', mp.command_native({'expand-path', '~~home/tools'}),
    }})
end)
