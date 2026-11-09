-- Source: iiiGerardoiii/mpv-hold-to-speedup, commit
-- 3e6d012183f10ae1e2ba6c30ee7ebdcc12c8e6c1.
-- Hold Space or the video area for 0.5 seconds to use 2x speed.
-- A short Space press still toggles pause; release restores the prior speed.
-- Local fixes keep OSC/menu mouse bindings in control and cancel stale holds.

local speed_multiplier = 2.0
local hold_threshold = 0.5
local is_speeding = false
local timer = nil
local pre_hold_speed = 1.0
local active_key = nil
local menu_open = false

local function speed_on()
    if not active_key or menu_open then return end
    timer = nil
    is_speeding = true
    pre_hold_speed = mp.get_property_number("speed", 1.0)
    mp.set_property("speed", speed_multiplier)
    mp.set_osd_ass(0, 0, "▶▶ " .. speed_multiplier .. "x faster")
end

local function speed_off()
    mp.set_property("speed", pre_hold_speed)
    mp.set_osd_ass(0, 0, "")
    is_speeding = false
    mp.osd_message("", 0)
    mp.osd_message("▶", 1)
end

local function cancel_hold()
    if timer then timer:kill(); timer = nil end
    active_key = nil
    if is_speeding then speed_off() end
end

local function handle_key(event, key, toggle_pause)
    if event.event == "down" then
        if menu_open or active_key or not mp.get_property("path") then return end
        active_key = key
        timer = mp.add_timeout(hold_threshold, speed_on)
    elseif event.event == "up" and active_key == key then
        if timer then timer:kill(); timer = nil end
        active_key = nil
        if is_speeding then
            speed_off()
        elseif toggle_pause and not event.canceled and not menu_open then
            mp.command("cycle pause")
        end
    end
end

local function handle_space(event)
    handle_key(event, "space", true)
end

local function handle_click(event)
    handle_key(event, "mouse", false)
end

mp.add_forced_key_binding("space", "speed_space", handle_space, {complex = true})
-- The OSC's forced mouse bindings must win over this video-area binding.
mp.add_key_binding("MBTN_LEFT", "speed_click", handle_click, {complex = true})

mp.register_script_message("shim-menu-enable", function(value)
    menu_open = value == "True" or value == "true" or value == "yes"
    if menu_open then cancel_hold() end
end)
mp.register_event("end-file", cancel_hold)
mp.register_event("shutdown", cancel_hold)
mp.observe_property("focused", "bool", function(_, focused)
    if focused == false then cancel_hold() end
end)
