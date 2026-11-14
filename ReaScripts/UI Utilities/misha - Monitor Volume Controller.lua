-- @description Monitor Volume Controller
-- @author Misha Oshkanov
-- @version 5.4
-- @about
--  UI panel to quicly change level of your monitoring. It's a stepped contoller with defined levels.
--  If you need more levels or change db values you can edit buttons table.
--  Use right click to change modes between volume control and listen filters
-- @changelog
--  Channel Listen: mousewheel now wraps around between first and last mode
--  Channel Listen: clicking the active mode again resets it to Stereo
--  Added "Reverse mousewheel" setting that inverts every wheel interaction (saved to extstate)
--  MetricAB is looked up on the master track first, then in Monitoring FX (location setting removed)
--  Added "Use custom name for MetricAB" option: off uses "ADPTR MetricAB", on uses the custom name
--  MetricAB plugin name is saved to extstate
--  fixed Use Metric AB instead of JS setting save

-----------------------------------------------------------------------------

REF_FOLDER_NAME = 'Refs'
REF_BUTTON_COLOR_U32 = 0x70E596FF -- default REF button color (green, like solo state)
-- Default MetricAB plugin name (ADPTR Metric AB).
METRIC_AB_DEFAULT = 'ADPTR MetricAB'
-- When false the script always looks for METRIC_AB_DEFAULT. When true it uses
-- the custom name stored in METRIC_AB (editable in Settings).
USE_CUSTOM_METRIC_AB = false
-- Custom MetricAB plugin name (saved to extstate as METRIC_AB). The script
-- searches the master track FX chain first, then falls back to Monitoring FX.
METRIC_AB = METRIC_AB_DEFAULT
-- When true, every mouse-wheel interaction in the script is inverted
-- (Settings -> Advanced -> "Reverse mousewheel", saved to extstate).
REVERSE_MOUSEWHEEL = false
CORRECTION_CONTAINER_NAME = "Corrections"
ROW_TAIL_GAP = 1

ref_button_name = "R"
buttons = {} -- presets in dB
SLOPE = 2    -- 1 = 12db, 2 = 24db, 3 = 36db, 4 = 48db,5 = 60db, 6 = 72db

listen_buttons = {
    { str = 'Sub',  short = 'S', l = 20,   h = 60,    col = { 81, 100, 123, 0.8 } },
    { str = 'Bass', short = 'B', l = 20,   h = 250,   col = { 86, 111, 128, 0.8 } },
    { str = 'Low',  short = 'L', l = 250,  h = 800,   col = { 90, 120, 135, 0.8 } },
    { str = 'Mid',  short = 'M', l = 800,  h = 3570,  col = { 86, 128, 98, 0.8 } },
    { str = 'High', short = 'H', l = 4000, h = 20000, col = { 121, 157, 107, 0.7 } },
    { str = 'Free', short = 'F', l = 20,   h = 20000, col = { 161, 145, 99, 0.7 } },
}

local layers = {
    [1] = { vol = true, lis = false, corr = true, ref = false, ab = false, chl = false },
    [2] = { vol = false, lis = false, corr = true, ref = true, ab = false, chl = false },
    [3] = { vol = false, lis = true, corr = false, ref = false, ab = false, chl = true },
}

for i = 1, 3 do
    layers[i].grid = i <= 2
    layers[i].mtr = true
end

-- Per-layer button-unit memory: each layer remembers its own stretch, so
-- switching layers back and forth preserves every layer's width instead of
-- sharing (and clobbering) one global unit.
local layer_units = {}
local last_layer_idx = nil

function rgba(r, g, b, a)
    b = b / 255
    g = g / 255
    r = r / 255
    local b = math.floor(b * 255) * 256
    local g = math.floor(g * 255) * 256 * 256
    local r = math.floor(r * 255) * 256 * 256 * 256
    local a = math.floor(a * 255)
    return r + g + b + a
end

function col(col, a)
    r, g, b = reaper.ColorFromNative(col)
    result = rgba(r, g, b, a)
    return result
end

local layer_colors = {
    [1] = { r = 70, g = 105, b = 126 },
    [2] = { r = 86, g = 133, b = 80 },
    [3] = { r = 126, g = 71, b = 70 },
}

correction_buttons = {}

local should_resize = false
------------------------------------------------------------------------------------
function print(msg) reaper.ShowConsoleMsg(tostring(msg) .. '\n') end

function printt(t, indent)
    indent = indent or 0
    for k, v in pairs(t) do
        if type(v) == "table" then
            print(string.rep(" ", indent) .. k .. " = {")
            printt(v, indent + 2)
            print(string.rep(" ", indent) .. "}")
        else
            print(string.rep(" ", indent) .. k .. " = " .. tostring(v))
        end
    end
end

function print_name(track)
    _, buf = reaper.GetTrackName(track)
    return buf
end

function ButtonsToString(tbl)
    return table.concat(tbl, ", ")
end

function StringToButtons(str)
    local tbl = {}
    for val in str:gmatch("([^,]+)") do
        local num = tonumber(val:match("^%s*(.-)%s*$"))
        if num then table.insert(tbl, num) end
    end
    table.sort(tbl)
    return tbl
end

function TrimString(s)
    return (tostring(s or ''):match("^%s*(.-)%s*$"))
end

local os                 = reaper.GetOS()
local is_windows         = os:match('Win')
local is_macos           = os:match('OSX') or os:match('macOS')
local is_linux           = os:match('Other')

local font_size1         = 14
local font_size2         = 14
-- Volume-button label scaling (see draw_volume_buttons):
--   VOL_BTN_MIN_FONT      smallest size the row's labels shrink to.
--   VOL_BTN_FIT_STRENGTH  0..1 how hard to shrink for a narrow button:
--                         1 = always fully fit, 0.5 = fix half the overflow,
--                         0 = never scale (old behaviour).
local VOL_BTN_MIN_FONT      = 8
local VOL_BTN_FIT_STRENGTH  = 0.7
-- Below this drawn size the dB value is also shown as a tooltip on hover.
local VOL_BTN_TOOLTIP_BELOW = 12
local unit_w             = 45 -- начальное значение по умолчанию
-- Shared button-unit width (total = fixed + units * unit). Declared early so
-- SaveSettings/DrawSettingsWindow/loop all see the same local.
local ui_unit
local buttons_text       = ButtonsToString(buttons)

local ctx                = reaper.ImGui_CreateContext('Monitor Controller')
font                     = reaper.ImGui_CreateFont('arial', 0)

-- Single entry point for all mouse-wheel input in the script. Returns vertical
-- and horizontal wheel deltas, inverted when "Reverse mousewheel" is enabled,
-- so every module (grid, AB, listen bands, refs, channel listen, free slider)
-- follows the same direction setting.
function GetScriptMouseWheel()
    local vertical, horizontal = reaper.ImGui_GetMouseWheel(ctx)
    if REVERSE_MOUSEWHEEL then
        return -vertical, -horizontal
    end
    return vertical, horizontal
end

free_l                   = 0
free_h                   = 22000

min_hz                   = 20
max_hz                   = 20000
width                    = 2
controller_fx            = 'Monitor Volume Controller'
local SECTION            = 'MISHA_MONITOR_SETTINGS'
listen_state             = false
correction               = false
item_count_total_width   = 0

base_freq_ext            = tonumber(reaper.GetExtState('MISHA_MONITOR', 'BASE_FREQ'))
base_width_ext           = tonumber(reaper.GetExtState('MISHA_MONITOR', 'BASE_WIDTH'))
base_slope_ext           = tonumber(reaper.GetExtState('MISHA_MONITOR', 'BASE_SLOPE'))
ext_folder_name          = reaper.GetExtState('MISHA_MONITOR', 'REF_FOLDER')
local MAX_LAYERS         = tonumber(reaper.GetExtState(SECTION, 'MAX_LAYERS')) or 3
local current_layer      = tonumber(reaper.GetExtState(SECTION, 'CURRENT_LAYER')) or 1

local pdc_button_idx     = tonumber(reaper.GetExtState(SECTION, 'PDC_IDX')) or 0
local last_regular_idx   = tonumber(reaper.GetExtState(SECTION, 'LAST_REG_IDX')) or 1
local current_volume_idx = 1 -- текущая активная кнопка (виртуальная)

if ext_folder_name ~= REF_FOLDER_NAME then
    reaper.SetExtState('MISHA_MONITOR', 'REF_FOLDER', REF_FOLDER_NAME, true)
end

if base_width_ext == nil then base_width_ext = 2 end

if base_freq_ext == nil then base_freq_ext = 1000 end
if base_slope_ext == nil then base_slope_ext = SLOPE end

slider_range = base_freq_ext

window_flags = reaper.ImGui_WindowFlags_NoTitleBar() +
    -- reaper.ImGui_WindowFlags_NoDocking() +
    reaper.ImGui_WindowFlags_NoScrollbar() +
    -- reaper.ImGui_WindowFlags_NoResize() +
    reaper.ImGui_WindowFlags_NoScrollWithMouse()

local ImGui = {}
for name, func in pairs(reaper) do
    name = name:match('^ImGui_(.+)$')
    if name then ImGui[name] = func end
end

mon = (0x1000000)

-- function update_pdc_logic(master)
--     -- Проверяем опцию 43150 (Auto-bypass FX with PDC on record arm)
--     -- 0 = выкл, 1 = вкл. Используем GetConfigVar
--     local auto_bypass_pdc = reaper.SNM_GetIntConfigVar("pdcbypass", -1) == 1
--     print(auto_bypass_pdc)

--     -- Проверяем, есть ли хоть один трек на записи
--     local any_record_arm = false
--     for i = 0, reaper.CountTracks(0) - 1 do
--         local tr = reaper.GetTrack(0, i)
--         if reaper.GetMediaTrackInfo_Value(tr, "I_RECARM") == 1 then
--             any_record_arm = true
--             break
--         end
--     end
--     -- ЛОГИКА ПЕРЕКЛЮЧЕНИЯ
--     if pdc_button_idx > 0 and auto_bypass_pdc and any_record_arm then
--         -- Если условия PDC соблюдены — включаем PDC кнопку
--         if current_volume_idx ~= pdc_button_idx then
--             current_volume_idx = pdc_button_idx
--             set_volume(master, buttons[pdc_button_idx]) -- ваша функция установки громкости
--         end
--     else
--         -- Иначе возвращаемся к последней выбранной вручную кнопке
--         if current_volume_idx ~= last_regular_idx then
--             current_volume_idx = last_regular_idx
--             set_volume(master, buttons[last_regular_idx])
--         end
--     end
-- end

-- Persists one button-unit value per layer, comma separated and in fixed
-- positional order so LoadSettings can map them back by index. Used by
-- SaveSettings and by the atexit handler, so a width the user stretched can
-- never be lost just because the script was closed without an extra click.
function SaveLayerUnits()
    local lu_parts = {}
    for i = 1, #layers do
        lu_parts[#lu_parts + 1] = string.format('%.3f', tonumber(layer_units[i] or ui_unit or unit_w) or 45)
    end
    reaper.SetExtState(SECTION, 'LAYER_UNITS', table.concat(lu_parts, ','), true)
end

function SaveSettings()
    local metric_name = TrimString(METRIC_AB)
    local settings = {
        USE_VOLUME_BUTTONS         = USE_VOLUME_BUTTONS and '1' or '0',
        USE_LISTEN_BANDS           = USE_LISTEN_BANDS and '1' or '0',
        USE_REFS_SWITCH            = USE_REFS_SWITCH and '1' or '0',
        USE_METRICAB_SWITCH        = USE_METRICAB_SWITCH and '1' or '0',
        USE_METRICAB               = USE_METRICAB and '1' or '0',
        USE_CUSTOM_METRIC_AB       = USE_CUSTOM_METRIC_AB and '1' or '0',
        REVERSE_MOUSEWHEEL         = REVERSE_MOUSEWHEEL and '1' or '0',
        SHOW_CORRECTION_BTN        = SHOW_CORRECTION_BTN and '1' or '0',
        USE_ITEM_COUNT             = USE_ITEM_COUNT and '1' or '0',
        USE_MONFX                  = USE_MONFX and '1' or '0',
        USE_GRID_BOX               = USE_GRID_BOX and '1' or '0',
        USE_CHANNEL_LISTEN         = USE_CHANNEL_LISTEN and '1' or '0',
        STATIC_LISTEN_W            = STATIC_LISTEN_W and '1' or '0',
        DISABLE_CORR_ON_START      = DISABLE_CORR_ON_START and '1' or '0',
        FREE_MODE_POS              = tostring(FREE_MODE_POS or 1),

        pw                         = tostring(math.floor(pw or 600)),
        UNIT_W                     = string.format('%.3f', tonumber(ui_unit or unit_w) or 45),
        METRIC_AB                  = metric_name ~= '' and metric_name or METRIC_AB_DEFAULT,
    }

    for key, value in pairs(settings) do
        reaper.SetExtState(SECTION, key, value, true)
    end
    reaper.SetExtState(SECTION, 'BUTTONS_LIST', ButtonsToString(buttons), true)
    local mfx_parts = {}
    for _, p in ipairs(mon_fx_presets or {}) do
        mfx_parts[#mfx_parts + 1] = tostring(p.fx) .. '|' .. tostring(p.name) .. '|' ..
            tostring(tonumber(p.w) or 20) .. '|' .. string.format('%08x', p.col_u32 or 0x6CAEEBFF)
    end
    reaper.SetExtState(SECTION, 'MON_FX_PRESETS', table.concat(mfx_parts, ';'), true)
    -- reaper.SetExtState(SECTION, 'USE_METRICAB', USE_METRICAB and '1' or '0', true)
    reaper.SetExtState(SECTION, 'REF_NAME', REF_FOLDER_NAME, true)
    reaper.SetExtState(SECTION, 'REF_BTN_COLOR', string.format('%08x', REF_BUTTON_COLOR_U32 or 0x70E596FF), true)
    reaper.SetExtState(SECTION, 'SLOPE', tostring(SLOPE), true)
    reaper.SetExtState(SECTION, 'SCROLL', tostring(scroll_accuracy), true)
    reaper.SetExtState(SECTION, 'BTN_H', tostring(button_h), true)
    reaper.SetExtState(SECTION, 'GRID_W', tostring(grid_width), true)
    reaper.SetExtState(SECTION, 'TAIL_GAP', tostring(ROW_TAIL_GAP), true)
    reaper.SetExtState(SECTION, 'METER_W', tostring(meter_width), true)
    reaper.SetExtState(SECTION, 'LISTEN_W', tostring(listen_btn_w), true)

    reaper.SetExtState(SECTION, 'MAX_LAYERS', tostring(MAX_LAYERS), true)
    reaper.SetExtState(SECTION, 'CURRENT_LAYER', tostring(current_layer), true)

    for i = 1, #layers do
        local l = layers[i]
        local str = string.format("%d,%d,%d,%d,%d,%d,%d,%d,%d,%d",
            l.vol and 1 or 0, l.lis and 1 or 0, l.corr and 1 or 0,
            l.ref and 1 or 0, l.ab and 1 or 0, l.item_count and 1 or 0, l.monfx and 1 or 0, l.grid and 1 or 0,
            l.mtr and 1 or 0, l.chl and 1 or 0)
        reaper.SetExtState(SECTION, "LAYER_" .. i, str, true)
    end
    SaveLayerUnits()
end

-- Derives the free mode flags from the slider position:
-- 0 = Top, 1 = Bottom, 2 = In line (in the main row).
function apply_free_mode_pos()
    FREE_MODE_TOP    = FREE_MODE_POS == 0
    FREE_MODE_INLINE = FREE_MODE_POS == 2
end

function LoadSettings()
    local function get_bool(key, default)
        local val = reaper.GetExtState(SECTION, key)
        if val == '' then return default end
        return val == '1'
    end

    USE_VOLUME_BUTTONS         = get_bool('USE_VOLUME_BUTTONS', true)
    USE_LISTEN_BANDS           = get_bool('USE_LISTEN_BANDS', true)
    USE_REFS_SWITCH            = get_bool('USE_REFS_SWITCH', true)
    USE_METRICAB_SWITCH        = get_bool('USE_METRICAB_SWITCH', true)
    USE_METRICAB               = get_bool('USE_METRICAB', true)
    USE_CUSTOM_METRIC_AB       = get_bool('USE_CUSTOM_METRIC_AB', false)
    REVERSE_MOUSEWHEEL         = get_bool('REVERSE_WHEEL', false)
    SHOW_CORRECTION_BTN        = get_bool('SHOW_CORRECTION_BTN', true)
    USE_ITEM_COUNT             = get_bool('USE_ITEM_COUNT', true)
    USE_MONFX                  = get_bool('USE_MONFX', true)
    USE_GRID_BOX               = get_bool('USE_GRID_BOX', true)
    USE_CHANNEL_LISTEN         = get_bool('USE_CHANNEL_LISTEN', false)
    STATIC_LISTEN_W            = get_bool('STATIC_LISTEN_W', false)

    REF_FOLDER_NAME            = reaper.GetExtState(SECTION, 'REF_NAME')
    if REF_FOLDER_NAME == '' then REF_FOLDER_NAME = 'Refs' end

    METRIC_AB                  = TrimString(reaper.GetExtState(SECTION, 'METRIC_AB'))
    if METRIC_AB == '' then METRIC_AB = METRIC_AB_DEFAULT end

    do
        local saved_ref_col = reaper.GetExtState(SECTION, 'REF_BTN_COLOR')
        if saved_ref_col ~= '' then
            local v = tonumber(saved_ref_col, 16)
            if v then
                if #saved_ref_col == 6 then v = v * 256 + 255 end
                REF_BUTTON_COLOR_U32 = v
            else
                REF_BUTTON_COLOR_U32 = 0x70E596FF
            end
        else
            REF_BUTTON_COLOR_U32 = 0x70E596FF
        end
    end

    SLOPE = tonumber(reaper.GetExtState(SECTION, 'SLOPE')) or 2
    scroll_accuracy = tonumber(reaper.GetExtState(SECTION, 'SCROLL')) or 1.2
    button_h = tonumber(reaper.GetExtState(SECTION, 'BTN_H')) or 24
    grid_width = tonumber(reaper.GetExtState(SECTION, 'GRID_W')) or 60
    ROW_TAIL_GAP = tonumber(reaper.GetExtState(SECTION, 'TAIL_GAP')) or 1
    meter_width = tonumber(reaper.GetExtState(SECTION, 'METER_W')) or 70
    listen_btn_w = tonumber(reaper.GetExtState(SECTION, 'LISTEN_W')) or 68
    do
        local lu = reaper.GetExtState(SECTION, 'LAYER_UNITS')
        if lu ~= '' then
            local idx = 0
            for v in lu:gmatch('[^,]+') do
                idx = idx + 1
                local n = tonumber(v)
                if n and n >= 10 and n <= 500 then layer_units[idx] = n end
            end
        end
    end
    DISABLE_CORR_ON_START = get_bool('DISABLE_CORR_ON_START', false)

    local saved_pos = tonumber(reaper.GetExtState(SECTION, 'FREE_MODE_POS'))
    if saved_pos == nil then
        -- Migrate the old separate checkboxes: top -> 0, bottom -> 1, in line -> 2
        saved_pos = get_bool('FREE_MODE_INLINE', false) and 2
            or (get_bool('FREE_MODE_TOP', false) and 0 or 1)
    end
    FREE_MODE_POS = saved_pos
    apply_free_mode_pos()


    local saved_buttons = reaper.GetExtState(SECTION, 'BUTTONS_LIST')
    if saved_buttons ~= "" then
        buttons = StringToButtons(saved_buttons)
        buttons_text = saved_buttons
    else
        buttons = { -32, -24, -14, -8, -4, 0, 4, 12, 18 } -- дефолт
    end

    mon_fx_presets = {}
    local saved_mfx = reaper.GetExtState(SECTION, 'MON_FX_PRESETS')
    for entry in saved_mfx:gmatch('[^;]+') do
        local fx, nm, w, cl = entry:match('^(.-)|(.-)|(.-)|(.+)$')
        if not fx then fx, nm, w = entry:match('^(.-)|(.-)|(.+)$') end
        if fx then
            local cu32
            if cl and cl ~= '' then
                cu32 = tonumber(cl, 16)
                if #cl == 6 then cu32 = cu32 * 256 + 255 end
            end
            mon_fx_presets[#mon_fx_presets + 1] =
            { fx = fx, name = nm, w = tonumber(w) or 20, col_u32 = cu32 or 0x6CAEEBFF }
        end
    end

    local saved_pw = tonumber(reaper.GetExtState(SECTION, 'pw'))
    if saved_pw then pw = saved_pw end

    -- Unit width of the dynamic buttons. Persisted so the total window width
    -- (which is derived as fixed + units * unit) survives restarts and still
    -- adapts to currently active modules + meter visibility.
    local saved_uw = tonumber(reaper.GetExtState(SECTION, 'UNIT_W'))
    if saved_uw and saved_uw >= 10 and saved_uw <= 500 then unit_w = saved_uw end

    for i = 1, #layers do
        local str = reaper.GetExtState(SECTION, "LAYER_" .. i)
        if str ~= "" then
            local v, li, c, r, a, ic, mf, gr, mt, ch = str:match("(%d),(%d),(%d),(%d),(%d),(%d),(%d),?(%d?),?(%d?),?(%d?)")
            if v then
                local l = {
                    vol = v == '1',
                    lis = li == '1',
                    corr = c == '1',
                    ref = r == '1',
                    ab = a == '1',
                    item_count = ic == '1',
                    monfx = mf == '1',
                    grid = layers[i].grid,
                    mtr = layers[i].mtr,
                    chl = (ch == '1'),
                }
                if gr ~= '' then l.grid = gr == '1' end
                if mt ~= '' and mt ~= nil then l.mtr = mt == '1' end
                layers[i] = l
            end
        end
    end
end

LoadSettings()

function draw_color(color, px)
    min_x, min_y = reaper.ImGui_GetItemRectMin(ctx)
    max_x, max_y = reaper.ImGui_GetItemRectMax(ctx)
    draw_list = reaper.ImGui_GetWindowDrawList(ctx)
    reaper.ImGui_DrawList_AddRect(draw_list, min_x, min_y, max_x, max_y, color, 0, 0, px)
end

function draw_text(text, color, x_offset, y_offset)
    min_x, min_y = reaper.ImGui_GetItemRectMin(ctx)
    max_x, max_y = reaper.ImGui_GetItemRectMax(ctx)
    draw_list = reaper.ImGui_GetWindowDrawList(ctx)
    reaper.ImGui_DrawList_AddText(draw_list, min_x + x_offset, max_y + y_offset, color, text)
end

function get_state(master)
    index = reaper.TrackFX_AddByName(master, controller_fx, true, 0)
    retval, minval, maxval = reaper.TrackFX_GetParam(master, index + (0x1000000), 4)
    return retval
end

function get_listen_freq(master)
    index = reaper.TrackFX_AddByName(master, controller_fx, true, 0)
    low_retval, _, _ = reaper.TrackFX_GetParam(master, index + (0x1000000), 2)
    high_retval, _, _ = reaper.TrackFX_GetParam(master, index + (0x1000000), 3)
    return low_retval, high_retval
end

function get_listen_state(master)
    index = reaper.TrackFX_AddByName(master, controller_fx, true, 0)
    enabled, _, _ = reaper.TrackFX_GetParam(master, index + (0x1000000), 0)
    return enabled
end

-- Returns the plugin name actually used for lookups: the custom name when the
-- "Use custom name for MetricAB" option is on, otherwise the built-in default.
function get_metric_ab_name()
    if USE_CUSTOM_METRIC_AB then
        local custom = TrimString(METRIC_AB)
        if custom ~= '' then return custom end
    end
    return METRIC_AB_DEFAULT
end

-- Looks for the MetricAB plugin: master track FX chain first, then Monitoring FX.
-- Returns the FX index ready for TrackFX_* calls (Monitoring FX indexes already
-- include the 0x1000000 offset), or nil when the plugin is loaded nowhere.
function find_metric_ab(master)
    master = master or reaper.GetMasterTrack()
    local name = get_metric_ab_name()
    if not master or name == '' then return nil end

    -- 1) Master track FX chain (preferred)
    local index = reaper.TrackFX_AddByName(master, name, false, 0)
    if index and index >= 0 then return index end

    -- 2) Monitoring FX fallback
    index = reaper.TrackFX_AddByName(master, name, true, 0)
    if index and index >= 0 then return index + (0x1000000) end

    return nil
end

function get_ab_state(master)
    local index = find_metric_ab(master)
    if index then
        return reaper.TrackFX_GetParam(master, index, 0)
    end
end

function set_listen_state(master, state)
    if USE_METRICAB then
        local index = find_metric_ab(master)
        if index then
            reaper.TrackFX_SetParam(master, index, 16, state)
        end
    else
        index = reaper.TrackFX_AddByName(master, controller_fx, true, 0)
        reaper.TrackFX_SetParam(master, index + (0x1000000), 0, state)
    end
    -- enabled = reaper.TrackFX_SetEnabled(master, index+mon, state)
end

function trunc(num, digits)
    local mult = 10 ^ (digits)
    return math.modf(num * mult) / mult
end

function frequency_to_normalized(f)
    local f_min = 10
    local f_mid = 2637
    local f_max = 22050

    local t = math.log(f / f_min) / math.log(f_mid / f_min)

    -- Проверяем СНАЧАЛА самые высокие частоты!
    if f >= 4000 then
        -- print('da')  -- Теперь это сработает для f >= 4000
        t = t ^ 2.302
    elseif f >= 801 then
        t = t ^ 2.374
    elseif f >= 301 then
        t = t ^ 2.59
    elseif f >= 61 then
        t = t ^ 2.68
    elseif f >= 41 then
        t = t ^ 2.51
    elseif f >= 10 then
        t = t ^ 2.1
    end

    return 0.5 * t
end

function set_param_freq(master, param, value)
    if USE_METRICAB then
        if param == 2 then
            param = 19
        elseif param == 3 then
            param = 20
        end
        local index = find_metric_ab(master)
        if index then
            reaper.TrackFX_SetParam(master, index, param, frequency_to_normalized(value))
        end
    else
        listen_index = reaper.TrackFX_AddByName(master, controller_fx, true, 100)
        value = (math.log(value) - math.log(min_hz)) * (100 - 0) / (math.log(max_hz) - math.log(min_hz)) + 0
        reaper.TrackFX_SetParam(master, listen_index + (0x1000000), param, value)
    end
end

function count_playing_items_in_lanes(track)
    local items = reaper.CountTrackMediaItems(track)
    num = 0
    not_playing_num = 0
    for i = 0, items - 1 do
        local item = reaper.GetTrackMediaItem(track, i)
        is_mute = reaper.GetMediaItemInfo_Value(item, 'B_MUTE') == 1
        local lane_plays = reaper.GetMediaItemInfo_Value(item, 'C_LANEPLAYS') > 0
        if not is_mute then
            if lane_plays then num = num + 1 else not_playing_num = not_playing_num + 1 end
        else
            not_playing_num = not_playing_num + 1
        end
    end
    return num, not_playing_num
end

function count_child_playing_items(track)
    local is_folder = reaper.GetMediaTrackInfo_Value(track, 'I_FOLDERDEPTH') == 1
    local num = 0
    local not_playing_num = 0
    if is_folder then
        local children = get_children(track)
        for c = 1, #children do
            local child = children[c]
            if not reaper.IsTrackSelected(child) then
                child_playing, child_not_playing = count_playing_items_in_lanes(child)
                num = num + child_playing
                not_playing_num = not_playing_num + child_not_playing
            end
        end
    end
    return num, not_playing_num
end

function get_children(parent)
    if parent then
        local parentdepth = reaper.GetTrackDepth(parent)
        local parentnumber = reaper.GetMediaTrackInfo_Value(parent, "IP_TRACKNUMBER")
        local children = {}
        for i = parentnumber, reaper.CountTracks(0) - 1 do
            local track = reaper.GetTrack(0, i)
            local depth = reaper.GetTrackDepth(track)
            if depth > parentdepth then table.insert(children, track) else break end
        end
        return children
    end
end

------------------------------------------------------------------------------------
-- Grid Box module (logic ported from FeedTheCat's Gridbox / Adaptive Grid, MIT)

GRID_EXT = 'FTC.AdaptiveGrid'

local _, grid_script_path = reaper.get_action_context()
local grid_dir = grid_script_path:match('^(.+)[\\/]')
local function gpath(...)
    return table.concat({ ... }, package.config:sub(1, 1))
end
-- Locate FTC Tools/Adaptive grid by walking up from the script's folder,
-- so the controller works no matter how deep it is installed
-- (was a fixed '../..' climb that only matched a 2-level-deep install).
local grid_adapt_script, grid_service_script
do
    local dir = grid_dir
    while dir and dir ~= '' do
        local adapt = gpath(dir, 'FTC Tools', 'Adaptive grid', 'Adapt grid to zoom level.lua')
        local service = gpath(dir, 'FTC Tools', 'Adaptive grid', 'Adaptive grid (background service).lua')
        if reaper.file_exists(adapt) and reaper.file_exists(service) then
            grid_adapt_script, grid_service_script = adapt, service
            break
        end
        dir = dir:match('^(.+)[\\/]') -- strip one path component (nil at drive root)
    end
end
local grid_has_adaptive = grid_adapt_script ~= nil
grid_text = '1/4'
grid_hovered = false

-- The grid button grows when the current mode name is wider than the
-- configured width (e.g. "Frame", "1/128T"), so the label is never clipped.
-- Measured while drawing (with the real font) and reused by the row layout.
local grid_text_w = 0
local GRID_TEXT_PAD = 16
local function get_grid_button_width()
    return math.max(grid_width, grid_text_w + GRID_TEXT_PAD)
end

-- Double-click resets must stay applied while the second click is still held:
-- an active slider rewrites its value from the mouse position every frame.
local swing_reset_pending = false
local grid_reset_pending = false

local function GridGetMultiplier(is_midi)
    return tonumber(reaper.GetExtState(GRID_EXT, is_midi and 'midi_mult' or 'main_mult')) or 0
end

local function GridSetMultiplier(mult, is_midi)
    reaper.SetExtState(GRID_EXT, is_midi and 'midi_mult' or 'main_mult', tostring(mult), true)
end

local function GridServiceRunning()
    return reaper.GetExtState(GRID_EXT, 'is_service_running') ~= ''
end

local function GridRunAdapt(is_midi)
    if not grid_adapt_script then return end
    if is_midi and not reaper.MIDIEditor_GetActive() then return end
    local env = setmetatable({ _G = { mode = is_midi and 2 or 1 } }, { __index = _G })
    local chunk = loadfile(grid_adapt_script, 'bt', env)
    if chunk then chunk() end
end

local function GridStartService()
    if not grid_service_script or not reaper.file_exists(grid_service_script) then return end
    local cmd = reaper.AddRemoveReaScript(true, 0, grid_service_script, true)
    reaper.Main_OnCommand(cmd, 0)
    reaper.AddRemoveReaScript(false, 0, grid_service_script, true)
end

local function DecimalToFraction(x, error)
    error = error or 0.0000000001
    local n = math.floor(x)
    x = x - n
    if x < error then return n, 1 end
    if 1 - error < x then return n + 1, 1 end
    local lower_n, lower_d = 0, 1
    local upper_n, upper_d = 1, 1
    while true do
        local middle_n = lower_n + upper_n
        local middle_d = lower_d + upper_d
        if middle_d * (x + error) < middle_n then
            upper_n, upper_d = middle_n, middle_d
        elseif middle_n < (x - error) * middle_d then
            lower_n, lower_d = middle_n, middle_d
        else
            return n * middle_d + middle_n, middle_d
        end
    end
end

local function curr_grid_div() return select(2, reaper.GetSetProjectGrid(0, 0)) end

local function IsStraightGrid(d)
    d = d or curr_grid_div()
    return math.log(d, 2) % 1 == 0
end

local function IsTripletGrid(d)
    d = d or curr_grid_div()
    if d > 1 then return 2 * d % (2 / 3) == 0 else return 2 / d % 3 == 0 end
end

local function IsQuintupletGrid(d)
    d = d or curr_grid_div()
    if d > 1 then return 4 * d % (4 / 5) == 0 else return 4 / d % 5 == 0 end
end

local function IsSeptupletGrid(d)
    d = d or curr_grid_div()
    if d > 1 then return 4 * d % (4 / 7) == 0 else return 4 / d % 7 == 0 end
end

local function IsDottedGrid(d)
    d = d or curr_grid_div()
    if d > 1 then return 2 * d % 3 == 0 else return 2 / d % (2 / 3) == 0 end
end

local function ClosestStraightGrid(d)
    d = d or curr_grid_div()
    return 2 ^ math.floor(math.log(d, 2) + 0.5)
end

local function StraightenDiv(d)
    if IsStraightGrid(d) then return d end
    if IsTripletGrid(d) then return d * (3 / 2) end
    if IsQuintupletGrid(d) then return d * (5 / 4) end
    if IsSeptupletGrid(d) then return d * (7 / 4) end
    if IsDottedGrid(d) then return d * (2 / 3) end
    return ClosestStraightGrid(d)
end

local function SaveProjGridType(d, swing, amt)
    if reaper.GetExtState(GRID_EXT, 'preserve_grid_type') ~= '1' then return end
    local sd = StraightenDiv(d)
    if not sd then return end
    local state = ''
    if swing == 1 and amt then
        state = 's' .. amt
    elseif sd ~= d then
        state = ('%.32f'):format(d)
    end
    reaper.SetProjExtState(0, GRID_EXT, sd, state)
end

local function LoadProjGridType(d)
    if reaper.GetExtState(GRID_EXT, 'preserve_grid_type') ~= '1' then return false end
    local sd = StraightenDiv(d)
    if not sd then return false end
    local _, state = reaper.GetProjExtState(0, GRID_EXT, sd)
    local swing, amt = 0, nil
    d = sd
    if state ~= '' then
        if state:sub(1, 1) == 's' then
            swing, amt = 1, tonumber(state:sub(2))
        else
            d = tonumber(state)
        end
    end
    reaper.GetSetProjectGrid(0, 1, d, swing, amt)
    return true
end

local function GridSetStraight()
    local _, d, _, amt = reaper.GetSetProjectGrid(0, 0)
    if not IsStraightGrid(d) then
        d = StraightenDiv(d)
        reaper.GetSetProjectGrid(0, 1, d, 0, amt)
        SaveProjGridType(d, 0, amt)
    end
end

local function GridSetKind(target)
    local _, d, _, amt = reaper.GetSetProjectGrid(0, 0)
    local cur_t, cur_q = IsTripletGrid(d), IsQuintupletGrid(d)
    local cur_s, cur_do = IsSeptupletGrid(d), IsDottedGrid(d)
    local has = ({ triplet = cur_t, quint = cur_q, sept = cur_s, dotted = cur_do })[target]
    if has then return end
    local f = ({ triplet = 2 / 3, quint = 4 / 5, sept = 4 / 7, dotted = 3 / 2 })[target]
    if cur_t then
        d = d * (3 / 2) * f
    elseif cur_q then
        d = d * (5 / 4) * f
    elseif cur_s then
        d = d * (7 / 4) * f
    elseif cur_do then
        d = d * (2 / 3) * f
    else
        d = ClosestStraightGrid(d) * f
    end
    reaper.GetSetProjectGrid(0, 1, d, 0, amt)
    SaveProjGridType(d, 0, amt)
end

local function GridSwingEnabled()
    local _, _, s, a = reaper.GetSetProjectGrid(0, 0)
    return s == 1 and (a or 0) ~= 0
end

local function GridSetSwing(on)
    local _, d, _, a = reaper.GetSetProjectGrid(0, 0)
    reaper.GetSetProjectGrid(0, 1, d, on and 1 or 0, a)
    SaveProjGridType(d, on and 1 or 0, a)
end

local function GridSetSwingAmount(pct)
    GridSetStraight()
    local _, d = reaper.GetSetProjectGrid(0, 0)
    reaper.GetSetProjectGrid(0, 1, nil, 1, pct / 100)
    SaveProjGridType(d, 1, pct / 100)
end

local function GridSetFixed(div)
    if reaper.GetToggleCommandState(41885) == 1 then reaper.Main_OnCommand(41885, 0) end
    if reaper.GetToggleCommandState(40725) == 1 then reaper.Main_OnCommand(40725, 0) end
    if reaper.GetToggleCommandState(40145) == 0 then reaper.Main_OnCommand(40145, 0) end
    GridSetMultiplier(0, false)
    if LoadProjGridType(div) then return end
    local _, d, s, a = reaper.GetSetProjectGrid(0, 0)
    if IsTripletGrid(d) then div = div * 2 / 3 end
    if IsQuintupletGrid(d) then div = div * 4 / 5 end
    if IsSeptupletGrid(d) then div = div * 4 / 7 end
    if IsDottedGrid(d) then div = div * 3 / 2 end
    reaper.GetSetProjectGrid(0, 1, div, s, a)
end

local function GridCheckFixed(div)
    if reaper.GetToggleCommandState(41885) == 1 or reaper.GetToggleCommandState(40725) == 1 then return false end
    if reaper.GetToggleCommandState(40145) == 0 or GridGetMultiplier(false) ~= 0 then return false end
    local _, d = reaper.GetSetProjectGrid(0, 0)
    if IsTripletGrid(d) then div = div * 2 / 3 end
    if IsQuintupletGrid(d) then div = div * 4 / 5 end
    if IsSeptupletGrid(d) then div = div * 4 / 7 end
    if IsDottedGrid(d) then div = div * 3 / 2 end
    return div == d
end

local function GridPromptSpacing(is_midi)
    local key = is_midi and 'midi_custom_spacing' or 'custom_spacing'
    local cur = reaper.GetExtState(GRID_EXT, key)
    local ret, val = reaper.GetUserInputs('Adaptive Grid', 1, 'Minimum grid spacing in pixels:', cur)
    if not ret then return false end
    val = tonumber(val)
    if not val or val <= 0 then return false end
    reaper.SetExtState(GRID_EXT, key, tostring(val), true)
    return true
end

local function GridSetAdaptive(mult, is_midi)
    if mult == -1 and not GridPromptSpacing(is_midi) then return end
    if GridGetMultiplier(is_midi) == mult then mult = 0 end
    if not is_midi then
        if reaper.GetToggleCommandState(41885) == 1 then reaper.Main_OnCommand(41885, 0) end
        if reaper.GetToggleCommandState(40725) == 1 then reaper.Main_OnCommand(40725, 0) end
        if reaper.GetToggleCommandState(40145) == 0 then reaper.Main_OnCommand(40145, 0) end
    else
        local ed = reaper.MIDIEditor_GetActive()
        if ed and reaper.GetToggleCommandStateEx(32060, 1017) == 0 then
            reaper.MIDIEditor_OnCommand(ed, 1017)
        end
    end
    GridSetMultiplier(mult, is_midi)
    if mult ~= 0 then
        GridRunAdapt(is_midi)
        if not GridServiceRunning() then GridStartService() end
    end
end

local function GridChangeDivision(wph)
    local factor = tonumber(reaper.GetExtState(GRID_EXT, 'zoom_div')) or 2
    local _, d, s, a = reaper.GetSetProjectGrid(0, 0)
    if d ~= d then d = 1 end
    SaveProjGridType(d, s, a)
    d = wph < 0 and d * factor or d / factor
    if d > 8 then d = 8 elseif d < 1 / 32 then d = 1 / 32 end
    if not LoadProjGridType(d) then
        reaper.GetSetProjectGrid(0, 1, d, s, a)
    end
end

local function GridAdjustSwing(wph)
    local _, d, s, a = reaper.GetSetProjectGrid(0, 0)
    if s == 0 then
        GridSetStraight()
        s, a = 1, 0.5
    end
    a = a + wph * 0.02
    if a <= 0.005 then
        s, a = 0, 0
    elseif a > 1 then
        a = 1
    end
    a = math.floor(a * 100 + 0.5) / 100
    reaper.GetSetProjectGrid(0, 1, nil, s, a)
    SaveProjGridType(d, s, a)
end

local function GridUpdateText()
    local _, d, s = reaper.GetSetProjectGrid(0, 0)
    if d ~= d then d = 1 end
    local t
    if reaper.GetToggleCommandState(40904) == 1 or reaper.GetToggleCommandState(41885) == 1 then
        t = 'Frame'
    elseif s == 3 then
        t = 'Meas'
    else
        local num, denom = DecimalToFraction(d)
        local suf = ''
        local is_t, is_q, is_s, is_do
        if d > 1 then
            is_t = 2 * d % (2 / 3) == 0
            is_q = 4 * d % (4 / 5) == 0
            is_s = 4 * d % (4 / 7) == 0
            is_do = 2 * d % 3 == 0
        else
            is_t = 2 / d % 3 == 0
            is_q = 4 / d % 5 == 0
            is_s = 4 / d % 7 == 0
            is_do = 2 / d % (2 / 3) == 0
        end
        if is_t then
            suf = 'T'; denom = denom * 2 / 3
        elseif is_q then
            suf = 'Q'; denom = denom * 4 / 5
        elseif is_s then
            suf = 'S'; denom = denom * 4 / 7
        elseif is_do then
            suf = 'D'; denom = denom / 2; num = num / 3
        end
        if num > 1 then
            local rest = denom % num
            if rest == 0 then
                denom = denom / num; num = 1
            end
        end
        if num >= denom and num % denom == 0 then
            t = ('%.0f%s'):format(num / denom, suf)
        else
            t = ('%.0f/%.0f%s'):format(num, denom, suf)
        end
    end
    grid_text = t
end

-- Values offered by the fixed-grid / adaptive sliders in the grid popup.
local GRID_STEPS = {
    { 1 / 128, '1/128' }, { 1 / 64, '1/64' }, { 1 / 32, '1/32' },
    { 1 / 16,  '1/16' },  { 1 / 8,  '1/8' },  { 1 / 4,  '1/4' },
    { 1 / 2,   '1/2' },   { 1,      '1' },    { 2,      '2' },
    { 4,       '4' },
}

local ADAPT_STEPS = {
    { 0,  'Fixed' }, { 1, 'Narrowest' }, { 2, 'Narrow' }, { 3, 'Medium' },
    { 4,  'Wide' },  { 5, 'Wider' },     { 6, 'Widest' }, { -1, 'Custom...' },
}

-- Closest slider step for a grid division. Triplets/dotted/etc. are folded to
-- their straight equivalent so the slider stays on the base division.
local function GridStepIndex(d)
    local sd = StraightenDiv(d)
    if not sd or sd ~= sd or sd <= 0 then return 6 end
    local best, best_err = 6, math.huge
    for i, v in ipairs(GRID_STEPS) do
        local err = math.abs(math.log(v[1]) - math.log(sd))
        if err < best_err then best, best_err = i, err end
    end
    return best
end

local function AdaptiveStepIndex(mult)
    for i, v in ipairs(ADAPT_STEPS) do
        if v[1] == mult then return i end
    end
    return 1
end

-- One slider for all adaptive levels (Fixed ... Widest, plus Custom spacing).
local function DrawAdaptiveSlider(label, is_midi)
    local mult = GridGetMultiplier(is_midi)
    local idx = AdaptiveStepIndex(mult)
    local txt = (mult == -1) and 'Custom' or ADAPT_STEPS[idx][2]
    local changed, new_idx = ImGui.SliderInt(ctx, label, idx, 1, #ADAPT_STEPS, txt)
    if ADAPT_STEPS[new_idx][1] == -1 then
        -- "Custom..." opens an input box, so only ask once the slider is released.
        if ImGui.IsItemDeactivatedAfterEdit(ctx) then GridSetAdaptive(-1, is_midi) end
    elseif changed then
        GridSetAdaptive(ADAPT_STEPS[new_idx][1], is_midi)
    end
end

local b_col  = rgba(82, 81, 77, 0.7)
local bh_col = rgba(88, 73, 55, 0.9)
local ba_col = rgba(192, 157, 13, 0.4)
local t_col  = rgba(205, 175, 50, 1)

function draw_grid_button()
    GridUpdateText()
    local snap = reaper.GetToggleCommandState(1157) == 1

    local base_label = grid_text
    if GridGetMultiplier(false) ~= 0 then base_label = 'A ' .. base_label end
    -- Measure the persistent mode text (not the temporary swing readout) so the
    -- width stays stable on hover but always fits the mode name.
    grid_text_w = select(1, reaper.ImGui_CalcTextSize(ctx, base_label)) or grid_text_w

    local label = base_label
    if grid_hovered then
        local _, _, s, a = reaper.GetSetProjectGrid(0, 0)
        if s == 1 and (a or 0) ~= 0 then
            label = ('sw %d%%'):format(math.floor(a * 100 + 0.5))
        end
    end

    if not snap then
        b_col  = rgba(82, 81, 77, 0.7)
        bh_col = rgba(88, 73, 55, 0.9)
        ba_col = rgba(98, 83, 65, 1)
        t_col  = rgba(215, 185, 60, 1)
    else
        b_col  = rgba(38, 117, 149, 0.4)
        bh_col = rgba(38, 117, 149, 0.6)
        ba_col = rgba(192, 157, 13, 0.4)
        t_col  = rgba(106, 198, 235, 1)
    end
    ImGui.PushStyleColor(ctx, ImGui.Col_Button(), b_col)
    ImGui.PushStyleColor(ctx, ImGui.Col_ButtonHovered(), bh_col)
    ImGui.PushStyleColor(ctx, ImGui.Col_ButtonActive(), ba_col)
    ImGui.PushStyleColor(ctx, ImGui.Col_Text(), t_col)

    -- reaper.ImGui_PushFont(ctx, font, 12)


    -- reaper.ImGui_PushStyleVar( ctx, reaper.ImGui_StyleVar_FramePadding(), 0, 5)
    -- reaper.ImGui_AlignTextToFramePadding( ctx )

    ImGui.Button(ctx, label .. '##grid', get_grid_button_width(), button_h)
    -- reaper.ImGui_PopFont( ctx )
    -- reaper.ImGui_PopStyleVar( ctx )


    if ImGui.IsItemClicked(ctx, 1) then
        ImGui.OpenPopup(ctx, 'grid_settings_menu')
    end
    -- if ImGui.IsItemClicked(ctx, 0) then
    --   reaper.Main_OnCommand(1157, 0)
    -- end
    ImGui.PopStyleColor(ctx, 4)

    -- if snap then
    --   local min_x, min_y = ImGui.GetItemRectMin(ctx)
    --   local max_x, max_y = ImGui.GetItemRectMax(ctx)
    --   local draw_list = ImGui.GetWindowDrawList(ctx)
    --   ImGui.DrawList_AddRect(draw_list, min_x, min_y, max_x, max_y, rgba(38,176,167,1), 0, 0, 1)
    -- end

    grid_hovered = reaper.ImGui_IsItemHovered(ctx)

    if grid_hovered and not ImGui.IsPopupOpen(ctx, 'grid_settings_menu') then
        local vertical, horizontal = GetScriptMouseWheel()
        if vertical ~= 0 then GridChangeDivision(vertical) end
        if horizontal ~= 0 then GridAdjustSwing(horizontal) end
    end

    if reaper.ImGui_IsMouseClicked(ctx, reaper.ImGui_MouseButton_Left()) and grid_hovered then
        reaper.Main_OnCommand(1157, 0)
    end


    -- Drop stale reset locks if the popup went away mid-click.
    if not ImGui.IsPopupOpen(ctx, 'grid_settings_menu') then
        swing_reset_pending, grid_reset_pending = false, false
    end

    if ImGui.BeginPopup(ctx, 'grid_settings_menu') then
        local _, d, s, a = reaper.GetSetProjectGrid(0, 0)
        if d ~= d then d = 1 end

        -- Accent colour (red) shared by the active grid-type button and the
        -- selected option rows.
        local accent     = rgba(195, 105, 105, 0.60)
        local accent_hov = rgba(205, 105, 105, 0.80)
        local accent_act = rgba(205, 105, 105, 1.00)

        -- Selectable with the accent background when selected, so on/off rows
        -- read the same as the highlighted Straight/Triplet/Dotted button.
        local function SelectableAccent(label, selected)
            if selected then
                ImGui.PushStyleColor(ctx, ImGui.Col_Header(), accent)
                ImGui.PushStyleColor(ctx, ImGui.Col_HeaderHovered(), accent_hov)
                ImGui.PushStyleColor(ctx, ImGui.Col_HeaderActive(), accent_act)
                ImGui.PushStyleColor(ctx, ImGui.Col_Text(), rgba(245, 245, 245, 1))
            else
                ImGui.PushStyleColor(ctx, ImGui.Col_Header(), rgba(100, 100, 100, 0.35))
                ImGui.PushStyleColor(ctx, ImGui.Col_HeaderHovered(), rgba(120, 120, 120, 0.50))
                ImGui.PushStyleColor(ctx, ImGui.Col_HeaderActive(), rgba(140, 140, 140, 0.60))
            end
            local clicked = ImGui.Selectable(ctx, label, selected)
            ImGui.PopStyleColor(ctx, selected and 4 or 3)
            return clicked
        end

        -- Slider palette: grey track with an accent-red handle.
        local sl_bg       = rgba(70, 70, 70, 0.55)
        local sl_bg_hov   = rgba(88, 88, 88, 0.70)
        local sl_bg_act   = rgba(100, 100, 100, 0.85)
        local sl_grab     = accent_hov
        local sl_grab_act = accent_act

        ImGui.PushStyleColor(ctx, ImGui.Col_FrameBg(), sl_bg)
        ImGui.PushStyleColor(ctx, ImGui.Col_FrameBgHovered(), sl_bg_hov)
        ImGui.PushStyleColor(ctx, ImGui.Col_FrameBgActive(), sl_bg_act)
        ImGui.PushStyleColor(ctx, ImGui.Col_SliderGrab(), sl_grab)
        ImGui.PushStyleColor(ctx, ImGui.Col_SliderGrabActive(), sl_grab_act)
        -- The popup auto-sizes to its widest item: this slider width plus the
        -- label text ("Adaptive" is the longest). Lower this to narrow the menu.
        reaper.ImGui_PushItemWidth(ctx, 170)

        -- Swing: one slider, 0 = off, negative values = reverse swing
        local swing_on = s == 1 and (a or 0) ~= 0
        local swing_val = swing_on and math.floor((a or 0) * 100 + 0.5) or 0
        -- "%d%%" (not "53%") - ImGui treats the format as a printf template
        local swing_txt = swing_on and '%d%%' or 'Off'
        local ch_swing, new_swing = ImGui.SliderInt(ctx, 'Swing', swing_val, -100, 100, swing_txt,
            ImGui.SliderFlags_NoInput())
        local swing_dbl = (ImGui.IsItemHovered(ctx) or ImGui.IsItemActive(ctx))
            and ImGui.IsMouseDoubleClicked(ctx, ImGui.MouseButton_Left())
        if swing_reset_pending or swing_dbl then
            swing_reset_pending = ImGui.IsMouseDown(ctx, ImGui.MouseButton_Left())
            GridSetSwing(false) -- double-click resets to 0 (off)
        elseif ch_swing then
            if new_swing == 0 then
                GridSetSwing(false)
            else
                GridSetSwingAmount(new_swing)
            end
        end

        -- Fixed grid: one slider stepping through all grid divisions.
        -- While an adaptive mode is active it owns the division, so the fixed
        -- slider is shown read-only (dimmed) instead of fighting the adaptive one.
        local grid_adaptive = GridGetMultiplier(false) ~= 0
        if grid_adaptive then ImGui.BeginDisabled(ctx) end
        local ch_grid, new_grid_idx = ImGui.SliderInt(ctx, 'Grid', GridStepIndex(d), 1, #GRID_STEPS, grid_text,
            ImGui.SliderFlags_NoInput())
        local grid_dbl = (ImGui.IsItemHovered(ctx) or ImGui.IsItemActive(ctx))
            and ImGui.IsMouseDoubleClicked(ctx, ImGui.MouseButton_Left())
        if grid_reset_pending or grid_dbl then
            grid_reset_pending = ImGui.IsMouseDown(ctx, ImGui.MouseButton_Left())
            GridSetFixed(1 / 8) -- double-click resets to 1/8
        elseif ch_grid then
            GridSetFixed(GRID_STEPS[new_grid_idx][1])
        end
        if grid_adaptive then ImGui.EndDisabled(ctx) end

        if grid_has_adaptive then
            DrawAdaptiveSlider('Adaptive', false)

            if ImGui.BeginMenu(ctx, ' MIDI editor') then
                DrawAdaptiveSlider('Adaptive##midi', true)
                ImGui.EndMenu(ctx)
            end
        end

        reaper.ImGui_PopItemWidth(ctx)
        ImGui.PopStyleColor(ctx, 5)
        ImGui.Separator(ctx)

        -- Frame grid is not exposed through GetSetProjectGrid, use the actions:
        -- 40904 sets the framerate grid on, 41885 toggles it back off.
        local frame_on = reaper.GetToggleCommandState(40904) == 1 or reaper.GetToggleCommandState(41885) == 1
        if SelectableAccent(' Frame grid', frame_on) then
            if frame_on then
                reaper.Main_OnCommand(41885, 0)
            else
                reaper.Main_OnCommand(40904, 0)
            end
        end

        local preserve = reaper.GetExtState(GRID_EXT, 'preserve_grid_type') == '1'
        if SelectableAccent(' Preserve grid type per size', preserve) then
            reaper.SetExtState(GRID_EXT, 'preserve_grid_type', preserve and '0' or '1', true)
        end

        ImGui.Separator(ctx)

        -- Straight/Triplet/Dotted span the whole popup width:
        -- re-read the grid (a slider above may have changed it this frame),
        -- then split the available row width between the three buttons.
        local _, d_now = reaper.GetSetProjectGrid(0, 0)
        if d_now ~= d_now then d_now = d end
        local types = {
            { 'Straight', IsStraightGrid(d_now), GridSetStraight },
            { 'Triplet',  IsTripletGrid(d_now),  function() GridSetKind('triplet') end },
            { 'Dotted',   IsDottedGrid(d_now),   function() GridSetKind('dotted') end },
        }
        local avail_w = select(1, ImGui.GetContentRegionAvail(ctx)) or 0
        if avail_w < 60 then avail_w = 250 end
        local spacing = 2
        if ImGui.GetStyleVar then
            local sv = select(1, ImGui.GetStyleVar(ctx, ImGui.StyleVar_ItemSpacing()))
            if type(sv) == 'number' then spacing = sv end
        end
        local type_w = (avail_w - spacing * (#types - 1)) / #types

        for ti, t in ipairs(types) do
            if t[2] then
                ImGui.PushStyleColor(ctx, ImGui.Col_Button(), accent)
                ImGui.PushStyleColor(ctx, ImGui.Col_ButtonHovered(), accent_hov)
                ImGui.PushStyleColor(ctx, ImGui.Col_ButtonActive(), accent_act)
                ImGui.PushStyleColor(ctx, ImGui.Col_Text(), rgba(224, 224, 224, 1))
            else
                ImGui.PushStyleColor(ctx, ImGui.Col_Button(), rgba(100, 100, 100, 0.5))
                ImGui.PushStyleColor(ctx, ImGui.Col_ButtonHovered(), rgba(120, 120, 120, 0.6))
                ImGui.PushStyleColor(ctx, ImGui.Col_ButtonActive(), rgba(140, 140, 140, 0.7))
            end
            if ImGui.Button(ctx, t[1], type_w) then t[3]() end
            ImGui.PopStyleColor(ctx, t[2] and 4 or 3)
            if ti < #types then ImGui.SameLine(ctx) end
        end

        ImGui.EndPopup(ctx)
    end
end

function toggle_monitor_fx(fxname)
    index = reaper.TrackFX_AddByName(master, fxname, true, 0)
    is_open = reaper.TrackFX_GetOpen(master, mon + index)
    reaper.TrackFX_Show(master, mon + index, is_open and 2 or 3)
    reaper.TrackFX_SetEnabled(master, mon + index, is_open and 0 or 1)
    reaper.SetCursorContext(1, nil)
end

function draw_item_count()
    local num3             = 0
    local num4             = 0
    local num1_lanes_found = false
    local num2_lanes_found = false
    local color            = '28290987'

    local count            = reaper.CountSelectedTracks(0)
    if count > 0 then
        local folder_found = false
        for i2 = 0, count - 1 do
            local track = reaper.GetSelectedTrack(0, i2)
            local other_playing, other_not_playing = count_playing_items_in_lanes(track)
            local other_child_playing, other_child_not_playing = count_child_playing_items(track)

            num3 = num3 + other_playing + other_child_playing
            num4 = num4 + other_not_playing + other_child_not_playing
        end
    end
    if num3 ~= '' then
        dummy_spacing1 = 3 -- между группами
        reaper.ImGui_Dummy(ctx, dummy_spacing1, 1)
        reaper.ImGui_SameLine(ctx)
    end

    reaper.ImGui_TextColored(ctx, rgba(200, 200, 200, 1), num3)
    if 1 then
        reaper.ImGui_SameLine(ctx)
        reaper.ImGui_Dummy(ctx, 2, 1)
        reaper.ImGui_SameLine(ctx)
        reaper.ImGui_TextColored(ctx, rgba(120, 120, 120, 1), num4)
    end

    local num3_str = tostring(num3)
    local num4_str = tostring(num4)
    local width3, height3 = reaper.ImGui_CalcTextSize(ctx, num3_str)
    local width4, height4 = reaper.ImGui_CalcTextSize(ctx, num4_str)

    item_count_total_width = width3 + width4 + 15
    -- spacing_x * 2  -- запас между элементами
    -- -10           -- немного дополнительного отsступа

    return item_count_total_width
end

function draw_volume_buttons(master, w)
    -- Room inside the button after the frame padding (minus a 2px safety gap).
    local pad = 4
    if ImGui.GetStyleVar then
        local fp = select(1, ImGui.GetStyleVar(ctx, ImGui.StyleVar_FramePadding()))
        if type(fp) == 'number' then pad = fp end
    end
    local text_avail = math.max(0, (w or 0) - pad * 2 - 2)

    -- One shared label size for the whole row: fit the widest value, so every
    -- button shrinks by the same amount instead of each one scaling on its own.
    local max_tw = 0
    for _, b in ipairs(buttons) do
        local tw = select(1, ImGui.CalcTextSize(ctx, tostring(b))) or 0
        if tw > max_tw then max_tw = tw end
    end

    local fsz = font_size1
    if text_avail > 0 and max_tw > text_avail then
        local fit = text_avail / max_tw                    -- 0..1 needed to fit
        local scale = 1 - (1 - fit) * VOL_BTN_FIT_STRENGTH -- strength applied
        fsz = math.max(VOL_BTN_MIN_FONT, font_size1 * scale)
    end
    local scale_row = (fsz ~= font_size1)
    if scale_row then ImGui.PushFont(ctx, nil, fsz) end

    local hover_label = nil
    for i, b in ipairs(buttons) do
        -- local is_pdc = (i == pdc_button_idx)
        -- local is_active = (i == current_volume_idx)

        if state == b then s = 1 else s = 0 end
        ImGui.PushID(ctx, i)
        if s == 0 then
            ImGui.PushStyleColor(ctx, ImGui.Col_ButtonActive(), rgba(195, 105, 105, 0.2))
            ImGui.PushStyleColor(ctx, ImGui.Col_ButtonHovered(), rgba(195, 105, 105, 0.4))
            ImGui.PushStyleColor(ctx, ImGui.Col_Text(), rgba(240, 240, 240, 1))
            ImGui.PushStyleColor(ctx, ImGui.Col_Button(), rgba(100, 100, 100, 0.8))
        else
            -- if is_pdc then
            --   ImGui.PushStyleColor(ctx, ImGui.Col_Button(), rgba(200, 100, 255, 0.4)) -- PDC метка (Фиолетовая)
            -- else
            ImGui.PushStyleColor(ctx, ImGui.Col_Button(), rgba(195, 105, 105, 0.6))
            -- end
            ImGui.PushStyleColor(ctx, ImGui.Col_ButtonActive(), rgba(195, 105, 105, 0.9))
            ImGui.PushStyleColor(ctx, ImGui.Col_ButtonHovered(), rgba(205, 105, 105, 0.8))
            ImGui.PushStyleColor(ctx, ImGui.Col_Text(), rgba(224, 224, 224, 1))
        end

        -- Narrow button: scale the label down so the dB value never clips
        -- (also keeps it mirrored on wide layouts, where size stays nominal).
        b_button = ImGui.Button(ctx, tostring(b), w, button_h)
        -- Tiny labels: remember the hovered value so it can be shown as a
        -- tooltip at the normal font size (drawn after PopFont below).
        if fsz < VOL_BTN_TOOLTIP_BELOW and ImGui.IsItemHovered(ctx) then
            hover_label = tostring(b)
        end

        -- Slight white stroke around the 0 dB button for quick orientation.
        if b == 0 then
            local dl = ImGui.GetWindowDrawList(ctx)
            local x0, y0 = ImGui.GetItemRectMin(ctx)
            local x1, y1 = ImGui.GetItemRectMax(ctx)
            if dl and x0 and y0 and x1 and y1 then
                ImGui.DrawList_AddRect(dl, x0 + 0.5, y0 + 0.5, x1 - 0.5, y1 - 0.5,
                    rgba(235, 235, 235, 0.55), 3, 0, 1)
            end
        end

        if i < #buttons then ImGui.SameLine(ctx) end
        ImGui.PopID(ctx)
        ImGui.PopStyleColor(ctx, 4)

        if b_button then
            -- local modifiers = reaper.JS_Mouse_GetState(-1)
            -- if modifiers == 4 then -- CTRL + ЛКМ
            --   if pdc_button_idx == i then
            --     pdc_button_idx = 0 -- Сброс PDC
            --   else
            --     pdc_button_idx = i -- Установка PDC
            --   end
            --   reaper.SetExtState(SECTION, 'PDC_IDX', tostring(pdc_button_idx), true)
            -- else
            -- last_regular_idx = i
            -- current_volume_idx = i
            reaper.SetExtState(SECTION, 'LAST_REG_IDX', tostring(i), true)
            index = reaper.TrackFX_AddByName(master, controller_fx, true, 100)
            if reaper.TrackFX_GetOpen(master, index + (0x1000000)) then reaper.TrackFX_Show(master, index + (0x1000000),
                    0) end
            reaper.TrackFX_SetParam(master, index + (0x1000000), 4, b)
            -- end
        end

        -- if is_pdc then
        --   local min_x, min_y = ImGui.GetItemRectMin(ctx)
        --   local draw_list = ImGui.GetWindowDrawList(ctx)
        --   ImGui.DrawList_AddText(draw_list, min_x + 2, min_y + 2, rgba(255, 255, 255, 0.8), "PDC")
        -- end

        -- if reaper.ImGui_IsMouseClicked( ctx, reaper.ImGui_MouseButton_Right() ) and reaper.ImGui_IsItemHovered(ctx) then
        --   USE_LISTEN_BANDS = not USE_LISTEN_BANDS
        --   should_resize = true
        --   SaveSettings()
        -- end
    end

    if scale_row then ImGui.PopFont(ctx) end

    -- Tooltip uses the normal font (pushed size was popped above).
    if hover_label then ImGui.SetTooltip(ctx, hover_label .. ' dB') end
end

function set_correction(master, name, state)
    local fx = reaper.TrackFX_AddByName(master, CORRECTION_CONTAINER_NAME, true, 0)
    local _, container_count = reaper.TrackFX_GetNamedConfigParm(master, fx + (0x1000000), "container_count")
    for i = 0, container_count - 1 do
        local _, item = reaper.TrackFX_GetNamedConfigParm(master, fx + (0x1000000), "container_item." .. i)
        local _, fxname = reaper.TrackFX_GetFXName(master, item)
        local enabled = reaper.TrackFX_GetEnabled(master, item)
        if fxname == name then
            reaper.TrackFX_SetEnabled(master, item, state)
        else
            reaper.TrackFX_SetEnabled(master, item, not state)
        end
    end
end

-- Correction profiles = the plugins inside the "Corrections" container, in
-- container order (exactly what the popup menu lists). Returned as a list of
-- { idx, item, name } so callers can address a profile by position instead of
-- by name (two profiles may share a name, and names are stripped of the
-- "VST:"/"JS:" prefix here, as in the popup and in the button label).
function get_correction_profiles()
    local profiles = {}
    local fx = reaper.TrackFX_AddByName(master, CORRECTION_CONTAINER_NAME, true, 0)
    if fx == -1 then return profiles end
    local _, count_str = reaper.TrackFX_GetNamedConfigParm(master, fx + (0x1000000), "container_count")
    for i = 0, (tonumber(count_str) or 0) - 1 do
        local _, item = reaper.TrackFX_GetNamedConfigParm(master, fx + (0x1000000), "container_item." .. i)
        local _, fxname = reaper.TrackFX_GetFXName(master, item)
        profiles[#profiles + 1] = {
            idx = i,
            item = item,
            name = (fxname or ''):gsub("^%w+:%s*", ""),
        }
    end
    return profiles
end

-- 1-based position of the currently enabled profile, 0 when none is (OFF).
function get_active_correction_pos(profiles)
    for i, p in ipairs(profiles) do
        if reaper.TrackFX_GetEnabled(master, p.item) then return i end
    end
    return 0
end

-- Enables exactly the profile at `pos` and bypasses every other one, the same
-- way a click in the popup does.
function set_correction_profile(pos)
    local profiles = get_correction_profiles()
    if #profiles == 0 then return false end
    pos = math.floor(tonumber(pos) or 0)
    if pos < 1 then pos = 1 end
    if pos > #profiles then pos = #profiles end
    for i, p in ipairs(profiles) do
        reaper.TrackFX_SetEnabled(master, p.item, i == pos)
    end
    return true
end

-- Mousewheel over the corrections button steps through the profiles and wraps
-- around. OFF is not part of the cycle: the wheel always lands on a real
-- calibration profile, while a click on the button (popup -> OFF) still works.
-- Direction follows "Reverse mousewheel" via GetScriptMouseWheel().
function cycle_correction_profile(delta)
    local profiles = get_correction_profiles()
    local n = #profiles
    if n == 0 then return false end
    local cur = get_active_correction_pos(profiles)
    local pos
    if cur == 0 then
        -- Nothing active: first turn selects the first (or the last) profile.
        pos = (delta > 0) and 1 or n
    else
        pos = cur + ((delta > 0) and 1 or -1)
        if pos > n then pos = 1 end
        if pos < 1 then pos = n end
    end
    return set_correction_profile(pos)
end

function draw_correction_single_button(w)
    local active_name = get_active_correction_name()

    local btn_color = (active_name == "OFF") and rgba(100, 100, 100, 0.5) or rgba(211, 161, 85, 0.6)
    ImGui.PushStyleColor(ctx, ImGui.Col_ButtonHovered(), rgba(211, 161, 85, 0.8))
    ImGui.PushStyleColor(ctx, ImGui.Col_Button(), btn_color)
    if ImGui.Button(ctx, active_name .. "##corr_pop", w, button_h) then
        ImGui.OpenPopup(ctx, 'corr_popup_menu')
    end
    ImGui.PopStyleColor(ctx, 2)

    -- Wheel over the button = next / previous calibration profile. Must be
    -- checked right after the button, before the popup submits any items.
    if reaper.ImGui_IsItemHovered(ctx) then
        local wheel = GetScriptMouseWheel()
        if wheel ~= 0 then
            cycle_correction_profile(wheel)
        end
    end

    if ImGui.BeginPopup(ctx, 'corr_popup_menu') then
        -- 2. Список плагинов
        local fx_container = reaper.TrackFX_AddByName(master, CORRECTION_CONTAINER_NAME, true, 0)
        if fx_container ~= -1 then
            local _, count_str = reaper.TrackFX_GetNamedConfigParm(master, fx_container + (0x1000000), "container_count")
            local count = tonumber(count_str) or 0

            if count == 0 then
                ImGui.Text(ctx, "(Container is empty)")
            end

            ImGui.PushStyleColor(ctx, ImGui.Col_Header(), rgba(211, 161, 85, 0.3))         -- Цвет активной строки
            ImGui.PushStyleColor(ctx, ImGui.Col_HeaderHovered(), rgba(211, 161, 85, 0.5))  -- Цвет при наведении
            ImGui.PushStyleColor(ctx, ImGui.Col_HeaderActive(), rgba(211, 161, 85, 0.7))   -- Цвет при клике


            for i = 0, count - 1 do
                local _, item = reaper.TrackFX_GetNamedConfigParm(master, fx_container + (0x1000000),
                    "container_item." .. i)
                local _, full_fxname = reaper.TrackFX_GetFXName(master, item)
                local clean_name = full_fxname:gsub("^%w+:%s*", "")

                local is_selected = (active_name == clean_name)

                if ImGui.Selectable(ctx, clean_name .. "##" .. i, is_selected) then
                    for j = 0, count - 1 do
                        local _, other_item = reaper.TrackFX_GetNamedConfigParm(master, fx_container + (0x1000000),
                            "container_item." .. j)
                        reaper.TrackFX_SetEnabled(master, other_item, (i == j))
                    end
                end
            end

            ImGui.PopStyleColor(ctx, 3)
        else
            ImGui.Text(ctx, "Container not found")
            if ImGui.Button(ctx, " + Add Corrections Container ", -1) then
                check_or_create_correction_container()
            end
        end
        ImGui.Separator(ctx)

        ImGui.PushStyleColor(ctx, ImGui.Col_Header(), rgba(150, 50, 50, 0.4))         -- Фоновый цвет если выбрано
        ImGui.PushStyleColor(ctx, ImGui.Col_HeaderHovered(), rgba(180, 60, 60, 0.6))  -- Цвет при наведении
        ImGui.PushStyleColor(ctx, ImGui.Col_HeaderActive(), rgba(200, 70, 70, 0.8))   -- Цвет при клике
        ImGui.PushStyleColor(ctx, ImGui.Col_Text(), rgba(180, 70, 70, 0.8))

        if ImGui.Selectable(ctx, "OFF", active_name == "OFF") then
            disable_corrections()
        end
        ImGui.PopStyleColor(ctx, 4)
        ImGui.EndPopup(ctx)
    end

    local corr_hovered = reaper.ImGui_IsItemHovered(ctx)

    if reaper.ImGui_IsMouseClicked(ctx, reaper.ImGui_MouseButton_Right()) and corr_hovered then
        local index = reaper.TrackFX_AddByName(master, CORRECTION_CONTAINER_NAME, true, 0)
        reaper.TrackFX_SetOpen(master, index + mon, not reaper.TrackFX_GetOpen(master, index + mon))
    end
end

function draw_free_mode_slider(master, w)
    if not free_mode then return end

    local minFreq, maxFreq = 20, 22000

    lowCut                 = slider_range / (2 ^ (base_width_ext / 2))
    highCut                = slider_range * (2 ^ (base_width_ext / 2))
    lowCut                 = math.max(lowCut, minFreq)
    highCut                = math.min(highCut, maxFreq)

    local vertical         = GetScriptMouseWheel()
    if vertical ~= 0 then
        local dir = vertical > 0 and 1 or -1
        local is_ctrl = reaper.JS_Mouse_GetState(-1) == 4

        if is_ctrl then
            base_width_ext = math.min(math.max(base_width_ext + (0.3 * dir), 0.4), 10)
            reaper.SetExtState('MISHA_MONITOR', 'BASE_WIDTH', base_width_ext, true)
        else
            local step = math.floor(((math.log(slider_range) - math.log(min_hz)) * 100 / (math.log(max_hz) - math.log(min_hz))) /
            scroll_accuracy)
            slider_range = slider_range + (step * dir)
            reaper.SetExtState('MISHA_MONITOR', 'BASE_FREQ', slider_range, true)
        end
        set_param_freq(master, 2, lowCut)
        set_param_freq(master, 3, highCut)
    end


    ImGui.PushStyleColor(ctx, ImGui.Col_SliderGrab(), rgba(195, 105, 105, 0.7))
    ImGui.PushStyleColor(ctx, ImGui.Col_SliderGrabActive(), rgba(195, 105, 105, 0.9))
    ImGui.PushStyleColor(ctx, ImGui.Col_FrameBg(), rgba(96, 68, 68, 0.4))
    ImGui.PushStyleColor(ctx, ImGui.Col_FrameBgActive(), rgba(100, 72, 72, 0.8))
    ImGui.PushStyleColor(ctx, ImGui.Col_FrameBgHovered(), rgba(100, 72, 72, 0.6))

    reaper.ImGui_PushItemWidth(ctx, w or -1)
    local range_retval
    -- Narrow slider: hide the frequency value text (width is estimated here,
    -- the real rect is known only after drawing; top/bottom spans full width).
    local fmt_narrow = w and (w / 5 < 35) or false
    range_retval, slider_range = reaper.ImGui_SliderInt(ctx, '##free_slider', slider_range, 20, 20000,
        fmt_narrow and '' or formatIn,
        reaper.ImGui_SliderFlags_Logarithmic())

    if range_retval then
        reaper.SetExtState('MISHA_MONITOR', 'BASE_FREQ', slider_range, true)
        set_param_freq(master, 2, lowCut)
        set_param_freq(master, 3, highCut)
    end

    local min_x, min_y = reaper.ImGui_GetItemRectMin(ctx)
    local max_x, max_y = reaper.ImGui_GetItemRectMax(ctx)
    local draw_list = reaper.ImGui_GetWindowDrawList(ctx)
    local w = max_x - min_x

    -- Band overlay: five equal, non-clickable rectangles labelled like the
    -- listen buttons (Sub..High), tinted with their colors at low opacity.
    -- Narrow segment -> one-letter label, same rule as the buttons.
    local seg_w = w / 5
    local overlay_narrow = seg_w < 35
    ImGui.PushFont(ctx, font2, font_size2)
    for bi = 1, 5 do
        local lb = listen_buttons[bi]
        local x0 = min_x + (bi - 1) * seg_w

        reaper.ImGui_DrawList_AddRectFilled(draw_list, x0, min_y, x0 + seg_w, max_y,
            rgba(lb.col[1], lb.col[2], lb.col[3], 0.25), 0)
        reaper.ImGui_DrawList_AddRect(draw_list, x0, min_y, x0 + seg_w, max_y, rgba(0, 0, 0, 0.35), 0, 0, 1)

        local lb_txt = (overlay_narrow and lb.short) or lb.str
        local tw, th = reaper.ImGui_CalcTextSize(ctx, lb_txt)
        if lb.str ~= "Low" and seg_w >= 18 then
        reaper.ImGui_DrawList_AddText(draw_list, x0 + (seg_w - tw) / 2, min_y + ((max_y - min_y) - th) / 2,
            rgba(240, 180, 180, 0.35), lb_txt)
        end
    end
    ImGui.PopFont(ctx)

    local function freq_to_pos(f) return (math.log(f) - math.log(20)) / (math.log(20000) - math.log(20)) end
    local low_x = min_x + (freq_to_pos(lowCut) * w)
    local high_x = min_x + (freq_to_pos(highCut) * w)

    reaper.ImGui_DrawList_AddRectFilled(draw_list, low_x, min_y, high_x, max_y, rgba(200, 200, 200, 0.4), 2)

    ImGui.PopStyleColor(ctx, 5)
    reaper.ImGui_PopItemWidth(ctx)
end

function draw_ab_button(master, w)
    if not USE_METRICAB_SWITCH then return end

    local ab_state = get_ab_state(master)
    local ab_col = {}

    if ab_state == 1 then
        ab_col = { r = 225, g = 176, b = 116 } -- Оранжевый (Активен)
    else
        ab_col = { r = 26, g = 148, b = 225 } -- Синий (Выключен)
    end

    ImGui.PushStyleColor(ctx, ImGui.Col_ButtonActive(), rgba(ab_col.r, ab_col.g, ab_col.b, 0.9))
    ImGui.PushStyleColor(ctx, ImGui.Col_ButtonHovered(), rgba(ab_col.r, ab_col.g, ab_col.b, 0.8))
    ImGui.PushStyleColor(ctx, ImGui.Col_Button(), rgba(ab_col.r, ab_col.g, ab_col.b, 0.6))

    if ImGui.Button(ctx, 'AB', w, button_h) then
        local index = find_metric_ab(master)
        if index then
            reaper.TrackFX_SetParam(master, index, 0, ab_state == 1 and 0 or 1)
            reaper.SetExtState('MISHA_MONITOR', 'AB', ab_state == 1 and '0' or '1', true)
        end
    end

    ab_hovered = reaper.ImGui_IsItemHovered(ctx)

    if reaper.ImGui_IsMouseClicked(ctx, reaper.ImGui_MouseButton_Right()) and ab_hovered then
        local index = find_metric_ab(master)
        if index then
            reaper.TrackFX_SetOpen(master, index, not reaper.TrackFX_GetOpen(master, index))
        end
    end

    if ab_hovered and ab_state == 1 then
        local wheel = GetScriptMouseWheel()
        if wheel ~= 0 then
            local index = find_metric_ab(master)
            if index then
                local val = reaper.TrackFX_GetParam(master, index, 4)
                local cur = math.floor(val * 15 + 0.5)
                cur = cur + (wheel > 0 and 1 or -1)
                if cur < 0 then cur = 15 end
                if cur > 15 then cur = 0 end
                reaper.TrackFX_SetParam(master, index, 4, cur / 15)
            end
        end
    end

    ImGui.PopStyleColor(ctx, 3)

    if ab_state == 1 and draw_color then
        draw_color(rgba(242, 170, 81, 1), 1)
    end
end

-- Switch to listen band ni (1..#listen_buttons): extstate + filter state +
-- band frequencies. Same actions as clicking the band button.
function switch_listen_band(master, ni)
    local lb = listen_buttons[ni]
    if not lb then return end
    reaper.SetExtState('MISHA_MONITOR', 'LISTEN', ni, true)
    set_listen_state(master, base_slope_ext)
    if lb.str == 'Free' then
        if FREE_MODE_TOP and not FREE_MODE_INLINE then
            local x, y = reaper.ImGui_GetWindowPos(ctx)
            reaper.ImGui_SetWindowPos(ctx, x, y + (free_mode and 26 or -26))
        end
        local lc = slider_range / (2 ^ (base_width_ext / 2))
        local hc = slider_range * (2 ^ (base_width_ext / 2))
        set_param_freq(master, 2, lc)
        set_param_freq(master, 3, hc)
    else
        if free_mode then
            local x, y = reaper.ImGui_GetWindowPos(ctx)
            reaper.ImGui_SetWindowPos(ctx, x, y + (free_mode and 26 or -26))
        end
        set_param_freq(master, 2, lb.l)
        set_param_freq(master, 3, lb.h)
    end
end

function draw_listen_buttons(master, w)
    -- FREE_MODE_INLINE: while free mode is active, the five band buttons are
    -- replaced by the free-mode slider drawn in their place. The slider spans
    -- the exact footprint of those five buttons (5 x w + their 4 x 2px gaps),
    -- so the Free button and the total row width stay exactly where they were.
    local inline = free_mode and FREE_MODE_INLINE

    if inline then
        draw_free_mode_slider(master, w * 5 + 2 * 4)
        reaper.ImGui_SameLine(ctx)
    end

    for i2, lb in ipairs(listen_buttons) do
        if not inline or lb.str == 'Free' then
            ImGui.PushID(ctx, i)
            ImGui.PushFont(ctx, font2, font_size2)

            listen_low, listen_high = get_listen_freq(master)
            listen_state = get_listen_state(master)
            if USE_METRICAB_SWITCH then ab_state = get_ab_state(master) end

            -- Narrow buttons: one-letter label instead of the full name,
            -- hidden entirely below 18px (unique ## ID keeps buttons distinct).
            local lb_label = ((w or 0) < 35 and lb.short) or lb.str
            if (w or 0) < 18 then lb_label = '##lb' .. i2 end

            -- Text in a brightened version of the button's own color.
            local tr = math.min(lb.col[1] + 70, 255)
            local tg = math.min(lb.col[2] + 70, 255)
            local tb = math.min(lb.col[3] + 70, 255)
            ImGui.PushStyleColor(ctx, ImGui.Col_Text(), rgba(tr, tg, tb, 1))

            if ext == i2 then
                ImGui.PushStyleColor(ctx, ImGui.Col_ButtonActive(), rgba(195, 105, 105, 0.9))
                ImGui.PushStyleColor(ctx, ImGui.Col_ButtonHovered(), rgba(205, 105, 105, 0.8))
                ImGui.PushStyleColor(ctx, ImGui.Col_Button(), rgba(195, 105, 105, 0.6))
            else
                ImGui.PushStyleColor(ctx, ImGui.Col_ButtonActive(), rgba(lb.col[1] + 10, lb.col[2] + 10, lb.col[3] + 10,
                    lb.col[4]))
                ImGui.PushStyleColor(ctx, ImGui.Col_ButtonHovered(), rgba(lb.col[1] + 20, lb.col[2] + 20, lb.col[3] + 20, 1))
                ImGui.PushStyleColor(ctx, ImGui.Col_Button(), rgba(lb.col[1], lb.col[2], lb.col[3], lb.col[4]))
            end
            listen_button = ImGui.Button(ctx, lb_label, w, button_h)
            if i2 < #listen_buttons then ImGui.SameLine(ctx) end

            -- Wheel over a band button cycles Sub..High (Free excluded).
            -- Past Sub down / past High up turns listen off (no wrap).
            -- When nothing is active, wheel in either direction enables
            -- the band under the cursor (except Free).
            if reaper.ImGui_IsItemHovered(ctx) then
                local lb_wheel = GetScriptMouseWheel()
                if lb_wheel ~= 0 then
                    local wheel_last = #listen_buttons - 1 -- High; Free can't be entered via wheel
                    local cur = ext or 0
                    if cur == 0 then
                        if i2 <= wheel_last then
                            switch_listen_band(master, i2)
                        end
                    elseif cur == #listen_buttons then
                        -- Free is outside the wheel chain: wheel turns listen off
                        set_listen_state(master, 0)
                        reaper.SetExtState('MISHA_MONITOR', 'LISTEN', '0', true)
                        if free_mode and FREE_MODE_TOP and not FREE_MODE_INLINE then
                            local x, y = reaper.ImGui_GetWindowPos(ctx)
                            reaper.ImGui_SetWindowPos(ctx, x, y + 26)
                        end
                    else
                        local ni = cur + (lb_wheel > 0 and 1 or -1)
                        if ni < 1 or ni > wheel_last then
                            set_listen_state(master, 0)
                            reaper.SetExtState('MISHA_MONITOR', 'LISTEN', '0', true)
                        else
                            switch_listen_band(master, ni)
                        end
                    end
                end
            end

            ImGui.PopID(ctx)
            ImGui.PopFont(ctx)
            ImGui.PopStyleColor(ctx, 4)

            if listen_button then
                if ext == 0 or (ext > 0 and ext ~= i2) then
                    reaper.SetExtState('MISHA_MONITOR', 'LISTEN', i2, true)
                    set_listen_state(master, base_slope_ext)
                elseif ext == i2 then
                    set_listen_state(master, 0)
                    reaper.SetExtState('MISHA_MONITOR', 'LISTEN', '0', true)
                end

                if lb.str == 'Free' then
                    if FREE_MODE_TOP and not FREE_MODE_INLINE then
                        local x, y = reaper.ImGui_GetWindowPos(ctx)
                        reaper.ImGui_SetWindowPos(ctx, x, y + (free_mode and 26 or -26))
                    end

                    lowCut  = slider_range / (2 ^ (base_width_ext / 2))
                    highCut = slider_range * (2 ^ (base_width_ext / 2))
                    set_param_freq(master, 2, lowCut)
                    set_param_freq(master, 3, highCut)
                else
                    if free_mode then
                        local x, y = reaper.ImGui_GetWindowPos(ctx)
                        reaper.ImGui_SetWindowPos(ctx, x, y + (free_mode and 26 or -26))
                    end
                    set_param_freq(master, 2, lb.l)
                    set_param_freq(master, 3, lb.h)
                end
            end
        end
    end

    if reaper.ImGui_IsMouseClicked(ctx, reaper.ImGui_MouseButton_Right()) then
        if ab_hovered then
            local index = find_metric_ab(master)
            if index then
                reaper.TrackFX_SetOpen(master, index, not reaper.TrackFX_GetOpen(master, index))
            end
        end
    end
end

function solo_children(parent, state)
    if parent then
        local parentdepth = reaper.GetTrackDepth(parent)
        local parentnumber = reaper.GetMediaTrackInfo_Value(parent, "IP_TRACKNUMBER")
        local children = {}
        for i = parentnumber, reaper.CountTracks(0) - 1 do
            local track = reaper.GetTrack(0, i)
            local depth = reaper.GetTrackDepth(track)
            local solo = reaper.GetMediaTrackInfo_Value(track, 'I_SOLO') ~= 0

            if depth > parentdepth then
                reaper.SetMediaTrackInfo_Value(track, "I_SOLO", state == true and 2 or 0)
            else
                break
            end
        end
    end
end

function get_children_refs(parent)
    if parent then
        local parentdepth = reaper.GetTrackDepth(parent)
        local parentnumber = reaper.GetMediaTrackInfo_Value(parent, "IP_TRACKNUMBER")
        local children = {}
        for i = parentnumber, reaper.CountTracks(0) - 1 do
            local data = {}
            donotmute = false
            local track = reaper.GetTrack(0, i)
            local depth = reaper.GetTrackDepth(track)
            local color = reaper.GetTrackColor(track)
            local solo = reaper.GetMediaTrackInfo_Value(track, 'I_SOLO') ~= 0
            local mute = reaper.GetMediaTrackInfo_Value(track, 'B_MUTE')
            local _, name = reaper.GetTrackName(track)
            local is_folder = reaper.GetMediaTrackInfo_Value(track, "I_FOLDERDEPTH") == 1
            if is_folder and reaper.CountTrackMediaItems(track) == 0 then
                donotmute = true
                name = name .. ' (folder)'
            end

            data.track = track
            data.color = color
            data.solo = solo
            data.name = name
            data.donotmute = donotmute

            if depth > parentdepth then
                if donotmute then
                    if mute == 1 then reaper.SetMediaTrackInfo_Value(track, 'B_MUTE', 0) end
                else
                    if mute == 0 then reaper.SetMediaTrackInfo_Value(track, 'B_MUTE', 1) end
                end
                table.insert(children, data)
            else
                break
            end
        end
        return children
    end
end

ref_data = {}
solos = {}

function save_solos()
    local count = reaper.CountTracks(0)
    for k, v in ipairs(ref_data) do
        if v.solo then
            is_ref_soloed = true
        end
    end
    if not is_ref_soloed then solos = {} end
    for i = 0, count - 1 do
        local track = reaper.GetTrack(0, i)
        local solo = reaper.GetMediaTrackInfo_Value(track, 'I_SOLO')
        if solo > 0 then
            is_ref = false
            is_ref_soloed = false
            for k, v in ipairs(ref_data) do
                -- if v.solo then
                --   is_ref_soloed = true
                -- end
                if v.track == track then
                    is_ref = true
                end
            end
            if not is_ref then
                local data = {}
                data.solo = solo
                data.track = track
                table.insert(solos, data)
            end
        end
    end
    write_solos_to_ext()
end

function write_solos_to_ext()
    local parts = {}
    for i, v in ipairs(solos) do
        local guid = reaper.GetTrackGUID(v.track)
        parts[#parts + 1] = string.format("%d:%s:%.1f", i, guid, v.solo)
    end
    local str = table.concat(parts, "|")
    reaper.SetProjExtState(0, "MISHA_MONITOR", "SOLOS", str)
end

function unsolo_all_tracks()
    local count = reaper.CountTracks(0)
    for i = 0, count - 1 do
        local track = reaper.GetTrack(0, i)
        local solo = reaper.GetMediaTrackInfo_Value(track, 'I_SOLO')
        if solo > 0 then
            reaper.SetMediaTrackInfo_Value(track, 'I_SOLO', 0)
        end
    end
end

function restore_solos()
    unsolo_all_tracks()
    if #solos < 0 then return end
    for k, v in ipairs(solos) do
        reaper.SetMediaTrackInfo_Value(v.track, 'I_SOLO', v.solo)
    end
    reaper.SetProjExtState(0, "MISHA_MONITOR", "SOLOS", "")
end

function save_last_ref_solo(value)
    reaper.SetProjExtState(0, 'MISHA_MONITOR', 'LAST_SOLO', value)
end

local function get_reference_tracks()
    local refs = {}
    local count = reaper.CountTracks(0)
    for i = 0, count - 1 do
        local folder = reaper.GetTrack(0, i)
        local _, name = reaper.GetTrackName(folder)
        if name == REF_FOLDER_NAME then
            refs = get_children_refs(folder) or {}
            break
        end
    end
    return refs
end

local function is_any_ref_soloed()
    local refs = get_reference_tracks()
    for _, r in ipairs(refs) do
        if r.solo then return true end
    end
    return false
end

local function toggle_solo_last_reference()
    local refs = get_reference_tracks()
    if #refs == 0 then return end

    -- If any ref is currently soloed, restore the previous project solo state.
    if is_any_ref_soloed() then
        for _, ref in ipairs(refs) do
            if ref.solo then
                reaper.SetMediaTrackInfo_Value(ref.track, 'I_SOLO', 0)
            end
        end
        restore_solos()
        return
    end

    -- Find the last-used reference and solo it.
    local _, guid = reaper.GetProjExtState(0, 'MISHA_MONITOR', 'LAST_SOLO')
    for i, ref in ipairs(refs) do
        if guid ~= '' and reaper.GetTrackGUID(ref.track) == guid then
            save_solos()
            unsolo_all_tracks()
            reaper.SetMediaTrackInfo_Value(ref.track, 'I_SOLO', 2)
            save_last_ref_solo(reaper.GetTrackGUID(ref.track))
            return
        end
    end

    -- Fallback: solo the last ref in the folder.
    save_solos()
    unsolo_all_tracks()
    reaper.SetMediaTrackInfo_Value(refs[#refs].track, 'I_SOLO', 2)
    save_last_ref_solo(reaper.GetTrackGUID(refs[#refs].track))
end

local function solo_reference_at(index)
    local refs = get_reference_tracks()
    if #refs == 0 then return end
    index = ((index - 1) % #refs) + 1
    save_solos()
    unsolo_all_tracks()
    reaper.SetMediaTrackInfo_Value(refs[index].track, 'I_SOLO', 2)
    save_last_ref_solo(reaper.GetTrackGUID(refs[index].track))
end

local function solo_adjacent_reference(direction)
    local refs = get_reference_tracks()
    if #refs == 0 then return end
    local _, guid = reaper.GetProjExtState(0, 'MISHA_MONITOR', 'LAST_SOLO')
    local current = 0
    for i, ref in ipairs(refs) do
        if guid ~= '' and reaper.GetTrackGUID(ref.track) == guid then
            current = i; break
        end
    end
    if current == 0 then current = direction > 0 and #refs or 1 end
    solo_reference_at(current + direction)
end

function draw_refs_button(w)
    if not USE_REFS_SWITCH then return end

    -- Use live track state, not the potentially stale global ref_data.
    local any_solo = is_any_ref_soloed()

    -- Custom REF color, same approach as Monitoring FX buttons (mon_fx_presets):
    -- base U32 -> rgb + per-state alpha. Solo = brighter (0.6), idle = 0.25.
    local _, rr, rg, rb = reaper.ImGui_ColorConvertU32ToDouble4(REF_BUTTON_COLOR_U32 or 0x70E596FF)
    reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_Text(),
        reaper.ImGui_ColorConvertDouble4ToU32(rr, rg, rb, 1))
    reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_Button(),
        reaper.ImGui_ColorConvertDouble4ToU32(rr, rg, rb, any_solo and 0.6 or 0.25))
    reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_ButtonHovered(),
        reaper.ImGui_ColorConvertDouble4ToU32(rr, rg, rb, any_solo and 0.8 or 0.4))
    reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_ButtonActive(),
        reaper.ImGui_ColorConvertDouble4ToU32(rr, rg, rb, any_solo and 0.9 or 0.6))

    if reaper.ImGui_Button(ctx, ref_button_name, w, button_h) then
        toggle_solo_last_reference()
    end


    local hovered = reaper.ImGui_IsItemHovered(ctx)
    if hovered and reaper.ImGui_IsMouseClicked(ctx, reaper.ImGui_MouseButton_Right()) then
        ImGui.OpenPopup(ctx, 'ref_list_popup')
    end
    ref_data = get_reference_tracks()
    -- Calculate popup width from the longest ref name.
    local popup_w = 150
    if ref_data then
        for _, ref in ipairs(ref_data) do
            local tw, _ = reaper.ImGui_CalcTextSize(ctx, ref.name)
            if tw + 40 > popup_w then popup_w = tw + 40 end
        end
    end
    reaper.ImGui_SetNextWindowSize(ctx, popup_w, 0, reaper.ImGui_Cond_Always())
    if ImGui.BeginPopup(ctx, 'ref_list_popup') then
        if ref_data and #ref_data > 0 then
            for k, ref in ipairs(ref_data) do
                ImGui.PushID(ctx, k)
                ImGui.PushStyleColor(ctx, ImGui.Col_Button(), col(ref.color, 0.3))
                ImGui.PushStyleColor(ctx, ImGui.Col_ButtonHovered(), col(ref.color, 0.5))
                ImGui.PushStyleColor(ctx, ImGui.Col_ButtonActive(), col(ref.color, 0.6))
                if ImGui.Button(ctx, ref.name .. "##btn", popup_w - 10, 26) then
                    if ref.solo then
                        for _, r in ipairs(ref_data) do
                            if r.solo then reaper.SetMediaTrackInfo_Value(r.track, 'I_SOLO', 0) end
                        end
                        restore_solos()
                    else
                        save_last_ref_solo(reaper.GetTrackGUID(ref.track))
                        save_solos()
                        unsolo_all_tracks()
                        reaper.SetMediaTrackInfo_Value(ref.track, 'I_SOLO', 2)
                    end
                end
                if ref.solo then
                    local min_x, min_y = ImGui.GetItemRectMin(ctx)
                    local dl = ImGui.GetWindowDrawList(ctx)
                    ImGui.DrawList_AddCircleFilled(dl, min_x + 10, min_y + 13, 3, rgba(229, 201, 112, 1))
                end
                ImGui.PopStyleColor(ctx, 3)
                ImGui.PopID(ctx)
            end
        else
            ImGui.Text(ctx, "Ref folder not found or empty")
        end
        ImGui.EndPopup(ctx)
    end
    if hovered then
        local wheel = GetScriptMouseWheel()
        if wheel > 0 then
            solo_adjacent_reference(1)
        elseif wheel < 0 then
            solo_adjacent_reference(-1)
        end
    end

    reaper.ImGui_PopStyleColor(ctx, 4)
end

function disable_corrections()
    local fx_container = reaper.TrackFX_AddByName(master, CORRECTION_CONTAINER_NAME, true, 0)
    if fx_container ~= -1 then
        local _, count = reaper.TrackFX_GetNamedConfigParm(master, fx_container + (0x1000000), "container_count")
        for i = 0, tonumber(count or 0) - 1 do
            local _, item = reaper.TrackFX_GetNamedConfigParm(master, fx_container + (0x1000000), "container_item." .. i)
            reaper.TrackFX_SetEnabled(master, item, false)
        end
    end
end

function get_active_correction_name()
    local fx = reaper.TrackFX_AddByName(master, CORRECTION_CONTAINER_NAME, true, 0)
    if fx == -1 then return "OFF" end

    local _, container_count = reaper.TrackFX_GetNamedConfigParm(master, fx + (0x1000000), "container_count")
    container_count = tonumber(container_count) or 0

    for i = 0, container_count - 1 do
        local _, item = reaper.TrackFX_GetNamedConfigParm(master, fx + (0x1000000), "container_item." .. i)
        if reaper.TrackFX_GetEnabled(master, item) then
            local _, fxname = reaper.TrackFX_GetFXName(master, item)
            return fxname:gsub("^%w+:%s*", "")
        end
    end

    return "OFF"
end

function get_correction_button_width()
    if not SHOW_CORRECTION_BTN then return 0 end
    local name = get_active_correction_name()
    local text_w, _ = reaper.ImGui_CalcTextSize(ctx, name)
    return text_w + 10
end

------------------------------------------------------------------------------------
-- Channel Listen module: drives the Channel Solo slider (slider9) of
-- Monitor Controller Trim.jsfx. JSFX params are positional among the defined
-- sliders (1,2,4,5,8,9 -> 0..5), so slider9 is param 5.

local CH_LISTEN_MODES = { 'Stereo', 'Mid', 'Side', 'L', 'R', 'Swap' }
local CH_LISTEN_COLORS = {
    { 130, 160, 160 }, -- Stereo: steel
    { 211, 161, 85 },  -- Mid: amber
    { 70, 150, 150 },  -- Side: teal
    { 106, 174, 235 }, -- L: blue
    { 205, 110, 110 }, -- R: red
    { 170, 130, 200 }, -- Swap: purple
}
local CH_SOLO_PARAM = 5
-- Mode that was active when the mouse button went down on the slider. While the
-- button is still held, the slider keeps reporting this mode from the grab
-- position; those reports are ignored so they can't undo the Stereo reset.
local ch_press_mode = nil

function get_channel_mode(master)
    local index = reaper.TrackFX_AddByName(master, controller_fx, true, 0)
    local retval = reaper.TrackFX_GetParam(master, index + (0x1000000), CH_SOLO_PARAM)
    local mode = math.floor((tonumber(retval) or 0) + 0.5)
    if mode < 0 then mode = 0 end
    if mode > #CH_LISTEN_MODES - 1 then mode = #CH_LISTEN_MODES - 1 end
    return mode
end

function set_channel_mode(master, mode)
    local index = reaper.TrackFX_AddByName(master, controller_fx, true, 0)
    reaper.TrackFX_SetParam(master, index + (0x1000000), CH_SOLO_PARAM, mode)
end

local ch_listen_w_cache = nil
function get_channel_listen_width()
    -- Measured once and reused: row_layout (pre-Begin font) and Main
    -- (pushed font) must use the identical value, otherwise the window
    -- is undercounted and trailing modules get clipped.
    if ch_listen_w_cache then return ch_listen_w_cache end
    local maxw = 0
    for _, s in ipairs(CH_LISTEN_MODES) do
        local tw, _ = reaper.ImGui_CalcTextSize(ctx, s)
        if tw and tw > maxw then maxw = tw end
    end
    ch_listen_w_cache = maxw + 38
    return ch_listen_w_cache
end

function draw_channel_listen(master)
    -- reaper.ImGui_PushStyleVar( ctx, reaper.ImGui_StyleVar_FramePadding(), 0, 0 )
    local mode = get_channel_mode(master)
    local mode_col = CH_LISTEN_COLORS[mode + 1] or CH_LISTEN_COLORS[1]
    -- Transparent slider frame and grab: only the mode strip below is visible.
    ImGui.PushStyleColor(ctx, ImGui.Col_FrameBg(), rgba(0, 0, 0, 0))
    ImGui.PushStyleColor(ctx, ImGui.Col_FrameBgHovered(), rgba(0, 0, 0, 0))
    ImGui.PushStyleColor(ctx, ImGui.Col_FrameBgActive(), rgba(0, 0, 0, 0))
    ImGui.PushStyleColor(ctx, ImGui.Col_SliderGrab(), rgba(0, 0, 0, 0))
    ImGui.PushStyleColor(ctx, ImGui.Col_SliderGrabActive(), rgba(0, 0, 0, 0))
    reaper.ImGui_PushItemWidth(ctx, get_channel_listen_width())
    -- Empty format: value text is hidden, the mode name is drawn via draw list below.
    local changed, new_mode = reaper.ImGui_SliderInt(ctx, '##ch_listen', mode, 0, #CH_LISTEN_MODES - 1, '')
    reaper.ImGui_PopItemWidth(ctx)
    ImGui.PopStyleColor(ctx, 5)

    -- Clicking the already active mode a second time resets Channel Listen to
    -- Stereo. This is evaluated on mouse-down, so the switch happens on the same
    -- frame as the click instead of waiting for the mouse release: if the click
    -- did not change the mode, it landed on the active segment.
    local ch_clicked = reaper.ImGui_IsItemClicked(ctx, reaper.ImGui_MouseButton_Left())
    if ch_clicked then ch_press_mode = mode end

    if ch_clicked and new_mode == mode and mode ~= 0 then
        set_channel_mode(master, 0)
        mode = 0                      -- draw the strip as Stereo this same frame
        mode_col = CH_LISTEN_COLORS[1]
    elseif changed then
        -- While the mouse is still held down, the slider keeps re-reporting the
        -- mode it was pressed on (the grab follows the cursor), which would
        -- immediately undo the reset above. Ignore exactly that value; as soon
        -- as the cursor moves to another segment the new mode is applied and
        -- normal dragging resumes.
        if ch_press_mode == nil or new_mode ~= ch_press_mode then
            set_channel_mode(master, new_mode)
            if ch_press_mode ~= nil then ch_press_mode = nil end
        end
    end
    if not reaper.ImGui_IsItemActive(ctx) then ch_press_mode = nil end

    -- Mode strip: 7 colored segments over the slider width, active one brighter.
    -- Inset by 2px on each side so the outer segments align with the slider grab area.
    local min_x, min_y = reaper.ImGui_GetItemRectMin(ctx)
    local max_x, max_y = reaper.ImGui_GetItemRectMax(ctx)
    local draw_list = reaper.ImGui_GetWindowDrawList(ctx)
    local ix0 = min_x + 2
    local ix1 = max_x - 2
    local total_w = ix1 - ix0
    local seg_w = total_w / #CH_LISTEN_MODES
    local cy = (min_y + max_y) / 2
    local radius = seg_w / 2
    for i, col in ipairs(CH_LISTEN_COLORS) do
        local cx_seg = ix0 + (i - 0.5) * seg_w
        local active = (i - 1) == mode
        reaper.ImGui_DrawList_AddCircleFilled(draw_list, cx_seg, cy, radius,
            rgba(col[1], col[2], col[3], active and 0.55 or 0.38), 0)
        reaper.ImGui_DrawList_AddCircle(draw_list, cx_seg, cy, radius, rgba(0, 0, 0, 0.35), 0, 1)
        if active then
            reaper.ImGui_DrawList_AddCircle(draw_list, cx_seg, cy, radius, rgba(240, 240, 240, 0), 0, 1)
        end
    end

    -- Custom grab in the active mode color, centered on the active segment.
    local grab_r = 5
    local cx = ix0 + (mode + 0.5) * seg_w
    reaper.ImGui_DrawList_AddCircleFilled(draw_list, cx, cy, grab_r,
        rgba(mode_col[1], mode_col[2], mode_col[3], 0.4), 0)
    reaper.ImGui_DrawList_AddCircle(draw_list, cx, cy, grab_r,
        -- rgba(240, 240, 240, 0.4), 0, 1)
         rgba(mode_col[1], mode_col[2], mode_col[3], 1), 0)

    -- Active mode name centered over the strip.
    local label = CH_LISTEN_MODES[mode + 1] or '?'
    local ltw, lth = reaper.ImGui_CalcTextSize(ctx, label)
    if reaper.ImGui_IsItemHovered(ctx) then
        local wheel = GetScriptMouseWheel()
        local mode_count = #CH_LISTEN_MODES
        -- Wrap around in both directions: last -> first and first -> last.
        if wheel > 0 then
            set_channel_mode(master, (mode + 1) % mode_count)
        elseif wheel < 0 then
            set_channel_mode(master, (mode - 1) % mode_count)
        end
        ImGui.PushFont(ctx, font2, font_size2)
        reaper.ImGui_DrawList_AddText(draw_list, ix0 + (total_w - ltw) / 2,
            min_y + ((max_y - min_y) - lth) / 2, rgba(240, 240, 240, 0.95), label)
        ImGui.PopFont(ctx)
    end
    -- reaper.ImGui_PopStyleVar( ctx )
end

function check_or_create_correction_container()
    local fx_index = reaper.TrackFX_AddByName(master, "Corrections", true, 0)
    local _, fx_name = reaper.TrackFX_GetFXName(master, fx_index + mon)

    if not fx_name:find("Corrections") then
        local new_fx = reaper.TrackFX_AddByName(master, "Container", true, 1000)
        reaper.TrackFX_SetNamedConfigParm(master, new_fx + mon, "renamed_name", "Corrections")
        return new_fx
    end
    return fx_index
end

function DrawSettingsWindow()
    reaper.ImGui_SetNextWindowSize(ctx, 400, 400, reaper.ImGui_Cond_FirstUseEver())

    local visible, open = reaper.ImGui_Begin(ctx, 'Monitor Settings', true, reaper.ImGui_WindowFlags_None())
    if visible then
        if reaper.ImGui_BeginTable(ctx, "LayersTable", 3, reaper.ImGui_TableFlags_BordersInnerV()) then
            -- for i = 1, MAX_LAYERS do
            --     reaper.ImGui_TableSetupColumn(ctx, "Layer " .. i)
            -- end

            -- local row_keys = {"vol", "lis", "corr", "ref", "ab"}
            -- local row_names = {"Volume", "Listen", "Corr", "Ref", "MetricAB"}

            -- for r = 1, #row_keys do
            --   reaper.ImGui_TableNextRow(ctx)
            --   for i = 1, MAX_LAYERS do
            --       reaper.ImGui_TableSetColumnIndex(ctx, i-1)

            --       -- Подсветка активной колонки
            --       if current_layer == i then
            --           local c = layer_colors[i]
            --           if i == current_layer then a = 0.4 else a = 0.2 end
            --           reaper.ImGui_TableSetBgColor(ctx, reaper.ImGui_TableBgTarget_CellBg(), rgba(c.r,c.g,c.b,a))
            --       end

            --       local l = layers[i]
            --       if reaper.ImGui_Checkbox(ctx, row_names[r].."##"..i, l[row_keys[r]]) then
            --           l[row_keys[r]] = not l[row_keys[r]]
            --           should_resize = true
            --           SaveSettings()
            --       end
            --   end
            -- end
            -- reaper.ImGui_TableSetupColumn(ctx, "Blocks")

            reaper.ImGui_TableSetupColumn(ctx, "Layer 1" .. (current_layer == 1 and " [Active]" or ""))
            reaper.ImGui_TableSetupColumn(ctx,
                "Layer 2" .. (current_layer == 2 and " [Active]" or "") .. (MAX_LAYERS == 1 and " [OFF]" or ""))
            reaper.ImGui_TableSetupColumn(ctx,
                "Layer 3" .. (current_layer == 3 and " [Active]" or "") .. (MAX_LAYERS <= 2 and " [OFF]" or ""))
            reaper.ImGui_TableHeadersRow(ctx)
            -- 1-я строка: Volume
            reaper.ImGui_TableNextRow(ctx)
            for i = 1, #layers do
                reaper.ImGui_TableSetColumnIndex(ctx, i - 1)
                local c = layer_colors[i]
                local l = layers[i]
                if i == current_layer then a = 0.4 else a = 0.2 end
                reaper.ImGui_TableSetBgColor(ctx, reaper.ImGui_TableBgTarget_CellBg(), rgba(c.r, c.g, c.b, a))
                if reaper.ImGui_Checkbox(ctx, "Volume##" .. i, l.vol) then
                    l.vol = not l.vol; should_resize = true; SaveSettings()
                end
            end

            -- 2-я строка: Listen
            reaper.ImGui_TableNextRow(ctx)

            for i = 1, #layers do
                reaper.ImGui_TableSetColumnIndex(ctx, i - 1)
                local c = layer_colors[i]
                local l = layers[i]
                if i == current_layer then a = 0.4 else a = 0.2 end
                reaper.ImGui_TableSetBgColor(ctx, reaper.ImGui_TableBgTarget_CellBg(), rgba(c.r, c.g, c.b, a))
                if reaper.ImGui_Checkbox(ctx, "Listen Bands##" .. i, l.lis) then
                    l.lis = not l.lis; should_resize = true; SaveSettings()
                end
            end

            -- Строка: Channel Listen
            reaper.ImGui_TableNextRow(ctx)

            for i = 1, #layers do
                reaper.ImGui_TableSetColumnIndex(ctx, i - 1)
                local c = layer_colors[i]
                local l = layers[i]
                if i == current_layer then a = 0.4 else a = 0.2 end
                reaper.ImGui_TableSetBgColor(ctx, reaper.ImGui_TableBgTarget_CellBg(), rgba(c.r, c.g, c.b, a))
                if reaper.ImGui_Checkbox(ctx, "Channel Listen##" .. i, l.chl) then
                    l.chl = not l.chl; should_resize = true; SaveSettings()
                end
            end

            -- 3-я строка: Correction
            reaper.ImGui_TableNextRow(ctx)
            for i = 1, #layers do
                reaper.ImGui_TableSetColumnIndex(ctx, i - 1)
                local c = layer_colors[i]
                local l = layers[i]
                if i == current_layer then a = 0.4 else a = 0.2 end
                reaper.ImGui_TableSetBgColor(ctx, reaper.ImGui_TableBgTarget_CellBg(), rgba(c.r, c.g, c.b, a))
                if reaper.ImGui_Checkbox(ctx, "Corrections##" .. i, l.corr) then
                    l.corr = not l.corr; should_resize = true; SaveSettings()
                end
            end

            -- 4-я строка: Reference
            reaper.ImGui_TableNextRow(ctx)
            for i = 1, #layers do
                reaper.ImGui_TableSetColumnIndex(ctx, i - 1)
                local c = layer_colors[i]
                local l = layers[i]
                if i == current_layer then a = 0.4 else a = 0.2 end
                reaper.ImGui_TableSetBgColor(ctx, reaper.ImGui_TableBgTarget_CellBg(), rgba(c.r, c.g, c.b, a))
                if reaper.ImGui_Checkbox(ctx, "Refs##" .. i, l.ref) then
                    l.ref = not l.ref; should_resize = true; SaveSettings()
                end
            end

            -- 5-я строка: Metric AB
            reaper.ImGui_TableNextRow(ctx)
            for i = 1, #layers do
                reaper.ImGui_TableSetColumnIndex(ctx, i - 1)
                local c = layer_colors[i]
                local l = layers[i]
                if i == current_layer then a = 0.4 else a = 0.2 end
                reaper.ImGui_TableSetBgColor(ctx, reaper.ImGui_TableBgTarget_CellBg(), rgba(c.r, c.g, c.b, a))
                if reaper.ImGui_Checkbox(ctx, "AB from Metric##" .. i, l.ab) then
                    l.ab = not l.ab; should_resize = true; SaveSettings()
                end
            end

            reaper.ImGui_TableNextRow(ctx)
            for i = 1, #layers do
                reaper.ImGui_TableSetColumnIndex(ctx, i - 1)
                local c = layer_colors[i]
                local l = layers[i]
                if i == current_layer then a = 0.4 else a = 0.2 end
                reaper.ImGui_TableSetBgColor(ctx, reaper.ImGui_TableBgTarget_CellBg(), rgba(c.r, c.g, c.b, a))
                if reaper.ImGui_Checkbox(ctx, "Item Count##" .. i, l.item_count) then
                    l.item_count = not l.item_count; should_resize = true; SaveSettings()
                end
            end

            reaper.ImGui_TableNextRow(ctx)
            for i = 1, #layers do
                reaper.ImGui_TableSetColumnIndex(ctx, i - 1)
                local c = layer_colors[i]
                local l = layers[i]
                if i == current_layer then a = 0.4 else a = 0.2 end
                reaper.ImGui_TableSetBgColor(ctx, reaper.ImGui_TableBgTarget_CellBg(), rgba(c.r, c.g, c.b, a))
                if reaper.ImGui_Checkbox(ctx, "Grid Box##" .. i, l.grid) then
                    l.grid = not l.grid; should_resize = true; SaveSettings()
                end
            end

            reaper.ImGui_TableNextRow(ctx)
            for i = 1, #layers do
                reaper.ImGui_TableSetColumnIndex(ctx, i - 1)
                local c = layer_colors[i]
                local l = layers[i]
                if i == current_layer then a = 0.4 else a = 0.2 end
                reaper.ImGui_TableSetBgColor(ctx, reaper.ImGui_TableBgTarget_CellBg(), rgba(c.r, c.g, c.b, a))
                if reaper.ImGui_Checkbox(ctx, "Meter##" .. i, l.mtr) then
                    l.mtr = not l.mtr; should_resize = true; SaveSettings()
                end
            end

            reaper.ImGui_TableNextRow(ctx)
            for i = 1, #layers do
                reaper.ImGui_TableSetColumnIndex(ctx, i - 1)
                local c = layer_colors[i]
                local l = layers[i]
                if i == current_layer then a = 0.4 else a = 0.2 end
                reaper.ImGui_TableSetBgColor(ctx, reaper.ImGui_TableBgTarget_CellBg(), rgba(c.r, c.g, c.b, a))
                if reaper.ImGui_Checkbox(ctx, "Monitoring FX##" .. i, l.monfx) then
                    l.monfx = not l.monfx; should_resize = true; SaveSettings()
                end
            end

            reaper.ImGui_EndTable(ctx)
        end

        reaper.ImGui_Separator(ctx)

        -- local function Toggle(label, var_name)
        --     local current_val = _G[var_name]
        --     local changed, new_val = reaper.ImGui_Checkbox(ctx, label, current_val)
        --     if changed then
        --         _G[var_name] = new_val
        --         should_resize = true
        --         SaveSettings()
        --     end
        -- end

        -- Toggle("Volume Buttons", "USE_VOLUME_BUTTONS")
        -- Toggle("Listen Bands",   "USE_LISTEN_BANDS")
        -- Toggle("Corrections", "SHOW_CORRECTION_BTN")
        -- Toggle("Metric AB",      "USE_METRICAB_SWITCH")
        -- Toggle("References",   "USE_REFS_SWITCH")

        reaper.ImGui_Separator(ctx)
        if reaper.ImGui_TreeNode(ctx, "Advanced Settings") then
            reaper.ImGui_Spacing(ctx)

            local rv_ml, new_ml = reaper.ImGui_SliderInt(ctx, "Active Layers", MAX_LAYERS, 1, 3)
            if rv_ml then
                MAX_LAYERS = new_ml
                if current_layer > MAX_LAYERS then current_layer = 1 end
                should_resize = false
                SaveSettings()
            end

            local changed_useab, new_useab = reaper.ImGui_Checkbox(ctx, "Use Metric AB instead of JS", USE_METRICAB)
            if changed_useab then
                USE_METRICAB = new_useab
                SaveSettings()
            end

            local changed_custom_ab, new_custom_ab = reaper.ImGui_Checkbox(ctx,
                "Use custom name for MetricAB", USE_CUSTOM_METRIC_AB)
            if changed_custom_ab then
                USE_CUSTOM_METRIC_AB = new_custom_ab
                SaveSettings()
            end

            -- Custom MetricAB plugin name. The script looks for it on the master
            -- track first and falls back to Monitoring FX automatically.
            reaper.ImGui_PushItemWidth(ctx, 140)
            if USE_CUSTOM_METRIC_AB then
                local changed_ab_name, new_ab_name = reaper.ImGui_InputText(ctx, "MetricAB plugin name", METRIC_AB)
                if changed_ab_name then
                    METRIC_AB = new_ab_name
                    SaveSettings()
                end
            else
                reaper.ImGui_Text(ctx, "MetricAB plugin name: " .. METRIC_AB_DEFAULT)
            end
            reaper.ImGui_PopItemWidth(ctx)

            local changed, new_text = reaper.ImGui_InputText(ctx, "Volume Buttons", buttons_text)
            if changed then buttons_text = new_text end

            reaper.ImGui_Dummy(ctx, 20, 20)
            reaper.ImGui_Separator(ctx)
            reaper.ImGui_Text(ctx, "Monitoring FX buttons")
            if reaper.ImGui_BeginTable(ctx, "MonFxPresets", 5, reaper.ImGui_TableFlags_BordersInnerV() + reaper.ImGui_TableFlags_RowBg()) then
                reaper.ImGui_TableSetupColumn(ctx, "Plugin name", reaper.ImGui_TableColumnFlags_WidthStretch(), 1)
                reaper.ImGui_TableSetupColumn(ctx, "Button",reaper.ImGui_TableColumnFlags_WidthStretch(), 0.2)
                reaper.ImGui_TableSetupColumn(ctx, "Width", reaper.ImGui_TableColumnFlags_WidthFixed(), 100)
                reaper.ImGui_TableSetupColumn(ctx, "Color", reaper.ImGui_TableColumnFlags_WidthFixed(), 36)
                reaper.ImGui_TableSetupColumn(ctx, "", reaper.ImGui_TableColumnFlags_WidthFixed(), 26)
                reaper.ImGui_TableHeadersRow(ctx)

                for i, p in ipairs(mon_fx_presets) do
                    reaper.ImGui_TableNextRow(ctx)
                    reaper.ImGui_PushID(ctx, "mfx" .. i)
                    reaper.ImGui_SetNextItemWidth(ctx, -1)

                    reaper.ImGui_TableSetColumnIndex(ctx, 0)
                    local ch_fx, v_fx = reaper.ImGui_InputText(ctx, "##mfx_fx", p.fx)
                    p.fx = ch_fx and v_fx or p.fx

                    reaper.ImGui_TableSetColumnIndex(ctx, 1)
                    reaper.ImGui_SetNextItemWidth(ctx, -1)
                    local ch_nm, v_nm = reaper.ImGui_InputText(ctx, "##mfx_name", p.name)
                    p.name = ch_nm and v_nm or p.name

                    reaper.ImGui_TableSetColumnIndex(ctx, 2)
                    reaper.ImGui_SetNextItemWidth(ctx, 100)

                    local ch_w, v_w = reaper.ImGui_InputInt(ctx, "##mfx_w", tonumber(p.w) or 24)
                    p.w = ch_w and v_w or p.w

                    reaper.ImGui_TableSetColumnIndex(ctx, 3)
                    local ch_c, new_col = reaper.ImGui_ColorEdit4(ctx, '##mfx_col',
                        p.col_u32 or 0x6CAEEBFF,
                        reaper.ImGui_ColorEditFlags_NoInputs() + reaper.ImGui_ColorEditFlags_NoAlpha())
                    if ch_c then p.col_u32 = new_col end

                    reaper.ImGui_TableSetColumnIndex(ctx, 4)
                    if reaper.ImGui_Button(ctx, "-", -1, 0) then
                        table.remove(mon_fx_presets, i)
                        SaveSettings()
                    end

                    reaper.ImGui_PopID(ctx)
                end
                reaper.ImGui_EndTable(ctx)
            end
            if reaper.ImGui_Button(ctx, "+ Add") then
                mon_fx_presets[#mon_fx_presets + 1] = { fx = '', name = '', w = 20, col_u32 = 0xB37474FF }
                SaveSettings()
            end
            reaper.ImGui_Dummy(ctx, 20, 20)


            reaper.ImGui_PushItemWidth(ctx, 120)
            local slopes_txt = { "12dB", "24dB", "36dB", "48dB", "60dB", "72dB" }
            local rv_sl, new_sl = reaper.ImGui_SliderInt(ctx, "Listen Filter Slope", SLOPE, 1, 6, slopes_txt[SLOPE])
            if rv_sl then
                SLOPE = new_sl
                base_slope_ext = SLOPE
                reaper.SetExtState('MISHA_MONITOR', 'BASE_SLOPE', tostring(SLOPE), true)
                SaveSettings()
            end

            local rv_sc, new_sc = reaper.ImGui_SliderDouble(ctx, "Scroll Speed in free mode", scroll_accuracy, 0.1, 5.0,
                "%.1f")
            if rv_sc then
                scroll_accuracy = new_sc; SaveSettings()
            end

            local rv_ref, new_ref = reaper.ImGui_InputText(ctx, "Refs Folder Name", REF_FOLDER_NAME)
            if rv_ref then
                REF_FOLDER_NAME = new_ref; SaveSettings()
            end

            local ch_refc, new_refc = reaper.ImGui_ColorEdit4(ctx, 'Ref button color',
                REF_BUTTON_COLOR_U32 or 0x70E596FF,
                reaper.ImGui_ColorEditFlags_NoInputs() + reaper.ImGui_ColorEditFlags_NoAlpha())
            if ch_refc then REF_BUTTON_COLOR_U32 = new_refc; SaveSettings() end

            local rv_bh, new_bh = reaper.ImGui_SliderInt(ctx, "Global Button Height", button_h, 16, 50)
            if rv_bh then
                button_h = new_bh; should_resize = false; SaveSettings()
            end

            local rv_gw, new_gw = reaper.ImGui_SliderInt(ctx, "Grid Button Width", grid_width, 20, 150)
            if rv_gw then
                grid_width = new_gw; should_resize = false; SaveSettings()
            end

            local rv_mw, new_mw = reaper.ImGui_SliderInt(ctx, "Meter Width", meter_width, 20, 250)
            if rv_mw then
                meter_width = new_mw; should_resize = false; SaveSettings()
            end

            local changed_slw, slw = reaper.ImGui_Checkbox(ctx, "Static listen buttons width", STATIC_LISTEN_W)
            if changed_slw then
                STATIC_LISTEN_W = slw; should_resize = false; SaveSettings()
            end

            if STATIC_LISTEN_W then
                local rv_lbw, new_lbw = reaper.ImGui_SliderInt(ctx, "Listen Button Width", listen_btn_w or 68, 18,
                    150)
                if rv_lbw then
                    listen_btn_w = new_lbw; should_resize = false; SaveSettings()
                end
            end

            local changed_dco, dco = reaper.ImGui_Checkbox(ctx, "Disable corrections on start", DISABLE_CORR_ON_START)
            if changed_dco then
                DISABLE_CORR_ON_START = dco; SaveSettings()
            end

            local changed_rw, rw = reaper.ImGui_Checkbox(ctx, "Reverse mousewheel", REVERSE_MOUSEWHEEL)
            if changed_rw then
                REVERSE_MOUSEWHEEL = rw; SaveSettings()
            end

            local free_mode_pos_txt = { [0] = 'Top', [1] = 'Bottom', [2] = 'In line' }
            local changed_fmp, fmp = reaper.ImGui_SliderInt(ctx, "Free mode slider position", FREE_MODE_POS, 0, 2,
                free_mode_pos_txt[FREE_MODE_POS] or '?')
            if changed_fmp then
                FREE_MODE_POS = fmp
                apply_free_mode_pos()
                should_resize = false; SaveSettings()
            end

            -- local rv_tg, new_tg = reaper.ImGui_SliderInt(ctx, "End Gap", ROW_TAIL_GAP, 0, 30)
            -- if rv_tg then ROW_TAIL_GAP = new_tg; should_resize = false; SaveSettings() end

            reaper.ImGui_Separator(ctx)

            reaper.ImGui_PopItemWidth(ctx)

            local reset_btn_w = 50

            if reaper.ImGui_Button(ctx, "Save", -reset_btn_w - 4) then
                buttons = StringToButtons(buttons_text)
                should_resize = true
            end

            reaper.ImGui_SameLine(ctx)
            reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_Button(), rgba(150, 50, 50, 0.6))
            if reaper.ImGui_Button(ctx, "RESET", reset_btn_w) then
                USE_VOLUME_BUTTONS = true
                USE_LISTEN_BANDS = false
                USE_REFS_SWITCH = false
                USE_METRICAB_SWITCH = false
                SHOW_CORRECTION_BTN = false
                REF_FOLDER_NAME = 'Refs'
                REF_BUTTON_COLOR_U32 = 0x70E596FF
                SLOPE = 2
                scroll_accuracy = 1.2
                button_h = 24
                grid_width = 60
                ROW_TAIL_GAP = 1
                meter_width = 70
                STATIC_LISTEN_W = false
                listen_btn_w = 68
                DISABLE_CORR_ON_START = false
                FREE_MODE_POS = 1
                apply_free_mode_pos()
                buttons = { -32, -24, -14, -8, -4, 0, 4, 12, 18 }
                buttons_text = ButtonsToString(buttons)
                USE_METRICAB = false
                USE_CUSTOM_METRIC_AB = false
                REVERSE_MOUSEWHEEL = false
                METRIC_AB = METRIC_AB_DEFAULT
                USE_GRID_BOX = true
                pw = 600
                unit_w = 45
                ui_unit = 45
                should_resize = true
                SaveSettings()
            end
            reaper.ImGui_PopStyleColor(ctx)
            reaper.ImGui_TreePop(ctx)
        end

        reaper.ImGui_End(ctx)
    end
    if not open then show_settings_window = false end
end

function draw_settings_button(settings_w)
    if reaper.ImGui_Button(ctx, "?", settings_w, button_h) then
        show_settings_window = not show_settings_window
    end

    -- Wheel over the "?" button steps through the active layers, wrapping
    -- inside 1..MAX_LAYERS ("Active Layers" in Settings -> Advanced), so the
    -- wheel can never land on a layer that is switched off. Direction follows
    -- "Reverse mousewheel" via GetScriptMouseWheel(). The layer-switch
    -- bookkeeping (stash the old layer's width, restore the new one's, re-fit
    -- the window) happens at the top of the next frame, exactly like a
    -- right-click layer switch.
    if reaper.ImGui_IsItemHovered(ctx) then
        local wheel = GetScriptMouseWheel()
        if wheel ~= 0 and MAX_LAYERS > 1 then
            local next_layer = current_layer + ((wheel > 0) and 1 or -1)
            if next_layer > MAX_LAYERS then next_layer = 1 end
            if next_layer < 1 then next_layer = MAX_LAYERS end
            if next_layer ~= current_layer then
                current_layer = next_layer
                SaveSettings()
            end
        end
    end
end

function toggle_mon_fx_plugin(fxname)
    if not fxname or fxname == '' then return end
    local m = reaper.GetMasterTrack()
    local index = reaper.TrackFX_AddByName(m, fxname, true, 0)
    if index == -1 then return end
    local mon = (0x1000000)
    local is_open = reaper.TrackFX_GetOpen(m, mon + index)
    reaper.TrackFX_Show(m, mon + index, is_open and 2 or 3)
    reaper.TrackFX_SetEnabled(m, mon + index, is_open and 0 or 1)
    reaper.SetCursorContext(1, nil)
end

------------------------------------------------------------------------------------
-- Track Meter module (logic from ineed_slick track meter.lua)

local MTR_QUIET = -12
local MTR_HOLD_TIME = 0.7
local mtr_track = nil
local mtr_p1, mtr_p2 = 0, 0
local mtr_d1, mtr_d2 = -150, -150
local mtr_h1, mtr_h2 = -150, -150
local mtr_pk1, mtr_pk2 = -150, -150
local mtr_t1, mtr_t2 = reaper.time_precise(), reaper.time_precise()
local mtr_text = ''
local mtr_show_now = false
local mtr_prev_shown = false

local function mtr_should_show()
    return USE_METER
        and reaper.GetPlayState() ~= 0
        -- and mtr_text ~= '-inf'
end

function mtr_val2db(v)
    if v and v > 0.0000000298023223876953125 then return 20 * math.log(v, 10) end
    return -150.0
end

function mtr_db_norm(dB)
    return 10 ^ (dB / 20)
end

local MTR_MID_DB, MTR_MID_FRAC = -6, 0.7
local MTR_FLOOR_DB = -60

function mtr_db_to_frac(db)
    if db >= 0 then return 1 end
    if db >= MTR_MID_DB then
        return 1 + db * ((1 - MTR_MID_FRAC) / (0 - MTR_MID_DB))
    end
    local f = MTR_MID_FRAC * (db - MTR_FLOOR_DB) / (MTR_MID_DB - MTR_FLOOR_DB)
    if f < 0 then return 0 end
    if f > MTR_MID_FRAC then f = MTR_MID_FRAC end
    return f
end

function mtr_update()
    local track = reaper.GetSelectedTrack(0, 0)
    if not track then track = mtr_track end
    if not track or not reaper.ValidatePtr(track, 'MediaTrack*') then
        mtr_track = nil
        return
    end

    mtr_track = track

    if reaper.GetPlayState() == 0 then
        reaper.Track_GetPeakHoldDB(track, 0, true)
        reaper.Track_GetPeakHoldDB(track, 1, true)
        mtr_p1, mtr_p2 = 0, 0
        mtr_d1, mtr_d2 = -150, -150
        mtr_h1, mtr_h2 = -150, -150
        mtr_pk1, mtr_pk2 = -150, -150
        mtr_text = '-inf'
        return
    end

    mtr_p1 = reaper.Track_GetPeakInfo(track, 0)
    mtr_p2 = reaper.Track_GetPeakInfo(track, 1)
    mtr_d1 = mtr_val2db(mtr_p1)
    mtr_d2 = mtr_val2db(mtr_p2)
    mtr_h1 = reaper.Track_GetPeakHoldDB(track, 0, false)
    mtr_h2 = reaper.Track_GetPeakHoldDB(track, 1, false)

    local now = reaper.time_precise()
    if mtr_d1 > mtr_pk1 or now - mtr_t1 >= MTR_HOLD_TIME then
        mtr_pk1 = mtr_d1; mtr_t1 = now
    end
    if mtr_d2 > mtr_pk2 or now - mtr_t2 >= MTR_HOLD_TIME then
        mtr_pk2 = mtr_d2; mtr_t2 = now
    end

    local peak = math.max(mtr_pk1, mtr_pk2)
    mtr_text = peak > -50 and tostring(trunc(peak, 1)) or '-inf'
end

function mtr_peak_rgb(db)
    if db > 0 then return 209, 105, 105 end
    -- if db > -3 then return 219, 172, 90 end
    if db > -6 then return 232, 204, 132 end
    if db > -18 then return 220, 218, 217 end
    if db > -30 then return 90, 219, 149 end
    return 114, 178, 255
end

function draw_meter()
    local mw = math.max(8, meter_width or 70)
    local bh = math.max(4, math.floor(((button_h or 24)) / 2) - 1) + 1

    local dl = reaper.ImGui_GetWindowDrawList(ctx)
    local x0, y0 = reaper.ImGui_GetCursorScreenPos(ctx)
    reaper.ImGui_Dummy(ctx, mw, bh * 2)

    for ch = 1, 2 do
        local d = (ch == 1) and mtr_d1 or mtr_d2
        local p = (ch == 1) and mtr_p1 or mtr_p2
        local h = (ch == 1) and mtr_h1 or mtr_h2
        local y = y0 + (ch - 1) * bh

        local quiet = d < MTR_QUIET

        local c_bg = quiet and rgba(8, 8, 8, 0.9) or rgba(22, 22, 22, 1)
        reaper.ImGui_DrawList_AddRectFilled(dl, x0, y, x0 + mw, y + bh, c_bg)

        -- Peak bar with tiered color.
        local pw = math.min(mtr_db_to_frac(d), 1) * mw
        if pw > 0 then
            local r, g, b = mtr_peak_rgb(d)
            reaper.ImGui_DrawList_AddRectFilled(dl, x0, y, x0 + pw, y + bh,
                rgba(r, g, b, quiet and 0.20 or 0.25))
        end

        -- Hold indicator.
        local hw = math.min(mtr_db_to_frac(h), 1) * mw
        if hw > 0 then
            reaper.ImGui_DrawList_AddRectFilled(dl, x0, y, x0 + hw, y + bh,
                rgba(140, 140, 140, 0.15))
        end
    end

    if mtr_text ~= '' then
        local tw, th = reaper.ImGui_CalcTextSize(ctx, mtr_text)
        local tx = x0 + 4
        local ty = y0 + math.floor((bh * 2 - th) / 2)

        local pk_db = math.max(mtr_d1, mtr_d2)
        local r, g, b = mtr_peak_rgb(pk_db)
        local col_txt = rgba(r, g, b, 1)

        -- reaper.ImGui_DrawList_AddText(dl, tx + 1, ty + 1, rgba(200, 200, 200, 0.3), mtr_text)
        reaper.ImGui_DrawList_AddText(dl, tx, ty, rgba(r, g, b, 1), mtr_text)
    end
end

local ROW_SPACING, ROW_GAP = 2, 1
local SETTINGS_W, AB_REF_W = 16, 24
-- (ui_unit declared near unit_w so all functions share it)

-- Unified row model ----------------------------------------------------------
-- One spec drives both width calculation (row_layout) and drawing (Main),
-- so they can never drift apart. To add/change a module, edit build_row()
-- only. With every module enabled the row is:
-- settings = corrections = volume = listen = channel = grid = AB R = monfx = itemcount = meter
-- "=" is exactly one inter-module gap (trailing SameLine + Dummy + SameLine).
-- No gaps at row edges: length is computed exactly from modules + gaps.
-- Group members join by bare SameLine: AB + R form one tight pair ("| AB R |"),
-- the monitoring-FX presets their own cluster after it. Invisible entries
-- (flag off, empty group) contribute no gaps, never two gaps in a row.

function draw_monfx_button(mp)
    local _, dr, dg, db = reaper.ImGui_ColorConvertU32ToDouble4(mp.col_u32 or 0x6CAEEBFF)
    reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_Text(),
        reaper.ImGui_ColorConvertDouble4ToU32(dr, dg, db, 1))
    reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_Button(),
        reaper.ImGui_ColorConvertDouble4ToU32(dr, dg, db, 0.25))
    reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_ButtonHovered(),
        reaper.ImGui_ColorConvertDouble4ToU32(dr, dg, db, 0.4))
    reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_ButtonActive(),
        reaper.ImGui_ColorConvertDouble4ToU32(dr, dg, db, 0.6))

    if reaper.ImGui_Button(ctx, mp.name .. "##monfx", tonumber(mp.w) or 20, button_h) then
        toggle_mon_fx_plugin(mp.fx)
    end
    reaper.ImGui_PopStyleColor(ctx, 4)
end

local function build_row()
    local uw = unit_w
    local listen_w = (STATIC_LISTEN_W and (listen_btn_w or 68) or uw * 1.5)
    local entries = {}

    -- settings (always visible)
    entries[#entries + 1] = {
        fixed = SETTINGS_W,
        draw = function()
            local c = layer_colors[current_layer]
            reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_Button(), rgba(c.r, c.g, c.b, 0.7))
            reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_ButtonHovered(), rgba(c.r, c.g, c.b, 1))
            draw_settings_button(SETTINGS_W)
            reaper.ImGui_PopStyleColor(ctx, 2)
        end,
    }

    if SHOW_CORRECTION_BTN then
        local cw = get_correction_button_width(master)
        entries[#entries + 1] = {
            fixed = cw,
            pad = 10, -- measured text runs a few px short of the drawn button
            draw = function() draw_correction_single_button(cw) end,
        }
    end

    if USE_VOLUME_BUTTONS then
        entries[#entries + 1] = {
            units = #buttons,
            fixed = math.max(0, #buttons - 1) * ROW_SPACING,
            draw = function() draw_volume_buttons(master, uw) end,
        }
    end

    if USE_LISTEN_BANDS then
        local e = {
            fixed = math.max(0, #listen_buttons - 1) * ROW_SPACING,
            draw = function() draw_listen_buttons(master, listen_w) end,
        }
        if STATIC_LISTEN_W then
            e.fixed = e.fixed + #listen_buttons * (listen_btn_w or 68)
        else
            e.units = #listen_buttons * 1.5
        end
        entries[#entries + 1] = e
    end

    if USE_CHANNEL_LISTEN then
        entries[#entries + 1] = {
            fixed = get_channel_listen_width(),
            draw = function() draw_channel_listen(master) end,
        }
    end

    if USE_GRID_BOX then
        entries[#entries + 1] = {
            fixed = get_grid_button_width(),
            draw = function() draw_grid_button() end,
        }
    end
    -- AB + refs: one tight pair, joined by a bare SameLine so the two switch
    -- buttons read as a single unit ("| AB R |") with a gap on either side.
    do
        local members = {}
        if USE_METRICAB_SWITCH then
            members[#members + 1] = {
                fixed = AB_REF_W,
                draw = function() draw_ab_button(master, AB_REF_W) end,
            }
        end
        if USE_REFS_SWITCH then
            members[#members + 1] = {
                fixed = AB_REF_W,
                draw = function() draw_refs_button(AB_REF_W) end,
            }
        end
        if #members > 0 then entries[#entries + 1] = { group = members } end
    end
    -- switches group: the monitoring-FX preset buttons, their own tight cluster
    do
        local members = {}
        if USE_MONFX and mon_fx_presets then
            for _, mp in ipairs(mon_fx_presets) do
                if mp.name ~= '' then
                    local item = mp -- per-iteration copy for the closure
                    local w = tonumber(item.w) or 20
                    members[#members + 1] = {
                        fixed = w,
                        draw = function() draw_monfx_button(item) end,
                    }
                end
            end
        end
        if #members > 0 then entries[#entries + 1] = { group = members } end
    end

    if USE_ITEM_COUNT then
        entries[#entries + 1] = {
            fixed = item_count_total_width,
            draw = function() item_count_total_width = draw_item_count() end,
        }
    end

    if mtr_show_now then
        entries[#entries + 1] = {
            fixed = meter_width or 70,
            draw = function() draw_meter() end,
        }
    end

    return entries
end

local function row_layout()
    local entries = build_row()
    local fixed, units = 0, 0
    for _, e in ipairs(entries) do
        if e.group then
            for _, m in ipairs(e.group) do
                fixed = fixed + (tonumber(m.fixed) or 0) + (tonumber(m.pad) or 0)
                units = units + (tonumber(m.units) or 0)
            end
            fixed = fixed + math.max(0, #e.group - 1) * ROW_SPACING
        else
            fixed = fixed + (tonumber(e.fixed) or 0) + (tonumber(e.pad) or 0)
            units = units + (tonumber(e.units) or 0)
        end
    end
    -- one inter-module gap per boundary (trailing SameLine + Dummy + SameLine)
    -- plus the trailing SameLine phantom, exactly as drawn (no edge gaps)
    if #entries > 0 then
        fixed = fixed + (#entries - 1) * (ROW_GAP + 2 * ROW_SPACING) + ROW_SPACING
    end
    return fixed, units, 0
end

function Main()
    if free_mode and FREE_MODE_TOP and not FREE_MODE_INLINE then
        draw_free_mode_slider(master)
        reaper.ImGui_Spacing(ctx)
    end

    state = get_state(master)
    ext = tonumber(reaper.GetExtState('MISHA_MONITOR', 'LISTEN'))
    if ext == nil then ext = 0 end

    local entries = build_row()
    for i, e in ipairs(entries) do
        if i > 1 then
            -- exactly one gap between entries, none at row edges
            -- (a leading/trailing Dummy breaks the row, so edges stay bare)
            reaper.ImGui_Dummy(ctx, ROW_GAP, 0)
            reaper.ImGui_SameLine(ctx)
        end
        if e.group then
            for mi, m in ipairs(e.group) do
                m.draw()
                if mi < #e.group then reaper.ImGui_SameLine(ctx) end
            end
        else
            e.draw()
        end
        reaper.ImGui_SameLine(ctx)
    end

    if free_mode and not FREE_MODE_TOP and not FREE_MODE_INLINE then
        reaper.ImGui_Spacing(ctx)
        draw_free_mode_slider(master)
    end

    if reaper.ImGui_IsMouseReleased(ctx, 0) and ImGui.IsWindowFocused(ctx) then
        reaper.SetCursorContext(1, nil)
    end
end

function GetClientBounds(hwnd)
    ret, left, top, right, bottom = reaper.JS_Window_GetClientRect(hwnd)
    return left, top, right - left, bottom - top
end

function FindChildByClass(hwnd, classname, occurance)
    local arr = reaper.new_array({}, 255)
    reaper.JS_Window_ArrayAllChild(hwnd, arr)
    local adr = arr.table()
    local control_occurance = 0
    for j = 1, #adr do
        local hwnd = reaper.JS_Window_HandleFromAddress(adr[j])
        if reaper.JS_Window_GetClassName(hwnd) == classname then
            control_occurance = control_occurance + 1
            if occurance == control_occurance then return hwnd end
        end
    end
end

function get_bounds(hwnd)
    local _, left, top, right, bottom = reaper.JS_Window_GetRect(hwnd)
    if reaper.GetOS():match("^OSX") then
        local screen_height = reaper.ImGui_GetMainViewport(ctx).WorkSize.y
        top = screen_height - bottom
        bottom = screen_height - top
    end
    -- return left, top, right-left, bottom-top
    return left, top, right, bottom
end

-- Width-restore state. The window width is dynamic:
--   total = fixed_part + units * unit_w (+ meter when visible).
-- We persist the button *unit* (not just the total), so on restart the total
-- is rebuilt for the currently active modules instead of collapsing.
local size_initialized = false
local last_snap_f, last_snap_u, last_snap_a, last_window_h = nil, nil, nil, nil
local last_real_ph = nil -- real window height from previous frame (to detect manual stretch)

function loop()
    master              = reaper.GetMasterTrack()
    -- The layer this frame's row is actually built for. The layer-switch click
    -- below advances current_layer *after* the row has been laid out, so the
    -- button unit measured at the end of this frame still belongs to this
    -- layer. Storing it under current_layer is what used to wipe the width of
    -- the layer we had just left.
    local laid_out_layer = current_layer
    local layout        = layers[current_layer]
    USE_VOLUME_BUTTONS  = layout.vol
    USE_LISTEN_BANDS    = layout.lis
    USE_CHANNEL_LISTEN = layout.chl
    SHOW_CORRECTION_BTN = layout.corr
    USE_REFS_SWITCH     = layout.ref
    USE_METRICAB_SWITCH = layout.ab
    USE_ITEM_COUNT      = layout.item_count
    USE_GRID_BOX        = layout.grid
    USE_MONFX           = layout.monfx
    USE_METER           = layout.mtr
    -- Layer switch: stash the old layer's stretch, restore the new one's,
    -- then re-fit the window to it. The stash writes to last_layer_idx (the
    -- layer that was laid out), never to current_layer, so the slot we write
    -- is never the slot we are about to read.
    last_layer_idx = last_layer_idx or current_layer
    if current_layer ~= last_layer_idx then
        if tonumber(ui_unit) then layer_units[last_layer_idx] = ui_unit end
        local su = layer_units[current_layer]
        if su and su >= 10 and su <= 500 then
            ui_unit = su
            unit_w = su
        end
        last_layer_idx = current_layer
        should_resize = true
        SaveLayerUnits()
    end
    mtr_update()
    mtr_show_now = mtr_should_show()
    if mtr_show_now ~= mtr_prev_shown then
        mtr_prev_shown = mtr_show_now
        should_resize = true
    end
    -- -----------------------

    -- Central free-mode state: true while the Free listen band is selected.
    -- (Was set/reset inside draw functions, which broke INLINE mode whenever
    -- the volume module drew first, and left stale values on layers without
    -- listen buttons.)
    free_mode = (tonumber(reaper.GetExtState('MISHA_MONITOR', 'LISTEN')) or 0) == #listen_buttons

    window_h = button_h + 8 + (free_mode and not FREE_MODE_INLINE and 26 or 0)
    local snap_f, snap_u, snap_a = row_layout()


    -- Keep the resize calculation valid even when every optional module is off.
    -- In that state there may be no content width to contribute to the layout.
    snap_f = tonumber(snap_f) or 0
    snap_u = tonumber(snap_u) or 0
    snap_a = tonumber(snap_a) or 0

    -- Layout geometry itself changed (modules toggled, correction/item-count
    -- text width, grid/meter visibility, height): re-fit the window while
    -- keeping the current button unit, so manual stretch is preserved.
    if size_initialized then
        local geom_changed = false
        if window_h ~= (last_window_h or window_h) then
            geom_changed = true
        elseif snap_u ~= (last_snap_u or snap_u) then
            geom_changed = true
        elseif math.abs(snap_f - (last_snap_f or snap_f)) > 1.0 then
            geom_changed = true
        elseif math.abs(snap_a - (last_snap_a or snap_a)) > 1.0 then
            geom_changed = true
        end
        if geom_changed then should_resize = true end
    end

    if not size_initialized then
        -- First run: rebuild the width from the saved button unit so the
        -- total matches the currently active modules + meter visibility.
        -- Old installs without UNIT_W fall back to deriving the unit from
        -- the saved total width.
        local u = tonumber(unit_w) or tonumber(ui_unit) or 45
        local has_unit = reaper.GetExtState(SECTION, 'UNIT_W') ~= ''
        if not has_unit and tonumber(pw) and tonumber(pw) > 60 and snap_u > 0 then
            local derived = (tonumber(pw) - 10 - snap_f - snap_a) / snap_u
            if derived and derived >= 10 and derived <= 500 then u = derived end
        end
        if not u or u < 10 then u = 45 end
        unit_w = u
        ui_unit = u
        local target_pw = math.floor(snap_f + snap_u * u + snap_a + 10)
        if target_pw < 60 then target_pw = 60 end
        reaper.ImGui_SetNextWindowSize(ctx, target_pw, window_h, reaper.ImGui_Cond_Always())
        pw = target_pw
        size_initialized = true
    elseif should_resize then
        local u = tonumber(ui_unit or unit_w) or 45
        local target_pw = math.floor(snap_f + snap_u * u + snap_a + 10)
        if target_pw < 60 then target_pw = 60 end
        reaper.ImGui_SetNextWindowSize(ctx, target_pw, window_h, reaper.ImGui_Cond_Always())
        pw = target_pw
        should_resize = false
    else
        -- No layout change: width is free for manual stretch, but height is
        -- locked to window_h. The only legit window_h change is the free-mode
        -- slider appearing on top/bottom (handled via should_resize above).
        -- If the user stretched the height, snap it back, keeping current width.
        if last_real_ph and math.abs(last_real_ph - window_h) > 1.5 then
            local cur_pw = tonumber(pw) or 0
            if cur_pw > 50 then
                reaper.ImGui_SetNextWindowSize(ctx, cur_pw, window_h, reaper.ImGui_Cond_Always())
            end
        end
    end

    reaper.ImGui_PushStyleVar(ctx, reaper.ImGui_StyleVar_WindowPadding(), 5, 4)
    reaper.ImGui_PushStyleVar(ctx, reaper.ImGui_StyleVar_ItemSpacing(), 2, 2)
    reaper.ImGui_PushStyleVar  (ctx,  reaper.ImGui_StyleVar_FrameRounding(), 3.0)
    reaper.ImGui_PushStyleVar  (ctx,  reaper.ImGui_StyleVar_WindowRounding(), 5.0)

    reaper.ImGui_PushFont(ctx, nil, font_size1)

    local visible, open = reaper.ImGui_Begin(ctx, 'Monitor Controller', true, window_flags)
    local real_pw, real_ph = reaper.ImGui_GetWindowSize(ctx)
    if real_ph and real_ph > 10 then
        last_real_ph = real_ph
    end
    if real_pw and real_pw > 50 then
        pw = real_pw
    elseif not pw or pw <= 50 then
        -- Fallback only, never clobber a valid restored width with 40.
        local u = tonumber(ui_unit or unit_w) or 45
        pw = math.floor(snap_f + snap_u * u + snap_a + 10)
        if pw < 60 then pw = 60 end
    end

    local win_content_w = pw - 10

    if visible then
        if reaper.ImGui_IsWindowHovered(ctx) and reaper.ImGui_IsMouseReleased(ctx, 1) then
            current_layer = current_layer + 1
            if current_layer > MAX_LAYERS then current_layer = 1 end
            -- should_resize = true
            SaveSettings()
        end

        local dynamic_area = win_content_w - (snap_f + snap_a)
        if snap_u > 0 then
            unit_w = dynamic_area / snap_u
            if unit_w < 10 then unit_w = 10 end
            if unit_w > 300 then unit_w = 300 end
            ui_unit = unit_w
        end
        -- With no unit-based button in this layer there is nothing to measure:
        -- keep the unit we already have instead of forcing the 45 default,
        -- which used to be stored as this layer's width (and, because of the
        -- stale index, as the next layer's width too).

        Main()
        reaper.ImGui_End(ctx)
    end

    if show_settings_window then DrawSettingsWindow() end

    if reaper.ImGui_IsMouseReleased(ctx, 0) then SaveSettings() end

    reaper.ImGui_PopStyleVar(ctx, 4)
    reaper.ImGui_PopFont(ctx)

    last_snap_f, last_snap_u, last_snap_a, last_window_h = snap_f, snap_u, snap_a, window_h
    if tonumber(ui_unit) then layer_units[laid_out_layer] = ui_unit end

    if open then reaper.defer(loop) end
end

if DISABLE_CORR_ON_START then
    master = reaper.GetMasterTrack()
    disable_corrections()
end

reaper.atexit(function()
    if pw then
        reaper.SetExtState(SECTION, 'pw', tostring(math.floor(pw)), true)
    end
    local uw = tonumber(ui_unit or unit_w)
    if uw then
        reaper.SetExtState(SECTION, 'UNIT_W', string.format('%.3f', uw), true)
    end
    SaveLayerUnits()
end)

loop()
