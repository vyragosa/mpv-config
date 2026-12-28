--[[
Copyright: Ajatt-Tools and contributors; https://github.com/Ajatt-Tools
License: GNU GPL, version 3 or later; http://www.gnu.org/licenses/gpl.html

Prepare and perform one Anki note update request.
]]

local h = require("helpers")
local dec_counter = require("utils.dec_counter")
local utils = require("mp.utils")

-- Windows profile, 2026-12-28: retain only new-note export. The caller captures
-- the hover fields and timestamp. There is no background note-update workflow.
local function make_completion_collector()
    local private = { errors = {}, count = 0 }
    local public = {}

    --- Set the number of callbacks in this batch before starting work.
    function public.count(count)
        h.assert_type(count, "number")
        private.count = count
        return public
    end

    --- Register the aggregate error handler.
    function public.on_failure(on_failure_fn)
        h.assert_type(on_failure_fn, "function")
        private.on_failure = on_failure_fn
        return public
    end

    --- Register the handler for a batch with no errors.
    function public.on_success(on_success_fn)
        h.assert_type(on_success_fn, "function")
        private.on_success = on_success_fn
        return public
    end

    --- Decide the outcome after the last callback, including skipped media jobs.
    local function on_finish()
        if #private.errors > 0 then
            private.on_failure(private.errors)
        else
            private.on_success()
        end
    end

    --- Associate a completion with its note or media job.
    function public.callback_for(label)
        --- Record an error before decrementing the counter.
        -- Every labeled callback must decrement the same batch countdown.
        private.countdown = private.countdown or dec_counter.new(private.count).on_finish(on_finish)
        return function(result, error)
            if error ~= nil then
                table.insert(private.errors, string.format("%s: %s", label, tostring(error)))
            end
            private.countdown.decrease()
        end
    end

    return public
end

local function create_export_media(encoder, request)
    encoder.set_output_dir(request.dir)
    local snapshot = encoder.snapshot.create_job(request.subtitle, request.timestamp)
    local audio = encoder.audio.create_job(request.subtitle, request.padding)
    return { snapshot = snapshot, audio = audio }
end

local function export_note(request)
    local job = { tag = request.tag, note_fields = request.fields }
    local client = request.ankiconnect
    client.validate(job, function(result, err)
        if err or type(result) ~= "table" then return request.finish(nil, err) end
        if not result.canAdd then return request.finish(nil, result.error) end

        local media = create_export_media(request.encoder, request)
        local function attachment(filename, field)
            if filename then
                return { filename = filename, path = utils.join_path(request.dir, filename), fields = {field} }
            end
        end
        job.picture = attachment(media.snapshot.filename, "Image")
        job.audio = attachment(media.audio.filename, "Audio")

        local function start_export_media()
            client.add_note(job, request.finish)
        end
        local completion = make_completion_collector()
            .count(2)
            .on_success(start_export_media)
            .on_failure(function(errors) request.finish(nil, table.concat(errors, "; "), "media-error") end)
        media.snapshot.on_finish(completion.callback_for("snapshot")).run_async()
        media.audio.on_finish(completion.callback_for("audio")).run_async()
    end)
end

return { export_note = export_note }
