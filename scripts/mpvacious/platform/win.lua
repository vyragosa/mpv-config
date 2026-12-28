--[[
Copyright: Ajatt-Tools and contributors; https://github.com/Ajatt-Tools
License: GNU GPL, version 3 or later; http://www.gnu.org/licenses/gpl.html

Platform-specific functions for Windows.
]]

local mp = require("mp")
local h = require("helpers")
local utils = require("mp.utils")
-- Windows profile, 2026-12-28: keep JSON out of command lines and delete it on completion.
-- mpv on Windows may silently send an empty stdin_data stream.
local pending = {}
mp.register_event("shutdown", function()
    for file in pairs(pending) do os.remove(file) end
end)
local self = { windows = true }

function self.json_curl_request(o)
    local filename = utils.join_path(os.getenv("TEMP"), ("mpvacious-%d-%d.json"):format(
        utils.getpid(), math.floor(mp.get_time() * 1000000)))
    if utils.file_info(filename) then return o.completion_fn(false, nil, "Temporary file exists") end
    local file = io.open(filename, "wb")
    if not file then return o.completion_fn(false, nil, "Cannot create request") end
    local ok = file:write(o.request_json)
    if not file:close() or not ok then
        os.remove(filename)
        return o.completion_fn(false, nil, "Cannot write request")
    end
    pending[filename] = true
    return h.subprocess {
        args = {
            utils.join_path(os.getenv("SystemRoot"), "System32/curl.exe"),
            "--disable", "--noproxy", "*", "--silent", "--connect-timeout", "1", "--max-time", "5",
            "--header", "Content-Type: application/json; charset=UTF-8", "--data-binary", "@" .. filename, o.url,
        },
        completion_fn = function(...)
            os.remove(filename)
            pending[filename] = nil
            o.completion_fn(...)
        end,
        suppress_log = true,
    }
end

return self
