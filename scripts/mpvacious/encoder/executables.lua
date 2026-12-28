--[[
Copyright: Ajatt-Tools and contributors; https://github.com/Ajatt-Tools
License: GNU GPL, version 3 or later; http://www.gnu.org/licenses/gpl.html
]]

local utils = require("mp.utils")

-- Windows profile, 2026-12-28. Prefer the player's own tools over PATH.
local mp = require("mp")
return {
    mpv = mp.command_native({"expand-path", "~~exe_dir/mpv.exe"}),
    ffmpeg = mp.command_native({"expand-path", "~~home/tools/ffmpeg.exe"}),
}
