-- Item and fluid names in each player's language, for the Items pane's search box. The game
-- only translates on request, a batch at a time (flib's dictionary module does that); until a
-- player's language is done, the search matches internal names only.

local flib_dictionary = require("__flib__.dictionary")

local search = {}

local DICT = "bce-search"

--- Whether flib's dictionary storage is set up. A save that had this mod before the search came
--- in, without a version change since, starts it on its first tick (search.on_tick).
local function ready()
    return storage.__flib ~= nil and storage.__flib.dictionary ~= nil
end

local function build()
    flib_dictionary.new(DICT)
    for name, proto in pairs(prototypes.item) do
        flib_dictionary.add(DICT, "item/" .. name, { "?", proto.localised_name, name })
    end
    for name, proto in pairs(prototypes.fluid) do
        flib_dictionary.add(DICT, "fluid/" .. name, { "?", proto.localised_name, name })
    end
end

--- Mod or game changes: names may have changed, translate again.
function search.on_configuration_changed()
    flib_dictionary.on_configuration_changed()
    build()
end

---@param e EventData.on_tick
function search.on_tick(e)
    if (not ready()) then
        flib_dictionary.on_init()
        build()
    end
    flib_dictionary.on_tick()
end

---@param e EventData.on_string_translated
function search.on_string_translated(e)
    if (ready()) then
        flib_dictionary.on_string_translated(e)
    end
end

---@param e EventData.on_player_joined_game | EventData.on_player_locale_changed
function search.on_player_joined_game(e)
    if (ready()) then
        flib_dictionary.on_player_joined_game(e)
    end
end

--- "item/<name>" or "fluid/<name>" -> its name in the player's language; nil until translated.
---@param player_index integer
---@return table<string, string>?
function search.names(player_index)
    if (not ready() or not storage.__flib.dictionary.raw[DICT]) then
        return nil
    end
    return flib_dictionary.get(player_index, DICT)
end

return search
