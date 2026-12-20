-- @description Smart render first FX to lane
-- @author Misha Oshkanov
-- @version 1.3.3
-- @about
--  Render first FX to lane
--
--  Renders selected items (or razor edit areas) through FX to a new lane on the same track.
--  Plugins listed in targetFXNames are rendered in chain order and bypassed after the render,
--  so you can print several effects at once and keep them out of the way afterwards.
--  If none of the whitelisted plugins are found on a track, only FX #0 is rendered (legacy behavior).
--  All other FX, active envelopes and track volume/pan/width are bypassed during rendering, then restored.
--  The render is placed on a fresh fixed lane and respects comping (activates the new lane as comp lane).
--  Rendered takes keep their original name and get a prefix with the plugin initial(s) and render pass,
--  e.g. "M1 - 20_LeadVox2.wav".
--  On later render passes (pass 2+) with more than one lane already and comping off,
--  a Yes/No prompt asks whether to turn comping on.
-- @changelog
--  + re-rendering a rendered take no longer stacks prefixes ("M2 - M1 - name" -> "M2 - name")
--  + razor edit areas are rendered too; on razor tracks all items are deselected first (razor takes precedence)
--  + comping prompt only appears when the track already has more than one lane
--  + on later passes, asks whether to turn comping on when it is off (Yes/No)
--  + FX names are cleaned like in Master FX Inverter Panel ("VST3: Melodyne (Celemony)" -> "Melodyne")
--  + take names now keep the original name and get a prefix: plugin initial(s) + render pass ("M1 - ...")
--  + whitelisted plugins (targetFXNames): render multiple FX and bypass them afterwards
--  + comping support
--  + proper new-lane placement (same lane mechanism as Smart render to lane)


-- Plugins to render and bypass afterwards (case-insensitive partial names; chain order is preserved).
-- If none of these are found on a track, only FX #0 is rendered.
local targetFXNames = { "Melodyne", "DynAssist", "Revoice", "Vovious", "kontakt", "Auto-Tune", "VST3: SLIMZ TUNE X" }

-- ADD_TAIL = false
TAIL = 5000
USE_WV = false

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


function table_contains(table, element)
    for _, value in pairs(table) do
      if value == element then
        return true
      end
    end
    return false
end

function rgba(r, g, b, a)
    b = b/255
    g = g/255
    r = r/255
    local b = math.floor(b * 255) * 256
    local g = math.floor(g * 255) * 256 * 256
    local r = math.floor(r * 255) * 256 * 256 * 256
    local a = math.floor(a * 255)
    return r + g + b + a
end

function col(col,a)
    r, g, b = reaper.ColorFromNative(col)
    result = rgba(r,g,b,a)
    return result
end

function get_children(parent)
    if parent then
        local parentdepth = reaper.GetTrackDepth(parent)
        local parentnumber = reaper.GetMediaTrackInfo_Value(parent, "IP_TRACKNUMBER")
        local children = {}
        for i=parentnumber, reaper.CountTracks(0)-1 do
                local track = reaper.GetTrack(0,i)
                local depth = reaper.GetTrackDepth(track)
                if depth > parentdepth then
                    table.insert(children, track)
                else
                    break
                end
        end
        return children
    end
end

function unselect_all_tracks()
    local count_tracks = reaper.CountTracks(0)
    for i = 0, count_tracks - 1 do
        local track = reaper.GetTrack(0, i)
        if reaper.IsTrackSelected(track) then
            reaper.SetTrackSelected(track, 0)
        end
    end
end

function save_render_settings()
    local S = {};
    S.RENDER_SETTINGS    = reaper.GetSetProjectInfo       (0,"RENDER_SETTINGS"    ,0,0)--Sourse
    S.RENDER_NORMALIZE   = reaper.GetSetProjectInfo       (0,"RENDER_NORMALIZE"    ,0,0)--Sourse

    S.RENDER_BOUNDSFLAG  = reaper.GetSetProjectInfo       (0,"RENDER_BOUNDSFLAG"  ,0,0)--Bounds
    S.RENDER_TAILFLAG    = reaper.GetSetProjectInfo       (0,"RENDER_TAILFLAG"    ,0,0)--Tail
    S.RENDER_TAILMS      = reaper.GetSetProjectInfo       (0,"RENDER_TAILMS"      ,0,0)--Tail ms
    S.RENDER_SRATE       = reaper.GetSetProjectInfo       (0,"RENDER_SRATE"       ,0,0)--Sample rate
    S.RENDER_CHANNELS    = reaper.GetSetProjectInfo       (0,"RENDER_CHANNELS"    ,0,0)--channels
    S.RENDER_ADDTOPROJ   = reaper.GetSetProjectInfo       (0,"RENDER_ADDTOPROJ"   ,0,0)--add rendered files to project

    S._,S.RENDER_FORMAT  = reaper.GetSetProjectInfo_String(0,"RENDER_FORMAT"      ,0,0)--render_format
    S._,S.RENDER_FORMAT2 = reaper.GetSetProjectInfo_String(0,"RENDER_FORMAT2"     ,0,0)--render_format2

    S._, S.RENDER_FILE   = reaper.GetSetProjectInfo_String(0,"RENDER_FILE"        ,0,0) -- render directory
    S._, S.RENDER_NAME   = reaper.GetSetProjectInfo_String(0,"RENDER_PATTERN",""    ,0)-- Render Name

    S.RENDER_SPEED       = reaper.SNM_GetIntConfigVar     (  "projrenderlimit"      ,0)--speed
    S.RENDER_RESAMPLE    = reaper.SNM_GetIntConfigVar     (  "projrenderresample"   ,0)--resample
    -- S.RENDER_STEMS       = reaper.SNM_GetIntConfigVar     (  "projrenderstems"      ,0)

    S.SILENTLY_iNCREMENT = reaper.SNM_GetIntConfigVar     (  "renderclosewhendone"  ,0)--Silently increment filenames to avoid overwriting 1 of / 17 on
    return S
end

function restore_render_settings(S)
    reaper.GetSetProjectInfo(0,"RENDER_SETTINGS"      ,S.RENDER_SETTINGS  ,1)
    reaper.GetSetProjectInfo(0,"RENDER_NORMALIZE"     ,S.RENDER_NORMALIZE  ,1)

    reaper.GetSetProjectInfo(0,"RENDER_BOUNDSFLAG"    ,S.RENDER_BOUNDSFLAG,1)
    reaper.GetSetProjectInfo(0,"RENDER_TAILFLAG"      ,S.RENDER_TAILFLAG  ,1)
    reaper.GetSetProjectInfo(0,"RENDER_TAILMS"        ,S.RENDER_TAILMS    ,1)
    reaper.GetSetProjectInfo(0,"RENDER_SRATE"         ,S.RENDER_SRATE     ,1)
    reaper.GetSetProjectInfo(0,"RENDER_CHANNELS"      ,S.RENDER_CHANNELS  ,1)
    reaper.GetSetProjectInfo(0,"RENDER_ADDTOPROJ"     ,S.RENDER_ADDTOPROJ ,1)

    reaper.GetSetProjectInfo_String(0,"RENDER_FORMAT" ,S.RENDER_FORMAT    ,1)
    reaper.GetSetProjectInfo_String(0,"RENDER_FORMAT2",S.RENDER_FORMAT2   ,1)

    reaper.GetSetProjectInfo_String(0,"RENDER_FILE"   ,S.RENDER_FILE      ,1)
    reaper.GetSetProjectInfo_String(0,"RENDER_PATTERN",S.RENDER_NAME      ,1)

    reaper.SNM_SetIntConfigVar("projrenderlimit"      ,S.RENDER_SPEED       )
    -- reaper.SNM_SetIntConfigVar("projrenderstems"      ,S.RENDER_STEMS       )
    reaper.SNM_SetIntConfigVar("projrenderresample"   ,S.RENDER_RESAMPLE    )
    reaper.SNM_SetIntConfigVar("renderclosewhendone"  ,S.SILENTLY_iNCREMENT )

end

function set_razor_render_settings(S,render_name)

    -- if reaper.MB('Add Tail?', '', 4)== 1 then
    --     ADD_TAIL = true
    -- else ADD_TAIL = false end

    -- retval, retvals_csv = reaper.GetUserInputs( 'Render first FX to lane', 1, 'Add Tail?', 5000 )
    -- if retval then ADD_TAIL = true TAIL = retvals_csv else ADD_TAIL = false end
    ADD_TAIL = false
    if USE_WV then
        render_format = "a3B2dwQAAAABAAAAAAAAAAMAAAA"
    else
        render_format = "wav"
    end

    reaper.GetSetProjectInfo(0,"RENDER_SETTINGS",   4096 | 16, 1)
    reaper.GetSetProjectInfo(0,"RENDER_NORMALIZE",  0, 1)

    reaper.GetSetProjectInfo(0,"RENDER_BOUNDSFLAG", 6,      1)
    reaper.GetSetProjectInfo(0,"RENDER_TAILFLAG",   ADD_TAIL==true and 72 or 16,     1)
    reaper.GetSetProjectInfo(0,"RENDER_TAILMS"        ,TAIL,1)
    reaper.GetSetProjectInfo(0,"RENDER_SRATE"         ,S.RENDER_SRATE     ,1)
    reaper.GetSetProjectInfo(0,"RENDER_CHANNELS"      ,2  ,1)
    reaper.GetSetProjectInfo(0,"RENDER_ADDTOPROJ"     ,1 ,1)

    reaper.GetSetProjectInfo_String(0,"RENDER_FORMAT",  render_format   ,1)
    reaper.GetSetProjectInfo_String(0,"RENDER_FORMAT2",  ''   ,1)
    reaper.GetSetProjectInfo_String(0,"RENDER_FILE"   ,     'Media/lane render/'    ,1)
    reaper.GetSetProjectInfo_String(0,"RENDER_PATTERN",     render_name    ,    1)


    reaper.SNM_SetIntConfigVar("projrenderlimit"      ,S.RENDER_SPEED )
    -- reaper.SNM_SetIntConfigVar("projrenderstems"      ,16   )
    reaper.SNM_SetIntConfigVar("projrenderresample"   ,S.RENDER_RESAMPLE )
    reaper.SNM_SetIntConfigVar("renderclosewhendone"  ,16|1)
end

function get_playing_lanes(track,count_lanes)
    local lanes = {}
    for l=0, count_lanes-1 do
        if reaper.GetMediaTrackInfo_Value(track, 'C_LANEPLAYS:'..l) > 0 then
            table.insert(lanes,l )
        end
    end
    return lanes
end

function find_envelopes(track)
    active_envs = {}
    local count_envs = reaper.CountTrackEnvelopes(track)
    for i=0, count_envs-1 do
        local env = reaper.GetTrackEnvelope(track,i)
        local retval, str = reaper.GetEnvelopeStateChunk(env, '', false)
        if string.find(str,'ACT 1') then
            table.insert(active_envs, env)
            -- reaper.SetEnvelopeStateChunk(pre_fx_env, str:gsub('ACT 1', 'ACT 0'), false)
        end
    end
    return active_envs
end

function bypass_envelope(env)
    local retval, str = reaper.GetEnvelopeStateChunk(env, '', false)
    if string.find(str,'ACT 1') then reaper.SetEnvelopeStateChunk(env, str:gsub('ACT 1', 'ACT 0'), false) end
end

function unbypass_envelope(env)
    local retval, str = reaper.GetEnvelopeStateChunk(env, '', false)
    if string.find(str,'ACT 0') then reaper.SetEnvelopeStateChunk(env, str:gsub('ACT 0', 'ACT 1'), false) end
end

function save_selected_tracks()
    selected_tracks = {}
    local count_tracks = reaper.CountTracks(0)
    for i = 0, count_tracks - 1 do
        local track = reaper.GetTrack(0, i)
        if reaper.IsTrackSelected(track) then table.insert( selected_tracks, track) end
    end
    return selected_tracks
end

function restore_selected_tracks(table)
    for k,track in ipairs(table) do reaper.SetTrackSelected(track, true) end
end


-- True if at least one media item is selected in the project
function any_item_selected()
    for i = 0, reaper.CountMediaItems(0) - 1 do
        if reaper.IsMediaItemSelected(reaper.GetMediaItem(0, i)) then return true end
    end
    return false
end

-- Razor edit areas of a track, e.g. "12.5 18.2 {GUID}" -> {st, en}
function get_razor_areas(track)
    local _, razor_str = reaper.GetSetMediaTrackInfo_String(track, "P_RAZOREDITS", "", false)
    local razors = {}
    if razor_str and razor_str ~= "" then
        for s, e in razor_str:gmatch("([%d%.]+)%s+([%d%.]+)%s*%S*%s*") do
            table.insert(razors, { st = tonumber(s), en = tonumber(e) })
        end
    end
    return razors
end

-- True if an item overlaps any of the given time ranges
function item_overlaps(item, ranges)
    local pos = reaper.GetMediaItemInfo_Value(item, 'D_POSITION')
    local len = reaper.GetMediaItemInfo_Value(item, 'D_LENGTH')
    for _, r in ipairs(ranges) do
        if math.min(pos + len, r.en) > math.max(pos, r.st) then return true end
    end
    return false
end

function check_for_render(track)
    local check = false
    local freemode = reaper.GetMediaTrackInfo_Value(track, 'I_FREEMODE')
    local count_lanes = reaper.GetMediaTrackInfo_Value(track, 'I_NUMFIXEDLANES')
    local playing_lanes = get_playing_lanes(track, count_lanes)
    local count_items = reaper.GetTrackNumMediaItems(track)

    -- Razor edit areas take precedence: if this track will render its razor, drop any item selection
    local razors = get_razor_areas(track)
    if #razors > 0 then
        for it = 0, count_items - 1 do
            if item_overlaps(reaper.GetTrackMediaItem(track, it), razors) then
                for i = 0, count_items - 1 do
                    local item = reaper.GetTrackMediaItem(track, i)
                    if reaper.IsMediaItemSelected(item) then reaper.SetMediaItemSelected(item, false) end
                end
                return true
            end
        end
    end

    for it = 0, count_items - 1 do
        local item = reaper.GetTrackMediaItem(track, it)
        if reaper.IsMediaItemSelected(item) then
            local is_mute = reaper.GetMediaItemInfo_Value(item, 'B_MUTE') == 1
            local item_lane = reaper.GetMediaItemInfo_Value(item, 'I_FIXEDLANE')
            local lane_plays = (freemode ~= 2) or table_contains(playing_lanes, item_lane)
            if is_mute or not lane_plays then
                reaper.SetMediaItemSelected(item, 0)
            else
                check = true
            end
        end
    end

    return check
end

---------------------------------------------------------------------------------
-- Comping detection (same approach as "Smart render to lane")
function IsCompingActiveViaLaneRec(track)
    local _, chunk = reaper.GetTrackStateChunk(track, "", false)
    local lanerec = chunk:match("LANEREC%s+([%-%d]+%s+[%-%d]+%s+[%-%d]+)")
    if lanerec then
        local _, f2 = lanerec:match("([%-%d]+)%s+([%-%d]+)%s+([%-%d]+)")
        if f2 then
            return tonumber(f2) ~= -1
        end
    end
    return false
end

-- Comping only makes sense when there are already several lanes to comp between
function has_multiple_lanes(track)
    return reaper.GetMediaTrackInfo_Value(track, 'I_NUMFIXEDLANES') > 1
end

-- Asks to turn comping on when re-rendering a track that already has render passes
function confirm_comping(track, pass)
    if pass <= 1 then return false end
    if not has_multiple_lanes(track) then return false end
    if IsCompingActiveViaLaneRec(track) then return false end
    local _, name = reaper.GetTrackName(track)
    local msg = "Track: " .. name
        .. "\n\nThis is render pass " .. pass .. ", but comping is off on this track."
        .. "\n\nTurn comping on and add the new lane to the comp?"
    return reaper.MB(msg, "Render first FX to lane", 4) == 6
end

-- Strips the plugin format tag and vendor/parenthetical, like the Master FX Inverter Panel:
-- "VST3: Melodyne (Celemony)" -> "Melodyne", "JS: Utility/volume" -> "Utility/volume"
function clean_fx_name(track, fx)
    local _, fx_type = reaper.TrackFX_GetNamedConfigParm(track, fx, 'fx_type')
    local ok, fx_name = reaper.TrackFX_GetNamedConfigParm(track, fx, 'fx_name')
    if not ok or not fx_name or fx_name == "" then
        _, fx_name = reaper.TrackFX_GetFXName(track, fx, "")
    end
    if not fx_name or fx_name == "" then return "FX" end

    if fx_type and fx_type ~= "" then fx_name = fx_name:gsub(fx_type .. ': ', '') end
    fx_name = fx_name:gsub('^[%w%-%s]+:%s*', '')      -- leftover prefixes like "VST:", "AU:", "CLAP:"
    fx_name = fx_name:gsub('%s*%b()', ''):gsub('%s+$', '')
    if fx_name == "" then fx_name = "FX" end
    return fx_name
end

function match_whitelist(fxName)
    local lower_name = fxName:lower()
    for _, name in ipairs(targetFXNames) do
        if lower_name:find(name:lower(), 1, true) then return name end
    end
end

function add_unique(list, value)
    for _, v in ipairs(list) do
        if v == value then return end
    end
    table.insert(list, value)
end

-- Take-name prefix letters, e.g. Melodyne -> "M", Melodyne + DynAssist -> "MD"
function plugin_initials(names)
    local initials = ""
    for _, name in ipairs(names) do
        local letter = name:match("%a")
        if letter then
            letter = letter:upper()
            if not initials:find(letter, 1, true) then initials = initials .. letter end
        end
    end
    if initials == "" then initials = "FX" end
    return initials
end

-- Renders already on the track are named like "M3 - ...", so the next pass is max+1
function next_render_pass(track)
    local max_pass = 0
    for i = 0, reaper.GetTrackNumMediaItems(track) - 1 do
        local take = reaper.GetActiveTake(reaper.GetTrackMediaItem(track, i))
        if take then
            local num = reaper.GetTakeName(take):match("^%u+%s*(%d+)%s*%-%s")
            if num then max_pass = math.max(max_pass, tonumber(num)) end
        end
    end
    return max_pass + 1
end

-- Remember the take names of the items we are about to render (selected items or items inside razor areas)
function save_source_takes(track)
    local razors = get_razor_areas(track)
    local sources = {}
    for i = 0, reaper.GetTrackNumMediaItems(track) - 1 do
        local item = reaper.GetTrackMediaItem(track, i)
        if reaper.IsMediaItemSelected(item) or (#razors > 0 and item_overlaps(item, razors)) then
            local take = reaper.GetActiveTake(item)
            table.insert(sources, {
                pos = reaper.GetMediaItemInfo_Value(item, 'D_POSITION'),
                len = reaper.GetMediaItemInfo_Value(item, 'D_LENGTH'),
                name = take and reaper.GetTakeName(take) or "",
            })
        end
    end
    return sources
end

-- Removes existing render prefixes ("M2 - M1 - name" -> "name") so re-rendering doesn't stack prefixes
function strip_render_prefix(name)
    if not name then return name end
    local stripped = name
    while true do
        local next_name = stripped:gsub("^%u+%s*%d+%s*%-%s*", "")
        if next_name == stripped then break end
        stripped = next_name
    end
    return stripped
end

-- Original take name of the source item a rendered item came from (best time overlap)
function source_take_name(sources, item)
    local pos = reaper.GetMediaItemInfo_Value(item, 'D_POSITION')
    local len = reaper.GetMediaItemInfo_Value(item, 'D_LENGTH')
    local best_name, best_overlap = nil, 0
    for _, src in ipairs(sources or {}) do
        local overlap = math.min(pos + len, src.pos + src.len) - math.max(pos, src.pos)
        if overlap > best_overlap then
            best_name, best_overlap = src.name, overlap
        end
    end
    if best_name and best_name ~= "" then return best_name end
end

-- Bypass everything except the plugins we want to print. Remembers previous states.
function prepare_fx(track)
    local fx_count = reaper.TrackFX_GetCount(track)
    local state = { saved = {}, targets = {}, names = {} }
    if fx_count == 0 then
        state.names[1] = "Dry"
        return state
    end

    for i = 0, fx_count - 1 do
        local fx_name = clean_fx_name(track, i)
        if match_whitelist(fx_name) then
            state.targets[i] = true
            add_unique(state.names, fx_name)
        end
    end

    if next(state.targets) == nil then
        -- No whitelisted plugin on this track: legacy mode, print FX #0 only
        state.targets[0] = true
        state.names[1] = clean_fx_name(track, 0)
    end

    for i = 0, fx_count - 1 do
        state.saved[i + 1] = reaper.TrackFX_GetEnabled(track, i) and 1 or 0
        if not state.targets[i] then
            reaper.TrackFX_SetEnabled(track, i, 0)
        end
    end

    return state
end

-- Restore bypassed FX; rendered plugins stay bypassed so the new lane isn't processed twice.
function restore_fx(track, state)
    if not state then return end
    for i = 0, reaper.TrackFX_GetCount(track) - 1 do
        if state.targets[i] then
            reaper.TrackFX_SetEnabled(track, i, 0)
        else
            reaper.TrackFX_SetEnabled(track, i, state.saved[i + 1] or 1)
        end
    end
end

reaper.Undo_BeginBlock()

og_render_settings = save_render_settings()
-- selected_tracks = save_selected_tracks()

function main()
    local processed = {}
    local count_tracks = reaper.CountTracks(0)

    for i = 0, count_tracks - 1 do
        local track = reaper.GetTrack(0, i)
        if check_for_render(track) then
            local pass = next_render_pass(track)
            local enable_comping = confirm_comping(track, pass)
            local fx_state = prepare_fx(track)
            local sources = save_source_takes(track)

            local vol   = reaper.GetMediaTrackInfo_Value(track, 'D_VOL')
            local pan   = reaper.GetMediaTrackInfo_Value(track, 'D_PAN')
            local width = reaper.GetMediaTrackInfo_Value(track, 'D_WIDTH')
            reaper.SetMediaTrackInfo_Value(track, 'D_VOL', 1)
            reaper.SetMediaTrackInfo_Value(track, 'D_PAN', 0)
            reaper.SetMediaTrackInfo_Value(track, 'D_WIDTH', 0)

            local envs = find_envelopes(track)
            if envs then for e = 1, #envs do bypass_envelope(envs[e]) end end

            table.insert(processed, {
                track = track,
                fx_state = fx_state,
                sources = sources,
                pass = pass,
                enable_comping = enable_comping,
                envs = envs,
                vol = vol,
                pan = pan,
                width = width,
            })
        end
    end

    if #processed == 0 then return end

    local existing_tracks = {}
    for i = 0, reaper.CountTracks(0) - 1 do
        existing_tracks[reaper.GetTrack(0, i)] = true
    end

    if any_item_selected() then
        reaper.Main_OnCommand(42630, 0) -- Razor edit: Enclose media items
    end
    set_razor_render_settings(og_render_settings, 'LR_$track')
    reaper.Main_OnCommand(42230, 0) -- RENDER

    -- Collect the freshly created render tracks (render may insert them anywhere)
    local render_tracks = {}
    for i = 0, reaper.CountTracks(0) - 1 do
        local t = reaper.GetTrack(0, i)
        if not existing_tracks[t] then table.insert(render_tracks, t) end
    end

    for p = 1, #processed do
        local entry = processed[p]
        local track = entry.track
        local render_track = render_tracks[p]
        local comping = nil

        if render_track then
            local new_items = {}
            for i = 0, reaper.GetTrackNumMediaItems(render_track) - 1 do
                table.insert(new_items, reaper.GetTrackMediaItem(render_track, i))
            end

            if reaper.GetMediaTrackInfo_Value(track, 'I_FREEMODE') ~= 2 then
                reaper.SetMediaTrackInfo_Value(track, 'I_FREEMODE', 2)
            end
            reaper.UpdateItemLanes(0)

            local col_r = math.random(50, 230)
            local col_g = math.random(50, 230)
            local col_b = math.random(50, 230)
            local item_color = reaper.ColorToNative(col_r, col_g, col_b) | 0x1000000

            -- Put the whole render of this track on one fresh lane
            local target_lane = nil
            for idx, new_item in ipairs(new_items) do
                reaper.MoveMediaItemToTrack(new_item, track)

                if idx == 1 then
                    reaper.SelectAllMediaItems(0, false)
                    reaper.SetMediaItemSelected(new_item, true)
                    reaper.UpdateItemLanes(0)
                    reaper.Main_OnCommand(42787, 0) -- place selected item on a new lane
                    target_lane = reaper.GetMediaItemInfo_Value(new_item, 'I_FIXEDLANE')
                elseif target_lane then
                    reaper.SetMediaItemInfo_Value(new_item, 'I_FIXEDLANE', target_lane)
                end

                reaper.SetMediaItemInfo_Value(new_item, 'I_CUSTOMCOLOR', item_color, 1)
            end
            reaper.UpdateItemLanes(0)

            -- Prefix the original take name: plugin initial(s) + render pass, e.g. "M1 - 20_LeadVox2.wav"
            local prefix = plugin_initials(entry.fx_state and entry.fx_state.names or {})
                .. (entry.pass or 1) .. " - "
            for _, new_item in ipairs(new_items) do
                local take = reaper.GetActiveTake(new_item)
                if take then
                    local old_name = source_take_name(entry.sources, new_item)
                    if not old_name then old_name = reaper.GetTakeName(take) end
                    old_name = strip_render_prefix(old_name)
                    if old_name == "" then old_name = "render" end
                    reaper.GetSetMediaItemTakeInfo_String(take, "P_NAME", prefix .. old_name, true)
                end
            end

            -- Comping support (turns comping on when the user confirmed it for a later pass)
            comping = IsCompingActiveViaLaneRec(track)
            if comping or entry.enable_comping then
                reaper.SelectAllMediaItems(0, false)
                for _, new_item in ipairs(new_items) do
                    reaper.SetMediaItemSelected(new_item, true)
                end
                reaper.Main_OnCommand(42652, 0) -- Comping: Activate lane
                comping = IsCompingActiveViaLaneRec(track)
            end
            if not comping and target_lane then
                reaper.SetMediaTrackInfo_Value(track, 'C_LANEPLAYS:' .. target_lane, 1)
            end
        end

        restore_fx(track, entry.fx_state)
        if entry.envs then for e = 1, #entry.envs do unbypass_envelope(entry.envs[e]) end end

        reaper.SetMediaTrackInfo_Value(track, 'D_VOL', entry.vol)
        reaper.SetMediaTrackInfo_Value(track, 'D_PAN', entry.pan)
        reaper.SetMediaTrackInfo_Value(track, 'D_WIDTH', entry.width)

        if render_track then
            if not comping then
                reaper.SetMediaTrackInfo_Value(track, 'C_LANESCOLLAPSED', 1)
            end
            reaper.DeleteTrack(render_track)
        end
    end
end

local success, err = pcall(main)

restore_render_settings(og_render_settings)
-- restore_selected_tracks(selected_tracks)
reaper.Main_OnCommand(42406, 0) -- remove razors

if not success then
    reaper.ShowConsoleMsg("ОШИБКА: " .. tostring(err) .. "\nНастройки рендера восстановлены.\n")
end
reaper.UpdateArrange()
reaper.Undo_EndBlock('Render First FX to lane', -1)
