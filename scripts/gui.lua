local flib_gui = require("__flib__.gui")
local api = require("__sw-rates-lib__.api-usage")
local detail = require("scripts.detail")
local model = require("scripts.model")
local search = require("scripts.search")

local gui = {
    events = {},
    ---@type { rescan: fun(player: LuaPlayer, cold: boolean?), reset: fun(player: LuaPlayer), remove_targets: fun(player: LuaPlayer, unit_numbers: integer[]), restore_targets: fun(player: LuaPlayer, entities: LuaEntity[]), apply_all: fun(player: LuaPlayer, speeds: table<string, number>, items: table<string, true>, targets: boolean), stop: fun(player: LuaPlayer), open_projects: fun(player: LuaPlayer), close_projects: fun(player: LuaPlayer), add_consumers: fun(player: LuaPlayer, type: string, name: string), pick_tool: fun(player: LuaPlayer) }
    callbacks = {},
}

local main_window_name = "bottleneck-calc-extreme_wnd_main"

---@class BCE.PlayerStorage
---@field gui? BCE.GuiElements
---@field is_pinned? true
---@field targets table<integer, LuaEntity>
---@field surface_index? integer
---@field scan? BCE.Scan
---@field built? table being solved
---@field solved? table
---@field cold_work_ref? number the solver work of the last solve from scratch: the progress bar's yardstick for the next
---@field scanned_targets? table<integer, LuaEntity> the targets the scan was made for; s.targets differing from it is a change waiting for Apply
---@field stopped? true the player stopped the last solve; Refresh starts again
---@field result? BCE.Result
---@field recenter? integer the window grew from the small "working it out" box at this tick: control.lua centers it again
---@field detail_closed? table<string, true> item report sections collapsed (help key: prod, down, goes-to)
---@field byproducts_open? table<string, true> scan row keys whose byproducts the item report shows in full
---@field down_job? table the item report's Downstream section being worked out (detail.downstream_start)
---@field proj_job? table projects being tried on the solved model (model.whatif_step); paused while their pane is closed
---@field projects_open? true the projects pane is shown (Recommend projects); they are only worked out while it is
---@field projects_details? true the projects pane shows each project's building changes with their numbers
---@field items_expanded? true the Items pane lists every item, past the "Maximum rows per section" setting
---@field items_search_open? true the Items pane's search box is shown
---@field items_filter? string what is typed in it: only items whose name contains it are listed
---@field void_changes? table<string, string|false> voidable switches that took effect at once ("Restrict voiding" unchecked): node id -> its override before (false: none). Apply redraws the Items pane so they move sections; undo takes them back
---@field make_more? { result: BCE.Result, index: table<string, integer[]>?, tips: table<string, LocalisedString|false>, short: table<string, true> } "Make more with" tooltips of one result (make_more_of): built once per item and kept until a new result
---@field void_section? table<string, true> items listed under Voidable, fixed at each full render (gui.render) so a right-click doesn't move rows
---@field detail_item? string node id of the item report shown under the targets
---@field detail_missing? { type: string, name: string } picked for the report, but not on the surface
---@field detail_history? { list: { id: string?, missing: { type: string, name: string }? }[], pos: integer } reports viewed, for back and forward
---@field jump? { ri: integer, i: integer } last building jumped to from the item report
---@field highlights? LuaRenderObject[] green boxes around the buildings jumped to
---@field overrides table<string, string>
---@field pending_items? table<string, string|false> items right-clicked, waiting for the Items pane's Apply: node id -> its new override ("ignored" | "voidable"), false: counted
---@field speeds table<string, number>
---@field no_void? true "Restrict voiding" is checked: only some items may be made faster than they are used
---@field ignore_close_tick? integer

---@class BCE.GuiElements
---@field wnd_main LuaGuiElement
---@field button_pin LuaGuiElement
---@field button_close LuaGuiElement
---@field label_status LuaGuiElement
---@field table_items LuaGuiElement?
---@field table_targets LuaGuiElement
---@field table_detail LuaGuiElement
---@field scroll_detail LuaGuiElement?
---@field button_detail_back LuaGuiElement?
---@field button_detail_forward LuaGuiElement?
---@field button_detail_refresh LuaGuiElement?
---@field button_detail_close LuaGuiElement?
---@field button_stop LuaGuiElement
---@field pane_items LuaGuiElement
---@field flow_left LuaGuiElement the left column (items, projects)
---@field pane_targets LuaGuiElement
---@field pane_detail LuaGuiElement
---@field pane_projects LuaGuiElement
---@field table_projects LuaGuiElement
---@field button_recommend_projects LuaGuiElement
---@field button_items_undo LuaGuiElement
---@field button_items_apply LuaGuiElement
---@field button_projects_close LuaGuiElement
---@field button_projects_details LuaGuiElement
---@field button_items_expand LuaGuiElement
---@field button_items_search LuaGuiElement
---@field textfield_items_search LuaGuiElement
---@field flow_right LuaGuiElement
---@field button_pick_tool LuaGuiElement?
---@field button_add_consumers LuaGuiElement
---@field label_add_consumers LuaGuiElement
---@field targets_locked boolean? the targets were drawn read-only, for a solve in progress

--- Whether projects are being tried right now (a search paused by closing their pane is not).
---@param s BCE.PlayerStorage
---@return boolean
function gui.projects_running(s)
    return s.proj_job ~= nil and s.projects_open == true
end

---@param player LuaPlayer
---@return BCE.PlayerStorage
function gui.get_storage(player)
    if (not storage.players) then
        storage.players = {}
    end
    local s = storage.players[player.index]
    if (not s) then
        -- Productivity and Downstream start collapsed: they take a while to work out
        s = { detail_closed = { prod = true, down = true } }
        storage.players[player.index] = s
    end
    s.overrides = s.overrides or {}
    s.targets = s.targets or {}
    s.speeds = s.speeds or {}
    return s
end

--- Target changes waiting for Apply: buildings added since the scan, and whether any were removed.
---@param s BCE.PlayerStorage
---@return integer added
---@return boolean removed
local function target_changes(s)
    local scanned = s.scanned_targets or {}
    local added = 0
    for id in pairs(s.targets) do
        if (not scanned[id]) then
            added = added + 1
        end
    end
    for id in pairs(scanned) do
        if (not s.targets[id]) then
            return added, true
        end
    end
    return added, false
end

---@param s BCE.PlayerStorage
---@return boolean
local function targets_dirty(s)
    local added, removed = target_changes(s)
    return added > 0 or removed
end

--- How many of a target group's buildings are still targets (fewer: removed, waiting for Apply).
---@param s BCE.PlayerStorage
---@param row BCE.Row
local function row_remaining(s, row)
    local n = 0
    for _, id in ipairs(row.entity_ids) do
        if (s.targets[id]) then
            n = n + 1
        end
    end
    return n
end

---@param player LuaPlayer
local function close_main_window(player)
    local window = player.gui.screen[main_window_name]
    if (window) then
        window.destroy()
    end
    gui.get_storage(player).gui = nil
end

---@param player LuaPlayer
---@return boolean
function gui.is_open(player)
    local window = player.gui.screen[main_window_name]
    return window ~= nil and window.valid
end

---@param player LuaPlayer
function gui.force_close(player)
    close_main_window(player)
end

---@param e EventData.on_gui_closed
local function on_window_closed(e)
    local player = game.get_player(e.player_index) ---@cast player -nil
    local s = gui.get_storage(player)
    if (s.is_pinned or s.ignore_close_tick == e.tick) then
        return
    end
    close_main_window(player)
end

---@param e EventData.on_gui_click
local function on_pin_button_click(e)
    local player = game.get_player(e.player_index) ---@cast player -nil
    local s = gui.get_storage(player)
    if (not s.gui) then
        return
    end
    -- Pinned = compact view: rebuild the window in the other layout, keeping its position.
    s.is_pinned = (not s.is_pinned) or nil
    local old = s.gui.wnd_main
    local location = old.valid and old.location
    local caption = s.gui.label_status.valid and s.gui.label_status.caption or ""
    close_main_window(player)
    if (s.result and not s.built) then
        gui.render(player, s.result)
    else
        gui.show_progress(player, caption)
    end
    if (location and s.gui) then
        s.gui.wnd_main.location = location
    end
end

---@param e EventData.on_gui_click
local function on_close_button_click(e)
    close_main_window(game.get_player(e.player_index) --[[@as LuaPlayer]])
end

---@param e EventData.on_gui_click
local function on_rescan_button_click(e)
    -- Ctrl+click: from scratch, never warm (undocumented: for timing cold Refreshes)
    gui.callbacks.rescan(game.get_player(e.player_index) --[[@as LuaPlayer]], e.control)
end

---@param e EventData.on_gui_click
local function on_pick_tool_click(e)
    local player = game.get_player(e.player_index) --[[@as LuaPlayer]]
    if (gui.get_storage(player).built) then
        return -- hidden while solving; this is only a safeguard
    end
    gui.callbacks.pick_tool(player)
end

---@param e EventData.on_gui_click
local function on_reset_button_click(e)
    gui.callbacks.reset(game.get_player(e.player_index) --[[@as LuaPlayer]])
end

---@param e EventData.on_gui_click
local function on_stop_button_click(e)
    gui.callbacks.stop(game.get_player(e.player_index) --[[@as LuaPlayer]])
end

---@param e EventData.on_gui_click
local function on_recommend_projects_click(e)
    gui.callbacks.open_projects(game.get_player(e.player_index) --[[@as LuaPlayer]])
end

local draw_items ---@type fun(player: LuaPlayer, s: BCE.PlayerStorage, result: BCE.Result)

--- The search box's look: shown with an orange button while open, as in the train overview.
---@param s BCE.PlayerStorage
local function update_items_search(s)
    local ui = s.gui
    if (not (ui and ui.wnd_main.valid and ui.button_items_search)) then
        return
    end
    local open = s.items_search_open == true
    ui.textfield_items_search.visible = open
    ui.button_items_search.style = open and "flib_selected_frame_action_button" or "frame_action_button"
end

---@param e EventData.on_gui_click
local function on_items_search_click(e)
    local player = game.get_player(e.player_index) --[[@as LuaPlayer]]
    local s = gui.get_storage(player)
    s.items_search_open = (not s.items_search_open) or nil
    update_items_search(s)
    local field = s.gui.textfield_items_search
    if (s.items_search_open) then
        field.focus()
        field.select_all()
    elseif (s.items_filter) then
        -- closing the search shows every item again
        s.items_filter = nil
        field.text = ""
        if (s.result and not s.built) then
            draw_items(player, s, s.result)
        end
    end
end

---@param e EventData.on_gui_text_changed
local function on_items_search_changed(e)
    local player = game.get_player(e.player_index) --[[@as LuaPlayer]]
    local s = gui.get_storage(player)
    local text = string.lower(e.element.text):gsub("^%s+", ""):gsub("%s+$", "")
    local filter = text ~= "" and text or nil
    if (filter == s.items_filter) then
        return
    end
    s.items_filter = filter
    if (s.result and not s.built) then
        draw_items(player, s, s.result)
    end
end

---@param e EventData.on_gui_click
local function on_items_expand_click(e)
    local player = game.get_player(e.player_index) --[[@as LuaPlayer]]
    local s = gui.get_storage(player)
    s.items_expanded = (not s.items_expanded) or nil
    if (s.result and not s.built) then
        draw_items(player, s, s.result)
    end
end

---@param e EventData.on_gui_click
local function on_projects_details_click(e)
    local player = game.get_player(e.player_index) --[[@as LuaPlayer]]
    local s = gui.get_storage(player)
    s.projects_details = (not s.projects_details) or nil
    gui.update_projects(player)
end

---@param e EventData.on_gui_click
local function on_projects_close_click(e)
    gui.callbacks.close_projects(game.get_player(e.player_index) --[[@as LuaPlayer]])
end

--- What a signal slot holds, if it is an item or a fluid (a ghost or an item in the cursor, or
--- one picked). Virtual signals and the rest: nil.
---@param value SignalID?
---@return string? type "item" | "fluid"
---@return string? name
---@return string? quality
local function signal_item(value)
    if (not value or not value.name) then
        return nil
    end
    local t = value.type or "item"
    if (t ~= "item" and t ~= "fluid") then
        return nil
    end
    local quality = value.quality
    if (type(quality) == "table") then
        quality = quality.name
    end
    return t, value.name, quality
end

--- An item or fluid dropped on the "add consumers" slot: every building using it becomes a target.
---@param e EventData.on_gui_elem_changed
local function on_consumers_elem_changed(e)
    local t, name = signal_item(e.element.elem_value --[[@as SignalID?]])
    e.element.elem_value = nil
    local player = game.get_player(e.player_index) --[[@as LuaPlayer]]
    if (gui.get_storage(player).built) then
        return -- hidden while solving; this is only a safeguard
    end
    if (t and name) then
        gui.callbacks.add_consumers(player, t, name)
    end
end

--- "Restrict voiding" of the results being drawn (gui.render), for the item icons.
local render_no_void = false
--- The Items pane is expanded (gui.render): every item, no rows cut off.
local render_all_rows = false
--- The player storage draw_items is drawing for (its item icons read their Make more tooltips).
local render_s = nil ---@type BCE.PlayerStorage?
--- The search box cuts the Items pane's lists (draw_items).
local render_filtered = false
--- The "Restrict voiding" checkbox's state, until the first section title of draw_items takes it.
local render_checkbox = nil ---@type boolean?

--- An item's override as the results have it: "ignored" (unlimited), "voidable" or nil (counted).
---@param e BCE.Item
---@return string?
local function item_override(e)
    if (e.mode ~= "counted") then
        return "ignored"
    end
    return e.void == "override" and "voidable" or nil
end

--- Where a right-click takes an item: counted, then voidable (with "Restrict voiding" on, for an
--- item that may not be voided otherwise), then unlimited, then counted again.
---@param e BCE.Item
---@param from string|false|nil its override now (false or nil: counted)
---@param no_void boolean
---@return string|false
local function next_override(e, from, no_void)
    if (from == "ignored") then
        return false
    end
    -- offered with "Restrict voiding" off too: when it is on, blocked items aren't listed to right-click
    if (not from and e.void ~= "default") then
        return "voidable"
    end
    return "ignored"
end

--- Style and tooltip of an item icon a right-click switches: grey counted, blue voidable, green
--- unlimited, yellow while a switch waits for Apply.
---@param e BCE.Item
---@param own LocalisedString? the item's own tooltip
---@param pending string|false|nil its override once applied (nil: nothing waiting)
---@param no_void boolean "Restrict voiding" is on
---@param more LocalisedString? its "Make more with" (make_more_of)
---@return string style
---@return LocalisedString tooltip
local function item_button_look(e, own, pending, no_void, more)
    local cur = item_override(e)
    local style, text
    -- what it is now: voidable because you marked it, or anyway (and why)
    local heading = (cur == "voidable" and { "gui.bottleneck-calc-extreme-item-voidable" })
        or (e.void == "default" and cur ~= "ignored" and { "gui.bottleneck-calc-extreme-item-voidable-" .. (e.void_why or "other") })
        or nil
    if (pending ~= nil) then
        style = "flib_slot_button_yellow"
        local nxt = next_override(e, pending, no_void)
        local next_key = ((nxt or nil) == cur and "item-next-keep") or (nxt == "ignored" and "item-next-unlimited")
            or (nxt == "voidable" and "item-next-voidable") or "item-next-count"
        local key = (pending == "ignored" and "item-pending-unlimited") or (pending == "voidable" and "item-pending-voidable")
            or "item-pending-count"
        text = { "", { "gui.bottleneck-calc-extreme-" .. key }, " ",
            { "gui.bottleneck-calc-extreme-item-pending-next", { "gui.bottleneck-calc-extreme-" .. next_key } } }
    else
        style = (cur == "ignored" and "flib_slot_button_green") or (cur == "voidable" and "flib_slot_button_blue")
            or "flib_slot_button_default"
        local nxt = next_override(e, cur, no_void)
        local key = (nxt == "ignored" and "item-click-unlimited") or (nxt == "voidable" and "item-click-voidable")
            or "item-click-count"
        -- allowing voiding waits for Apply only when it changes the report (box unchecked)
        local hint = nxt == "voidable" and { no_void and "gui.bottleneck-calc-extreme-item-click-apply-hint"
            or "gui.bottleneck-calc-extreme-item-click-now" } or ""
        text = { "", { "gui.bottleneck-calc-extreme-" .. key }, nxt == "voidable" and " " or "", hint }
    end
    return style, { "", own or "", (own and "\n\n" or ""), heading or "", heading and "\n" or "",
        more or "", more and "\n\n" or "", text, "\n", { "gui.bottleneck-calc-extreme-item-right-click" } }
end

--- Rows a Make more tooltip lists before "and N more".
local MAKE_MORE_ROWS = 8

--- A short item's "Make more with": every building group making it that the plan adds buildings
--- to (the item report's "new" column), and how many other groups make it without help.
---@param s BCE.PlayerStorage
---@param cache table s.make_more
---@param id string
---@return LocalisedString?
local function make_more_tooltip(s, cache, id)
    local result = cache.result
    local rows = s.scan and s.scan.rows
    if (not (rows and result.row_x and result.row_extra)) then
        return nil
    end
    -- item -> the plan's groups making it: one pass over the groups per result, on first use
    local index = cache.index
    if (not index) then
        index = {}
        for ri, _ in pairs(result.row_x) do
            local row = rows[ri]
            if (row and not row.is_target) then
                for _, a in ipairs(row.amounts) do
                    if (a.amount > 0) then
                        local list = index[a.id]
                        if (not list) then
                            list = {}
                            index[a.id] = list
                        end
                        list[#list + 1] = ri
                    end
                end
            end
        end
        cache.index = index
    end
    local adds, others = {}, 0
    for _, ri in ipairs(index[id] or {}) do
        local x = result.row_extra[ri]
        if (x and x > 1e-3) then
            adds[#adds + 1] = { row = rows[ri], x = x, ri = ri }
        else
            others = others + 1
        end
    end
    if (#adds == 0) then
        return nil
    end
    table.sort(adds, function(a, b)
        if (a.x ~= b.x) then return a.x > b.x end
        return a.ri < b.ri
    end)
    local lines = { "", { "gui.bottleneck-calc-extreme-make-more" } }
    for k, add in ipairs(adds) do
        if (k > MAKE_MORE_ROWS) then
            lines[#lines + 1] = { "", "\n", { "gui.bottleneck-calc-extreme-make-more-rest", tostring(#adds - MAKE_MORE_ROWS) } }
            break
        end
        local conf = add.row.conf
        if (conf and conf.type == "meta" and conf.children and conf.children[1]) then
            conf = conf.children[1]
        end
        local recipe, resource, entity = conf and conf.recipe, conf and conf.resource, conf and conf.entity
        local icon = (recipe and "[recipe=" .. recipe.name .. "]") or (resource and "[entity=" .. resource.name .. "]") or ""
        local building = entity and ("[entity=" .. entity.name .. "]") or ""
        local name = (recipe and recipe.localised_name) or (resource and resource.localised_name)
            or (entity and entity.localised_name) or "?"
        lines[#lines + 1] = { "", "\n", icon, " ", building, " ", name, string.format(", +%.1f", add.x) }
    end
    if (others > 0) then
        lines[#lines + 1] = { "", "\n", { "gui.bottleneck-calc-extreme-make-more-others", tostring(others) } }
    end
    return lines
end

--- A short item's "Make more with", built the first time its icon is drawn (only rows that get
--- drawn, so not past the row limit or the search) and kept for this result: search, expand and
--- right-clicks redraw from the cache. Factorio has no event for a tooltip being shown.
---@param s BCE.PlayerStorage?
---@param e BCE.Item
---@return LocalisedString?
local function make_more_of(s, e)
    local cache = s and s.make_more
    if (not (cache and cache.short[e.id])) then
        return nil
    end
    local tip = cache.tips[e.id]
    if (tip == nil) then
        tip = make_more_tooltip(s --[[@as BCE.PlayerStorage]], cache, e.id) or false
        cache.tips[e.id] = tip
    end
    return tip or nil
end

--- The item's own tooltip, as its icon gets it.
---@param e BCE.Item
---@return LocalisedString?
local function item_own_tooltip(e)
    local data = api.gui.gui_button_and_text(api.node.gui_default(e.node), nil)
    local tip = data.button and data.button.tooltip
    return tip ~= "" and tip or nil
end

--- Shows the Items pane's undo and Apply buttons while item switches wait, and not while solving.
---@param s BCE.PlayerStorage
local function update_items_apply_buttons(s)
    local ui = s.gui
    if (not (ui and ui.wnd_main.valid and ui.button_items_apply)) then
        return
    end
    local waiting = (s.pending_items ~= nil or s.void_changes ~= nil) and s.built == nil
    ui.button_items_apply.visible = waiting
    ui.button_items_undo.visible = waiting
    -- the compact title bar has no room for both: Recommend projects steps aside meanwhile
    ui.button_recommend_projects.visible = not s.projects_open and s.solved ~= nil
        and not (waiting and s.is_pinned) and s.solved.lp.status == "optimal"
end

--- Item icons: click shows its report under the targets; right-click marks the item for its next
--- state (next_override), which waits for the Items pane's Apply (right-clicking on through the
--- states back to the one it has takes the mark off).
---@param e EventData.on_gui_click
local function on_item_button_click(e)
    local node_id = e.element.tags.node_id --[[@as string?]]
    if (not node_id) then
        return
    end
    local player = game.get_player(e.player_index) --[[@as LuaPlayer]]
    local s = gui.get_storage(player)
    if (e.button == defines.mouse_button_type.left) then
        gui.show_item_detail(player, node_id)
    elseif (e.button == defines.mouse_button_type.right and e.element.tags.can_toggle
        and not s.built and s.result) then
        -- not while solving (the last results stay visible while a speed change is worked out)
        local item
        for _, it in ipairs(s.result.items) do
            if (it.id == node_id) then
                item = it
                break
            end
        end
        if (not item) then
            return
        end
        local no_void = s.result.no_void == true
        local pending = s.pending_items or {}
        local cur = item_override(item)
        local from = pending[node_id]
        if (from == nil) then
            from = cur
        end
        local nxt = next_override(item, from, no_void)
        if (not no_void and nxt ~= "ignored" and cur ~= "ignored") then
            -- With "Restrict voiding" unchecked, counted and voidable give the same report: the
            -- switch takes effect right away (the next Refresh starts from it). Apply and undo
            -- still show: Apply moves the item to its section, undo takes the switch back.
            local changes = s.void_changes or {}
            if (changes[node_id] == nil) then
                changes[node_id] = cur or false
            elseif ((changes[node_id] or nil) == (nxt or nil)) then
                changes[node_id] = nil
            end
            s.void_changes = next(changes) and changes or nil
            s.overrides[node_id] = nxt or nil
            item.void = (nxt == "voidable" and "override") or (item.void ~= "override" and item.void) or nil
            pending[node_id] = nil
        elseif ((nxt or nil) == cur) then
            pending[node_id] = nil
        else
            pending[node_id] = nxt
        end
        s.pending_items = next(pending) and pending or nil
        -- restyled in place: drawing the items again would scroll the list back to the top
        e.element.style, e.element.tooltip = item_button_look(item, item_own_tooltip(item), pending[node_id], no_void,
            make_more_of(s, item))
        update_items_apply_buttons(s)
    end
end

--- Restyles the item icons in a list of elements and everything under them (after undo).
---@param elem LuaGuiElement
---@param by_id table<string, BCE.Item>
---@param no_void boolean "Restrict voiding" was on for these results
---@param s BCE.PlayerStorage
local function restyle_item_icons(elem, by_id, no_void, s)
    for _, child in ipairs(elem.children) do
        local id = child.type == "sprite-button" and child.tags.can_toggle and child.tags.node_id
        local item = id and by_id[id --[[@as string]]]
        if (item) then
            child.style, child.tooltip = item_button_look(item, item_own_tooltip(item), nil, no_void, make_more_of(s, item))
        elseif (#child.children > 0) then
            restyle_item_icons(child, by_id, no_void, s)
        end
    end
end

--- The Items pane's undo button: take the marks off every item waiting for Apply.
---@param e EventData.on_gui_click
local function on_items_undo_click(e)
    local player = game.get_player(e.player_index) ---@cast player -nil
    local s = gui.get_storage(player)
    local pending, changes = s.pending_items, s.void_changes
    s.pending_items, s.void_changes = nil, nil
    update_items_apply_buttons(s)
    -- voidable switches that took effect at once go back too
    for id, before in pairs(changes or {}) do
        s.overrides[id] = before or nil
    end
    local ti = s.gui and s.gui.table_items
    if ((pending or changes) and s.result and ti and ti.valid) then
        local by_id = {}
        for _, item in ipairs(s.result.items) do
            local before = changes and changes[item.id]
            if (before ~= nil) then
                item.void = (before == "voidable" and "override") or (item.void ~= "override" and item.void) or nil
            end
            if ((pending and pending[item.id] ~= nil) or before ~= nil) then
                by_id[item.id] = item
            end
        end
        restyle_item_icons(ti, by_id, s.result.no_void == true, s)
    end
end

--- Target building icons: click removes those buildings from the targets.
---@param e EventData.on_gui_click
local function on_building_button_click(e)
    local player = game.get_player(e.player_index) ---@cast player -nil
    local s = gui.get_storage(player)
    local key = e.element.tags.row_key --[[@as string?]]
    if (not key or not s.scan or s.built or not e.element.tags.removable or e.button ~= defines.mouse_button_type.left) then
        return
    end
    -- waits for Apply; clicking a removed group again brings it back
    for _, r in ipairs(s.scan.rows) do
        if (r.key == key and r.is_target) then
            if (row_remaining(s, r) == 0) then
                gui.callbacks.restore_targets(player, r.entities)
            else
                gui.callbacks.remove_targets(player, r.entity_ids)
            end
            return
        end
    end
end

--- Speeds a target group can be set to, in percent: one slider notch each.
local SPEED_STEPS = { 0, 10, 20, 30, 40, 50, 60, 80, 100, 150, 200 }

--- Slider notch closest to a speed.
---@param speed number 1 = 100%
---@return integer
local function speed_step(speed)
    local best, best_d = 1, math.huge
    for i, pct in ipairs(SPEED_STEPS) do
        local d = math.abs(pct - speed * 100)
        if (d < best_d) then
            best, best_d = i, d
        end
    end
    return best
end

---@param speed number
---@param pending boolean? not applied yet
local function speed_caption(speed, pending)
    local text = string.format("%d%%", math.floor(speed * 100 + 0.5))
    return pending and ("[color=yellow]" .. text .. "[/color]") or text
end

---@param s BCE.PlayerStorage
local function update_apply_button(s)
    local tf = s.gui and s.gui.table_targets
    if (not (tf and tf.valid)) then
        return
    end
    local flow = tf.bce_apply_flow
    if (not (flow and flow.valid)) then
        return
    end
    -- Apply and Undo go together, shown only while something waits (Undo is never disabled:
    -- with nothing to undo, the two are hidden instead)
    flow.visible = s.pending_speeds ~= nil or targets_dirty(s)
end

--- A slider moved: show the Apply button, or hide it if the slider went back.
---@param s BCE.PlayerStorage
local function show_apply_button(s)
    update_apply_button(s)
end

--- Speed of a target group. Moving the slider only marks the new speed; the Apply button
--- works it out, so nothing starts while the player is still choosing.
---@param e EventData.on_gui_value_changed
local function on_speed_changed(e)
    local player = game.get_player(e.player_index) ---@cast player -nil
    local s = gui.get_storage(player)
    if (s.built) then
        return -- the slider is disabled while solving; this is only a safeguard
    end
    local key = e.element.tags.row_key --[[@as string]]
    local step = math.max(1, math.min(#SPEED_STEPS, math.floor(e.element.slider_value + 0.5)))
    local speed = SPEED_STEPS[step] / 100
    local current = s.speeds[key] or 1
    local pending = s.pending_speeds or {}
    if (math.abs(speed - current) < 1e-9) then
        pending[key] = nil
    else
        pending[key] = speed
    end
    s.pending_speeds = next(pending) and pending or nil
    local label = e.element.parent and e.element.parent.bce_speed_label
    if (label and label.valid) then
        label.caption = speed_caption(speed, pending[key] ~= nil)
    end
    show_apply_button(s)
end

--- The targets back to the ones last scanned, dropping changes waiting for Apply.
---@param s BCE.PlayerStorage
local function restore_scanned_targets(s)
    local old = s.targets
    s.targets = {}
    for id, entity in pairs(s.scanned_targets or {}) do
        -- (an older build kept only `true` here: then the entity still in the targets, if any).
        -- A LuaEntity is userdata, not a table: test for the old `true` instead.
        local ref = entity ~= true and entity or old[id]
        if (ref and ref ~= true and ref.valid) then
            s.targets[id] = ref
        end
    end
end

--- Drop every change waiting for Apply (target changes, speeds, right-clicked items), for a
--- Refresh. With no scan of targets yet, the targets are not changes
--- waiting for Apply (they start the scan right away), so they stay.
---@param s BCE.PlayerStorage
function gui.discard_pending(s)
    s.pending_speeds = nil
    s.pending_items = nil
    -- (voidable switches that took effect stay; the new report draws them in their sections)
    s.void_changes = nil
    if (s.scanned_targets and next(s.scanned_targets)) then
        restore_scanned_targets(s)
    end
end

--- Undo everything waiting for Apply: the sliders go back to the speeds worked out, and the
--- targets to the ones scanned.
---@param e EventData.on_gui_click
local function on_undo_changes_click(e)
    local player = game.get_player(e.player_index) ---@cast player -nil
    local s = gui.get_storage(player)
    if (s.built) then
        return -- the button is hidden while solving; this is only a safeguard
    end
    s.pending_speeds = nil
    restore_scanned_targets(s)
    gui.refresh_targets(player)
end

--- Both Apply buttons (the targets' and the Items pane's): everything waiting goes in at once,
--- whichever pane it was changed in: target changes, speeds and right-clicked items. Separate
--- calls would each start the solve over.
---@param e EventData.on_gui_click
local function on_apply_click(e)
    local player = game.get_player(e.player_index) ---@cast player -nil
    local s = gui.get_storage(player)
    if (s.built) then
        return -- the buttons are hidden while solving; this is only a safeguard
    end
    local speeds, items, targets = s.pending_speeds, s.pending_items, targets_dirty(s)
    local moved = s.void_changes ~= nil
    s.void_changes = nil
    if (not (speeds or items or targets)) then
        -- only voidable switches that took effect at once: draw the Items pane again, so they
        -- move to their sections (no new report needed)
        if (moved and s.result) then
            update_items_apply_buttons(s)
            gui.render(player, s.result)
        end
        return
    end
    s.pending_speeds, s.pending_items = nil, nil
    update_apply_button(s)
    update_items_apply_buttons(s)
    gui.callbacks.apply_all(player, speeds or {}, items or {}, targets)
end

--- With results the window takes this much of the screen's height and its panes stretch to fill
--- it; with only the targets showing (no results yet) it shrinks to fit them.
local WINDOW_HEIGHT_FRACTION = 0.85
--- The most of the window's height the projects pane takes, scrolling past that.
local PROJECTS_HEIGHT_FRACTION = 0.6

---@param player LuaPlayer
---@return number
local function get_max_height(player)
    return player.display_resolution.height / player.display_scale * WINDOW_HEIGHT_FRACTION
end

--- Whether a pane that stretches down to the bottom is showing.
---@param ui BCE.GuiElements
---@return boolean
local function has_fill_pane(ui)
    return ui.pane_items.visible or ui.pane_detail.visible or ui.pane_projects.visible
end

---@param player LuaPlayer
---@param ui BCE.GuiElements
local function apply_window_height(player, ui)
    local style = ui.wnd_main.style
    local max = get_max_height(player)
    if (ui.scroll_projects and ui.scroll_projects.valid) then
        ui.scroll_projects.style.maximal_height = max * PROJECTS_HEIGHT_FRACTION
    end
    if (has_fill_pane(ui)) then
        style.height = max
    else
        style.minimal_height = 0
        style.maximal_height = max
    end
end

---@param player LuaPlayer
local function resize_main_window(player)
    local s = gui.get_storage(player)
    if (s.gui) then
        local wnd_main = s.gui.wnd_main
        if (wnd_main and wnd_main.valid) then
            apply_window_height(player, s.gui)
        else
            close_main_window(player)
        end
    end
end

function gui.events.on_player_display_resolution_changed(e)
    resize_main_window(game.get_player(e.player_index) --[[@as LuaPlayer]])
end

function gui.events.on_player_display_scale_changed(e)
    resize_main_window(game.get_player(e.player_index) --[[@as LuaPlayer]])
end

flib_gui.add_handlers({
    on_window_closed = on_window_closed,
    on_pin_button_click = on_pin_button_click,
    on_close_button_click = on_close_button_click,
    on_rescan_button_click = on_rescan_button_click,
    on_reset_button_click = on_reset_button_click,
    on_stop_button_click = on_stop_button_click,
    on_recommend_projects_click = on_recommend_projects_click,
    on_projects_close_click = on_projects_close_click,
    on_projects_details_click = on_projects_details_click,
    on_items_expand_click = on_items_expand_click,
    on_items_search_click = on_items_search_click,
    on_items_search_changed = on_items_search_changed,
    on_pick_tool_click = on_pick_tool_click,
    on_item_button_click = on_item_button_click,
    on_consumers_elem_changed = on_consumers_elem_changed,
    on_building_button_click = on_building_button_click,
    on_speed_changed = on_speed_changed,
    on_apply_click = on_apply_click,
    on_items_undo_click = on_items_undo_click,
    on_undo_changes_click = on_undo_changes_click,
}, nil, "bce")

local function frame_action_button(name, sprite, tooltip, handler)
    return {
        type = "sprite-button",
        name = name,
        style = "frame_action_button",
        sprite = sprite,
        tooltip = tooltip,
        mouse_button_filter = { "left" },
        handler = { [defines.events.on_gui_click] = handler },
    }
end

local on_detail_back_click, on_detail_forward_click, on_detail_refresh_click, on_detail_close_click
local on_detail_section_click
local on_byproducts_click

--- A pane with a subheader; with a help key the caption gets an info icon whose tooltip explains it.
---@param caption LocalisedString
---@param content flib.GuiElemDef
---@param help string?
---@param name string the frame's name, to hide the pane while it is empty
---@param fill boolean? stretch down to the bottom of the frame
---@param buttons flib.GuiElemDef[]? right aligned in the subheader
---@param scroll_name string? name of the scroll-pane, to change it later
local function pane(caption, content, help, name, fill, buttons, scroll_name)
    local label = { type = "label", style = "subheader_caption_label", caption = caption }
    if (help) then
        label.caption = { "", caption, " [img=info]" }
        label.tooltip = { "gui.bottleneck-calc-extreme-help-" .. help }
    end
    local subheader = {
        type = "frame",
        style = "subheader_frame",
        label,
    }
    -- buttons marked bce_left go right after the title, the rest to the right edge
    for _, b in ipairs(buttons or {}) do
        if (b.bce_left) then
            b.bce_left = nil
            b.bce_right_done = true
            subheader[#subheader + 1] = b
        end
    end
    subheader[#subheader + 1] = { type = "empty-widget", style = "flib_horizontal_pusher" }
    for _, b in ipairs(buttons or {}) do
        if (b.bce_right_done) then
            b.bce_right_done = nil
        else
            subheader[#subheader + 1] = b
        end
    end
    return {
        type = "frame",
        name = name,
        style = "inside_shallow_frame",
        direction = "vertical",
        visible = false,
        subheader,
        {
            type = "scroll-pane",
            name = scroll_name,
            horizontal_scroll_policy = scroll_name and "auto" or "never",
            vertical_scroll_policy = "auto-and-reserve-space",
            style = "flib_naked_scroll_pane",
            style_mods = { top_padding = 8, bottom_padding = 8, horizontally_stretchable = true,
                vertically_stretchable = fill or nil },
            content
        }
    }
end

---@param player LuaPlayer
---@return BCE.GuiElements
function gui.build(player)
    local s = gui.get_storage(player)
    -- button_items_search: a window from an older version of the mod gets rebuilt
    if (s.gui and s.gui.wnd_main.valid and s.gui.button_items_search) then
        return s.gui
    end
    local existing = player.gui.screen[main_window_name]
    if (existing) then
        existing.destroy()
    end

    local compact = s.is_pinned == true
    local status_flow = {
        type = "flow",
        direction = "horizontal",
        style_mods = { vertical_align = "center" },
        {
            type = "sprite-button",
            name = "button_pick_tool",
            sprite = "item/bottleneck-calc-extreme-tool",
            tooltip = { "gui.bottleneck-calc-extreme-pick-tool" },
            style = "slot_button",
            style_mods = { right_margin = 8 },
            handler = { [defines.events.on_gui_click] = on_pick_tool_click },
        },
        {
            type = "label",
            name = "label_status",
            caption = "",
            style_mods = { single_line = false, maximal_width = 900 },
        },
        {
            -- shown while a solve runs over the ticks: stops it (and the lag)
            type = "sprite-button",
            name = "button_stop",
            style = "tool_button",
            sprite = "virtual-signal/signal-deny",
            tooltip = { "gui.bottleneck-calc-extreme-stop" },
            visible = false,
            style_mods = { left_margin = 8 },
            mouse_button_filter = { "left" },
            handler = { [defines.events.on_gui_click] = on_stop_button_click },
        },
        { type = "empty-widget", style = "flib_horizontal_pusher" },
    }
    status_flow[#status_flow + 1] = {
        type = "label",
        name = "label_add_consumers",
        caption = { "gui.bottleneck-calc-extreme-add-consumers" },
        tooltip = { "gui.bottleneck-calc-extreme-add-consumers-tooltip" },
        style_mods = { left_margin = 16 },
    }
    status_flow[#status_flow + 1] = {
        type = "choose-elem-button",
        name = "button_add_consumers",
        elem_type = "signal",
        mouse_button_filter = { "left" },
        tooltip = { "gui.bottleneck-calc-extreme-add-consumers-tooltip" },
        handler = { [defines.events.on_gui_elem_changed] = on_consumers_elem_changed },
    }
    -- children are read as an array: no nil gaps, or flib silently skips everything after one
    local panes = {
        type = "flow",
        style = "inset_frame_container_horizontal_flow",
        direction = "horizontal",
    }
    -- left half: the items, and under them the project recommendations, half the height each
    local items_pane = pane({ "gui.bottleneck-calc-extreme-pane-items" }, {
        type = "flow",
        name = "table_items",
        direction = "vertical",
        style_mods = { minimal_width = compact and 0 or 520, vertical_spacing = 0, left_padding = 8, right_padding = 8 },
    }, nil, "pane_items", true, {
        {
            -- the projects are slow to work out: only on request
            type = "button",
            name = "button_recommend_projects",
            style = "frame_button",
            caption = { "gui.bottleneck-calc-extreme-recommend-projects" },
            tooltip = { "gui.bottleneck-calc-extreme-recommend-projects-tooltip" },
            mouse_button_filter = { "left" },
            style_mods = { height = 24, left_padding = 8, right_padding = 8, font = "default-semibold",
                font_color = { 1, 1, 1 }, hovered_font_color = { 0, 0, 0 }, clicked_font_color = { 0, 0, 0 } },
            handler = { [defines.events.on_gui_click] = on_recommend_projects_click },
        },
        -- right-clicked items wait for these, like the targets' changes wait for their Apply: right
        -- of the title and in the same light buttons, so they're hard to miss
        {
            type = "sprite-button",
            name = "button_items_undo",
            style = "tool_button",
            sprite = "utility/reset",
            tooltip = { "gui.bottleneck-calc-extreme-items-undo" },
            visible = false,
            style_mods = { left_margin = 12, right_margin = 4 },
            mouse_button_filter = { "left" },
            handler = { [defines.events.on_gui_click] = on_items_undo_click },
            bce_left = true,
        },
        {
            type = "button",
            name = "button_items_apply",
            caption = { "gui.bottleneck-calc-extreme-apply-speeds" },
            tooltip = { "gui.bottleneck-calc-extreme-items-apply" },
            visible = false,
            mouse_button_filter = { "left" },
            handler = { [defines.events.on_gui_click] = on_apply_click },
            bce_left = true,
        },
        {
            type = "textfield",
            name = "textfield_items_search",
            style = "search_popup_textfield",
            style_mods = { width = 120, left_margin = 8 },
            text = s.items_filter or "",
            visible = s.items_search_open == true,
            tooltip = { "gui.bottleneck-calc-extreme-items-search-field" },
            handler = { [defines.events.on_gui_text_changed] = on_items_search_changed },
        },
        {
            type = "sprite-button",
            name = "button_items_search",
            style = s.items_search_open and "flib_selected_frame_action_button" or "frame_action_button",
            sprite = "utility/search",
            tooltip = { "gui.bottleneck-calc-extreme-items-search" },
            style_mods = { left_margin = 4 },
            mouse_button_filter = { "left" },
            handler = { [defines.events.on_gui_click] = on_items_search_click },
        },
        {
            type = "sprite-button",
            name = "button_items_expand",
            style = "frame_action_button",
            sprite = "utility/expand",
            tooltip = { "gui.bottleneck-calc-extreme-items-expand" },
            mouse_button_filter = { "left" },
            handler = { [defines.events.on_gui_click] = on_items_expand_click },
        },
    })
    items_pane.style_mods = { vertically_stretchable = true }
    -- right half: the targets, and under them the item report
    local targets_pane = pane({ "gui.bottleneck-calc-extreme-pane-targets" }, {
        type = "flow",
        name = "table_targets",
        direction = "vertical",
        style_mods = { vertical_spacing = 4, left_padding = 8, right_padding = 8 },
    }, "targets", "pane_targets")
    targets_pane.style_mods = { horizontally_stretchable = true }
    local projects_pane = pane({ "gui.bottleneck-calc-extreme-pane-projects" }, {
        type = "flow",
        name = "table_projects",
        direction = "vertical",
        style_mods = { vertical_spacing = 4, left_padding = 8, right_padding = 8 },
    }, "projects", "pane_projects", false, {
        {
            type = "sprite-button",
            name = "button_projects_details",
            style = "frame_action_button",
            sprite = "utility/expand",
            tooltip = { "gui.bottleneck-calc-extreme-projects-details-show" },
            mouse_button_filter = { "left" },
            handler = { [defines.events.on_gui_click] = on_projects_details_click },
        },
        {
            type = "sprite-button",
            name = "button_projects_close",
            style = "frame_action_button",
            sprite = "utility/close",
            tooltip = { "gui.bottleneck-calc-extreme-projects-close" },
            mouse_button_filter = { "left" },
            handler = { [defines.events.on_gui_click] = on_projects_close_click },
        },
    }, "scroll_projects")
    -- as tall as its rows (up to PROJECTS_HEIGHT_FRACTION of the window); the items take the rest
    projects_pane.style_mods = { horizontally_stretchable = true }
    panes[#panes + 1] = {
        type = "flow",
        name = "flow_left",
        style = "inset_frame_container_vertical_flow",
        direction = "vertical",
        style_mods = { vertically_stretchable = true },
        items_pane,
        projects_pane,
    }
    local detail_pane = pane({ "gui.bottleneck-calc-extreme-detail-title" }, {
        type = "flow",
        name = "table_detail",
        direction = "vertical",
        style_mods = { vertical_spacing = 4, left_padding = 8, right_padding = 8, horizontally_stretchable = true },
    }, "detail", "pane_detail", true, {
        {
            type = "sprite-button",
            name = "button_detail_refresh",
            style = "frame_action_button",
            sprite = "bottleneck-calc-extreme-refresh-white",
            tooltip = { "gui.bottleneck-calc-extreme-detail-refresh" },
            enabled = false,
            style_mods = { right_margin = 8 },
            mouse_button_filter = { "left" },
            handler = { [defines.events.on_gui_click] = on_detail_refresh_click },
        },
        {
            type = "sprite-button",
            name = "button_detail_back",
            style = "frame_action_button",
            sprite = "utility/backward_arrow",
            tooltip = { "gui.bottleneck-calc-extreme-detail-back" },
            enabled = false,
            mouse_button_filter = { "left" },
            handler = { [defines.events.on_gui_click] = on_detail_back_click },
        },
        {
            type = "sprite-button",
            name = "button_detail_forward",
            style = "frame_action_button",
            sprite = "utility/forward_arrow",
            tooltip = { "gui.bottleneck-calc-extreme-detail-forward" },
            enabled = false,
            mouse_button_filter = { "left" },
            handler = { [defines.events.on_gui_click] = on_detail_forward_click },
        },
        {
            type = "sprite-button",
            name = "button_detail_close",
            style = "frame_action_button",
            sprite = "utility/close",
            tooltip = { "gui.bottleneck-calc-extreme-detail-close" },
            enabled = false,
            style_mods = { left_margin = 8 },
            mouse_button_filter = { "left" },
            handler = { [defines.events.on_gui_click] = on_detail_close_click },
        },
    }, "scroll_detail")
    detail_pane.style_mods = { horizontally_stretchable = true, vertically_stretchable = true }
    panes[#panes + 1] = {
        type = "flow",
        name = "flow_right",
        visible = false,
        style = "inset_frame_container_vertical_flow",
        direction = "vertical",
        style_mods = { vertically_stretchable = true },
        targets_pane,
        detail_pane,
    }

    local elems = flib_gui.add(player.gui.screen, {
        type = "frame",
        name = main_window_name,
        handler = { [defines.events.on_gui_closed] = on_window_closed },
        style_mods = { maximal_height = get_max_height(player), height = get_max_height(player) },
        direction = "vertical",
        {
            type = "flow",
            style = "flib_titlebar_flow",
            drag_target = main_window_name,
            {
                type = "label",
                style = "flib_frame_title",
                caption = { "gui.bottleneck-calc-extreme-title" },
                ignored_by_interaction = true
            },
            { type = "empty-widget", style = "flib_titlebar_drag_handle", ignored_by_interaction = true },
            frame_action_button("button_reset", "utility/reset_white", { "gui.bottleneck-calc-extreme-reset" },
                on_reset_button_click),
            {
                -- icon and word: the one button you press all the time, so easy to find
                type = "button",
                name = "button_rescan",
                style = "frame_button",
                caption = { "", "[img=bottleneck-calc-extreme-refresh-white] ", { "gui.bottleneck-calc-extreme-refresh-caption" } },
                tooltip = { "gui.bottleneck-calc-extreme-rescan" },
                mouse_button_filter = { "left" },
                style_mods = { height = 24, left_padding = 6, right_padding = 8, font = "default-semibold",
                    font_color = { 1, 1, 1 }, hovered_font_color = { 0, 0, 0 }, clicked_font_color = { 0, 0, 0 } },
                handler = { [defines.events.on_gui_click] = on_rescan_button_click },
            },
            frame_action_button("button_pin", "flib_pin_white", { "gui.bottleneck-calc-extreme-pin" }, on_pin_button_click),
            frame_action_button("button_close", "utility/close", { "gui.close-instruction" }, on_close_button_click)
        },
        {
            type = "frame",
            style = "inside_shallow_frame_with_padding",
            style_mods = { horizontally_stretchable = true, bottom_margin = 8 },
            status_flow,
        },
        panes,
    }) --[[@as BCE.GuiElements]]

    elems.wnd_main = elems[main_window_name]
    elems[main_window_name] = nil
    elems.wnd_main.auto_center = true

    s.gui = elems
    if (s.is_pinned) then
        elems.button_pin.toggled = true
        elems.button_pin.tooltip = { "gui.bottleneck-calc-extreme-unpin" }
        elems.button_close.tooltip = { "gui.close" }
    else
        player.opened = elems.wnd_main
    end
    elems.wnd_main.bring_to_front()
    return elems
end

local render_targets ---@type fun(player: LuaPlayer, s: BCE.PlayerStorage, ui: BCE.GuiElements)

--- Panes show only when they have something in them; the stop button only while solving.
---@param s BCE.PlayerStorage
local function update_visibility(s)
    local ui = s.gui
    if (not (ui and ui.wnd_main.valid and ui.button_stop)) then
        return
    end
    ui.button_stop.visible = s.built ~= nil
    -- nothing that changes the targets while solving: cancel or wait first (Refresh and Reset
    -- start over, so they stay)
    if (ui.button_pick_tool) then
        ui.button_pick_tool.visible = s.built == nil
    end
    ui.label_add_consumers.visible = s.built == nil
    ui.button_add_consumers.visible = s.built == nil
    ui.pane_items.visible = #ui.table_items.children > 0
    -- the targets always show, read-only while solving. A solve can start without the targets
    -- being drawn again (Apply continuing from the last answer): lock them then.
    if ((s.built ~= nil) ~= (ui.targets_locked == true)) then
        render_targets(game.get_player(ui.wnd_main.player_index) --[[@as LuaPlayer]], s, ui)
    end
    ui.pane_targets.visible = true
    ui.flow_right.visible = true
    -- the item report goes with the results, even when it only says to click an item
    ui.pane_detail.visible = s.result ~= nil
    ui.pane_projects.visible = s.result ~= nil and s.projects_open == true and #ui.table_projects.children > 0
    -- projects need an answer the solver finished
    ui.button_recommend_projects.visible = not s.projects_open and s.solved ~= nil
        and not (s.is_pinned and (s.pending_items ~= nil or s.void_changes ~= nil) and s.built == nil)
        and s.solved.lp.status == "optimal"
    update_items_apply_buttons(s)
    -- an empty column would still take up the flow's spacing, pushing the right one over
    ui.flow_left.visible = ui.pane_items.visible or ui.pane_projects.visible
    apply_window_height(game.get_player(ui.wnd_main.player_index) --[[@as LuaPlayer]], ui)
end

---@param player LuaPlayer
---@param caption LocalisedString
function gui.show_progress(player, caption)
    local ui = gui.build(player)
    if (ui.table_items) then
        ui.table_items.clear()
    end
    ui.table_detail.clear()
    ui.table_projects.clear()
    ui.label_status.caption = caption
    local s = gui.get_storage(player)
    -- only the status and targets now: once the answer fills it, it is centered again
    ui.small = true
    render_targets(player, s, ui)
    update_visibility(s)
end

--- Only the status line: the last results stay visible while a new answer is worked out.
---@param player LuaPlayer
---@param caption LocalisedString
function gui.update_progress(player, caption)
    local s = gui.get_storage(player)
    if (s.gui and s.gui.label_status.valid) then
        s.gui.label_status.caption = caption
    end
    update_visibility(s)
end

-- ---------------------------------------------------------------------------
-- cells

local function create_count_label(text)
    return {
        type = "label",
        caption = text,
        ignored_by_interaction = true,
        style_mods = {
            width = 36,
            height = 36,
            left_margin = -35,
            right_margin = -1,
            bottom_margin = -4,
            font = "item-count",
            horizontal_align = "right",
            vertical_align = "bottom",
            single_line = true
        },
    }
end

local function create_count_qualifier(text)
    return {
        type = "label",
        caption = text,
        ignored_by_interaction = true,
        style_mods = {
            width = 36,
            height = 36,
            left_margin = -35,
            right_margin = -1,
            font = "default-tiny-bold",
            horizontal_align = "right",
            vertical_align = "top",
            single_line = true
        },
    }
end

---@param button Rates.Gui.ButtonDescription
---@param count LocalisedString?
---@param pipette { type: string, name: string }? makes the icon smart-pipettable (still not a button)
local function create_icon_from_button(button, count, pipette)
    local flow = {
        type = "flow",
        style = "packed_horizontal_flow",
        elem_tooltip = button.elem_tooltip,
        tooltip = button.tooltip,
    }
    if (button.sprite) then
        flow[#flow + 1] = {
            type = "sprite-button",
            style = "transparent_slot",
            ignored_by_interaction = true,
            sprite = button.sprite,
            quality = button.quality and button.quality.name,
        }
    elseif (count or button.qualifier) then
        flow[#flow + 1] = {
            type = "sprite-button",
            style = "transparent_slot",
            ignored_by_interaction = true,
            sprite = "virtual-signal/signal-question-mark"
        }
    end
    if (count) then
        flow[#flow + 1] = create_count_label(count)
    end
    if (button.qualifier) then
        flow[#flow + 1] = create_count_qualifier(button.qualifier.text)
    end
    local b = flow[1]
    if (pipette and b and button.sprite) then
        -- the pipette key reads the hovered element, so it must receive the mouse; the
        -- tooltip moves to it, since the flow no longer gets the hover
        b.ignored_by_interaction = false
        b.tags = { bce_pipette = pipette }
        b.tooltip = flow.tooltip
        b.elem_tooltip = flow.elem_tooltip
        flow.tooltip = nil
        flow.elem_tooltip = nil
    end
    return flow
end

local function create_node_icon(ui, count, pipette)
    return create_icon_from_button(api.gui.gui_button(ui), count, pipette)
end

--- What the pipette picks from a recipe icon: its main product, when that is an item or fluid.
---@param conf Rates.Configuration
---@return { type: string, name: string }?
local function recipe_pipette(conf)
    if (conf.type == "meta" and conf.children) then
        conf = conf.children[1]
    end
    local recipe = conf and conf.recipe
    if (not recipe) then
        return nil
    end
    local product = recipe.main_product or (recipe.products and #recipe.products == 1 and recipe.products[1])
    if (product and (product.type == "item" or product.type == "fluid")) then
        return { type = product.type, name = product.name }
    end
    return nil
end

--- What the pipette picks from an item or fluid icon.
---@param node Rates.Node
---@return { type: string, name: string }?
local function node_pipette(node)
    if (node.type == "item") then
        return { type = "item", name = node.item.name }
    elseif (node.type == "fluid") then
        return { type = "fluid", name = node.fluid.name }
    end
    return nil
end

local color_red = { r = 1, g = 0.35, b = 0.35 }
local color_green = { r = 0.45, g = 1, b = 0.45 }
local color_yellow = { r = 1, g = 0.85, b = 0.3 }
local color_grey = { r = 0.7, g = 0.7, b = 0.7 }

---@param x number 1 = 100%
local function percent(x)
    if (x >= 10) then
        -- far more than needed: a multiple reads better than "12345%"
        return x >= 1000 and "×999+" or string.format("×%.0f", x)
    elseif (x >= 0.1) then
        return string.format("%.0f%%", x * 100)
    end
    return string.format("%.1f%%", x * 100)
end

---@param row BCE.Row
local function cell_annotations(row)
    local annotations = row.annotations
    if (annotations == nil or #annotations == 0) then
        return { type = "label", caption = "" }
    end
    local severity = 0
    local tips = { "" }
    for _, annotation in ipairs(annotations) do
        local g = api.configuration.gui_annotation(annotation, row.conf)
        if (g.severity == "error") then
            severity = math.max(severity, 3)
        elseif (g.severity == "warning") then
            severity = math.max(severity, 2)
        elseif (g.severity == "information") then
            severity = math.max(severity, 1)
        end
        if (#tips > 1) then
            tips[#tips + 1] = "\n\n"
        end
        if (g.icon) then
            tips[#tips + 1] = "[img=" .. g.icon.sprite .. "]  "
        end
        tips[#tips + 1] = g.text
    end
    local sprite = "virtual-signal.signal-info"
    if (severity == 3) then
        sprite = "virtual-signal.signal-no-entry"
    elseif (severity == 2) then
        sprite = "utility.warning_icon"
    end
    return {
        type = "sprite",
        sprite = sprite,
        tooltip = tips,
        style_mods = { stretch_image_to_widget_size = true, width = 24, height = 24 },
    }
end

---@param row BCE.Row
---@param removable boolean click removes this target group
---@param removed boolean? every building of the group is removed, waiting for Apply: click restores
local function cell_entity(row, removable, removed)
    local button = api.gui.gui_button(api.configuration.gui_entity(row.conf))
    local icon = create_icon_from_button(button, tostring(row.count_max))
    local b = icon[1]
    if (b) then
        b.ignored_by_interaction = false
        if (removable) then
            b.style = "flib_slot_button_default"
            b.style_mods = { size = 36 }
            b.tooltip = { "", button.tooltip or "", (button.tooltip and "\n" or ""),
                { removed and "gui.bottleneck-calc-extreme-click-to-restore" or "gui.bottleneck-calc-extreme-click-to-remove" } }
            b.handler = { [defines.events.on_gui_click] = on_building_button_click }
        else
            b.tooltip = button.tooltip
        end
        b.elem_tooltip = button.elem_tooltip
        b.tags = { row_key = row.key, removable = removable or nil, bce_pipette = { type = "entity", name = row.conf.entity and row.conf.entity.name
            or (row.conf.children and row.conf.children[1].entity and row.conf.children[1].entity.name) } }
        icon.tooltip = nil
        icon.elem_tooltip = nil
    end

    local flow = { type = "flow", style = "packed_horizontal_flow", icon }
    local conf = row.conf
    if (conf.type == "meta") then
        conf = conf.children[1]
    end
    local module_effects = conf.module_effects
    if (module_effects) then
        for _, module in ipairs(module_effects.modules or {}) do
            flow[#flow + 1] = create_node_icon(api.node.gui_default(api.node.create.item(module.module, module.quality)),
                nil, { type = "item", name = module.module.name })
            flow[#flow + 1] = create_count_label(tostring(module.count))
        end
        for _, beacon in ipairs(module_effects.beacons or {}) do
            if (not beacon.beacon.hidden) then
                flow[#flow + 1] = create_node_icon(api.node.gui_default(
                    api.node.create.map_entity(beacon.beacon, beacon.quality)), nil,
                    { type = "entity", name = beacon.beacon.name })
                flow[#flow + 1] = create_count_label(tostring(beacon.count))
            end
            for _, module in ipairs(beacon.per_beacon_modules) do
                flow[#flow + 1] = create_node_icon(api.node.gui_default(
                    api.node.create.item(module.module, module.quality)), nil,
                    { type = "item", name = module.module.name })
                flow[#flow + 1] = create_count_label(tostring(module.count))
            end
        end
    end
    return flow
end

--- Speed slider of a target group, with its percentage and what the group makes at that speed.
---@param row BCE.Row
---@param speed number
---@param pending boolean speed chosen on the slider but not applied yet
---@param locked boolean? a solve is running: the slider shows but can't be moved
local function cell_speed(row, speed, pending, locked)
    local made = ""
    for _, a in ipairs(row.amounts) do
        if (a.amount > 0 and (a.node.type == "item" or a.node.type == "fluid")) then
            local ui = api.node.gui_default(a.node)
            made = { "", "[", a.node.type, "=", a.node.type == "item" and a.node.item.name or a.node.fluid.name, "] ",
                api.gui.gui_amount_text(ui, a.amount * row.count_max * speed) }
            break
        end
    end
    return {
        type = "flow",
        direction = "horizontal",
        style_mods = { vertical_align = "center", left_margin = 8 },
        {
            type = "slider",
            minimum_value = 1,
            maximum_value = #SPEED_STEPS,
            value = speed_step(speed),
            value_step = 1,
            discrete_values = true,
            tooltip = { "gui.bottleneck-calc-extreme-speed-tooltip" },
            tags = { row_key = row.key },
            enabled = not locked,
            style_mods = { width = 120 },
            handler = { [defines.events.on_gui_value_changed] = on_speed_changed },
        },
        {
            type = "label",
            name = "bce_speed_label",
            caption = speed_caption(speed, pending),
            style_mods = { font = "default-bold", minimal_width = 40, horizontal_align = "right" },
        },
        { type = "label", caption = made, style_mods = { font_color = color_grey, left_margin = 4 } },
    }
end

-- ---------------------------------------------------------------------------
-- items pane

local function node_type(node)
    local t = node.type
    if (t == "item") then return 10 end
    if (t == "fluid") then return 11 end
    if (t == "any") then
        local details = node.details
        if (details and details.type == "any-fluid") then return 11 end
    end
    return 100
end

--- Items used or made below this (per second) are solver rounding noise.
local FLOW_TOL = 1e-5

--- can make − needed, red or green with its sign; "" when it is basically 0 (an item exactly
--- at its limit), which is only noise.
---@param capacity number
---@param needed number
---@param fmt fun(x: number): LocalisedString amount with its unit
---@return LocalisedString
local function difference_caption(capacity, needed, fmt)
    local diff = capacity - needed
    if (math.abs(diff) > 1e-4 * math.max(needed, capacity) and math.abs(diff) > FLOW_TOL) then
        return { "", "[color=", diff < 0 and "#ff6060" or "#70e070", "]",
            diff < 0 and "−" or "+", fmt(math.abs(diff)), "[/color]" }
    end
    return ""
end

--- Compact view: how many short items are listed.
local COMPACT_SHORT_ROWS = 20

--- Fixed column widths: the two Enough tables (and Short) line up.
local ITEM_NAME_WIDTH = 220
local COLUMN_WIDTHS = { 70, 70, 80, 60 }

--- How much width the compact window moves from the right column (targets, item report) to the
--- left (items, projects): the item names get it.
local COMPACT_SHIFT = 53

--- Width of the regret mark ("!") in front of a short item's name.
local MARK_WIDTH = 12

---@param regret { project: BCE.Project, rank: integer }
---@return LocalisedString
local function regret_tooltip(regret)
    local p = regret.project
    return { "gui.bottleneck-calc-extreme-regret-tooltip", tostring(regret.rank), "[recipe=" .. p.recipe.name .. "]",
        p.recipe.localised_name, "[entity=" .. p.entity.name .. "]", p.entity.localised_name }
end

--- The bold red "!" of a regret, or an empty cell of the same width.
---@param regret { project: BCE.Project, rank: integer }?
---@param width number?
local function regret_mark(regret, width)
    if (not regret) then
        return { type = "empty-widget", style_mods = { width = width or MARK_WIDTH } }
    end
    return { type = "label", caption = "!", tooltip = regret_tooltip(regret),
        style_mods = { font = "default-large-bold", font_color = { r = 1, g = 0.2, b = 0.2 }, width = width or MARK_WIDTH,
            horizontal_align = "center" } }
end

---@param e BCE.Item
---@param mark table? a regret mark cell (regret_mark), for short items
---@param name_width number? the name's width (default ITEM_NAME_WIDTH)
---@param pending table<string, string|false>? items right-clicked, waiting for Apply
local function item_icon(e, mark, name_width, pending)
    pending = pending and pending[e.id]
    name_width = name_width or ITEM_NAME_WIDTH
    local ui = api.node.gui_default(e.node)
    local data = api.gui.gui_button_and_text(ui, nil)
    local icon = create_icon_from_button(data.button)
    local button = icon[1]
    if (button) then
        local clickable = e.mode == "counted" or e.default_mode == "counted"
        button.ignored_by_interaction = false
        button.handler = { [defines.events.on_gui_click] = on_item_button_click }
        local own = data.button.tooltip ~= "" and data.button.tooltip or nil
        if (clickable) then
            button.style, button.tooltip = item_button_look(e, own, pending, render_no_void, make_more_of(render_s, e))
        else
            button.style_mods = { margin = 4 }
            button.tooltip = { "", own or "", (own and "\n\n" or ""),
                { "gui.bottleneck-calc-extreme-item-right-click" } }
        end
        button.tags = { node_id = e.id, can_toggle = clickable or nil,
            bce_pipette = node_pipette(e.node) }
        button.elem_tooltip = data.button.elem_tooltip
        icon.tooltip = nil
        icon.elem_tooltip = nil
    end
    if (mark) then
        mark.style_mods.left_margin = 4
        return {
            type = "flow",
            style = "packed_horizontal_flow",
            style_mods = { vertical_align = "center" },
            icon,
            mark,
            { type = "label", caption = data.text, style_mods = { width = name_width - MARK_WIDTH } },
        }
    end
    return {
        type = "flow",
        style = "packed_horizontal_flow",
        style_mods = { vertical_align = "center" },
        icon,
        { type = "label", caption = data.text, style_mods = { left_margin = 4, width = name_width } },
    }
end

---@param e BCE.Item
---@param x number
local function amount(e, x)
    return api.gui.gui_amount_text(api.node.gui_default(e.node), x)
end

--- Section caption; with a help key it gets an info icon whose tooltip explains the section.
---@param caption LocalisedString
---@param help string?
local function header_def(caption, help)
    local def = {
        type = "label",
        caption = caption,
        style = "caption_label",
        style_mods = { top_margin = 6 },
    }
    if (help) then
        def.caption = { "", caption, " [img=info]" }
        def.tooltip = { "gui.bottleneck-calc-extreme-help-" .. help }
    end
    return def
end

--- Enough items above this coverage are surplus: only the most over-covered of them are listed.
local SURPLUS_COVERAGE = 1.25
--- How many of the most over-covered items to list after the skipped ones.
local SURPLUS_ROWS = 20

---@param e EventData.on_gui_checked_state_changed
local function on_void_surplus_changed(e)
    local player = game.get_player(e.player_index) --[[@as LuaPlayer]]
    gui.get_storage(player).no_void = e.element.state or nil
    gui.callbacks.rescan(player, true)
end

--- A section's title. The first one drawn (draw_items) gets the "Restrict voiding" checkbox,
--- right-aligned in its row.
---@param parent LuaGuiElement
---@param caption LocalisedString
---@param help string
local function section_header(parent, caption, help)
    local label = header_def(caption, help)
    local void_surplus = render_checkbox
    if (void_surplus == nil) then
        -- not the first section: a line above it, like the item report's sections
        flib_gui.add(parent, { type = "line", direction = "horizontal", style_mods = { top_margin = 6 } })
        flib_gui.add(parent, label)
        return
    end
    render_checkbox = nil
    label.style_mods = nil
    flib_gui.add(parent, {
        type = "flow",
        direction = "horizontal",
        style_mods = { top_margin = 6, bottom_margin = 4, vertical_align = "center", horizontally_stretchable = true },
        label,
        { type = "empty-widget", style = "flib_horizontal_pusher" },
        -- a separate label, so only the box itself reacts to the mouse
        { type = "label", caption = { "gui.bottleneck-calc-extreme-void-surplus" },
            tooltip = { "gui.bottleneck-calc-extreme-void-surplus-tooltip" } },
        {
            type = "checkbox",
            state = void_surplus,
            tooltip = { "gui.bottleneck-calc-extreme-void-surplus-tooltip" },
            handler = { [defines.events.on_gui_checked_state_changed] = on_void_surplus_changed },
        },
    })
end

--- A section of items with their need and what can be made.
---@param parent LuaGuiElement
---@param caption LocalisedString
---@param help string
---@param list BCE.Item[]
---@param max_rows integer
---@param kind "short" | "enough" | "used" | "unused" | "blocking" | "voidable" | "outside"
---@param compact boolean only the difference column, and fewer rows
---@param regrets table<string, { project: BCE.Project, rank: integer }>? short items better handled by a project
---@param pending table<string, string|false>? items right-clicked, waiting for Apply
local function item_section(parent, caption, help, list, max_rows, kind, compact, regrets, pending)
    if (kind == "short") then
        section_header(parent, caption, help)
        if (#list == 0) then
            if (not render_filtered) then
                flib_gui.add(parent, { type = "label", caption = { "gui.bottleneck-calc-extreme-no-shortages" } })
            end
            return
        end
    elseif (#list == 0) then
        return
    else
        section_header(parent, caption, help)
    end
    if (compact and kind == "enough" and not render_all_rows) then
        -- compact: only how many are close to their limit and how many have plenty (expanded:
        -- every item, like the other sections)
        local balanced = 0
        while (balanced < #list and list[balanced + 1].coverage <= SURPLUS_COVERAGE) do
            balanced = balanced + 1
        end
        for _, line in ipairs({ { "gui.bottleneck-calc-extreme-enough-balanced", tostring(balanced), balanced },
            { "gui.bottleneck-calc-extreme-enough-surplus", tostring(#list - balanced), #list - balanced } }) do
            if (line[3] > 0) then
                flib_gui.add(parent, { type = "label", caption = { line[1], line[2] }, style_mods = { font_color = color_grey } })
            end
        end
        return
    end
    -- used and made under needed and can make (compact: made - used, in the difference column)
    local used_made = kind == "used" or kind == "unused" or kind == "voidable"
    local two = kind == "blocking" or kind == "outside"
    local columns = (two or compact) and 2 or 5
    local name_width = compact and ITEM_NAME_WIDTH + COMPACT_SHIFT or nil
    local function new_table()
        local tbl = parent.add({ type = "table", column_count = columns })
        tbl.style.horizontal_spacing = 12
        tbl.style.vertical_spacing = 0
        for c = 2, columns do
            tbl.style.column_alignments[c] = "right"
        end
        return tbl
    end
    local function cell(caption, c, mods)
        mods = mods or {}
        mods.minimal_width = COLUMN_WIDTHS[c]
        mods.horizontal_align = "right"
        return { type = "label", caption = caption, style_mods = mods }
    end
    local function add_headers(t)
        local grey = function() return { font_color = color_grey } end
        if (compact) then
            flib_gui.add(t, { { type = "label", caption = "" },
                cell({ "gui.bottleneck-calc-extreme-col-difference" }, 3, grey()) })
            return
        end
        if (used_made) then
            -- used under needed, made under can make
            flib_gui.add(t, {
                { type = "label", caption = "" },
                cell({ "gui.bottleneck-calc-extreme-col-used" }, 1, grey()),
                cell({ "gui.bottleneck-calc-extreme-col-made" }, 2, grey()),
                cell("", 3),
                cell("", 4),
            })
            return
        end
        local coverage = cell({ "gui.bottleneck-calc-extreme-col-coverage" }, 4, grey())
        coverage.tooltip = { "gui.bottleneck-calc-extreme-col-coverage-tooltip" }
        flib_gui.add(t, {
            { type = "label", caption = "" },
            cell({ "gui.bottleneck-calc-extreme-col-needed" }, 1, grey()),
            cell({ "gui.bottleneck-calc-extreme-col-can-make" }, 2, grey()),
            cell({ "gui.bottleneck-calc-extreme-col-difference" }, 3, grey()),
            coverage,
        })
    end
    local tbl = new_table()

    local function add_row(t, e)
        if (kind == "outside") then
            flib_gui.add(t, { item_icon(e, nil, name_width, pending), { type = "label",
                caption = { "gui.bottleneck-calc-extreme-row-not-in-plan" }, style_mods = { font_color = color_grey } } })
            return
        end
        if (two) then
            local caption = { e.blocking_unused and "gui.bottleneck-calc-extreme-row-blocking-unused"
                or "gui.bottleneck-calc-extreme-row-blocking" }
            flib_gui.add(t, { item_icon(e, nil, name_width, pending), { type = "label", caption = caption } })
            return
        end
        if (used_made and compact) then
            -- made - used, white: like the other sections' difference, though not coverage
            local diff = e.made - e.needed
            local caption = ""
            if (math.abs(diff) > FLOW_TOL) then
                caption = { "", diff < 0 and "−" or "+", amount(e, math.abs(diff)) }
            end
            flib_gui.add(t, { item_icon(e, nil, name_width, pending), cell(caption, 3) })
            return
        end
        if (used_made) then
            local out = kind == "voidable" and e.made < FLOW_TOL and e.needed < FLOW_TOL
            flib_gui.add(t, {
                item_icon(e, nil, nil, pending),
                cell(amount(e, e.needed), 1),
                cell(amount(e, e.made), 2),
                cell(out and { "gui.bottleneck-calc-extreme-row-not-in-plan" } or "", 3, { font_color = color_grey }),
                cell("", 4),
            })
            return
        end
        local diff_caption = difference_caption(e.capacity, e.needed, function(x) return amount(e, x) end)
        local mark = kind == "short" and regret_mark(regrets and regrets[e.id]) or nil
        if (compact) then
            flib_gui.add(t, { item_icon(e, mark, name_width, pending), cell(diff_caption, 3) })
            return
        end
        local shown = percent(e.coverage)
        local color
        if (kind == "short") then
            -- short by a hair: it reads 100%, so it looks like the items just keeping up
            color = shown == "100%" and color_yellow or color_red
        else
            color = e.coverage < 1.05 and color_yellow or color_green
        end
        flib_gui.add(t, {
            item_icon(e, mark, nil, pending),
            cell(amount(e, e.needed), 1),
            cell(amount(e, e.capacity), 2),
            cell(diff_caption, 3),
            cell(shown, 4, { font = "default-bold", font_color = color }),
        })
    end

    -- Enough: the items close to running short, then (when there are many more) only the most
    -- over-covered ones. Expanded: every one.
    local shown_rows = math.min(#list, max_rows)
    local close = #list
    if (render_all_rows) then
        shown_rows = #list
    elseif (kind == "short" and compact) then
        shown_rows = math.min(#list, COMPACT_SHORT_ROWS)
    elseif (kind == "enough") then
        close = 0
        while (close < #list and list[close + 1].coverage <= SURPLUS_COVERAGE) do
            close = close + 1
        end
        shown_rows = math.min(shown_rows, close)
        if (not compact and #list - shown_rows <= SURPLUS_ROWS) then
            shown_rows = #list
        end
    end
    if (not two and shown_rows > 0) then
        add_headers(tbl)
    end
    for i = 1, shown_rows do
        add_row(tbl, list[i])
    end
    if (shown_rows < #list) then
        local rest = tostring(#list - shown_rows)
        if (compact and kind == "short") then
            -- sorted by coverage: the rest are all at least as covered as the first one left out
            flib_gui.add(parent, { type = "label", style_mods = { font_color = color_grey },
                caption = { "gui.bottleneck-calc-extreme-short-more", rest, percent(list[shown_rows + 1].coverage) } })
        elseif (kind == "enough" and not compact) then
            local tail = math.max(shown_rows + 1, #list - SURPLUS_ROWS + 1)
            flib_gui.add(parent, { type = "label", caption = { "gui.bottleneck-calc-extreme-surplus-skipped",
                tostring(tail - 1 - shown_rows) }, style_mods = { font_color = color_grey } })
            local t2 = new_table()
            add_headers(t2)
            for i = tail, #list do
                add_row(t2, list[i])
            end
        else
            flib_gui.add(parent, { type = "label", caption = { "gui.bottleneck-calc-extreme-more", tostring(#list - shown_rows) } })
        end
    end
end

---@param result BCE.Result
---@param short BCE.Item[]
---@param compact boolean
local function status_caption(result, short, compact)
    local caption = { "" }
    local first = short[1]
    if (first) then
        local ui = api.node.gui_default(first.node)
        local name = api.gui.gui_button_and_text(ui, nil).text
        caption[#caption + 1] = compact and { "gui.bottleneck-calc-extreme-summary-short-compact", name, percent(first.coverage) }
            or { "gui.bottleneck-calc-extreme-summary-short", name, percent(first.coverage), tostring(#short) }
    else
        caption[#caption + 1] = { "gui.bottleneck-calc-extreme-summary-covered" }
    end
    if (not compact) then
        caption[#caption + 1] = "\n"
        caption[#caption + 1] = { "gui.bottleneck-calc-extreme-summary-chain", tostring(result.target_entities),
            tostring(result.chain_buildings) }
    end
    for _, t in ipairs(result.targets) do
        if (t.reached < 0.999) then
            -- "Restrict voiding" on: held back by items that can't be voided (listed under
            -- "Holding back your targets"), not by a loop
            local held = false
            if (result.no_void) then
                for _, e in ipairs(result.items) do
                    if (e.blocking) then
                        held = true
                        break
                    end
                end
            end
            caption[#caption + 1] = "\n"
            caption[#caption + 1] = { held and "gui.bottleneck-calc-extreme-target-unreachable-void"
                or "gui.bottleneck-calc-extreme-target-unreachable", percent(t.reached) }
            break
        end
    end
    if (result.status ~= "optimal") then
        caption[#caption + 1] = "\n"
        caption[#caption + 1] = { "gui.bottleneck-calc-extreme-status-" .. result.status }
    end
    if (result.target_entities_without_conf > 0) then
        caption[#caption + 1] = "\n"
        caption[#caption + 1] = { "gui.bottleneck-calc-extreme-targets-idle", tostring(result.target_entities_without_conf) }
    end
    return caption
end

local render_detail ---@type fun(parent: LuaGuiElement, s: BCE.PlayerStorage, result: BCE.Result?)
local render_projects ---@type fun(s: BCE.PlayerStorage)
local render_prod ---@type fun(s: BCE.PlayerStorage)
local render_down ---@type fun(s: BCE.PlayerStorage)

-- ---------------------------------------------------------------------------
-- item report

--- Rows listed per part of the report.
--- Width of the report pane while a report is shown: a wider report scrolls sideways instead of
--- widening the window, so the back and forward buttons stay put.
local DETAIL_WIDTH = 688
local DETAIL_WIDTH_COMPACT = 460
--- Reports remembered for back and forward.
local DETAIL_HISTORY = 50

--- Back and forward are enabled when there is somewhere to go.
---@param s BCE.PlayerStorage
local function update_detail_nav(s)
    local ui = s.gui
    local h = s.detail_history
    local back, forward = ui and ui.button_detail_back, ui and ui.button_detail_forward
    if (back and back.valid) then
        back.enabled = h ~= nil and h.pos > 1
    end
    if (forward and forward.valid) then
        forward.enabled = h ~= nil and h.pos < #h.list
    end
    -- refresh and close: only with a report shown
    for _, b in ipairs({ ui and ui.button_detail_refresh or false, ui and ui.button_detail_close or false }) do
        if (b and b.valid) then
            b.enabled = s.detail_item ~= nil
        end
    end
end


---@param e EventData.on_gui_click
local function on_detail_item_click(e)
    local id = e.element.tags.detail_id --[[@as string?]]
    if (id) then
        gui.show_item_detail(game.get_player(e.player_index) --[[@as LuaPlayer]], id)
    end
end

---@param e EventData.on_gui_click
on_detail_close_click = function(e)
    local player = game.get_player(e.player_index) --[[@as LuaPlayer]]
    gui.show_item_detail(player, nil)
end

--- Back (-1) or forward (+1) through the reports viewed.
---@param player LuaPlayer
---@param step integer
local function detail_navigate(player, step)
    local s = gui.get_storage(player)
    local h = s.detail_history
    local entry = h and h.list[h.pos + step]
    if (not entry) then
        return
    end
    h.pos = h.pos + step
    gui.show_item_detail(player, entry.id, entry.missing, true)
end

---@param e EventData.on_gui_click
on_detail_back_click = function(e)
    detail_navigate(game.get_player(e.player_index) --[[@as LuaPlayer]], -1)
end

---@param e EventData.on_gui_click
on_detail_forward_click = function(e)
    detail_navigate(game.get_player(e.player_index) --[[@as LuaPlayer]], 1)
end

---@param e EventData.on_gui_click
on_detail_refresh_click = function(e)
    local player = game.get_player(e.player_index) --[[@as LuaPlayer]]
    local s = gui.get_storage(player)
    -- Downstream counts again, up to now: its span grows until the oldest reading is an hour back
    if (s.down_job and s.down_job.phase == "done") then
        s.down_job = nil
    end
    gui.show_item_detail(player, s.detail_item)
end

--- An item or fluid dropped on (or picked in) the report's slot: show its report.
---@param e EventData.on_gui_elem_changed
local function on_detail_pick_changed(e)
    local player = game.get_player(e.player_index) --[[@as LuaPlayer]]
    local s = gui.get_storage(player)
    local t, name, quality = signal_item(e.element.elem_value --[[@as SignalID?]])
    if (not t or not name) then
        gui.show_item_detail(player, s.detail_item, s.detail_missing) -- a virtual signal: put the slot back
        return
    end
    local id = s.scan and s.result and detail.find_id(s.scan, s.result, t, name, quality)
    gui.show_item_detail(player, id or nil, (not id) and { type = t, name = name } or nil)
end

--- How long the green boxes stay, in ticks.
local HIGHLIGHT_TICKS = 12 * 60
local HIGHLIGHT_COLOR = { r = 0, g = 0.9, b = 0, a = 1 }

--- Building icon in the item report: show those buildings on the map, one after the other on
--- each click, with green boxes around all of them for a while.
---@param e EventData.on_gui_click
local function on_detail_building_click(e)
    if (e.button ~= defines.mouse_button_type.left) then
        return
    end
    local player = game.get_player(e.player_index) ---@cast player -nil
    local s = gui.get_storage(player)
    local ri = e.element.tags.jump_row --[[@as integer?]]
    local row = ri and s.scan and s.scan.rows[ri]
    if (not row) then
        return
    end
    local valid = {} ---@type LuaEntity[]
    for _, entity in ipairs(row.entities or {}) do
        if (entity.valid) then
            valid[#valid + 1] = entity
        end
    end
    if (#valid == 0) then
        return
    end
    local i = (s.jump and s.jump.ri == ri) and (s.jump.i % #valid) + 1 or 1
    s.jump = { ri = ri, i = i }
    local target = valid[i]

    for _, obj in ipairs(s.highlights or {}) do
        if (obj.valid) then
            obj.destroy()
        end
    end
    local highlights = {}
    for _, entity in ipairs(valid) do
        local box = entity.selection_box
        highlights[#highlights + 1] = rendering.draw_rectangle({
            color = HIGHLIGHT_COLOR, width = 4, filled = false,
            left_top = box.left_top, right_bottom = box.right_bottom,
            surface = entity.surface, time_to_live = HIGHLIGHT_TICKS, players = { player },
        })
        highlights[#highlights + 1] = rendering.draw_rectangle({
            color = HIGHLIGHT_COLOR, width = 64, filled = false,
            left_top = box.left_top, right_bottom = box.right_bottom,
            surface = entity.surface, time_to_live = HIGHLIGHT_TICKS, players = { player }, render_mode = "chart",
        })
    end
    s.highlights = highlights

    -- switching to the remote view closes what the player had open: keep this window
    s.ignore_close_tick = game.tick
    player.set_controller({ type = defines.controllers.remote, position = target.position, surface = target.surface })
    player.zoom = 0.5 * player.display_resolution.width / 1920
    if (not s.is_pinned and s.gui and s.gui.wnd_main.valid) then
        player.opened = s.gui.wnd_main
    end
end

--- An item report section's arrow: collapse or expand it, and draw the report again. A
--- collapsed Productivity or Downstream section isn't worked out until it's expanded.
---@param e EventData.on_gui_click
on_detail_section_click = function(e)
    local key = e.element.tags.detail_section --[[@as string?]]
    local s = gui.get_storage(game.get_player(e.player_index) --[[@as LuaPlayer]])
    if (not key) then
        return
    end
    s.detail_closed = s.detail_closed or {}
    s.detail_closed[key] = (not s.detail_closed[key]) or nil
    if (s.result and s.gui and s.gui.wnd_main.valid and s.gui.table_detail) then
        render_detail(s.gui.table_detail, s, s.result)
    end
end

--- A "Made by" row's byproduct arrow: show all of them, or only the first two, and draw the
--- report again. Shown in full is remembered per recipe and building (the row's key).
---@param e EventData.on_gui_click
on_byproducts_click = function(e)
    local key = e.element.tags.byproducts_row --[[@as string?]]
    local s = gui.get_storage(game.get_player(e.player_index) --[[@as LuaPlayer]])
    if (not key) then
        return
    end
    s.byproducts_open = s.byproducts_open or {}
    s.byproducts_open[key] = (not s.byproducts_open[key]) or nil
    if (s.result and s.gui and s.gui.wnd_main.valid and s.gui.table_detail) then
        render_detail(s.gui.table_detail, s, s.result)
    end
end

flib_gui.add_handlers({
    on_detail_section_click = on_detail_section_click,
    on_byproducts_click = on_byproducts_click,
    on_detail_building_click = on_detail_building_click,
    on_detail_item_click = on_detail_item_click,
    on_detail_close_click = on_detail_close_click,
    on_detail_refresh_click = on_detail_refresh_click,
    on_detail_pick_changed = on_detail_pick_changed,
    on_detail_back_click = on_detail_back_click,
    on_detail_forward_click = on_detail_forward_click,
    on_void_surplus_changed = on_void_surplus_changed,
}, nil, "bce")

--- Draw the targets again after a change that waits for Apply.
---@param player LuaPlayer
function gui.refresh_targets(player)
    local s = gui.get_storage(player)
    if (s.gui and s.gui.wnd_main.valid and s.gui.button_add_consumers) then
        render_targets(player, s, s.gui)
        update_visibility(s)
    end
end

--- Redraw the projects pane (trying them: how far it got).
---@param player LuaPlayer
function gui.update_projects(player)
    local s = gui.get_storage(player)
    render_projects(s)
    update_visibility(s)
end

--- The projects pane opened or closed: redraw it, and the Productivity line, which waits while
--- projects are tried. The rest of the window stays as it is.
---@param player LuaPlayer
function gui.projects_toggled(player)
    local s = gui.get_storage(player)
    if (not (s.gui and s.gui.wnd_main.valid)) then
        return
    end
    render_projects(s)
    render_prod(s)
    render_down(s)
    update_visibility(s)
end

--- Redraw the report's Productivity section (its job is done).
---@param player LuaPlayer
function gui.update_prod(player)
    render_prod(gui.get_storage(player))
end

--- Redraw the report's Downstream section (its job is done).
---@param player LuaPlayer
function gui.update_down(player)
    render_down(gui.get_storage(player))
end

--- Show the report of an item in its pane (nil: close it).
---@param player LuaPlayer
---@param id string?
---@param missing { type: string, name: string }? picked, but nothing on the surface makes or uses it
---@param from_history boolean? back or forward: the history stays as it is
function gui.show_item_detail(player, id, missing, from_history)
    local s = gui.get_storage(player)
    s.detail_item = id
    s.detail_missing = missing
    if (not from_history and (id or missing)) then
        -- a new report: it goes after the one shown, and what was ahead of that is dropped
        local h = s.detail_history or { list = {}, pos = 0 }
        s.detail_history = h
        local cur = h.list[h.pos]
        local same = cur and cur.id == id and (cur.missing and cur.missing.type .. "/" .. cur.missing.name)
            == (missing and missing.type .. "/" .. missing.name)
        if (not same) then
            for i = #h.list, h.pos + 1, -1 do
                h.list[i] = nil
            end
            h.list[#h.list + 1] = { id = id, missing = missing }
            if (#h.list > DETAIL_HISTORY) then
                table.remove(h.list, 1)
            end
            h.pos = #h.list
        end
    end
    if (not s.result or not s.gui or not s.gui.wnd_main.valid or not s.gui.table_detail) then
        return
    end
    render_detail(s.gui.table_detail, s, s.result)
end

--- An item that may be voided (anyway, or because you marked it): its tooltip in the item report
--- says Voidable, under its coverage.
---@param item BCE.Item?
---@return boolean
local function voidable_surplus(item)
    return item ~= nil and item.void ~= nil and item.mode == "counted"
end

--- Clickable item icon: opens that item's report.
---@param node Rates.Node
---@param id string
---@param item BCE.Item?
---@param extra LocalisedString? a line above the coverage
local function detail_item_button(node, id, item, extra)
    local data = api.gui.gui_button_and_text(api.node.gui_default(node), nil)
    local button = data.button
    local tip = { "" }
    -- the icon's own tooltip is often empty (the item tooltip comes from elem_tooltip)
    local function line(text)
        if (#tip > 1) then
            tip[#tip + 1] = "\n"
        end
        tip[#tip + 1] = text
    end
    -- its name first, like the report header
    if (data.text and data.text ~= "") then
        line(data.text)
    end
    if (button.tooltip and button.tooltip ~= "") then
        line(button.tooltip)
    end
    if (extra) then
        line(extra)
    end
    if (item and item.coverage) then
        line({ "gui.bottleneck-calc-extreme-detail-coverage", percent(item.coverage) })
    end
    if (voidable_surplus(item)) then
        line({ "gui.bottleneck-calc-extreme-detail-voidable" })
    end
    -- set to unlimited in the Items pane: still listed where it's made, green like there
    local unlimited = item ~= nil and item.mode == "ignored" and item.default_mode == "counted"
    if (unlimited) then
        line({ "gui.bottleneck-calc-extreme-detail-unlimited-by-you" })
    end
    line({ "gui.bottleneck-calc-extreme-detail-click-item" })
    return {
        type = "sprite-button",
        style = unlimited and "flib_slot_button_green" or "flib_slot_button_default",
        style_mods = { size = 32 },
        sprite = button.sprite,
        quality = button.quality and button.quality.name,
        tooltip = tip,
        tags = { detail_id = id, bce_pipette = node_pipette(node) },
        handler = { [defines.events.on_gui_click] = on_detail_item_click },
    }
end

--- The slot at the top of the item report: shows the item or fluid, and takes another one (or a
--- ghost) dropped on it or picked, like the "add consumers" slot.
---@param value SignalID?
---@param item BCE.Item?
local function detail_picker(value, item)
    local tip = { "" }
    if (item and item.coverage) then
        tip[#tip + 1] = { "gui.bottleneck-calc-extreme-detail-coverage", percent(item.coverage) }
        tip[#tip + 1] = "\n"
    end
    if (voidable_surplus(item)) then
        tip[#tip + 1] = { "gui.bottleneck-calc-extreme-detail-voidable" }
        tip[#tip + 1] = "\n"
    end
    tip[#tip + 1] = { value and "gui.bottleneck-calc-extreme-detail-pick-another" or "gui.bottleneck-calc-extreme-detail-pick" }
    return {
        type = "choose-elem-button",
        elem_type = "signal",
        mouse_button_filter = { "left" },
        style = "flib_slot_button_default",
        tooltip = tip,
        tags = { bce_pipette = value and { type = value.type, name = value.name } or nil },
        elem_mods = { elem_value = value },
        handler = { [defines.events.on_gui_elem_changed] = on_detail_pick_changed },
    }
end

--- The slot's value for a report's node: items and fluids (a temperature range shows its fluid).
---@param node Rates.Node
---@return SignalID?
local function node_signal(node)
    if (node.type == "item") then
        return { type = "item", name = node.item.name, quality = node.quality.name }
    elseif (node.type == "fluid") then
        return { type = "fluid", name = node.fluid.name }
    elseif (node.type == "any" and node.details and node.details.type == "any-fluid" and node.details.fluid) then
        return { type = "fluid", name = node.details.fluid.name }
    elseif (node.type == "map-entity") then
        -- a crop a mega-farm grows, for its harvesters
        return { type = "entity", name = node.entity.name }
    end
    return nil
end

---@param coverage number?
local function coverage_color(coverage)
    if (not coverage) then
        return nil
    end
    if (coverage < 1 - 1e-6) then
        return percent(coverage) == "100%" and color_yellow or color_red
    end
    return coverage < 1.05 and color_yellow or color_green
end

--- What the buildings are doing right now.
---@param live BCE.Live?
---@param consumer boolean
---@param split boolean? return (head, tail) around the blocker icons
local function live_caption(live, consumer, split)
    if (not live or live.total == 0) then
        return ""
    end
    local parts = { "", { "gui.bottleneck-calc-extreme-live-working", tostring(live.working), tostring(live.total) } }
    if (live.waiting_this > 0) then
        parts[#parts + 1] = ", [color=#ff6060]"
        parts[#parts + 1] = { "gui.bottleneck-calc-extreme-live-waiting-this", tostring(live.waiting_this) }
        parts[#parts + 1] = "[/color]"
    end
    if (live.stalled > 0) then
        parts[#parts + 1] = ", "
        parts[#parts + 1] = { "gui.bottleneck-calc-extreme-live-stalled", tostring(live.stalled) }
    end
    -- what fills their output goes between head and tail, as icons (live_cell)
    local tail = parts
    if (live.output_full > 0) then
        parts[#parts + 1] = ", "
        parts[#parts + 1] = { "gui.bottleneck-calc-extreme-live-output-full", tostring(live.output_full) }
        if (split) then
            parts[#parts + 1] = " ("
            tail = { "", ")" }
        end
    end
    if (live.other > 0) then
        tail[#tail + 1] = ", "
        tail[#tail + 1] = { "gui.bottleneck-calc-extreme-live-other", tostring(live.other) }
    end
    -- localised strings take at most 20 parameters
    if (#parts > 20) then
        parts = { "", table.unpack(parts, 2, 20) }
    end
    if (split) then
        return parts, tail
    end
    return parts
end

--- "now" column: live_caption, with what fills the output of output-full buildings as icons
--- (at most 2) that show the game's own item tooltip.
---@param live BCE.Live?
---@param consumer boolean
local function live_cell(live, consumer)
    local blockers = live and live.output_full > 0 and live.output_by or {}
    if (#blockers == 0) then
        return { type = "label", caption = live_caption(live, consumer) }
    end
    local head, tail = live_caption(live, consumer, true)
    local flow = { type = "flow", style = "packed_horizontal_flow", style_mods = { vertical_align = "center" },
        { type = "label", caption = head } }
    for k, b in ipairs(blockers) do
        if (k > 2) then
            flow[#flow + 1] = { type = "label", caption = "…" }
            break
        end
        flow[#flow + 1] = { type = "sprite", sprite = b.type .. "/" .. b.name,
            elem_tooltip = { type = b.type, name = b.name },
            style_mods = { stretch_image_to_widget_size = true, width = 16, height = 16 } }
    end
    flow[#flow + 1] = { type = "label", caption = tail }
    return flow
end

--- "waiting for" column: the ingredients stalled buildings lack, as buttons that open their reports.
---@param live BCE.Live?
---@param items table<string, BCE.Item>
local function waiting_cell(live, items)
    local flow = { type = "flow", style = "packed_horizontal_flow", style_mods = { vertical_align = "center" } }
    for k, w in ipairs(live and live.waiting or {}) do
        if (k > 4) then
            flow[#flow + 1] = { type = "label", caption = "…" }
            break
        end
        local tip = { "gui.bottleneck-calc-extreme-detail-waiting-tooltip", tostring(w.n), tostring(live.total) }
        if (w.id and w.node) then
            flow[#flow + 1] = detail_item_button(w.node, w.id, items[w.id], tip)
        else
            -- no node for it in the scan: just its icon
            local t, n = w.icon:match("^%[(%a+)=(.+)%]$")
            local proto = t and prototypes[t] and prototypes[t][n]
            local name = proto and proto.localised_name
            flow[#flow + 1] = { type = "label", caption = w.icon, tooltip = name and { "", name, "\n", tip } or tip }
        end
    end
    return flow
end

--- One effect's icon, repeated up to 4 times, or once with "×N" past that.
---@param icon string rich text
---@param count number
local function effect_icons(icon, count)
    local n = math.floor(count + 0.5)
    if (math.abs(count - n) < 1e-6 and n >= 1 and n <= 4) then
        return string.rep(icon, n)
    end
    local amount = math.abs(count - n) < 1e-6 and tostring(n) or string.format("%.1f", count)
    return icon .. "×" .. amount
end

--- "Current effects:" of a group: its modules and the beacons on it, as rich text icons.
---@param conf Rates.Configuration
local function effects_tooltip(conf)
    if (conf.type == "meta" and conf.children) then
        conf = conf.children[1]
    end
    local fx = conf and conf.module_effects or {}
    local parts = {}
    for _, m in ipairs(fx.modules or {}) do
        parts[#parts + 1] = effect_icons(string.format("[item=%s,quality=%s]", m.module.name, m.quality.name), m.count)
    end
    for _, b in ipairs(fx.beacons or {}) do
        if (not b.beacon.hidden) then
            local text = effect_icons(string.format("[entity=%s,quality=%s]", b.beacon.name, b.quality.name), b.count)
            local inner = {}
            for _, m in ipairs(b.per_beacon_modules or {}) do
                inner[#inner + 1] = effect_icons(string.format("[item=%s,quality=%s]", m.module.name, m.quality.name), m.count)
            end
            if (#inner > 0) then
                text = text .. " (" .. table.concat(inner, " ") .. ")"
            end
            parts[#parts + 1] = text
        end
    end
    if (#parts == 0) then
        return { "gui.bottleneck-calc-extreme-detail-effects", { "gui.bottleneck-calc-extreme-detail-effects-none" } }
    end
    return { "gui.bottleneck-calc-extreme-detail-effects", table.concat(parts, "  ") }
end

--- A cost rounded to a whole number, unless that would make it 0: then one decimal.
---@param x number
local function round_cost(x)
    local r = string.format("%.0f", x)
    if (tonumber(r) == 0 and math.abs(x) >= 0.05) then
        return string.format("%.1f", x)
    end
    return r
end

---@param d BCE.DetailRow
local function detail_row_icons(d)
    local count = math.floor(d.have + 0.5)
    local entity = api.configuration.gui_entity(d.row.conf)
    local conf = d.row.conf
    local entity_name = conf.entity and conf.entity.name
        or (conf.children and conf.children[1].entity and conf.children[1].entity.name)
    local entity_icon = create_node_icon(entity, tostring(count), entity_name and { type = "entity", name = entity_name } or nil)
    local b = entity_icon[1]
    if (b and #(d.row.entities or {}) > 0) then
        -- a button that shows them on the map
        b.style = "flib_slot_button_default"
        b.style_mods = { size = 36 }
        b.ignored_by_interaction = false
        local own = entity_icon.tooltip or b.tooltip
        b.tooltip = { "", (own and own ~= "") and { "", own, "\n" } or "", effects_tooltip(conf), "\n",
            { "gui.bottleneck-calc-extreme-detail-jump", tostring(#d.row.entities) } }
        b.elem_tooltip = entity_icon.elem_tooltip or b.elem_tooltip
        entity_icon.tooltip, entity_icon.elem_tooltip = nil, nil
        local tags = b.tags or {}
        tags.jump_row = d.ri
        b.tags = tags
        b.handler = { [defines.events.on_gui_click] = on_detail_building_click }
    end
    return { type = "flow", direction = "horizontal", style_mods = { vertical_align = "center", horizontal_spacing = 8 },
        create_node_icon(api.configuration.gui_recipe(d.row.conf), nil, recipe_pipette(d.row.conf)), entity_icon }
end

--- "runs" column: the plan's buildings compared to the ones you have.
---@param d BCE.DetailRow
local function runs_cell(d)
    if (not d.x or d.row.is_target) then
        return { type = "label", caption = "" }
    end
    local u = d.have > 0 and d.x / d.have or (d.x > 0 and math.huge or 0)
    local caption = u == math.huge and "—" or percent(u)
    return { type = "label", caption = caption, style_mods = { font_color = u > 1 + 1e-6 and color_red or nil },
        tooltip = { "gui.bottleneck-calc-extreme-detail-runs-tooltip" } }
end

--- A producer's share of its buildings in use: x / have (huge when it has none but runs).
local function runs_share(d)
    if (d.have > 0) then
        return d.x / d.have
    end
    return d.x > 0 and math.huge or 0
end

--- A producer runs below its buildings while another producer of the same item runs past
--- theirs: the solver chose not to use these, because feeding them would grow the factory more.
---@param p table
---@param producers table[]
---@return boolean
local function runs_under_while_others_over(p, producers)
    if (not p.x or p.row.is_target or p.have <= 0 or runs_share(p) >= 1 - 1e-6) then
        return false
    end
    for _, q in ipairs(producers) do
        if (q ~= p and q.x and not q.row.is_target and runs_share(q) > 1 + 1e-6) then
            return true
        end
    end
    return false
end

--- The horizontal rule over each report section.
---@param parent LuaGuiElement
local function detail_separator(parent)
    flib_gui.add(parent, { type = "line", direction = "horizontal", style_mods = { top_margin = 6 } })
end

--- The report sections that can be collapsed (by help key): the ones that take a while to work
--- out, and "Goes to", which can be long. The others are always open.
local COLLAPSIBLE = { prod = true, down = true, ["goes-to"] = true }

--- Whether a report section is expanded (its help key names it).
---@param s BCE.PlayerStorage
---@param key string
---@return boolean
function gui.section_open(s, key)
    return not (COLLAPSIBLE[key] and s.detail_closed and s.detail_closed[key])
end

--- A report section's caption (with an info icon whose tooltip explains the section), after an
--- expand/collapse arrow if it can be collapsed.
---@param player_index integer
---@param caption LocalisedString
---@param help string help key, which also names the section
local function section_header(player_index, caption, help)
    local header = { type = "flow", direction = "horizontal", style_mods = { vertical_align = "center", horizontal_spacing = 2 } }
    if (COLLAPSIBLE[help]) then
        local open = gui.section_open(gui.get_storage(game.get_player(player_index) --[[@as LuaPlayer]]), help)
        header[#header + 1] = { type = "sprite-button", style = "bce_expand_collapse_button",
            sprite = open and "utility/collapse" or "utility/expand",
            tooltip = { open and "gui.bottleneck-calc-extreme-detail-collapse" or "gui.bottleneck-calc-extreme-detail-expand" },
            tags = { detail_section = help }, mouse_button_filter = { "left" },
            handler = { [defines.events.on_gui_click] = on_detail_section_click } }
    end
    header[#header + 1] = { type = "label", caption = { "", caption, " [img=info]" },
        tooltip = { "gui.bottleneck-calc-extreme-help-" .. help }, style = "caption_label" }
    return header
end

---@param parent LuaGuiElement
---@param caption LocalisedString
---@param help string help key: an info icon whose tooltip explains the section, and the section's name
local function detail_caption(parent, caption, help)
    local header = section_header(parent.player_index, caption, help)
    header.style_mods.top_margin = 6
    flib_gui.add(parent, header)
end

--- Extra space left of a report table's first number column, after the icons.
local DETAIL_GAP = 8

--- Gives a report table's second-column cell (the first number) its gap from the icons.
---@param cell table
---@return table
local function detail_gap(cell)
    cell.style_mods = cell.style_mods or {}
    cell.style_mods.left_padding = DETAIL_GAP
    return cell
end

--- A report section as one table: the section caption sits over the icon column, in the
--- headers' row. Column 1 is the icons (`detail_row_icons`), column 2 gets `detail_gap`.
---@param parent LuaGuiElement
---@param caption LocalisedString? nil: none in the table (it's on its own line above)
---@param help string help key: an info icon whose tooltip explains the section
---@param headers LocalisedString[] the headers of columns 2 and on
local function detail_table(parent, caption, help, headers)
    local tbl = parent.add({ type = "table", column_count = #headers + 1 })
    tbl.style.horizontal_spacing = 10
    tbl.style.vertical_spacing = 0
    tbl.style.top_margin = 6
    -- no caption: the section's caption is on its own line above (detail_caption)
    local row = { caption and section_header(parent.player_index, caption, help) or { type = "label", caption = "" } }
    for i, h in ipairs(headers) do
        -- { caption, help = key }: a header with its own info icon
        if (h.help) then
            row[i + 1] = { type = "label", caption = { "", h[1], " [img=info]" }, style_mods = { font_color = color_grey },
                tooltip = { "gui.bottleneck-calc-extreme-help-" .. h.help } }
        else
            row[i + 1] = { type = "label", caption = h, style_mods = { font_color = color_grey } }
        end
    end
    detail_gap(row[2])
    flib_gui.add(tbl, row)
    return tbl
end

--- The report's Productivity section: "calculating" until its job is done, then the list.
---@param s BCE.PlayerStorage
render_prod = function(s)
    local holder = s.gui and s.gui.flow_prod
    if (not holder or not holder.valid) then
        return
    end
    holder.clear()
    local job, result, id = s.prod_job, s.result, s.detail_item
    if (not gui.section_open(s, "prod")) then
        local item = nil
        for _, e in ipairs(result and result.items or {}) do
            if (e.id == id) then
                item = e
            end
        end
        if (item and item.needed > 0) then
            detail_separator(holder)
            detail_caption(holder, { "gui.bottleneck-calc-extreme-detail-prod" }, "prod")
        end
        return
    end
    if (not job or job.result ~= result or job.id ~= id) then
        return
    end
    if (job.phase ~= "done") then
        detail_separator(holder)
        detail_caption(holder, { "gui.bottleneck-calc-extreme-detail-prod" }, "prod")
        -- it waits while projects are tried, so the two don't slow the game down together
        flib_gui.add(holder, { type = "label", style_mods = { font_color = color_grey },
            caption = { gui.projects_running(s) and "gui.bottleneck-calc-extreme-detail-prod-waiting"
                or "gui.bottleneck-calc-extreme-detail-prod-calculating" } })
        return
    end
    if (job.pulling == 0) then
        return
    end
    local items = {} ---@type table<string, BCE.Item>
    for _, e in ipairs(result.items) do
        items[e.id] = e
    end
    local ui = api.node.gui_default(items[id].node)
    local function amt(x, rough)
        local text = api.gui.gui_amount_text(ui, x)
        return rough and { "", "~", text } or text
    end
    local compact = s.is_pinned == true
    do
        detail_separator(holder)
        if (#job.list == 0) then
            detail_caption(holder, { "gui.bottleneck-calc-extreme-detail-prod" }, "prod")
            flib_gui.add(holder, { type = "label", caption = { "gui.bottleneck-calc-extreme-detail-no-prod" } })
        else
            local headers
            if (compact) then
                headers = { { "gui.bottleneck-calc-extreme-detail-col-per-module" },
                    { { "gui.bottleneck-calc-extreme-detail-col-modules" }, help = "prod-modules" }, { "gui.bottleneck-calc-extreme-detail-col-status" } }
            else
                headers = { { "gui.bottleneck-calc-extreme-detail-col-draws" }, { "gui.bottleneck-calc-extreme-detail-col-saves" },
                    { "gui.bottleneck-calc-extreme-detail-col-per-module" }, { { "gui.bottleneck-calc-extreme-detail-col-modules" }, help = "prod-modules" },
                    { "gui.bottleneck-calc-extreme-detail-col-status" }, { "gui.bottleneck-calc-extreme-detail-col-for" } }
            end
            local tbl = detail_table(holder, { "gui.bottleneck-calc-extreme-detail-prod" }, "prod", headers)
            for c = 2, compact and 2 or 4 do
                tbl.style.column_alignments[c] = "right"
            end
            local status_color = { full = color_green, part = color_yellow, none = color_grey }
            local max_rows = settings.get_player_settings(holder.player_index)["bottleneck-calc-extreme-max-rows"].value --[[@as integer]]
            for i, r in ipairs(job.list) do
                if (i > max_rows) then
                    flib_gui.add(holder, { type = "label", caption = { "gui.bottleneck-calc-extreme-more", tostring(#job.list - max_rows) } })
                    break
                end
                local icons = detail_row_icons({ ri = r.ri, row = r.row, have = r.have })
                local m = r.info.module
                local modules = { type = "sprite-button", style = "transparent_slot", style_mods = { size = 32 },
                    sprite = "item/" .. m.name, number = r.modules, ignored_by_interaction = true,
                    tooltip = { "gui.bottleneck-calc-extreme-detail-modules-tooltip", m.localised_name,
                        tostring(r.info.slots), tostring(math.ceil(r.have - 1e-6)) } }
                local status = { type = "label", caption = { "gui.bottleneck-calc-extreme-detail-status-" .. r.status },
                    style_mods = { font_color = status_color[r.status] } }
                local rough_tip = r.rough and { "gui.bottleneck-calc-extreme-detail-rough-tooltip" } or nil
                local per_module = { type = "label", caption = amt(r.per_module, r.rough), tooltip = rough_tip }
                if (compact) then
                    flib_gui.add(tbl, { icons, detail_gap(per_module), modules, status })
                else
                    local makes = { type = "flow", style = "packed_horizontal_flow", style_mods = { vertical_align = "center" } }
                    local k = 0
                    for _, pid in ipairs(r.products) do
                        -- (an item neither made nor needed isn't in the results)
                        if (items[pid]) then
                            k = k + 1
                            if (k > 4) then
                                makes[#makes + 1] = { type = "label", caption = "…" }
                                break
                            end
                            local button = detail_item_button(items[pid].node, pid, items[pid])
                            if (pid == id) then
                                button.style = "flib_slot_button_green"
                            end
                            makes[#makes + 1] = button
                        end
                    end
                    flib_gui.add(tbl, { icons, detail_gap({ type = "label", caption = amt(r.draw, r.rough), tooltip = rough_tip }),
                        { type = "label", caption = amt(r.saves, r.rough), tooltip = rough_tip }, per_module, modules, status, makes })
                end
            end
        end
    end
end

--- An item or fluid as rich text ("" for anything else).
---@param node Rates.Node?
---@return string
local function node_rich_text(node)
    local signal = node and node_signal(node)
    if (not signal or signal.type == "entity") then
        return ""
    end
    if (signal.quality and signal.quality ~= "normal") then
        return "[" .. signal.type .. "=" .. signal.name .. ",quality=" .. signal.quality .. "]"
    end
    return "[" .. signal.type .. "=" .. signal.name .. "]"
end

--- "the past 23 minutes" / "the past 2.5 hours"
---@param ticks integer
local function span_text(ticks)
    local minutes = ticks / 3600
    if (minutes < 1.5) then
        return { "gui.bottleneck-calc-extreme-detail-down-span-minute" }
    elseif (minutes < 90) then
        return { "gui.bottleneck-calc-extreme-detail-down-span-minutes", tostring(math.floor(minutes + 0.5)) }
    end
    return { "gui.bottleneck-calc-extreme-detail-down-span-hours", string.format("%.1f", minutes / 60) }
end

--- The Downstream "past hour" tooltip: how hard the group ran, and how it was found out.
---@param r BCE.DownRow
---@param span integer? ticks the craft counts cover
local function down_hour_tooltip(r, span)
    local ran, x = string.format("%.1f", r.ran), string.format("%.1f", r.x)
    if (r.why == "count") then
        return { "gui.bottleneck-calc-extreme-detail-down-hour-count", ran, x, span_text(span or 0) }
    end
    return { "gui.bottleneck-calc-extreme-detail-down-hour-exact-" .. r.why, ran, x, node_rich_text(r.why_node) }
end

--- The Downstream section's countdown to its first count, in seconds, with how many buildings
--- wait for it.
---@param job table
local function down_first_note(job)
    return { "gui.bottleneck-calc-extreme-detail-down-first-note", tostring(job.gathering),
        tostring(math.max(1, math.ceil((job.first_at - game.tick) / 60))) }
end

--- Waiting for the first count: the seconds left in its note, in place.
---@param player LuaPlayer
function gui.update_down_wait(player)
    local s = gui.get_storage(player)
    local holder = s.gui and s.gui.flow_down
    local job = s.down_job
    if (not holder or not holder.valid or not job or not job.first_at or job.phase ~= "done") then
        return
    end
    local function walk(el)
        local tags = el.tags
        if (tags and tags.down_note) then
            el.caption = down_first_note(job)
        end
        for _, c in ipairs(el.children) do
            walk(c)
        end
    end
    walk(holder)
end

--- The report's Downstream section: the groups that consumed the item beyond what the plan
--- wants from them over the past hour, biggest first. "Calculating" until its job is done.
---@param s BCE.PlayerStorage
render_down = function(s)
    local holder = s.gui and s.gui.flow_down
    if (not holder or not holder.valid) then
        return
    end
    holder.clear()
    local job, result, id = s.down_job, s.result, s.detail_item
    local caption = { "gui.bottleneck-calc-extreme-detail-down" }
    if (not gui.section_open(s, "down")) then
        local found = false
        for _, e in ipairs(result and result.items or {}) do
            found = found or e.id == id
        end
        if (found) then
            detail_separator(holder)
            detail_caption(holder, caption, "down")
        end
        return
    end
    if (not job or job.result ~= result or job.id ~= id) then
        return
    end
    detail_separator(holder)
    if (job.phase ~= "done") then
        detail_caption(holder, caption, "down")
        flib_gui.add(holder, { type = "label", style_mods = { font_color = color_grey },
            caption = { gui.projects_running(s) and "gui.bottleneck-calc-extreme-detail-prod-waiting"
                or "gui.bottleneck-calc-extreme-detail-prod-calculating" } })
        return
    end
    -- buildings not counted yet (the first count is still to come): a note at the bottom
    local waiting = (job.gathering or 0) > 0 and job.first_at
    if (#job.list == 0) then
        detail_caption(holder, caption, "down")
        if (waiting) then
            flib_gui.add(holder, { type = "label", caption = down_first_note(job), tags = { down_note = true },
                style_mods = { font_color = color_grey, single_line = false } })
        else
            flib_gui.add(holder, { type = "label", caption = { "gui.bottleneck-calc-extreme-detail-down-none" } })
        end
        return
    end
    local items = {} ---@type table<string, BCE.Item>
    for _, e in ipairs(result.items) do
        items[e.id] = e
    end
    local ui = api.node.gui_default(items[id] and items[id].node or job.list[1].row.amounts[1].node)
    local function amt(x, rough)
        local text = api.gui.gui_amount_text(ui, x)
        return rough and { "", "~", text } or text
    end
    local compact = s.is_pinned == true
    local headers = { { { "gui.bottleneck-calc-extreme-detail-col-past-hour" }, help = "down-hour" },
        { "gui.bottleneck-calc-extreme-detail-col-runs" } }
    if (not compact) then
        headers[#headers + 1] = { { "gui.bottleneck-calc-extreme-detail-col-right-now" }, help = "down-now" }
    end
    headers[#headers + 1] = { "gui.bottleneck-calc-extreme-detail-col-through" }
    if (not compact) then
        headers[#headers + 1] = { "gui.bottleneck-calc-extreme-detail-col-for" }
        headers[#headers + 1] = { { "gui.bottleneck-calc-extreme-detail-col-chain" }, help = "down-chain" }
    end
    -- the caption on its own line, like the Items pane's sections: the columns are many
    detail_caption(holder, caption, "down")
    local tbl = detail_table(holder, nil, "down", headers)
    for c = 2, compact and 3 or 4 do
        tbl.style.column_alignments[c] = "right"
    end
    local max_rows = settings.get_player_settings(holder.player_index)["bottleneck-calc-extreme-max-rows"].value --[[@as integer]]
    for i, r in ipairs(job.list) do
        if (i > max_rows) then
            flib_gui.add(holder, { type = "label", caption = { "gui.bottleneck-calc-extreme-more", tostring(#job.list - max_rows) } })
            break
        end
        local icons = detail_row_icons({ ri = r.ri, row = r.row, have = r.have })
        local hour_tip = down_hour_tooltip(r, job.span)
        if (r.rough) then
            hour_tip = { "", hour_tip, "\n\n", { "gui.bottleneck-calc-extreme-detail-rough-tooltip" } }
        end
        local hour = { type = "label", caption = amt(r.draw, r.rough), tooltip = hour_tip }
        local runs = runs_cell({ x = r.x, have = r.have, row = r.row })
        local through = { type = "label", caption = "" }
        local via = r.via and items[r.via]
        if (via) then
            through = detail_item_button(via.node, r.via, via)
            if (r.via == id) then
                through.style = "flib_slot_button_green"
            end
        end
        if (compact) then
            flib_gui.add(tbl, { icons, detail_gap(hour), runs, through })
        else
            -- right now: the buildings working this moment, past what the plan runs
            local live = detail.read_live(r.row, nil, nil)
            local now = { type = "flow", style = "packed_horizontal_flow", style_mods = { vertical_align = "center" },
                tooltip = { "gui.bottleneck-calc-extreme-detail-down-now-tooltip", tostring(live.working), tostring(live.total),
                    string.format("%.1f", r.x) },
                { type = "label", caption = amt(math.max(0, live.working - r.x) * r.per, r.rough), ignored_by_interaction = true },
                { type = "label", caption = " " .. live.working .. "/" .. live.total, ignored_by_interaction = true,
                    style_mods = { font_color = color_grey } } }
            local makes = { type = "flow", style = "packed_horizontal_flow", style_mods = { vertical_align = "center" } }
            if (r.sink) then
                makes[1] = { type = "label", caption = { "gui.bottleneck-calc-extreme-detail-down-sink" },
                    style_mods = { font_color = color_grey }, tooltip = { "gui.bottleneck-calc-extreme-detail-down-sink-tooltip" } }
            end
            local k = 0
            for _, pid in ipairs(r.products) do
                -- (an item neither made nor needed isn't in the results)
                if (items[pid]) then
                    k = k + 1
                    if (k > 3) then
                        makes[#makes + 1] = { type = "label", caption = "…" }
                        break
                    end
                    makes[#makes + 1] = detail_item_button(items[pid].node, pid, items[pid])
                end
            end
            local chain = { type = "flow", style = "packed_horizontal_flow", style_mods = { vertical_align = "center" } }
            for j, f in ipairs(r.followers) do
                if (j > 4) then
                    chain[#chain + 1] = { type = "label", caption = { "", "+", tostring(#r.followers - 4) },
                        tooltip = { "gui.bottleneck-calc-extreme-detail-down-chain-more", tostring(#r.followers - 4) } }
                    break
                end
                local icon = create_node_icon(api.configuration.gui_recipe(f.row.conf), nil, recipe_pipette(f.row.conf))
                if (icon[1]) then
                    icon[1].style_mods = { size = 28 }
                end
                local tip = { "gui.bottleneck-calc-extreme-detail-down-follower-tooltip", tostring(math.floor(f.have + 0.5)), amt(f.draw, f.rough) }
                local target = (icon[1] and icon[1].ignored_by_interaction == false) and icon[1] or icon
                target.tooltip = target.tooltip and { "", target.tooltip, "\n", tip } or tip
                chain[#chain + 1] = icon
            end
            flib_gui.add(tbl, { icons, detail_gap(hour), runs, now, through, makes, chain })
        end
    end
    -- how long the craft counts cover, when not about an hour
    local note, note_tags = nil, nil
    if (waiting) then
        note, note_tags = down_first_note(job), { down_note = true }
    elseif (job.span and (job.span < 50 * 3600 or job.span > 75 * 3600)) then
        note = { "gui.bottleneck-calc-extreme-detail-down-span-note", span_text(job.span) }
    end
    if (note) then
        flib_gui.add(holder, { type = "label", caption = note, tags = note_tags, style_mods = { font_color = color_grey, single_line = false } })
    end
end

---@param parent LuaGuiElement
---@param s BCE.PlayerStorage
---@param result BCE.Result
render_detail = function(parent, s, result)
    parent.clear()
    local max_rows = settings.get_player_settings(parent.player_index)["bottleneck-calc-extreme-max-rows"].value --[[@as integer]]
    update_detail_nav(s)
    local d = s.detail_item and s.scan and result and detail.build(s.scan, result, s.detail_item)
    local scroll = s.gui and s.gui.scroll_detail
    if (scroll and scroll.valid) then
        -- at least this wide (no report: the compact width), and as wide as the pane: a fixed
        -- width left the pane's background showing to its right when the pane was wider
        scroll.style.minimal_width = s.is_pinned and DETAIL_WIDTH_COMPACT - COMPACT_SHIFT
            or (not d) and DETAIL_WIDTH_COMPACT or DETAIL_WIDTH
        scroll.style.maximal_width = 100000
        scroll.style.horizontally_stretchable = true
    end
    if (not d) then
        -- nothing picked, or something no building on this surface makes or uses
        local missing = s.detail_missing
        local proto = missing and prototypes and prototypes[missing.type] and prototypes[missing.type][missing.name]
        local value = proto and { type = missing.type, name = missing.name } or nil
        flib_gui.add(parent, { type = "flow", direction = "horizontal", style_mods = { vertical_align = "center" },
            detail_picker(value, nil),
            { type = "label", style_mods = { font_color = { 0.6, 0.6, 0.6 }, single_line = false, width = 340, left_margin = 8 },
                caption = value and { "gui.bottleneck-calc-extreme-detail-not-found", proto.localised_name }
                    or { "gui.bottleneck-calc-extreme-detail-empty" } } })
        return
    end
    local items = {} ---@type table<string, BCE.Item>
    for _, e in ipairs(result.items) do
        items[e.id] = e
    end
    local ui = api.node.gui_default(d.node)
    local function amt(x)
        return api.gui.gui_amount_text(ui, x)
    end

    local item = d.item
    local summary = { type = "flow", direction = "horizontal", style_mods = { vertical_align = "center" } }
    local signal = node_signal(d.node)
    if (signal) then
        summary[#summary + 1] = detail_picker(signal, item)
    else
        -- heat and such: its icon, and an empty slot to pick something else
        local icon = detail_item_button(d.node, d.id, item)
        icon.handler, icon.tags.detail_id = nil, nil
        icon.style_mods = nil
        icon.tooltip = item and item.coverage and { "gui.bottleneck-calc-extreme-detail-coverage", percent(item.coverage) } or nil
        summary[#summary + 1] = icon
        summary[#summary + 1] = detail_picker(nil, nil)
    end
    summary[#summary + 1] =
        { type = "label", caption = api.gui.gui_button_and_text(ui, nil).text, style = "bold_label", style_mods = { left_margin = 4 } }
    local compact = s.is_pinned == true
    local row_extra = result.row_extra or {}
    local projects = result.projects and result.projects.list and result.projects or nil
    --- The regret of the new buildings of these rows: a project that makes most of them unnecessary.
    local function regret_of(ris)
        if (not projects) then
            return nil
        end
        local p, _, rank = model.regret(projects, ris, row_extra)
        return p and { project = p, rank = rank } or nil
    end
    if (item) then
        if (not compact) then
            -- needed, then the new buildings the plan adds for it, then what the factory can make
            local needed = { type = "flow", style = "packed_horizontal_flow",
                style_mods = { vertical_align = "center", left_margin = 12 },
                { type = "label", caption = { "gui.bottleneck-calc-extreme-detail-summary-needed", amt(item.needed) } } }
            local ris = model.extra_rows_of(result, d.id)
            local n = 0
            for _, ri in ipairs(ris) do
                n = n + row_extra[ri]
            end
            if (n > 1e-3) then
                needed[#needed + 1] = { type = "label", style_mods = { left_margin = 4 },
                    caption = { "gui.bottleneck-calc-extreme-detail-summary-new", string.format("%.1f", n) },
                    tooltip = { "gui.bottleneck-calc-extreme-detail-summary-new-tooltip",
                        string.format("%.2f", (result.price or {})[d.id] or 0), amt(1) } }
                if (item.coverage and item.coverage < 1 - 1e-6) then
                    local regret = regret_of(ris)
                    if (regret) then
                        local mark = regret_mark(regret)
                        mark.style_mods.left_margin = 2
                        needed[#needed + 1] = mark
                    end
                end
            end
            summary[#summary + 1] = needed
            -- a wider gap after "(N buildings)"
            summary[#summary + 1] = { type = "label", style_mods = { left_margin = n > 1e-3 and 8 or 4 },
                caption = { "gui.bottleneck-calc-extreme-detail-summary-make", amt(item.capacity) } }
        end
        summary[#summary + 1] = { type = "label", caption = difference_caption(item.capacity, item.needed, amt),
            style_mods = { left_margin = 8 } }
    end
    flib_gui.add(parent, summary)

    --- "add" column: the buildings the plan adds to this group beyond the ones you have.
    ---@param ri integer
    ---@param with_regret boolean
    local function new_cell(ri, with_regret)
        local x = row_extra[ri]
        if (not x or x <= 1e-3) then
            return { type = "label", caption = "" }
        end
        local flow = { type = "flow", style = "packed_horizontal_flow", style_mods = { vertical_align = "center" },
            { type = "label", caption = string.format("+%.1f", x) } }
        local regret = with_regret and regret_of({ ri }) or nil
        if (regret) then
            flow[#flow + 1] = regret_mark(regret)
        end
        return flow
    end

    -- where it comes from
    detail_separator(parent)
    if (#d.producers == 0) then
        detail_caption(parent, { "gui.bottleneck-calc-extreme-detail-made-by" }, "made-by")
        flib_gui.add(parent, { type = "label", caption = { "gui.bottleneck-calc-extreme-detail-no-producers" } })
    else
        local tbl
        if (compact) then
            tbl = detail_table(parent, { "gui.bottleneck-calc-extreme-detail-made-by" }, "made-by", { { "gui.bottleneck-calc-extreme-col-difference" },
                { "gui.bottleneck-calc-extreme-detail-col-runs" }, { "gui.bottleneck-calc-extreme-detail-col-new" },
                { "gui.bottleneck-calc-extreme-detail-col-short-inputs" } })
            for c = 2, 4 do
                tbl.style.column_alignments[c] = "right"
            end
        else
            tbl = detail_table(parent, { "gui.bottleneck-calc-extreme-detail-made-by" }, "made-by", { { "gui.bottleneck-calc-extreme-detail-col-can-make" },
                { "gui.bottleneck-calc-extreme-detail-col-makes" }, { "gui.bottleneck-calc-extreme-detail-col-runs" },
                { "gui.bottleneck-calc-extreme-detail-col-new" },
                { "gui.bottleneck-calc-extreme-detail-col-also" }, { "gui.bottleneck-calc-extreme-detail-col-short-inputs" },
                { "gui.bottleneck-calc-extreme-detail-col-now" }, { "gui.bottleneck-calc-extreme-detail-col-waiting" } })
            for c = 2, 5 do
                tbl.style.column_alignments[c] = "right"
            end
        end
        for i, p in ipairs(d.producers) do
            if (i > max_rows) then
                flib_gui.add(parent, { type = "label", caption = { "gui.bottleneck-calc-extreme-more", tostring(#d.producers - max_rows) } })
                break
            end
            local icons = detail_row_icons(p)
            local also = { type = "flow", style = "packed_horizontal_flow", style_mods = { vertical_align = "center" } }
            -- more than 3: the first 2 and a ">" that shows them all (then a "<" to fold them)
            local by = p.byproducts or {}
            local open = s.byproducts_open and s.byproducts_open[p.row.key]
            local folds = #by > 3
            for k, id in ipairs(by) do
                if (folds and not open and k > 2) then
                    break
                end
                also[#also + 1] = detail_item_button(items[id].node, id, items[id])
            end
            if (folds) then
                also[#also + 1] = { type = "sprite-button", style = "bce_expand_collapse_button",
                    sprite = open and "bottleneck-calc-extreme-collapse-left" or "utility/expand",
                    tooltip = open and { "gui.bottleneck-calc-extreme-detail-byproducts-fewer" }
                        or { "gui.bottleneck-calc-extreme-detail-byproducts-all", tostring(#by - 2) },
                    tags = { byproducts_row = p.row.key }, mouse_button_filter = { "left" },
                    handler = { [defines.events.on_gui_click] = on_byproducts_click } }
            end
            -- inputs: short ones first (lowest coverage first, red), then the rest; at most 4
            local short = { type = "flow", style = "packed_horizontal_flow", style_mods = { vertical_align = "center" } }
            local short_list = {}
            for _, id in ipairs(p.short_inputs or {}) do
                short_list[#short_list + 1] = items[id]
            end
            table.sort(short_list, function(a, b) return a.coverage < b.coverage end)
            for _, e in ipairs(short_list) do
                local button = detail_item_button(e.node, e.id, e)
                button.style = "flib_slot_button_red"
                short[#short + 1] = button
            end
            local others = p.other_inputs or {}
            for k, id in ipairs(others) do
                if (#short_list + k > 4) then
                    short[#short + 1] = { type = "label", caption = "…" }
                    break
                end
                short[#short + 1] = detail_item_button(items[id].node, id, items[id])
            end
            if (compact) then
                flib_gui.add(tbl, {
                    icons,
                    detail_gap({ type = "label", caption = p.x and difference_caption(p.can_make, p.rate, amt) or "",
                        tooltip = not p.x and { "gui.bottleneck-calc-extreme-detail-not-for-targets-tooltip-made" } or nil }),
                    runs_cell(p),
                    new_cell(p.ri, true),
                    short,
                })
            else
                local held_back = runs_under_while_others_over(p, d.producers)
                flib_gui.add(tbl, {
                    icons,
                    detail_gap({ type = "label", caption = amt(p.can_make) }),
                    { type = "label", caption = p.x and (held_back and { "", "[img=info] ", amt(p.rate) } or amt(p.rate)) or "",
                        tooltip = not p.x and { "gui.bottleneck-calc-extreme-detail-not-for-targets-tooltip-made" }
                            or (held_back and { "gui.bottleneck-calc-extreme-detail-held-back-tooltip" }) or nil },
                    runs_cell(p),
                    new_cell(p.ri, true),
                    also,
                    short,
                    live_cell(p.live, false),
                    waiting_cell(p.live, items),
                })
            end
        end
    end

    -- where it goes
    detail_separator(parent)
    if (not gui.section_open(s, "goes-to")) then
        detail_caption(parent, { "gui.bottleneck-calc-extreme-detail-goes-to" }, "goes-to")
    elseif (#d.consumers == 0) then
        detail_caption(parent, { "gui.bottleneck-calc-extreme-detail-goes-to" }, "goes-to")
        flib_gui.add(parent, { type = "label", caption = { "gui.bottleneck-calc-extreme-detail-no-consumers" } })
    else
        local headers = { { "gui.bottleneck-calc-extreme-detail-col-uses" },
            { "gui.bottleneck-calc-extreme-detail-col-runs" }, { "gui.bottleneck-calc-extreme-detail-col-new" },
            { "gui.bottleneck-calc-extreme-detail-col-for" } }
        if (not compact) then
            headers[#headers + 1] = { "gui.bottleneck-calc-extreme-detail-col-now" }
            headers[#headers + 1] = { "gui.bottleneck-calc-extreme-detail-col-waiting" }
        end
        local tbl = detail_table(parent, { "gui.bottleneck-calc-extreme-detail-goes-to" }, "goes-to", headers)
        for col = 2, 4 do
            tbl.style.column_alignments[col] = "right"
        end
        for i, c in ipairs(d.consumers) do
            if (i > max_rows) then
                flib_gui.add(parent, { type = "label", caption = { "gui.bottleneck-calc-extreme-more", tostring(#d.consumers - max_rows) } })
                break
            end
            local icons = detail_row_icons(c)
            local uses
            if (c.x) then
                uses = { type = "label", caption = amt(c.rate) }
            else
                uses = { type = "label", caption = { "gui.bottleneck-calc-extreme-detail-not-for-targets" },
                    style_mods = { font_color = color_grey },
                    tooltip = { "gui.bottleneck-calc-extreme-detail-not-for-targets-tooltip", amt(c.per_building * c.have) } }
            end
            -- outputs: short ones first (lowest coverage first, red), then the rest; at most 4
            -- unless more are short
            local makes = { type = "flow", style = "packed_horizontal_flow", style_mods = { vertical_align = "center" } }
            local n_short = 0
            for _, id in ipairs(c.products or {}) do
                local e = items[id]
                if (e.coverage and e.coverage < 1) then
                    n_short = n_short + 1
                end
            end
            local shown = 0
            for _, id in ipairs(c.products or {}) do
                local e = items[id]
                local is_short = e.coverage and e.coverage < 1
                if (not is_short and math.max(shown, n_short) >= 4) then
                    makes[#makes + 1] = { type = "label", caption = "…" }
                    break
                end
                local button = detail_item_button(e.node, id, e)
                if (is_short) then
                    button.style = "flib_slot_button_red"
                end
                makes[#makes + 1] = button
                shown = shown + 1
            end
            local cells = { icons, detail_gap(uses), runs_cell(c), new_cell(c.ri, false), makes }
            if (not compact) then
                cells[#cells + 1] = live_cell(c.live, true)
                cells[#cells + 1] = waiting_cell(c.live, items)
            end
            flib_gui.add(tbl, cells)
        end
    end

    -- on to the targets
    if (#d.path > 0) then
        detail_separator(parent)
        detail_caption(parent, { "gui.bottleneck-calc-extreme-detail-path" }, "path")
        local flow = { type = "flow", direction = "horizontal", style_mods = { vertical_align = "top", horizontal_spacing = 2 } }
        --- Every step is a 32 px icon over a small label, so arrows and the target get an empty
        --- label under them too and line up with the item buttons.
        local function column(top, caption, color)
            return {
                type = "flow", direction = "vertical", style_mods = { horizontal_align = "center", vertical_spacing = 0 },
                top,
                { type = "label", caption = caption, style_mods = { font = "default-small-semibold", font_color = color } },
            }
        end
        local function add_step(e)
            flow[#flow + 1] = column(detail_item_button(e.node, e.id, e), e.coverage and percent(e.coverage) or " ",
                coverage_color(e.coverage))
        end
        if (item) then
            add_step(item)
        end
        for _, step in ipairs(d.path) do
            flow[#flow + 1] = column({ type = "label", caption = "→",
                style_mods = { font = "default-large", height = 32, vertical_align = "center" } }, " ")
            if (step.id) then
                if (#flow > 36) then
                    flow[#flow] = column({ type = "label", caption = "…",
                        style_mods = { height = 32, vertical_align = "center" } }, " ")
                    break
                end
                -- an item neither made nor needed isn't in the results (with "Restrict voiding"
                -- on, a blocked chain): shown without a coverage
                local e = items[step.id]
                local node = not e and s.solved and s.solved.nodes and s.solved.nodes[step.id]
                if (node) then
                    e = { id = step.id, node = node.node }
                end
                if (e) then
                    add_step(e)
                end
            elseif (step.row) then
                local icon = create_node_icon(api.configuration.gui_recipe(step.row.conf), nil, recipe_pipette(step.row.conf))
                if (icon[1]) then
                    icon[1].style_mods = { size = 32 }
                end
                flow[#flow + 1] = column(icon, " ")
            end
        end
        -- the whole report scrolls sideways when it is too wide
        flib_gui.add(parent, flow)
    end

    -- where productivity modules cut the demand for it the most: in its own flow, filled in
    -- once its job is done (on a big base that takes a few dozen ticks)
    s.gui.flow_prod = parent.add({ type = "flow", direction = "vertical" })
    local player = game.get_player(parent.player_index)
    if (player and item and item.needed > 0 and not gui.section_open(s, "prod")) then
        -- collapsed: not started (control.lua doesn't step one already running)
        if (s.prod_job and (s.prod_job.result ~= result or s.prod_job.id ~= d.id)) then
            s.prod_job = nil
        end
    elseif (player and item and item.needed > 0) then
        local job = s.prod_job
        if (not job or job.result ~= result or job.id ~= d.id) then
            job = detail.productivity_start(s.scan, result, d.id, player.force)
            s.prod_job = job
            -- a small one is done right away, without a "calculating" flash (not while projects
            -- are tried: then it waits)
            if (not gui.projects_running(s)) then
                detail.productivity_step(job, detail.PROD_WORK_PER_TICK)
            end
        end
    else
        s.prod_job = nil
    end
    render_prod(s)

    -- the groups that consumed it beyond the plan over the past hour: in its own flow, worked
    -- out after Productivity
    s.gui.flow_down = parent.add({ type = "flow", direction = "vertical" })
    if (player and item and not gui.section_open(s, "down")) then
        if (s.down_job and (s.down_job.result ~= result or s.down_job.id ~= d.id)) then
            s.down_job = nil
        end
    elseif (player and item) then
        local job = s.down_job
        if (not job or job.result ~= result or job.id ~= d.id) then
            s.down_job = detail.downstream_start(s.scan, result, d.id, player.force)
        end
    else
        s.down_job = nil
    end
    render_down(s)
end

-- ---------------------------------------------------------------------------
-- projects pane

--- Width of the build cost and running cost savings bars.
local BAR_WIDTH = 90
local BAR_COLOR = { r = 0.2, g = 1, b = 0.2 }
local BAR_RED = { r = 1, g = 0.25, b = 0.2 }
--- Rows listed in a project's "no longer needed" and "more needed" columns.
local PROJECT_DOWNS = 4
local PROJECT_UPS = 3

--- A group's recipe, small, with how its new buildings change.
---@param row BCE.Row
---@param d number
local function project_change(row, d, icon_only)
    local icon = create_node_icon(api.configuration.gui_recipe(row.conf), nil, recipe_pipette(row.conf))
    if (icon[1]) then
        icon[1].style_mods = { size = 28 }
    end
    local conf = row.conf
    if (conf.type == "meta" and conf.children) then
        conf = conf.children[1]
    end
    local entity = conf and conf.entity
    local key = d < 0 and "gui.bottleneck-calc-extreme-projects-change-down-tooltip"
        or "gui.bottleneck-calc-extreme-projects-change-up-tooltip"
    local tip = { key, round_cost(math.abs(d)), entity and ("[entity=" .. entity.name .. "]") or "",
        entity and entity.localised_name or "" }
    if (icon_only) then
        -- the number moves to the tooltip
        local target = (icon[1] and icon[1].ignored_by_interaction == false) and icon[1] or icon
        target.tooltip = target.tooltip and { "", target.tooltip, "\n", tip } or tip
        return icon
    end
    return {
        type = "flow",
        style = "packed_horizontal_flow",
        style_mods = { vertical_align = "center", right_margin = 6 },
        icon,
        { type = "label", caption = (d < 0 and "-" or "+") .. round_cost(math.abs(d)),
            tooltip = tip },
    }
end

---@param value number 0..1
---@param tooltip LocalisedString
local function bar(value, tooltip)
    return { type = "progressbar", value = math.max(0, math.min(1, value)), tooltip = tooltip,
        style_mods = { width = BAR_WIDTH, color = BAR_COLOR } }
end

--- A red bar that fills from the right: an empty bar, then a full red one. Past 1 it is full.
---@param value number 0.. (1 = full)
---@param tooltip LocalisedString
local function red_bar(value, tooltip)
    local w = math.floor(BAR_WIDTH * math.max(0, math.min(1, value)) + 0.5)
    w = math.max(w, 4)
    if (w > BAR_WIDTH - 4) then
        return { type = "progressbar", value = 1, tooltip = tooltip, style_mods = { width = BAR_WIDTH, color = BAR_RED } }
    end
    return { type = "flow", style = "packed_horizontal_flow", tooltip = tooltip, style_mods = { width = BAR_WIDTH },
        { type = "progressbar", value = 0, ignored_by_interaction = true, style_mods = { width = BAR_WIDTH - w } },
        { type = "progressbar", value = 1, ignored_by_interaction = true, style_mods = { width = w, color = BAR_RED } },
    }
end

--- The other buildings that can make a project's recipe, and how many of each give the same output.
---@param p BCE.Project
---@return LocalisedString?
local function alternatives_tooltip(p)
    local alts = p.alternatives
    if (not alts or #alts == 0) then
        return nil
    end
    local out = { "", { "gui.bottleneck-calc-extreme-projects-alts-title" } }
    local shown, total = 0, 0
    for _, a in ipairs(alts) do
        if (not a.prod) then
            total = total + 1
        end
        if (a.prod or shown < model.SHOW_ALTERNATIVES) then
            if (not a.prod) then
                shown = shown + 1
            end
            local line = "\n[entity=" .. a.entity.name .. "]"
            for _, m in ipairs(a.modules) do
                line = line .. "[item=" .. m.module.name .. "]"
            end
            out[#out + 1] = line .. " " .. string.format("%.1f", a.count)
        end
    end
    if (total > shown) then
        out[#out + 1] = { "", "\n", { "gui.bottleneck-calc-extreme-projects-alts-more", tostring(total - shown) } }
    end
    return out
end

---@param s BCE.PlayerStorage
render_projects = function(s)
    local ui = s.gui
    local holder = ui and ui.table_projects
    if (not holder or not holder.valid) then
        return
    end
    holder.clear()
    local result = s.result
    if (not result) then
        return
    end
    -- compact: no "no longer needed" or "more needed" columns. Without details: the icons of the
    -- first, without their numbers, and no "more needed"
    local compact = s.is_pinned == true
    local details = s.projects_details == true
    local toggle = ui.button_projects_details
    if (toggle and toggle.valid) then
        toggle.visible = not compact
        toggle.sprite = details and "utility/collapse" or "utility/expand"
        toggle.tooltip = { details and "gui.bottleneck-calc-extreme-projects-details-hide"
            or "gui.bottleneck-calc-extreme-projects-details-show" }
    end
    local grey = { font_color = color_grey }
    local pr = result.projects
    if (not pr) then
        local job = s.proj_job
        if (job and job.phase == "cands") then
            flib_gui.add(holder, { type = "label", style_mods = grey, caption = { "gui.bottleneck-calc-extreme-projects-looking" } })
        elseif (job) then
            flib_gui.add(holder, { type = "label", style_mods = grey, caption = { "gui.bottleneck-calc-extreme-projects-trying",
                tostring(math.min(job.k, #job.tests)), tostring(#job.tests) } })
        end
        return
    end
    if (#pr.list == 0) then
        flib_gui.add(holder, { type = "label", caption = { "gui.bottleneck-calc-extreme-projects-none" } })
        return
    end
    local tbl = holder.add({ type = "table", column_count = compact and 4 or (details and 6 or 5) })
    tbl.style.horizontal_spacing = 10
    tbl.style.vertical_spacing = 2
    tbl.style.column_alignments[2] = "right"
    tbl.style.column_alignments[3] = "center"
    tbl.style.column_alignments[4] = "center"
    local function header(key, help)
        return { type = "label", caption = help and { "", { key }, " [img=info]" } or { key }, style_mods = grey,
            tooltip = help and { "gui.bottleneck-calc-extreme-help-" .. help } or nil }
    end
    local headers = {
        { type = "label", caption = "" },
        header("gui.bottleneck-calc-extreme-projects-col-build", "projects-build"),
        header("gui.bottleneck-calc-extreme-projects-col-saves", "projects-saves"),
        header("gui.bottleneck-calc-extreme-projects-col-rent", "projects-rent"),
    }
    if (not compact and details) then
        headers[5] = header("gui.bottleneck-calc-extreme-projects-col-downs", "projects-downs")
        headers[6] = header("gui.bottleneck-calc-extreme-projects-col-ups", "projects-ups")
    elseif (not compact) then
        headers[5] = header("gui.bottleneck-calc-extreme-projects-col-downs", "projects-replaces")
    end
    flib_gui.add(tbl, headers)
    local max_saved, max_rent = 0, 0
    for _, p in ipairs(pr.list) do
        max_saved = math.max(max_saved, p.saved)
        max_rent = math.max(max_rent, -p.drent)
    end
    -- a full green bar takes at least 4% of the plan's build cost, so weak projects don't look strong
    max_saved = math.max(max_saved, 0.04 * (pr.extra_hassle or 0))
    -- likewise 2% of the plan's running cost (lower: projects seldom save much of it)
    max_rent = math.max(max_rent, 0.02 * (pr.total_rent or 0))
    local rows = s.scan and s.scan.rows or {}
    for k, p in ipairs(pr.list) do
        local quality = p.quality or prototypes.quality.normal
        local conf = { type = "crafting-machine", entity = p.entity, quality = quality, module_effects = p.module_effects or {},
            recipe = p.recipe, recipe_quality = quality }
        local alts_tip = alternatives_tooltip(p)
        local entity_icon = create_node_icon(api.configuration.gui_entity(conf), nil, { type = "entity", name = p.entity.name })
        if (alts_tip) then
            -- under the building's own tooltip
            local target = (entity_icon[1] and entity_icon[1].ignored_by_interaction == false) and entity_icon[1] or entity_icon
            local own = target.tooltip
            target.tooltip = (own and own ~= "") and { "", own, "\n\n", alts_tip } or alts_tip
        end
        local icons = { type = "flow", style = "packed_horizontal_flow", style_mods = { vertical_align = "center" },
            { type = "label", caption = tostring(k), style_mods = { font_color = color_grey, width = 20 } },
            create_node_icon(api.configuration.gui_recipe(conf), nil, recipe_pipette(conf)),
            entity_icon,
        }
        -- the modules it was tried with (a Pyanodon's farm's own): the hidden TURD beacon fills itself
        for _, m in ipairs(conf.module_effects.modules or {}) do
            icons[#icons + 1] = create_node_icon(api.node.gui_default(api.node.create.item(m.module, m.quality)),
                tostring(m.count), { type = "item", name = m.module.name })
        end
        local rent
        if (p.drent < -1e-6 and max_rent > 0) then
            rent = bar(-p.drent / max_rent, { "gui.bottleneck-calc-extreme-projects-rent-tooltip", round_cost(-p.drent),
                round_cost(pr.total_rent or 0) })
        else
            -- it goes up: red, on the same scale as the green bars, full past the greatest of them
            local tip = { "gui.bottleneck-calc-extreme-projects-rent-up-tooltip", round_cost(p.drent),
                round_cost(pr.total_rent or 0) }
            if (p.drent > 1e-6) then
                rent = red_bar(max_rent > 0 and p.drent / max_rent or 1, tip)
            else
                rent = { type = "empty-widget", style_mods = { width = BAR_WIDTH }, tooltip = tip }
            end
        end
        local downs = { type = "flow", style = "packed_horizontal_flow", style_mods = { vertical_align = "center" } }
        for i = 1, math.min(PROJECT_DOWNS, #p.downs) do
            local row = rows[p.downs[i].ri]
            if (row) then
                downs[#downs + 1] = project_change(row, p.downs[i].d, not details)
            end
        end
        if (#p.downs > PROJECT_DOWNS) then
            -- spaced from the icons in compact; the numbers in details already space it
            downs[#downs + 1] = { type = "label", caption = "…", style_mods = { left_margin = details and 0 or 4 } }
        end
        local ups = { type = "flow", style = "packed_horizontal_flow", style_mods = { vertical_align = "center" } }
        for i = 1, math.min(PROJECT_UPS, #p.ups) do
            local row = rows[p.ups[i].ri]
            if (row) then
                ups[#ups + 1] = project_change(row, p.ups[i].d)
            end
        end
        if (#p.ups > PROJECT_UPS) then
            ups[#ups + 1] = { type = "label", caption = "…" }
        end
        flib_gui.add(tbl, {
            icons,
            { type = "label", caption = string.format("%.1f", p.x), tooltip = alts_tip },
            bar(max_saved > 0 and p.saved / max_saved or 0, { "gui.bottleneck-calc-extreme-projects-saves-tooltip", string.format("%.0f", p.saved),
                string.format("%.0f", pr.extra_hassle) }),
            rent,
            (not compact) and downs or nil,
            (not compact and details) and ups or nil,
        })
    end
end

---@param player LuaPlayer
---@param s BCE.PlayerStorage
---@param ui BCE.GuiElements
render_targets = function(player, s, ui)
    -- targets and their speeds, from the scan: they show while solving and after a stop too.
    -- While solving they are read-only: cancel or wait to change them, so nothing changes under
    -- the solver.
    local locked = s.built ~= nil
    ui.targets_locked = locked
    local tf = ui.table_targets
    tf.clear()
    local targets = {}
    for _, row in ipairs(s.scan and s.scan.rows or {}) do
        if (row.is_target) then
            targets[#targets + 1] = { row = row }
        end
    end
    if (#targets == 0) then
        flib_gui.add(tf, { type = "label", caption = { "gui.bottleneck-calc-extreme-no-targets" },
            style_mods = { font_color = { 0.6, 0.6, 0.6 } } })
        return
    end
    local tb = tf.add({ type = "table", column_count = 5 })
    tb.style.vertical_spacing = 0
    tb.style.column_alignments[1] = "right"
    table.sort(targets, function(a, b) return a.row.key < b.row.key end)
    local compact = s.is_pinned == true
    local pending = s.pending_speeds or {}
    for _, t in ipairs(targets) do
        -- removals wait for Apply: the count shows what is left, yellow when it changed
        local remaining = row_remaining(s, t.row)
        local count_caption = tostring(remaining) .. " × "
        if (remaining ~= t.row.count_max) then
            count_caption = "[color=yellow]" .. count_caption .. "[/color]"
        end
        local speed_cell
        if (compact) then
            -- no slider: the speed the numbers were worked out for
            speed_cell = cell_speed(t.row, s.speeds[t.row.key] or 1, false)
            table.remove(speed_cell, 1)
        else
            speed_cell = cell_speed(t.row, pending[t.row.key] or s.speeds[t.row.key] or 1, pending[t.row.key] ~= nil, locked)
        end
        flib_gui.add(tb, {
            { type = "label", caption = count_caption, style_mods = { font = "item-count" } },
            cell_annotations(t.row),
            create_node_icon(api.configuration.gui_recipe(t.row.conf), nil, recipe_pipette(t.row.conf)),
            cell_entity(t.row, not locked, remaining == 0),
            speed_cell,
        })
    end
    -- the compact view has no sliders, but targets can be removed there too
    local added = target_changes(s)
    local waiting = (s.pending_speeds ~= nil or targets_dirty(s)) and not locked
    flib_gui.add(tf, {
        type = "flow",
        name = "bce_apply_flow",
        -- shown once something waits for it; after the answer is worked out it would only be clutter
        visible = waiting,
        style_mods = { vertical_align = "center", horizontally_stretchable = true, top_margin = 4 },
        {
            type = "label",
            caption = added > 0 and { "gui.bottleneck-calc-extreme-targets-to-add", tostring(added) } or "",
            style_mods = { font_color = { 1, 1, 0 } },
        },
        { type = "empty-widget", style = "flib_horizontal_pusher" },
        {
            type = "sprite-button",
            name = "bce_undo_changes",
            style = "tool_button",
            sprite = "utility/reset",
            tooltip = { "gui.bottleneck-calc-extreme-undo-changes" },
            style_mods = { right_margin = 4 },
            mouse_button_filter = { "left" },
            handler = { [defines.events.on_gui_click] = on_undo_changes_click },
        },
        {
            type = "button",
            name = "bce_apply_speeds",
            caption = { "gui.bottleneck-calc-extreme-apply-speeds" },
            tooltip = { "gui.bottleneck-calc-extreme-apply-speeds-tooltip" },
            handler = { [defines.events.on_gui_click] = on_apply_click },
        },
    })
end

---@param player LuaPlayer
---@param result BCE.Result
function gui.render(player, result)
    local s = gui.get_storage(player)
    local ui = gui.build(player)
    local compact = s.is_pinned == true
    if (ui.table_items) then
        ui.table_items.clear()
    end
    -- who is listed under Voidable: set here (a new answer, the window opened or rebuilt), not on
    -- each right-click, so rows don't jump between sections while you mark them
    s.void_section = {}
    for _, e in ipairs(result.items) do
        if (e.void == "override" and e.mode == "counted") then
            s.void_section[e.id] = true
        end
    end
    -- short as the Short section counts it (voidable items are listed under Voidable only)
    local short = {}
    for _, e in ipairs(result.items) do
        if (e.needed >= FLOW_TOL and e.mode == "counted" and e.coverage < 1 - 1e-6 and not s.void_section[e.id]) then
            short[#short + 1] = e
        end
    end
    table.sort(short, function(a, b)
        if (a.coverage ~= b.coverage) then return a.coverage < b.coverage end
        return a.id < b.id
    end)
    ui.label_status.caption = status_caption(result, short, compact)
    if (ui.small) then
        ui.small = nil
        if (not compact) then
            s.recenter = game.tick
        end
    end

    render_targets(player, s, ui)
    render_projects(s)
    render_detail(ui.table_detail, s, result)
    draw_items(player, s, result)
end

--- Whether an item's name contains what is typed in the search box: its name in the player's
--- language once translated (scripts/search.lua), or its internal name.
---@param e BCE.Item
---@param filter string lower case
---@param names table<string, string>?
---@return boolean
local function item_matches(e, filter, names)
    local node = e.node
    local key
    if (node.type == "item" and node.item) then
        key = "item/" .. node.item.name
    elseif (node.type == "fluid" and node.fluid) then
        key = "fluid/" .. node.fluid.name
    elseif (node.type == "any" and node.details and node.details.fluid) then
        key = "fluid/" .. node.details.fluid.name
    end
    local translated = key and names and names[key]
    if (translated and string.find(string.lower(translated), filter, 1, true)) then
        return true
    end
    return string.find(string.lower(key or e.id), filter, 1, true) ~= nil
end

--- The Items pane alone: its sections, cut to the search box's text. Typing redraws only this.
---@param player LuaPlayer
---@param s BCE.PlayerStorage
---@param result BCE.Result
draw_items = function(player, s, result)
    local ui = s.gui
    local ti = ui and ui.table_items
    if (not (ti and ti.valid)) then
        if (ui) then
            update_visibility(s)
        end
        return
    end
    ti.clear()
    local compact = s.is_pinned == true
    local max_rows = settings.get_player_settings(player)["bottleneck-calc-extreme-max-rows"].value --[[@as integer]]
    local filter = s.items_filter
    local names = filter and search.names(player.index) or nil

    local short, enough, inputs, unlimited, unused, blocking, voidable, outside = {}, {}, {}, {}, {}, {}, {}, {}
    local in_void = s.void_section or {}
    for _, e in ipairs(result.items) do
        if (filter and not item_matches(e, filter, names)) then
            -- left out by the search box
        elseif (in_void[e.id]) then
            -- marked voidable: listed there only
            voidable[#voidable + 1] = e
        elseif (e.blocking and e.mode == "counted") then
            blocking[#blocking + 1] = e
        elseif (e.needed < FLOW_TOL) then
            -- only made: a byproduct nothing here uses (counted ones are listed, to right-click),
            -- or solver noise. Items voidable anyway (fuels and the like) never stall anything:
            -- left out, their tooltip in the item report says Voidable
            if (e.made >= FLOW_TOL and e.mode == "counted" and e.void ~= "default") then
                unused[#unused + 1] = e
            elseif (e.mode == "ignored" and e.default_mode == "counted") then
                -- set to unlimited by the player: listed even when nothing uses it, so it can be
                -- right-clicked back to counted
                unlimited[#unlimited + 1] = e
            elseif (e.outside and filter) then
                -- made by your buildings, left out of the plan: only when searched for, to
                -- right-click (a byproduct keeping its recipe out of the plan)
                outside[#outside + 1] = e
            end
        elseif (e.mode == "ignored") then
            unlimited[#unlimited + 1] = e
        elseif (e.mode == "free") then
            inputs[#inputs + 1] = e
        elseif (e.coverage < 1 - 1e-6) then
            short[#short + 1] = e
        else
            enough[#enough + 1] = e
        end
    end
    local function by_coverage(a, b)
        if (a.coverage ~= b.coverage) then return a.coverage < b.coverage end
        return a.id < b.id
    end
    table.sort(short, by_coverage)
    table.sort(enough, by_coverage)
    local function by_type_then_amount(a, b)
        local ta, tb = node_type(a.node), node_type(b.node)
        if (ta ~= tb) then return ta < tb end
        if (a.needed ~= b.needed) then return a.needed > b.needed end
        return a.id < b.id
    end
    table.sort(inputs, by_type_then_amount)
    table.sort(unlimited, by_type_then_amount)
    table.sort(voidable, function(a, b) return a.id < b.id end)
    table.sort(outside, by_type_then_amount)
    table.sort(unused, function(a, b)
        if (a.made ~= b.made) then return a.made > b.made end
        return a.id < b.id
    end)
    -- nothing in the chain uses it first, then what voiding it would gain
    table.sort(blocking, function(a, b)
        if (a.blocking ~= b.blocking) then return a.blocking > b.blocking end
        return a.id < b.id
    end)

    local regrets = {} ---@type table<string, { project: BCE.Project, rank: integer }>
    if (result.projects and result.projects.list) then
        for _, e in ipairs(short) do
            local p, _, rank = model.regret(result.projects, model.extra_rows_of(result, e.id), result.row_extra)
            if (p) then
                regrets[e.id] = { project = p, rank = rank }
            end
        end
    end

    render_no_void = result.no_void == true
    render_all_rows = s.items_expanded == true
    render_filtered = filter ~= nil
    render_checkbox = s.no_void == true
    -- Make more tooltips: kept per result (a new result starts over); which items are short is
    -- set per draw, the tooltips themselves only built as their rows get drawn (make_more_of)
    local cache = s.make_more
    if (not cache or cache.result ~= result) then
        cache = { result = result, tips = {} }
        s.make_more = cache
    end
    cache.short = {}
    for _, e in ipairs(short) do
        cache.short[e.id] = true
    end
    render_s = s
    local expand = ui.button_items_expand
    if (expand and expand.valid) then
        expand.sprite = render_all_rows and "utility/collapse" or "utility/expand"
        expand.tooltip = { render_all_rows and "gui.bottleneck-calc-extreme-items-collapse"
            or "gui.bottleneck-calc-extreme-items-expand" }
    end
    item_section(ti, { "gui.bottleneck-calc-extreme-blocking", tostring(#blocking) }, "blocking", blocking, max_rows, "blocking", compact, nil, s.pending_items)
    item_section(ti, { "gui.bottleneck-calc-extreme-short", tostring(#short) }, "short", short, max_rows, "short", compact, regrets, s.pending_items)
    item_section(ti, { "gui.bottleneck-calc-extreme-enough", tostring(#enough) }, "enough", enough, max_rows, "enough", compact, nil, s.pending_items)
    item_section(ti, { "gui.bottleneck-calc-extreme-voidable", tostring(#voidable) }, "voidable", voidable, max_rows, "voidable", compact, nil, s.pending_items)
    item_section(ti, { "gui.bottleneck-calc-extreme-inputs" }, "inputs", inputs, max_rows, "used", compact, nil, s.pending_items)
    item_section(ti, { "gui.bottleneck-calc-extreme-unlimited" }, "unlimited", unlimited, max_rows, "used", compact, nil, s.pending_items)
    item_section(ti, { "gui.bottleneck-calc-extreme-unused", tostring(#unused) }, "unused", unused, max_rows, "unused", compact, nil, s.pending_items)
    item_section(ti, { "gui.bottleneck-calc-extreme-outside", tostring(#outside) }, "outside", outside, max_rows, "outside", compact, nil, s.pending_items)
    if (filter and #short + #enough + #inputs + #unlimited + #unused + #blocking + #voidable + #outside == 0) then
        flib_gui.add(ti, { type = "label", caption = { "gui.bottleneck-calc-extreme-items-no-match" },
            style_mods = { font_color = color_grey, top_margin = 6 } })
    end
    update_visibility(s)
end

return gui
