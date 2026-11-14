-- @description Monitor Volume Controller Shortcut - Channel Listen Swap
-- @author Misha Oshkanov
-- @version 0.1
-- @about
--  Toggles Channel Listen to "Swap" (Channel Solo slider of the Monitor Volume
--  Controller plugin). Pressing the shortcut while Swap is already active resets
--  Channel Listen back to Stereo, same behaviour as clicking the active mode in
--  the Monitor Controller panel.
-- @changelog
--  initial version

------------------------------------------------------------------------------
-- Settings
------------------------------------------------------------------------------

local CONTROLLER_FX   = 'Monitor Volume Controller' -- desc: from Monitor Controller Trim.jsfx
local CH_SOLO_PARAM   = 5                           -- slider9: Channel Solo
local CH_LISTEN_MODES = { 'Stereo', 'Mid', 'Side', 'L', 'R', 'Swap' }
local TARGET_MODE     = 5                           -- Swap (0 = Stereo)

------------------------------------------------------------------------------
-- Helpers
------------------------------------------------------------------------------

local MONITOR_FX_OFFSET = 0x1000000

-- Returns the FX index of the Monitor Volume Controller, ready for TrackFX_*
-- calls, or nil when the plugin is not loaded. The master FX chain is searched
-- first, then the Monitoring FX chain (whose indexes need an offset).
local function controller_index(master, rec_fx)
    local index = reaper.TrackFX_AddByName(master, CONTROLLER_FX, rec_fx, 0)
    if not index or index < 0 then return nil end
    if rec_fx then index = index + MONITOR_FX_OFFSET end

    -- Guard against a same-named plugin that is not this JSFX.
    local params = reaper.TrackFX_GetNumParams(master, index)
    if not params or params <= CH_SOLO_PARAM then return nil end

    return index
end

local function find_controller_fx(master)
    if not master then return nil end
    return controller_index(master, false) or controller_index(master, true)
end

local function get_channel_mode(master, index)
    local value = reaper.TrackFX_GetParam(master, index, CH_SOLO_PARAM)
    local mode = math.floor((tonumber(value) or 0) + 0.5)
    if mode < 0 then mode = 0 end
    if mode > #CH_LISTEN_MODES - 1 then mode = #CH_LISTEN_MODES - 1 end
    return mode
end

local function set_channel_mode(master, index, mode)
    reaper.TrackFX_SetParam(master, index, CH_SOLO_PARAM, mode)
end

------------------------------------------------------------------------------
-- Main
------------------------------------------------------------------------------

local master = reaper.GetMasterTrack()
local index = find_controller_fx(master)

if index then
    local current = get_channel_mode(master, index)

    -- Toggle: pressing the shortcut again while its mode is already active goes
    -- back to Stereo, mirroring the Channel Listen module of the panel.
    if TARGET_MODE ~= 0 and current == TARGET_MODE then
        set_channel_mode(master, index, 0)
    else
        set_channel_mode(master, index, TARGET_MODE)
    end
end
