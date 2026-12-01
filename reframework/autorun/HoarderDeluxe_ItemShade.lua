-- ItemShade 2.0.2 - part of the Hoarder Deluxe collection (Dragon's Dogma 2, REFramework Lua)
-- Shades gear the selected character can't equip, and marks quest / key items, in item grids (Withdraw / storage,
-- equipment change) and shop lists. Formerly "EquipShade"; its settings are carried over on first run.
--
-- How it works (found with in-game probes):
--   * Item grids are app.GUIBase.ItemGrid2Ref helpers; grid._ItemCtrl.Scg is the via.gui.ScrollGrid. Its children are
--     the cells (via.gui.SelectItem named "item<N>", in no particular order) plus a hit area.
--   * The game marks a can't-equip cell with a small red-slash icon: node PNL_item/PNL_Equip/tex_NoIcon is visible
--     (and PNL_Equip's PlayState is "NoEquipWait"). The game updates it when you switch character, so the mod just
--     follows it. (The ListInfo.IsNotEquipJob flags are NOT refreshed on a character switch.)
--   * Shading = set_ColorScale on the cell, re-applied every frame; cells go back to white when the mark goes away
--     (cells are reused while scrolling).
--   * Grids are found by scanning drawing GUIs for ItemGrid2Ref fields, plus hooks on the grid builders.
--   * Other lists (shops) are found by walking drawing GUIs for the mark nodes; the row shaded is the icon's nearest
--     via.gui.SelectItem ancestor. Shop rows (ui040601_00 SCL_List/item<N>) use PNL_EDisable/tex_Icon instead:
--     PNL_EDisable PlayState "DEFAULT" + tex_Icon visible = can't equip, PlayState "Hide" = can equip.
--   * Equipped gear ("E" icon, PNL_Equip/tex_Emark): PNL_Equip PlayState "EquipWait" / "RingEquipWait". The background
--     is the cell's own solid rect PNL_item/rect_CT01 (normally hidden, drawn behind the icon, fills the cell), shown
--     and coloured with set_Color (via.Color rgba, 0xAABBGGRR). It always draws opaque (Color alpha and ColorScale
--     alpha both ignored), so the colour is pre-mixed with the dark cell colour to look like a tint. The rect's colour
--     is read as linear (it shows brighter than written), so the mixed sRGB colour is converted with ^2.2.
--     The game also uses rect_CT01 itself in some views (e.g. Combine), so every rect the mod has coloured is
--     remembered by address with its original colour / visibility and put back as soon as the mod lets go of it.
--     When a tab is switched the game builds new cells by copying existing ones - a copy of a marked cell carries
--     the mod's colour - so unmarked cells whose rect still has one of the mod's colours are reset too.
--     (PNL_item/PNL_01/s9g_cursor is the game's cursor highlight - not usable as a marker.)

local MOD = "ItemShade"
local COLLECTION = "Hoarder Deluxe"
local VERSION = "2.0.2"
local CONFIG_FILE = MOD .. ".json"
local OLD_CONFIG_FILE = "EquipShade.json"   -- settings file of the mod's former name

local config = {
    Enabled = true,
    ShadeGear = true,    -- shade gear the selected character can't equip
    Style = 2,           -- 1 = red, 2 = faded (semi-transparent)
    Strength = 0.6,      -- 0..1
    HideGameIcon = true, -- hide the game's small red-slash icon on shaded cells
    ShadeShops = true,   -- also work in shop lists
    MarkQuest = true,    -- tint quest / key items (ItemCommonParam._Attr bit 0x04)
    QuestStyle = 1,      -- 1 = green, 2 = blue, 3 = purple
    QuestStrength = 0.75, -- 0..1
    MarkEquipped = true, -- mark gear that is currently equipped (the game's "E" icon)
    EquipColor = 3,      -- background colour: 1 = green, 2 = white, 3 = orange
    EquipStrength = 0.45, -- 0..1
    ConfigVersion = 2,   -- 2 (ItemShade 2.0.0): option lists shortened, see migration below
}
do
    local loaded = json.load_file(CONFIG_FILE)
    local migrated = false
    if type(loaded) ~= "table" then
        loaded = json.load_file(OLD_CONFIG_FILE)
        migrated = type(loaded) == "table"
    end
    if type(loaded) == "table" then
        for k, v in pairs(loaded) do if config[k] ~= nil and type(v) == type(config[k]) then config[k] = v end end
        if (tonumber(loaded.ConfigVersion) or 1) < 2 then
            -- 1.x lists: Style red/grey/faded, QuestStyle gold/green/blue/purple, EquipColor cyan/green/white/orange
            config.Style = ({ 1, 2, 2 })[config.Style] or 1
            config.QuestStyle = ({ 1, 1, 2, 3 })[config.QuestStyle] or 1
            config.EquipColor = ({ 1, 1, 2, 3 })[config.EquipColor] or 1
            config.EquipStrength = 0.45
            config.ConfigVersion = 2
            migrated = true
        end
    end
    if migrated then json.dump_file(CONFIG_FILE, config) end
end
local function save_config() json.dump_file(CONFIG_FILE, config) end

local function try(fn, ...)
    local ok, v = pcall(fn, ...)
    if ok then return v end
    return nil
end
local function call(obj, name, ...)
    if obj == nil then return nil end
    local args = { ... }
    return try(function() return obj:call(name, table.unpack(args)) end)
end
local function field(obj, name)
    if obj == nil then return nil end
    return try(function() return obj:get_field(name) end)
end
local function addr(obj) return try(function() return obj:get_address() end) end
local function tname(obj) return try(function() return obj:get_type_definition():get_full_name() end) or type(obj) end

local state = {
    grids = {},    -- address -> ItemGrid2Ref
    tinted = {},   -- cell address -> cell (shaded by us)
    hidden = {},   -- cell address -> the game's red-slash icon node (made transparent by us)
    bordered = {}, -- cell address -> { rect, was_visible, was_color } (background rect shown and coloured by us)
    lists = {},    -- GUI address -> { name, rows = { { row, ra, path } }, next }
}

---------------------------------------------------------------------------------------------------
-- Finding grids
---------------------------------------------------------------------------------------------------
local function remember(grid)
    local a = grid and addr(grid)
    if a and state.grids[a] == nil then
        pcall(function() grid:add_ref() end)
        state.grids[a] = grid
    end
end

do
    local t = sdk.find_type_definition("app.GUIBase.ItemGrid2Ref")
    if t then
        for _, m in ipairs(t:get_methods()) do
            local name = m:get_name()
            if name == "makeItemGrid" or name == "makeItemGridCharaAll" or name == "makeItemGridCharaAllMix"
                or name == "makeList" then
                pcall(sdk.hook, m, function(args)
                    pcall(function() remember(sdk.to_managed_object(args[2])) end)
                end, nil)
            end
        end
    end
end

local grid_fields_cache = {}
local function grid_fields_of(td)
    local key = td:get_full_name()
    if grid_fields_cache[key] then return grid_fields_cache[key] end
    local out = {}
    local t = td
    while t ~= nil and t:get_full_name() ~= "System.Object" do
        for _, f in ipairs(t:get_fields()) do
            if not f:is_static() and try(function() return f:get_type():get_full_name() end) == "app.GUIBase.ItemGrid2Ref" then
                out[#out + 1] = f:get_name()
            end
        end
        t = t:get_parent_type()
    end
    grid_fields_cache[key] = out
    return out
end

local children, mark_cache, mark_kind   -- defined below
local walk_list               -- defined below
local gui_t = sdk.typeof("via.gui.GUI")
local scene_t = sdk.find_type_definition("via.SceneManager")
local scan = { next = 0, owners = {} }
local function scan_guis()
    local now = os.clock()
    if now < scan.next then return end
    scan.next = now + 0.5
    local scene = sdk.call_native_func(sdk.get_native_singleton("via.SceneManager"), scene_t, "get_CurrentScene()")
    local arr = scene and scene:call("findComponents(System.Type)", gui_t)
    local owners = {}
    local lists = {}
    for _, g in ipairs(arr and (try(function() return arr:get_elements() end) or {}) or {}) do
        local go = call(g, "get_GameObject")
        if go ~= nil and call(go, "get_DrawSelf") == true then
            local has_grid = false
            local comps = call(go, "get_Components")
            for _, c in ipairs(comps and (try(function() return comps:get_elements() end) or {}) or {}) do
                local td = try(function() return c:get_type_definition() end)
                if td and try(function() return td:is_a("app.GUIBase") end) then
                    for _, fname in ipairs(grid_fields_of(td)) do
                        local grid = field(c, fname)
                        if grid ~= nil then
                            has_grid = true
                            remember(grid)
                            owners[#owners + 1] = (call(go, "get_Name") or "?") .. "." .. fname
                        end
                    end
                end
            end
            local ga = addr(g)
            if ga and config.ShadeShops then
                local old = state.lists[ga]
                if old and now < old.next then
                    lists[ga] = old
                else
                    local ok, rows = pcall(walk_list, g)
                    if ok and rows then
                        lists[ga] = { name = call(go, "get_Name") or "?", rows = rows, next = now + 2.0 }
                    end
                end
            end
        end
    end
    scan.owners = owners
    state.lists = lists
end

-- true / false, or nil when the grid's screen is gone (the grid is then dropped)
local function grid_scg(grid)
    local scg = field(field(grid, "_ItemCtrl"), "Scg")
    local v = call(scg, "get_ActualVisible")
    if type(v) ~= "boolean" then return nil end
    return v and scg or false
end

---------------------------------------------------------------------------------------------------
-- Cells and the game's can't-equip mark
---------------------------------------------------------------------------------------------------
function children(node)
    local out = {}
    local child = call(node, "get_Child")
    local guard = 0
    while child ~= nil and guard < 300 do
        guard = guard + 1
        out[#out + 1] = child
        child = call(child, "get_Next")
    end
    return out
end

local function child_named(node, name)
    for _, k in ipairs(children(node)) do
        if call(k, "get_Name") == name then return k end
    end
    return nil
end

local MARK_PATH = { "PNL_item", "PNL_Equip", "tex_NoIcon" }
mark_kind = {}    -- row address -> "grid" | "shop" (absent = grid)
mark_cache = {}   -- cell/row address -> { nodes from below the cell down to tex_NoIcon } or false
local function mark_chain(cell, ca)
    local c = mark_cache[ca]
    if c == nil then
        c = {}
        local node = cell
        for _, name in ipairs(MARK_PATH) do
            node = child_named(node, name)
            if node == nil then c = false; break end
            c[#c + 1] = node
        end
        mark_cache[ca] = c
    end
    return c
end

-- Walk a GUI's node tree for red-slash icons outside item grids (shop lists etc.).
-- Returns { { row = node, ra = address } }; registers each row's chain in mark_cache.
local SELECT_T = "via.gui.SelectItem"
function walk_list(g)
    local view = call(g, "get_View")
    if view == nil then return nil end
    local rows, budget, seen = {}, 4000, {}
    local function visit(node, anc, depth)
        if budget <= 0 or depth > 18 then return end
        for _, k in ipairs(children(node)) do
            budget = budget - 1
            local name = call(k, "get_Name")
            anc[#anc + 1] = { node = k, name = name or "?" }
            local parent = anc[#anc - 1]
            local kind = (name == "tex_NoIcon" and "grid")
                or (name == "tex_Icon" and parent and parent.name == "PNL_EDisable" and "shop") or nil
            if kind then
                local ri
                for i = #anc - 1, 1, -1 do
                    if tname(anc[i].node) == SELECT_T then ri = i; break end
                end
                if ri and #anc - ri >= 2 then
                    local row = anc[ri].node
                    local ra = addr(row)
                    if ra and seen[ra] ~= "shop" then
                        local chain = {}
                        for i = ri + 1, #anc do chain[#chain + 1] = anc[i].node end
                        mark_cache[ra] = chain
                        mark_kind[ra] = kind
                        local entry = { row = row, ra = ra }
                        if seen[ra] then
                            for i, r in ipairs(rows) do if r.ra == ra then rows[i] = entry end end
                        else
                            rows[#rows + 1] = entry
                        end
                        seen[ra] = kind
                    end
                end
            else
                visit(k, anc, depth + 1)
            end
            anc[#anc] = nil
        end
    end
    visit(view, {}, 0)
    return rows
end

-- The game's equip panel sits in a "NoEquip..." state (NoEquipWait) while the item can't be equipped.
-- That state is the primary signal, so hiding the icon (Visible=false) can't feed back into detection.
local function no_equip_state(panel, kind)
    local st = call(panel, "get_PlayState")
    if type(st) ~= "string" then return false end
    if kind == "shop" then return st == "DEFAULT" end
    return st:sub(1, 7) == "NoEquip"
end

local function marked(cell, ca)
    if call(cell, "get_Visible") ~= true then return false end
    local chain = mark_chain(cell, ca)
    if not chain then return false end
    for i = 1, #chain - 1 do
        if call(chain[i], "get_Visible") ~= true then return false end
    end
    if no_equip_state(chain[#chain - 1], mark_kind[ca]) then return true end
    return call(chain[#chain], "get_Visible") == true
end

---------------------------------------------------------------------------------------------------
-- Shading
---------------------------------------------------------------------------------------------------
local float4_t = sdk.find_type_definition("via.Float4")
local function color(r, g, b, a)
    local v = ValueType.new(float4_t)
    v.x, v.y, v.z, v.w = r, g, b, a
    return v
end
local WHITE = color(1, 1, 1, 1)
local CLEAR = color(1, 1, 1, 0)
local shade, shade_key = nil, nil
local function shade_color()
    local key = config.Style .. ":" .. config.Strength
    if key ~= shade_key then
        -- strength 0.1 already shows clearly; 0.75 is about what 1.0 was before 2.0.0 (default 0.6)
        local s = 0.3 + 0.7 * math.max(0, math.min(1, config.Strength))
        if config.Style == 2 then
            local v = 1 - 0.65 * s
            shade = color(v, v, v, 1 - 0.9 * s)
        else
            local gb = 1 - 0.95 * s
            shade = color(1 - 0.45 * s, gb, gb, 1)
        end
        shade_key = key
    end
    return shade
end

-- Visible=false is only used while the panel state says can't-equip; otherwise detection reads the icon's
-- Visible, so the icon is only made transparent.
local function state_based(a)
    local chain = mark_cache[a]
    return chain and #chain >= 2 and no_equip_state(chain[#chain - 1], mark_kind[a]) or false
end

local function hide_icon(a, icon)
    pcall(function() icon:call("set_ColorScale", CLEAR) end)
    if state_based(a) then pcall(function() icon:call("set_Visible", false) end) end
    state.hidden[a] = icon
end

local function unhide_icon(a)
    local icon = state.hidden[a]
    state.hidden[a] = nil
    if not icon then return end
    pcall(function() icon:call("set_ColorScale", WHITE) end)
    -- give the icon back only if the game still wants it shown
    if state_based(a) then pcall(function() icon:call("set_Visible", true) end) end
end

local function reapply_hidden()
    for a, icon in pairs(state.hidden) do
        pcall(function() icon:call("set_ColorScale", CLEAR) end)
        if state_based(a) then pcall(function() icon:call("set_Visible", false) end) end
    end
end

---------------------------------------------------------------------------------------------------
-- Equipped gear
---------------------------------------------------------------------------------------------------
local EQUIP_COLORS = { { 0.4, 1.0, 0.4 }, { 1.0, 1.0, 1.0 }, { 1.0, 0.6, 0.2 } }

local function equipped(cell, ca)
    if mark_kind[ca] == "shop" then return false end
    local chain = mark_chain(cell, ca)
    if not chain or call(chain[1], "get_Visible") ~= true or call(chain[2], "get_Visible") ~= true then return false end
    local st = call(chain[2], "get_PlayState")
    return type(st) == "string" and st:sub(1, 7) ~= "NoEquip" and st:find("Equip", 1, true) ~= nil
end

local bg_cache = {}   -- cell address -> PNL_item/rect_CT01 or false
local function bg_of(cell, ca)
    local r = bg_cache[ca]
    if r == nil then
        local chain = mark_chain(cell, ca)
        r = chain and child_named(chain[1], "rect_CT01") or false
        bg_cache[ca] = r
    end
    return r
end

local color_t = sdk.find_type_definition("via.Color")
local bg_value, bg_alpha, bg_key = nil, nil, nil
local OUR_RGBA = {}        -- every rgba the mod has written to a rect
local game_rgba = nil      -- the rect's own colour, as found on a rect the mod hadn't touched
local CELL_DARK = { 0.22, 0.17, 0.15 }   -- the grid's cell background, roughly
local function bg_color()
    local key = config.EquipColor .. ":" .. config.EquipStrength
    if key ~= bg_key then
        local base = EQUIP_COLORS[config.EquipColor] or EQUIP_COLORS[1]
        local k = math.max(0, math.min(1, config.EquipStrength))
        local function byte(v) return math.floor(math.max(0, math.min(1, v)) * 255 + 0.5) end
        -- mix with the cell's dark brown (the rect is opaque): ~9% colour at the lowest strength, 45% at full;
        -- then sRGB -> linear, since the game draws the rect's colour as linear
        local t = 0.05 + 0.4 * k
        local dark = CELL_DARK
        local function mix(i) return (dark[i] + t * (base[i] - dark[i])) ^ 2.2 end
        local rgba = (0xFF << 24) | (byte(mix(3)) << 16) | (byte(mix(2)) << 8) | byte(mix(1))
        OUR_RGBA[rgba] = true
        local ok, v = pcall(function()
            local c = ValueType.new(color_t)
            c.rgba = rgba
            return c
        end)
        bg_value = ok and v or nil
        bg_alpha = WHITE
        bg_key = key
    end
    return bg_value
end

-- rect address -> { rect, rgba, visible }: every rect the mod has coloured, with what it looked like before.
-- Captured once per rect, so a rect claimed again never records the mod's own colour as "original".
local touched = {}
local function claim_rect(r)
    local ra = addr(r)
    if not ra then return end
    if not touched[ra] then
        local c = call(r, "get_Color")
        local rgba = c and try(function() return c.rgba end)
        local copied = rgba ~= nil and OUR_RGBA[rgba] == true   -- a copy of a marked cell, not the game's look
        if copied then rgba = game_rgba elseif rgba and not game_rgba then game_rgba = rgba end
        touched[ra] = { rect = r, rgba = rgba, visible = (not copied) and call(r, "get_Visible") == true }
    end
    return ra
end
local function release_rect(ra)
    local t = touched[ra]
    touched[ra] = nil
    if not t then return end
    if t.rgba then
        pcall(function()
            local c = ValueType.new(color_t)
            c.rgba = t.rgba
            t.rect:call("set_Color", c)
        end)
    end
    pcall(function() t.rect:call("set_ColorScale", WHITE) end)
    pcall(function() t.rect:call("set_Visible", t.visible == true) end)
end

-- A rect showing one of the mod's colours on a cell the mod isn't marking was copied from a marked cell.
local function clean_copy(cell, ca)
    local r = bg_of(cell, ca)
    if not r or call(r, "get_Visible") ~= true then return end
    local ra = addr(r)
    if ra and touched[ra] then return end
    local c = call(r, "get_Color")
    local rgba = c and try(function() return c.rgba end)
    if not rgba or not OUR_RGBA[rgba] then return end
    if game_rgba then
        pcall(function()
            local v = ValueType.new(color_t)
            v.rgba = game_rgba
            r:call("set_Color", v)
        end)
    end
    pcall(function() r:call("set_Visible", false) end)
end

local function unborder(a)
    local b = state.bordered[a]
    state.bordered[a] = nil
    if b and b.ra then release_rect(b.ra) end
end

local function reapply_bg()
    if not bg_alpha then return end
    for _, b in pairs(state.bordered) do
        pcall(function() b.rect:call("set_ColorScale", bg_alpha) end)
    end
end

local function restore_all()
    for a, cell in pairs(state.tinted) do
        pcall(function() cell:call("set_ColorScale", WHITE) end)
        state.tinted[a] = nil
    end
    for a in pairs(state.hidden) do unhide_icon(a) end
    for a in pairs(state.bordered) do unborder(a) end
    for ra in pairs(touched) do release_rect(ra) end
end

---------------------------------------------------------------------------------------------------
-- Quest / key items (grids only). ListInfo has no plain item-ID field; the ID lives in the ListInfo.Storage
-- struct. The struct is never copied (copies of StorageData broke object lifetimes in StorageStacker): the ID is
-- read straight from memory at the field offsets.
---------------------------------------------------------------------------------------------------
local ATTR_QUEST = 0x04
-- full-strength multipliers per quest colour; strength blends from white toward them
local QUEST_COLORS = { { 0.2, 1.0, 0.2 }, { 0.25, 0.45, 1.0 }, { 0.8, 0.25, 1.0 } }
local quest_tint, quest_key = nil, nil
local function quest_color()
    local key = config.QuestStyle .. ":" .. config.QuestStrength
    if key ~= quest_key then
        local base = QUEST_COLORS[config.QuestStyle] or QUEST_COLORS[1]
        local k = 0.35 + 0.65 * math.max(0, math.min(1, config.QuestStrength))
        quest_tint = color(1 - k * (1 - base[1]), 1 - k * (1 - base[2]), 1 - k * (1 - base[3]), 1)
        quest_key = key
    end
    return quest_tint
end
local id_off, id_u16 = nil, true
do
    pcall(function()
        local li = sdk.find_type_definition("app.GUIBase.ItemGrid2Ref.ListInfo")
        local sd = sdk.find_type_definition("app.ItemDefine.StorageData")
        local fs, fi = li:get_field("Storage"), sd:get_field("_ItemId")
        id_off = fs:get_offset_from_base() + fi:get_offset_from_fieldptr()
        id_u16 = fi:get_type():get_full_name() == "System.UInt16"
    end)
end
local function item_id(info)
    if not id_off then return nil end
    local v = try(function() return info:read_dword(id_off) end)
    if type(v) ~= "number" then return nil end
    if id_u16 then v = v & 0xFFFF end
    return v
end

local quest_cache = {}   -- item id -> bool
local function is_quest(id)
    if not id or id <= 0 then return false end
    local q = quest_cache[id]
    if q == nil then
        q = false
        local im = sdk.get_managed_singleton("app.ItemManager")
        local attr = im and try(function() return im:call("getItemData(System.Int32)", id):get_field("_Attr") end)
        if type(attr) == "number" then q = (math.floor(attr) & ATTR_QUEST) ~= 0 end
        quest_cache[id] = q
    end
    return q
end

local grid_quest = {}    -- grid address -> { t = next refresh, set = { [ItemIndex] = true } }
local function quest_indices(ga, grid)
    local now = os.clock()
    local e = grid_quest[ga]
    if e and now < e.t then return e.set end
    local set = {}
    local list = field(field(grid, "_ItemCtrl"), "InfoList")
    local n = call(list, "get_Count")
    if type(n) == "number" then
        for i = 0, n - 1 do
            local info = call(list, "get_Item", i)
            local idx = field(info, "ItemIndex")
            if type(idx) == "number" and idx >= 0 and is_quest(item_id(info)) then set[idx] = true end
        end
    end
    grid_quest[ga] = { t = now + 0.2, set = set }
    return set
end

-- Shop rows carry no readable item ID, only the displayed name (row/txt_Name). Quest item names are collected once,
-- a few hundred item IDs per frame, from getItemData(id)._Attr and app.GUIBase.getItemName(id).
local QUEST_SCAN_MAX, QUEST_SCAN_STEP = 20000, 500
local quest_names = { next = 1, done = false, set = {}, count = 0 }
local function scan_quest_names()
    if quest_names.done then return end
    local im = sdk.get_managed_singleton("app.ItemManager")
    local gb = sdk.find_type_definition("app.GUIBase")
    local m_name = gb and gb:get_method("getItemName(System.Int32)")
    if not im or not m_name then return end
    local last = math.min(QUEST_SCAN_MAX, quest_names.next + QUEST_SCAN_STEP - 1)
    for id = quest_names.next, last do
        if is_quest(id) then
            local nm = try(function() return m_name:call(nil, id) end)
            if type(nm) == "string" and nm ~= "" and nm ~= "Invalid" then
                quest_names.set[nm] = true
                quest_names.count = quest_names.count + 1
            end
        end
    end
    quest_names.next = last + 1
    if quest_names.next > QUEST_SCAN_MAX then quest_names.done = true end
end

local row_name_node = {}  -- row address -> txt_Name node (or false)
local function row_is_quest(row, ra)
    local node = row_name_node[ra]
    if node == nil then
        node = child_named(row, "txt_Name") or false
        row_name_node[ra] = node
    end
    if not node then return false end
    local text = call(node, "get_Message")
    return type(text) == "string" and quest_names.set[text] == true
end

local cell_index = {}    -- cell address -> N of "item<N>" (or false)
local function index_of(cell, ca)
    local v = cell_index[ca]
    if v == nil then
        local name = call(cell, "get_Name")
        v = type(name) == "string" and tonumber(name:match("^item(%d+)$")) or false
        cell_index[ca] = v
    end
    return v
end

local function update()
    local want, quest, equip, plain = {}, {}, {}, {}
    if config.Enabled then
        pcall(scan_guis)
        for a, grid in pairs(state.grids) do
            local scg = grid_scg(grid)
            if scg == nil then
                state.grids[a] = nil
            elseif scg then
                local qset = config.MarkQuest and quest_indices(a, grid) or nil
                for _, cell in ipairs(children(scg)) do
                    local ca = addr(cell)
                    if ca and tname(cell) == "via.gui.SelectItem" then
                        if config.ShadeGear and marked(cell, ca) then
                            want[ca] = cell
                        elseif config.MarkEquipped and call(cell, "get_Visible") == true and equipped(cell, ca) then
                            equip[ca] = cell
                        elseif qset and call(cell, "get_Visible") == true then
                            local n = index_of(cell, ca)
                            if n and qset[n] then quest[ca] = cell end
                        end
                        if not equip[ca] then plain[ca] = cell end
                    end
                end
            end
        end
        if not config.ShadeShops then state.lists = {} end
        local shop_quest = config.MarkQuest and next(state.lists) ~= nil
        if shop_quest then pcall(scan_quest_names) end
        for _, list in pairs(state.lists) do
            for _, r in ipairs(list.rows) do
                if want[r.ra] == nil and quest[r.ra] == nil and call(r.row, "get_ActualVisible") == true then
                    if config.ShadeGear and marked(r.row, r.ra) then
                        want[r.ra] = r.row
                    elseif shop_quest and row_is_quest(r.row, r.ra) then
                        quest[r.ra] = r.row
                    end
                end
            end
        end
    end
    local border_equip = true
    for a, cell in pairs(state.tinted) do
        if want[a] == nil and quest[a] == nil then
            pcall(function() cell:call("set_ColorScale", WHITE) end)
            state.tinted[a] = nil
        end
    end
    local qc = quest_color()
    for a, cell in pairs(quest) do
        if pcall(function() cell:call("set_ColorScale", qc) end) then state.tinted[a] = cell end
    end
    local border = {}
    if border_equip then
        for a, cell in pairs(equip) do
            local r = bg_of(cell, a)
            if r then border[a] = r end
        end
    end
    for a, b in pairs(state.bordered) do
        if border[a] == nil then unborder(a) end
    end
    local bgc = border_equip and next(border) and bg_color() or nil
    local in_use = {}
    for a, r in pairs(border) do
        local b = state.bordered[a]
        if not b then
            b = { rect = r, ra = claim_rect(r) }
            state.bordered[a] = b
        end
        if b.ra then in_use[b.ra] = true end
        if bgc then pcall(function() r:call("set_Color", bgc) end) end
        pcall(function() r:call("set_ColorScale", bg_alpha) end)
        pcall(function() r:call("set_Visible", true) end)
    end
    -- anything coloured earlier and no longer marked (cell reused, screen changed) goes back to the game's look
    for ra in pairs(touched) do
        if not in_use[ra] then release_rect(ra) end
    end
    if next(OUR_RGBA) then
        for ca, cell in pairs(plain) do
            if not border[ca] then pcall(clean_copy, cell, ca) end
        end
    end
    local c = shade_color()
    for a, cell in pairs(want) do
        if pcall(function() cell:call("set_ColorScale", c) end) then state.tinted[a] = cell end
    end

    -- the game's own icon: transparent on shaded cells, back to normal everywhere else
    local hide = {}
    if config.HideGameIcon then
        for a in pairs(want) do
            local chain = mark_cache[a]
            local icon = chain and chain[#chain]
            if icon then hide[a] = icon end
        end
    end
    for a in pairs(state.hidden) do
        if hide[a] == nil then unhide_icon(a) end
    end
    for a, icon in pairs(hide) do hide_icon(a, icon) end
end

local frame, drawn_frame = 0, -1
re.on_frame(function() frame = frame + 1; pcall(update) end)
if re.on_pre_gui_draw_element then
    re.on_pre_gui_draw_element(function(element, context)
        if drawn_frame ~= frame and (next(state.hidden) or next(state.bordered)) then
            drawn_frame = frame
            pcall(reapply_hidden)
            pcall(reapply_bg)
        end
        return true
    end)
end
re.on_script_reset(function() pcall(restore_all) end)

---------------------------------------------------------------------------------------------------
-- Menu
---------------------------------------------------------------------------------------------------
local indent = imgui.indent or function() end
local unindent = imgui.unindent or function() end
local separator = imgui.separator or function() imgui.text("") end

local function set(key, v)
    config[key] = v
    save_config()
end
local function checkbox(label, key)
    local changed, v = imgui.checkbox(label, config[key])
    if changed then set(key, v) end
    return changed
end
local function combo(label, key, items)
    local changed, v = imgui.combo(label, config[key], items)
    if changed then set(key, v) end
end
local function slider(label, key)
    local changed, v = imgui.slider_float(label, config[key], 0.1, 1.0, "%.2f")
    if changed then set(key, v) end
end
local function section(title)
    separator()
    imgui.text(title)
end

re.on_draw_ui(function()
    if not imgui.tree_node(COLLECTION .. ": " .. MOD .. " " .. VERSION) then return end

    if checkbox("Enabled", "Enabled") and not config.Enabled then restore_all() end
    checkbox("Also in shop lists", "ShadeShops")

    section("Gear you can't equip")
    indent(12)
    checkbox("Shade it##gear", "ShadeGear")
    if config.ShadeGear then
        combo("Style##gear", "Style", { "Red", "Faded" })
        slider("Strength##gear", "Strength")
        checkbox("Hide the game's red-slash icon", "HideGameIcon")
    end
    unindent(12)

    section("Quest and key items")
    indent(12)
    checkbox("Mark them##quest", "MarkQuest")
    if config.MarkQuest then
        combo("Colour##quest", "QuestStyle", { "Green", "Blue", "Purple" })
        slider("Strength##quest", "QuestStrength")
    end
    unindent(12)

    section("Equipped gear")
    indent(12)
    if checkbox("Mark it##equip", "MarkEquipped") and not config.MarkEquipped then
        for a in pairs(state.bordered) do unborder(a) end
    end
    if config.MarkEquipped then
        combo("Background##equip", "EquipColor", { "Green", "White", "Orange" })
        slider("Strength##equip", "EquipStrength")
    end
    unindent(12)
    imgui.tree_pop()
end)
