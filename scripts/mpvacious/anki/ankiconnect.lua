--[[
Copyright: Ajatt-Tools and contributors; https://github.com/Ajatt-Tools
License: GNU GPL, version 3 or later; http://www.gnu.org/licenses/gpl.html

AnkiConnect requests
]]

local utils = require("mp.utils")
local msg = require("mp.msg")
local h = require("helpers")
local platform = require("platform.init")
-- Windows profile, 2026-12-28: keep the async client and new-note API.
-- Validate before encoding, then let Anki own attachment storage and rollback.
--- Create an AnkiConnect client for note and media requests.
local function make_ankiconnect(components)
    components = components or {}
    local logger = components.logger or msg
    local platform_api = components.platform or platform
    local self = {}

    --- Return the active configuration.
    local function config()
        return self.cfg_mgr.config()
    end

    local function get_request_key()
        if h.is_non_empty_str(config().ankiconnect_api_key) then
            return config().ankiconnect_api_key
        else
            return nil
        end
    end

    --- Parameters: request, completion_fn, suppress_log
    --- completion_fn = fn(success, result, error)
    --- https://github.com/mpv-player/mpv/blob/master/DOCS/man/lua.rst#mp-functions
    self.execute = function(o)
        o.request = h.shallow_copy(o.request) -- defensive: copy request to avoid mutations
        o.request.key = get_request_key()

        -- utils.format_json returns a string
        -- On error, request_json will contain "null", not nil.
        local request_json, error = utils.format_json(o.request)

        if error ~= nil or request_json == "null" then
            return o.completion_fn and o.completion_fn()
        else
            return platform_api.json_curl_request {
                url = config().ankiconnect_url,
                request_json = request_json,
                completion_fn = o.completion_fn,
                suppress_log = o.suppress_log,
            }
        end
    end

    self.parse_result = function(curl_output)
        -- there are two values that we actually care about: result and error
        -- but we need to crawl inside to get them.

        if curl_output == nil then
            return nil, "Failed to format json or no args passed"
        end

        if curl_output.status ~= 0 then
            return nil, "Ankiconnect isn't running"
        end

        local stdout_json = utils.parse_json(curl_output.stdout)

        if type(stdout_json) ~= "table" or stdout_json.apiVersion then
            return nil, "Fatal error from Ankiconnect"
        end

        if stdout_json.error ~= nil then
            return nil, tostring(stdout_json.error)
        end

        return stdout_json.result, nil
    end

    --- Note: h.subprocess() accepts completion_fn with args (success, result, error)
    --- But this function accepts completion_fn with args (parsed_json, error)
    self.make_result_parser_async = function(on_completed)
        if on_completed == nil then
            on_completed = function(_, _)
                -- parsed_json, error
                msg.warn("Ignoring Ankiconnect result")
            end
        end
        return function(success, result, error)
            local parsed_json
            if success and not error then
                parsed_json, error = self.parse_result(result)
                on_completed(parsed_json, error)
            else
                on_completed(nil, tostring(error))
            end
        end
    end

    self.call = function(action, params, callback)
        return self.execute {
            request = { action = action, params = params, version = 6 },
            completion_fn = self.make_result_parser_async(callback),
        }
    end

    --- Build the add-note payload from a captured export job.
    local function make_add_note_request(job)
        return {
            action = job.gui and "guiAddCards" or "addNote",
            version = 6,
            params = {
                note = {
                    deckName = config().deck_name,
                    modelName = config().model_name,
                    fields = job.note_fields,
                    picture = job.picture,
                    audio = job.audio,
                    options = {
                        allowDuplicate = config().allow_duplicates,
                        duplicateScope = "deck",
                    },
                    tags = h.is_empty(job.tag) and {} or { job.tag },
                },
            },
        }
    end

    self.validate = function(job, on_completed)
        self.call("canAddNoteWithErrorDetail", make_add_note_request(job).params, on_completed)
    end

    self.add_note = function(job, on_completed)
        self.execute {
            request = make_add_note_request(job),
            completion_fn = self.make_result_parser_async(on_completed),
        }
    end

    self.init = function(cfg_mgr)
        self.cfg_mgr = cfg_mgr
        self.cfg_mgr.fail_if_not_ready()
        return self
    end

    --- Create a fresh client with a supplied configuration and the same I/O dependencies.
    self.new = function(cfg_mgr)
        return make_ankiconnect(components).init(cfg_mgr)
    end

    return self
end

return {
    new = make_ankiconnect,
}
