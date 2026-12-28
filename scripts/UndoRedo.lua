-- Copyright (c) 2021, Eisa AlAwadhi
-- License: BSD 2-Clause License
-- UndoRedo 2.2, adapted for event-driven tracking in mpv 0.42.
-- Estimate the position just before seeking from the last playback restart.
-- No polling is required while playing or paused.

local undo, redo = {}, {}
local position, timestamp, rate
local restoring, last_seek = false, nil
local last_action = 'redo'

local function remember(stack, time)
    if #stack == 64 then table.remove(stack, 1) end
    stack[#stack + 1] = math.max(0, time)
end

local function anchor()
    if mp.get_property_bool('seeking') then return end
    position = mp.get_property_number('time-pos')
    timestamp = mp.get_time()
    local paused = mp.get_property_bool('pause') or mp.get_property_bool('paused-for-cache')
    rate = paused and 0 or mp.get_property_number('speed', 1)
end

mp.register_event('playback-restart', anchor)
mp.observe_property('pause', 'bool', anchor)
mp.observe_property('speed', 'number', anchor)
mp.observe_property('paused-for-cache', 'bool', anchor)

mp.register_event('seek', function()
    if restoring then
        restoring, last_seek = false, nil
        return
    end
    if not position then return end
    local now = mp.get_time()
    -- Continuous scrubbing and repeated arrow presses are a single undo step.
    if not last_seek or now - last_seek > 0.6 then
        remember(undo, position + rate * (now - timestamp))
    end
    last_seek, redo, last_action = now, {}, 'redo'
end)

mp.register_event('end-file', function()
    undo, redo = {}, {}
    position, last_seek, restoring, last_action = nil, nil, false, 'redo'
end)

local function restore(action)
    local back = action == 'undo'
    local from = back and undo or redo
    local to = back and redo or undo
    local time = mp.get_property_number('time-pos')
    if not time or not from[#from] then
        mp.osd_message(back and 'Нет перемоток для отмены' or 'Нет перемоток для повтора')
        return
    end
    if not mp.commandv('seek', from[#from], 'absolute+exact') then return end
    restoring = true
    table.remove(from)
    remember(to, time)
    last_action = action
    mp.osd_message(back and 'Перемотка отменена' or 'Перемотка возвращена')
end

mp.add_key_binding(nil, 'undo', function() restore('undo') end)
mp.add_key_binding(nil, 'redo', function() restore('redo') end)
mp.add_key_binding(nil, 'undoLoop', function()
    restore(last_action == 'undo' and 'redo' or 'undo')
end)
