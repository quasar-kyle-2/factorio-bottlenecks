local gui = require("scripts.gui")
local model = require("scripts.model")
local detail = require("scripts.detail")
local lp = require("scripts.lp")
local search = require("scripts.search")
local handler = require("__core__.lualib.event_handler")
local flib_gui = require("__flib__.gui")
local entity_tracker = require("__sw-entity-tracker__.interface")

local TOOL = "bottleneck-calc-extreme-tool"

handler.add_libraries({
    flib_gui,
    gui,
})

---@param player LuaPlayer
local function setting(player, name)
    return settings.get_player_settings(player)["bottleneck-calc-extreme-" .. name].value
end

---@param built table
---@return LocalisedString
local function progress_caption(built)
    -- r: the share of the solve done, as a share of its time (solver work: the work per tick is
    -- fixed). From scratch with a yardstick (the work of this player's last solve from scratch;
    -- the factory changes little between them), the work against it. Otherwise from iterations:
    -- from scratch 3 to 6 per item constraint, measured on large Py bases (2026-12-08: 6.0 on
    -- the newest), and the early ones are cheap: work share = iteration share ^ 1.3. Continuing
    -- after a speed change, 0.2-1.3 per constraint (2026-11-19). Linear up to 90%, then easing
    -- towards 99% so it keeps moving when the solve runs long.
    local r
    if (built.warm) then
        r = built.lp.iterations / math.max(1, 0.8 * built.n_constraints)
    elseif (built.work_ref) then
        r = built.lp.work / built.work_ref
    else
        r = (built.lp.iterations / math.max(1, 6 * built.n_constraints)) ^ 1.3
    end
    local pct = r < 0.9 and 100 * r or 90 + 9 * (1 - math.exp(-(r - 0.9) / 0.5))
    -- a Refresh that carries on from the last answer says so: if it gives up, the bar starts
    -- again from 0 for the analysis from scratch
    return { built.warm and "gui.bottleneck-calc-extreme-solving-warm" or "gui.bottleneck-calc-extreme-solving",
        tostring(math.floor(pct)) }
end

--- Starts looking for projects (s.proj_job) on the last answer, if the projects pane is open and
--- they haven't been worked out for this answer yet. A search paused by closing the pane carries
--- on where it was instead (the tick only works on it while the pane is open). The report's
--- Productivity section waits while it runs, so the two never add up to more lag.
---@param player LuaPlayer
local function start_projects(player)
    local s = gui.get_storage(player)
    local built = s.solved
    local surface = s.scan and game.get_surface(s.scan.surface_index)
    if (not s.projects_open or s.built or s.proj_job or not s.result or s.result.projects
            or not built or built.lp.status ~= "optimal" or not surface) then
        return
    end
    local job = model.whatif_start(built, s.scan, player.force --[[@as LuaForce]], surface)
    job.result, job.built = s.result, built
    s.proj_job = job
end

--- Milestones that need the next Refresh to start from scratch (research, mod settings, forces):
--- every model remembers the count it was built at, and a warm Refresh needs it unchanged.
local function bump_cold_epoch()
    storage.cold_epoch = (storage.cold_epoch or 0) + 1
end

--- Build the model from the last scan and start solving it over the next ticks. Once solved,
--- its supplies are capped (model.cap_supplies) and it is solved again from there; then the
--- results show. Projects wait for Recommend projects: their pane closes with every new answer.
--- With `from` (a Refresh: the last solved model and its scan), it continues from that answer
--- when the factory changed little enough (model.warm_build), instead of from scratch.
---@param player LuaPlayer
---@param from { built: table, scan: BCE.Scan }?
local function start_solve(player, from)
    local s = gui.get_storage(player)
    if (not s.scan) then
        return
    end
    s.stopped = nil
    s.proj_job = nil
    s.projects_open = nil
    local built
    s.refresh_how = "cold"
    if (from and from.built and from.built.epoch == (storage.cold_epoch or 0)) then
        local ok, why = model.warm_build(from.built, from.scan, s.scan, s.overrides, s.speeds, s.no_void)
        s.refresh_how = why
        if (ok) then
            built = from.built
        end
    elseif (from and from.built) then
        s.refresh_how = "research or settings changed"
    end
    if (not built) then
        built = model.build(s.scan, s.overrides, true, s.speeds, nil, s.no_void)
        built.epoch = storage.cold_epoch or 0
        built.work_ref = s.cold_work_ref
    end
    -- voidable marks on items that are voidable anyway do nothing and can't be seen to unmark
    for id, _ in pairs(built.dead_marks or {}) do
        if (s.overrides[id] == "voidable") then
            s.overrides[id] = nil
        end
        built.overrides[id] = nil
    end
    s.built = built
    s.solved = nil
    s.result = nil
    if (built.n_targets == 0) then
        s.built = nil
        gui.show_progress(player, { "gui.bottleneck-calc-extreme-no-targets" })
        return
    end
    gui.show_progress(player, progress_caption(built))
end

---@param player LuaPlayer
---@param cold boolean? solve from scratch, never continuing from the last answer
local function run_scan(player, cold)
    local s = gui.get_storage(player)
    -- the last answer, to continue from (none while a solve runs: it isn't finished)
    local from = (not cold and not s.built and s.solved and s.scan) and { built = s.solved, scan = s.scan } or nil
    s.stopped = nil
    local surface = s.surface_index and game.get_surface(s.surface_index)
    if (not surface) then
        return
    end

    local target_ids = {} ---@type table<integer, true>
    local any = false
    for unit_number, entity in pairs(s.targets) do
        if (entity.valid) then
            target_ids[entity.unit_number] = true
            any = true
        else
            s.targets[unit_number] = nil
        end
    end
    if (not any) then
        -- clean slate: an empty window, ready for "add consumers"
        s.scan, s.built, s.solved, s.result, s.scanned_targets = nil, nil, nil, nil, nil
        s.proj_job, s.projects_open = nil, nil
        gui.show_progress(player, { "gui.bottleneck-calc-extreme-empty" })
        return
    end

    s.scan = model.scan(surface, player.force --[[@as LuaForce]], target_ids,
        setting(player, "use-analyzer") --[[@as boolean]])
    -- a target's speed saved under its key from before fuel stopped splitting groups (2.1.1)
    for _, row in ipairs(s.scan.rows) do
        for old in pairs(row.old_keys or {}) do
            for _, speeds in ipairs({ s.speeds or {}, s.pending_speeds or {} }) do
                if (speeds[old] and not speeds[row.key]) then
                    speeds[row.key] = speeds[old]
                end
                speeds[old] = nil
            end
        end
    end
    -- with the entities, so Undo can put back removed ones
    local scanned = {} ---@type table<integer, LuaEntity>
    for id in pairs(target_ids) do
        scanned[id] = s.targets[id]
    end
    s.scanned_targets = scanned
    -- every crafting machine's craft count, for the item report's Downstream section
    detail.mark_crafts(s.scan)
    start_solve(player, from)
end

--- Refresh (the button, or opening the window with no answer kept, as after a mod update). It
--- drops every change still waiting for Apply (target changes, speeds, right-clicked items): only
--- Apply puts them in, so a Refresh never starts with changes the player may no longer remember
--- making.
---@param player LuaPlayer
---@param cold boolean? from scratch, never continuing from the last answer
local function refresh(player, cold)
    gui.discard_pending(gui.get_storage(player))
    run_scan(player, cold)
end

gui.callbacks.rescan = refresh

--- Whether the last scan had targets. Then target changes wait for Apply, so several can be
--- made before the (slow) scan and analysis; on a clean slate they start it right away.
---@param s BCE.PlayerStorage
local function has_applied_targets(s)
    return s.scan ~= nil and s.scanned_targets ~= nil and next(s.scanned_targets) ~= nil
end

local show_window ---@type fun(player: LuaPlayer)

--- Targets changed: wait for Apply when there were targets before, otherwise scan now.
---@param player LuaPlayer
local function targets_changed(player)
    if (has_applied_targets(gui.get_storage(player))) then
        show_window(player)
    else
        run_scan(player)
    end
end

gui.callbacks.remove_targets = function(player, unit_numbers)
    local s = gui.get_storage(player)
    for _, unit_number in ipairs(unit_numbers) do
        s.targets[unit_number] = nil
    end
    targets_changed(player)
end

--- A removed target group clicked again: back in, still waiting for Apply.
gui.callbacks.restore_targets = function(player, entities)
    local s = gui.get_storage(player)
    for _, entity in ipairs(entities) do
        if (entity.valid and entity.unit_number) then
            s.targets[entity.unit_number] = entity
        end
    end
    targets_changed(player)
end

gui.callbacks.add_consumers = function(player, type, name)
    local s = gui.get_storage(player)
    if (s.built) then
        return
    end
    local surface = s.surface_index and game.get_surface(s.surface_index)
    if (not surface) then
        return
    end
    -- Every building on the surface that uses it, whatever the targets or the last results are:
    -- the same every time. Ones that don't matter can be clicked off before Apply.
    if (not s.scan) then
        s.scan = model.scan(surface, player.force --[[@as LuaForce]], {}, setting(player, "use-analyzer") --[[@as boolean]])
    end
    local found, added = 0, 0
    for _, row in ipairs(s.scan.rows) do
        for _, a in ipairs(row.amounts) do
            if (a.amount < 0 and detail.node_is(a.node, type, name)) then
                -- the scan keeps entity references: game.get_entity_by_unit_number only
                -- finds a few entity types, not assemblers
                for _, entity in ipairs(row.entities or {}) do
                    if (entity.valid and entity.unit_number) then
                        found = found + 1
                        if (not s.targets[entity.unit_number]) then
                            s.targets[entity.unit_number] = entity
                            added = added + 1
                        end
                    end
                end
                break
            end
        end
    end
    if (found == 0) then
        player.print({ "gui.bottleneck-calc-extreme-no-consumers", "[" .. type .. "=" .. name .. "]" })
        return
    end
    if (added == 0) then
        return -- all of them are targets already
    end
    targets_changed(player)
end

--- The stop button: drop the solve in progress (and its lag). The last results go too, since
--- they no longer match the targets or speeds; the targets, speeds and unlimited items stay, and
--- Refresh starts again. Remembered, so opening the window again does not restart it either.
gui.callbacks.stop = function(player)
    local s = gui.get_storage(player)
    if (not s.built) then
        return
    end
    -- pending speeds stay: the targets still show, with their Apply button
    s.built, s.solved, s.result = nil, nil, nil
    s.stopped = true
    gui.show_progress(player, { "gui.bottleneck-calc-extreme-stopped" })
end

--- Recommend projects: show their pane, and work them out unless they were for this answer.
gui.callbacks.open_projects = function(player)
    local s = gui.get_storage(player)
    s.projects_open = true
    start_projects(player)
    if (s.result and not s.built) then
        gui.projects_toggled(player)
    end
end

--- The projects pane's close button: hide it. A search still running pauses (and its lag), to
--- carry on where it was when the pane opens again; finished projects are kept for then too.
gui.callbacks.close_projects = function(player)
    local s = gui.get_storage(player)
    s.projects_open = nil
    if (s.result and not s.built) then
        gui.projects_toggled(player)
    end
end

gui.callbacks.reset = function(player)
    local s = gui.get_storage(player)
    s.overrides = {}
    s.speeds = {}
    s.pending_speeds = nil
    s.pending_items = nil
    s.targets = {}
    run_scan(player)
end

--- Either Apply button: every change waiting goes in, with a fresh scan as Refresh does (an
--- answer worked out on an old scan can disagree with Refresh). Right-clicked items get their new
--- state: counted, voidable (with "Restrict voiding" on) or unlimited (not traced to where they
--- come from).
---@param speeds table<string, number> target group key -> new speed
---@param items table<string, string|false> node id -> its new override ("ignored" | "voidable"), false: counted
---@param targets boolean the targets changed (the scan runs either way)
gui.callbacks.apply_all = function(player, speeds, items, targets)
    local s = gui.get_storage(player)
    for node_id, v in pairs(items) do
        s.overrides[node_id] = v or nil
    end
    for row_key, speed in pairs(speeds) do
        s.speeds[row_key] = (math.abs(speed - 1) > 1e-9) and speed or nil
    end
    -- the factory as it is now, like Refresh; continues from the last answer when it can
    run_scan(player)
end

--- Shows the window as it was left: the last results, a running solve, or (after a restart or a
--- mod update, when only the targets are remembered) a fresh scan of them.
---@param player LuaPlayer
show_window = function(player)
    local s = gui.get_storage(player)
    if (s.built) then
        gui.show_progress(player, progress_caption(s.built))
    elseif (s.result) then
        start_projects(player)
        gui.render(player, s.result)
    elseif (s.stopped) then
        gui.show_progress(player, { "gui.bottleneck-calc-extreme-stopped" })
    else
        s.surface_index = s.surface_index or player.surface.index
        refresh(player)
    end
end

--- Shortcut button / ALT+B: open the window, or close it when it is already open.
---@param player LuaPlayer
local function toggle_window(player)
    if (gui.is_open(player)) then
        gui.force_close(player)
    else
        show_window(player)
    end
end

script.on_event(defines.events.on_lua_shortcut, function(e)
    if (e.prototype_name == "bottleneck-calc-extreme-shortcut") then
        toggle_window(game.get_player(e.player_index) --[[@as LuaPlayer]])
    end
end)

script.on_event("bottleneck-calc-extreme-custom-input", function(e)
    toggle_window(game.get_player(e.player_index) --[[@as LuaPlayer]])
end)

--- The window's tool button: put the selection tool in the cursor.
gui.callbacks.pick_tool = function(player)
    if (player.clear_cursor()) then
        player.cursor_stack.set_stack({ name = TOOL })
    end
end

---@param e EventData.on_player_selected_area | EventData.on_player_alt_selected_area | EventData.on_player_reverse_selected_area | EventData.on_player_alt_reverse_selected_area
local function on_player_selected_area(e)
    if (e.item ~= TOOL) then
        return
    end
    local player = game.get_player(e.player_index) ---@cast player -nil
    local s = gui.get_storage(player)
    if (s.built) then
        -- the targets can't change while solving: cancel or wait first
        player.create_local_flying_text({ text = { "gui.bottleneck-calc-extreme-busy" }, create_at_cursor = true })
        return
    end
    local remove = e.name == defines.events.on_player_reverse_selected_area
        or e.name == defines.events.on_player_alt_reverse_selected_area

    -- targets live on one surface: selecting on another one starts over there
    local changed, switched = false, false
    if (s.surface_index ~= e.surface.index) then
        if (remove) then
            return
        end
        changed = next(s.targets) ~= nil
        switched = true
        s.targets = {}
        s.speeds = {}
        s.pending_speeds = nil
        s.surface_index = e.surface.index
    end

    for _, entity in ipairs(e.entities) do
        local id = entity.unit_number
        if (id) then
            if (remove and s.targets[id]) then
                s.targets[id] = nil
                changed = true
            elseif (not remove and not s.targets[id]) then
                s.targets[id] = entity
                changed = true
            end
        end
    end

    if (changed and switched) then
        run_scan(player) -- another surface: starting over
    elseif (changed) then
        targets_changed(player)
    else
        show_window(player)
    end
end

script.on_event({
    defines.events.on_player_selected_area,
    defines.events.on_player_alt_selected_area,
    defines.events.on_player_reverse_selected_area,
    defines.events.on_player_alt_reverse_selected_area,
}, on_player_selected_area)

-- names in each player's language for the Items pane's search (scripts/search.lua)
script.on_event(defines.events.on_string_translated, search.on_string_translated)
script.on_event({ defines.events.on_player_joined_game, defines.events.on_player_locale_changed }, function(e)
    search.on_player_joined_game(e)
    -- a craft count mark for the item report's Downstream section (single player: on_tick)
    if (e.name == defines.events.on_player_joined_game) then
        detail.mark_all()
    end
end)

--- A craft count mark is due on loading into the game (not in storage: each load starts with it).
local load_mark_pending = true

script.on_event(defines.events.on_tick, function(e)
    search.on_tick(e)
    if (not storage.players) then
        return
    end
    -- craft counts for the item report's Downstream section: once on loading a single-player
    -- game (multiplayer: on_player_joined_game, so every peer does the same)
    if (load_mark_pending) then
        load_mark_pending = false
        if (not game.is_multiplayer()) then
            detail.mark_all()
        end
    end
    for player_index, s in pairs(storage.players) do
        -- the window grew from the small "working it out" box: center it again (a tick later,
        -- once its new size is known)
        if (s.recenter and s.recenter < e.tick) then
            s.recenter = nil
            if (s.gui and s.gui.wnd_main and s.gui.wnd_main.valid) then
                s.gui.wnd_main.force_auto_center()
            end
        end
        -- everything waits while the window is closed, and carries on where it was when it opens
        local owner = game.get_player(player_index)
        if (owner and owner.valid and not gui.is_open(owner)) then
            goto continue
        end
        local built = s.built
        if (built) then
            local player = game.get_player(player_index)
            local surface = s.scan and game.get_surface(s.scan.surface_index)
            if (not player or not player.valid or not s.scan or not surface) then
                s.built = nil
            elseif (not lp.step(built.lp, setting(player, "work-per-tick") --[[@as integer]])) then
                local wr = built.warm_refresh
                if (wr and built.cold_work and built.lp.work - wr.work0 > model.WARM_WORK_SHARE * built.cold_work) then
                    -- continuing takes too long: from scratch after all
                    s.built = nil
                    start_solve(player)
                    s.refresh_how = "warm gave up (work)"
                elseif (e.tick % 2 == 0) then
                    gui.update_progress(player, progress_caption(built))
                end
            elseif (built.warm_refresh and built.lp.status ~= "optimal") then
                s.built = nil
                start_solve(player)
                s.refresh_how = "warm gave up (" .. tostring(built.lp.status) .. ")"
            elseif (not built.capped and built.lp.status == "optimal"
                    and model.cap_supplies(built, player.force --[[@as LuaForce]], surface)) then
                -- solved: now with the supplies capped, solved again from there
            else
                s.built = nil
                s.solved = built
                built.warm = nil
                built.warm_refresh = nil
                if (built.cold) then
                    -- the yardstick for how long a warm Refresh may take
                    built.cold_work = built.lp.work
                    s.cold_work_ref = built.lp.work
                    built.cold = nil
                    built.warm_chain = 0
                end
                s.result = model.results(built, s.scan, s.speeds)
                gui.render(player, s.result)
            end
        end
        local pj = s.proj_job
        if (pj and not s.built and s.projects_open) then
            local player = game.get_player(player_index)
            if (not player or not player.valid or pj.result ~= s.result or pj.built ~= s.solved or not s.scan) then
                s.proj_job = nil
                if (player and player.valid) then
                    gui.update_prod(player) -- no longer waiting
                end
            elseif (model.whatif_step(pj, s.solved, s.scan, setting(player, "work-per-tick") --[[@as integer]])) then
                s.proj_job = nil
                s.result.projects = model.whatif_finish(pj, s.solved, s.scan, s.result)
                gui.render(player, s.result)
            elseif (e.tick % 10 == 0 or pj.phase == "test" and pj.k == 1) then
                gui.update_projects(player)
            end
        end
        -- craft counts while the window is open but Downstream isn't (open, its jobs read them)
        if (e.tick % 60 == 0 and s.scan and not (s.detail_item and gui.section_open(s, "down"))
                and detail.mark_age(s.scan.surface_index) >= detail.MARK_EVERY) then
            detail.mark_crafts(s.scan)
        end
        -- the report's Productivity section, a little each tick; it waits while projects are tried
        local job = s.prod_job
        if (job and job.phase ~= "done" and not gui.projects_running(s) and gui.section_open(s, "prod")) then
            if (job.result ~= s.result or job.id ~= s.detail_item) then
                s.prod_job = nil
            elseif (detail.productivity_step(job, detail.PROD_WORK_PER_TICK)) then
                local player = game.get_player(player_index)
                if (player and player.valid) then
                    gui.update_prod(player)
                end
            end
        end
        -- then its Downstream section, the same way
        local down = s.down_job
        if (down and down.phase == "done" and down.first_at and gui.section_open(s, "down")
                and down.result == s.result and down.id == s.detail_item and s.scan) then
            -- waiting for its first count: on time, start again; meanwhile the time left in its note
            local player = game.get_player(player_index)
            if (player and player.valid and e.tick >= down.first_at) then
                s.down_job = detail.downstream_start(s.scan, s.result, down.id, player.force)
                gui.update_down(player)
            elseif (player and player.valid and e.tick % 60 == 0) then
                gui.update_down_wait(player)
            end
            down = s.down_job
        end
        if (down and down.phase ~= "done" and not gui.projects_running(s) and gui.section_open(s, "down")
                and not (s.prod_job and s.prod_job.phase ~= "done" and gui.section_open(s, "prod"))) then
            if (down.result ~= s.result or down.id ~= s.detail_item) then
                s.down_job = nil
            elseif (detail.productivity_step(down, detail.PROD_WORK_PER_TICK)) then
                local player = game.get_player(player_index)
                if (player and player.valid) then
                    gui.update_down(player)
                end
            end
        end
        ::continue::
    end
end)

-- Pipette over an item, fluid or building in the window works like the game's smart pipette:
-- the item from your inventory if you have it, otherwise a ghost (fluids: whatever the game
-- picks for that fluid).
script.on_event("bottleneck-calc-extreme-pipette", function(e)
    local element = e.element
    if (not element or not element.valid) then
        return
    end
    local target = element.tags.bce_pipette --[[@as { type: string, name: string }?]]
    if (not target or not target.name) then
        return
    end
    local player = game.get_player(e.player_index)
    if (not player) then
        return
    end
    if (target.type == "fluid") then
        local fluid = prototypes.fluid[target.name]
        if (fluid) then
            player.pipette(fluid, nil, true)
        end
        return
    end
    local item
    if (target.type == "entity") then
        local entity = prototypes.entity[target.name]
        local places = entity and entity.items_to_place_this
        item = places and places[1] and prototypes.item[places[1].name]
    else
        item = prototypes.item[target.name]
    end
    if (item) then
        player.pipette(item, nil, true)
    end
end)

entity_tracker.on_unit_number_changed(function(event)
    if (not storage.players) then
        return
    end
    for _, s in pairs(storage.players) do
        if (s.targets and s.targets[event.from_unit_number]) then
            s.targets[event.from_unit_number] = nil
            s.targets[event.entity.unit_number] = event.entity
        end
    end
end)

-- Synchronous analysis for other mods and scripted tests: plain tables, no prototypes.
remote.add_interface("bottleneck-calc-extreme", {
    --- Number of buildings on the surface that consume an item (what "add consumers" would add).
    count_consumers = function(surface_index, force_name, item)
        local scan = model.scan(game.get_surface(surface_index), game.forces[force_name], {}, true)
        local n = 0
        for _, row in ipairs(scan.rows) do
            for _, a in ipairs(row.amounts) do
                if (a.amount < 0 and a.node.type == "item" and a.node.item.name == item) then
                    for _, entity in ipairs(row.entities) do
                        if (entity.valid) then n = n + 1 end
                    end
                    break
                end
            end
        end
        return n
    end,
    ---@param surface_index integer
    ---@param force_name string
    ---@param target_unit_numbers integer[]
    ---@param overrides table<string, string>? node id -> "ignored"
    ---@param use_analyzer boolean?
    ---@param track_steam boolean? false: steam is unlimited (the window always counts it)
    ---@param speeds table<string, number>? part of a target row key -> speed
    analyze = function(surface_index, force_name, target_unit_numbers, overrides, use_analyzer, track_steam, speeds)
        local surface = game.get_surface(surface_index)
        local force = game.forces[force_name]
        if (not surface or not force) then
            return nil
        end
        local ids = {}
        for _, unit_number in pairs(target_unit_numbers) do
            ids[unit_number] = true
        end
        local scan = model.scan(surface, force, ids, use_analyzer ~= false)
        local by_key = {}
        for _, row in ipairs(scan.rows) do
            for pattern, speed in pairs(speeds or {}) do
                if (row.is_target and string.find(row.key, pattern, 1, true)) then
                    by_key[row.key] = speed
                end
            end
        end
        local built = model.build(scan, overrides or {}, track_steam ~= false, by_key)
        if (built.n_targets == 0) then
            return nil
        end
        while (not lp.step(built.lp, 1e12)) do
        end
        if (built.lp.status == "optimal" and model.cap_supplies(built, force, surface)) then
            while (not lp.step(built.lp, 1e12)) do
            end
        end
        local result = model.results(built, scan, by_key)
        local items = {}
        for _, e in ipairs(result.items) do
            items[#items + 1] = { id = e.id, mode = e.mode, needed = e.needed, made = e.made, capacity = e.capacity,
                coverage = e.coverage }
        end
        local targets = {}
        for _, t in ipairs(result.targets) do
            targets[#targets + 1] = { key = t.row.key, count = t.row.count_max, speed = t.speed, reached = t.reached }
        end
        return {
            status = result.status,
            iterations = built.lp.iterations,
            work = built.lp.work,
            n_constraints = built.n_constraints,
            n_columns = built.lp.N,
            items = items,
            targets = targets,
            chain_buildings = result.chain_buildings,
            scanned_entities = result.scanned_entities,
        }
    end,
})

-- milestones after which a Refresh starts from scratch
script.on_event({
    defines.events.on_research_finished,
    defines.events.on_research_reversed,
    defines.events.on_technology_effects_reset,
    defines.events.on_force_reset,
    defines.events.on_forces_merged,
    defines.events.on_surface_cleared,
}, bump_cold_epoch)

script.on_event(defines.events.on_runtime_mod_setting_changed, function(e)
    -- this mod's own settings don't change what the factory makes (the analyzer one is checked
    -- by model.warm_build)
    if (string.sub(e.setting, 1, 24) ~= "bottleneck-calc-extreme-") then
        bump_cold_epoch()
    end
end)

script.on_configuration_changed(function()
    bump_cold_epoch()
    search.on_configuration_changed()
    if (storage.players) then
        for _, player in pairs(game.players) do
            gui.force_close(player)
        end
        -- scans hold prototypes and node ids that may be stale after mod changes
        for _, s in pairs(storage.players) do
            s.scan, s.built, s.solved, s.result, s.gui, s.prod_job, s.proj_job, s.down_job = nil, nil, nil, nil, nil, nil, nil, nil
            s.make_more, s.void_section = nil, nil
            -- without a scan a stopped window would show no targets: scan again on open
            s.stopped = nil
            -- left over from 0.1.x
            s.plan, s.tplan, s.refine, s.must_run, s.pending_must = nil, nil, nil, nil, nil
            -- item overrides: "ignored" (unlimited; "free" was its old name) and "voidable"
            for id, mode in pairs(s.overrides or {}) do
                s.overrides[id] = (mode == "free" or mode == "ignored") and "ignored"
                    or (mode == "voidable" and "voidable") or nil
            end
        end
    end
end)
