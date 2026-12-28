-- Source: iiiGerardoiii/mpv-hold-to-speedup, commit
-- 3e6d012183f10ae1e2ba6c30ee7ebdcc12c8e6c1.
-- Hold Space or the video area for 0.5 seconds to use 2x speed.
-- A tap toggles pause; releasing a hold restores the prior speed.
-- Local fixes keep OSC/menu mouse bindings in control and cancel stale holds.

local speed_multiplier = 2.0
local hold_threshold = 0.5
local is_speeding = false
local timer = nil
local pre_hold_speed = 1.0
local active_key = nil
local menu_open = false
local click_timer
local click_position

local function speed_on()
    if not active_key or menu_open then return end
    timer = nil
    is_speeding = true
    pre_hold_speed = mp.get_property_number("speed", 1.0)
    mp.set_property_number("speed", speed_multiplier)
    mp.osd_message("▶▶ 2×", 0.8)
end

local function speed_off()
    mp.set_property_number("speed", pre_hold_speed)
    is_speeding = false
    mp.osd_message("", 0)
    mp.commandv("script-binding", "uosc/flash-speed")
end

local function cancel_hold()
    if click_timer then click_timer:kill(); click_timer = nil end
    if timer then timer:kill(); timer = nil end
    active_key = nil
    if is_speeding then speed_off() end
end

local function handle_key(event, key)
    if event.event == "press" and not menu_open then
        mp.command("cycle pause")
        return
    end
    if event.event == "down" then
        if menu_open or active_key or not mp.get_property("path") then return end
        active_key = key
        if key == "mouse" then click_position = mp.get_property_native("mouse-pos") end
        timer = mp.add_timeout(hold_threshold, speed_on)
    elseif event.event == "up" and active_key == key then
        if timer then timer:kill(); timer = nil end
        active_key = nil
        if is_speeding then
            speed_off()
        elseif not event.canceled and not menu_open then
            if key == "space" then
                mp.command("cycle pause")
            else
                -- Let the double-click binding and window dragging take precedence.
                local pos = mp.get_property_native("mouse-pos")
                if pos and click_position and math.abs(pos.x-click_position.x) <= 4
                    and math.abs(pos.y-click_position.y) <= 4 then
                    if click_timer then click_timer:kill() end
                    click_timer = mp.add_timeout(mp.get_property_number("input-doubleclick-time", 300)/1000,
                        function() click_timer = nil; mp.command("cycle pause") end)
                end
            end
        end
    end
end

local function handle_space(event)
    handle_key(event, "space")
end

local function handle_click(event)
    handle_key(event, "mouse")
end

mp.add_key_binding("space", "speed_space", handle_space, {complex = true})
-- The OSC's forced mouse bindings must win over this video-area binding.
mp.add_key_binding("MBTN_LEFT", "speed_click", handle_click, {complex = true})

mp.add_key_binding("MBTN_LEFT_DBL", "fullscreen", function()
    cancel_hold()
    if not menu_open then mp.command("cycle fullscreen") end
end)

mp.observe_property("user-data/uosc/menu/type", "native", function(_, value)
    menu_open = value ~= nil
    if menu_open then cancel_hold() end
end)
mp.register_event("end-file", cancel_hold)
mp.register_event("shutdown", cancel_hold)
mp.observe_property("focused", "bool", function(_, focused)
    if focused == false then cancel_hold() end
end)
