-- @description Project notes with checkboxes, clickable timecodes and bulk import
-- @author Misha Oshkanov
-- @version 1.1
-- @about
--   # Notes
--   Project notes panel built on ReaImGui. Notes can be checked off, colored,
--   reordered, and jumped to via clickable timecodes; a bulk import dialog
--   turns pasted text into notes.
--
--   Notes are stored in the project's extension state (section MISHA_NOTES,
--   key PROJECT::notes) and are saved with the project (.RPP) - save the
--   project to keep the notes after closing REAPER. The native REAPER project
--   notes field is not used anymore. Older versions stored the block in the
--   native project notes field; such a block is migrated to the ext state on
--   first load, and the rest of the native notes is left as-is.
--
--   ### Usage:
--   - + button (bottom center): add a new note (opens the editor)
--   - double-click a note: edit it (or right-click > Edit note)
--   - checkbox: mark done - the note is greyed out
--   - click a timecode: go there (edit+play cursor, project time offset
--     projtimeoffs applied)
--   - drag a note: reorder it (a line shows where it will land)
--   - right-click a note: Edit / Delete + color palettes (note background
--     and checkbox colors)
--   - ::: button (header): Delete all notes / Delete completed notes
--   - Import bulk text...: paste a big text, set split dividers by clicking
--     [+] on a line (click a divider to remove it), then Import
--
--   ### Recognised timecodes:
--   4:14  04:14  4-14  4.14  1:02:03  1.02.03
--   (seconds always 2 digits and < 60; "4:14.5" fraction is supported).
--   Ranges like 14.00-14-35 render as two separate links (14.00 and 14-35),
--   each jumping to its own end; the dash between stays plain.
--
--   ### Requirements:
--   - REAPER v7 or higher
--   - ReaImGui extension
--
-- @changelog
--  initial release

-- Storage format (inside the project ext state):
--     <MISHA_NOTES>
--     @@MISHA_NOTE done=0 col=FFAA00 text=escaped\`\ntext
--     </MISHA_NOTES>
--   col = single 6-digit RRGGBB hex color for the note (background is a
--   darkened tint of it, checkbox uses it directly), "-" = default.
--   (Older two-color bg=/chk= lines are still read and merged into col.)
--   text is escaped single-line: \\ = backslash, \n = newline, \t = tab.

if not reaper.ImGui_CreateContext then
    reaper.ShowMessageBox(
        "ReaImGui is not installed.\nInstall it via ReaPack and run this script again.",
        "Notes", 0)
    return
end

local ctx = reaper.ImGui_CreateContext('ineed Notes')

-- larger UI text everywhere
-- ReaImGui 0.10+: CreateFont only takes (family, flags); the size is set
-- per frame with PushFont(ctx, font, size).
local FONT_SIZE = 15
local FONT_SIZE_SMALL = 12
local ui_font = nil
if reaper.ImGui_CreateFont then
    local ok, font = pcall(reaper.ImGui_CreateFont, 'sans-serif')
    if ok and font then
        ui_font = font
        if reaper.ImGui_Attach then
            reaper.ImGui_Attach(ctx, font)
        end
    end
end

-- ------------------------------------------------------------------
-- Constants / theme
-- ------------------------------------------------------------------
local BLOCK_BEGIN = "<MISHA_NOTES>"
local BLOCK_END = "</MISHA_NOTES>"
local NOTE_TAG = "@@MISHA_NOTE"

local COL_TEXT_DONE = 0x9AA0A8FF
local COL_TC = 0x82CACFFF        -- timecode link (sky blue)
local COL_TC_DONE = 0x788AA7FF   -- timecode link on a done note
local COL_ADD_BUTTON = 0x2F6B80FF -- "+ Add note" button
local COL_CHECKMARK = 0x4A94ADFF  -- checkmark: a bit brighter than the add button
local COL_BORDER = 0x3B3F46FF      -- visible note-card border
local COL_BORDER_DONE = 0x282B30FF -- darker border for completed notes
local COL_BORDER_CLEAR = 0x3B3F4600 -- same colour, alpha 0 (notes-list frame)
-- Progress bar / counter gradient: blue accent at 0% to green at 100%,
-- so the colour stays inside the existing theme palette.
local COL_PROGRESS_FROM = "4A9BC0"
local COL_PROGRESS_TO = "82C97B"

local PALETTE = {
    { name = "Red",    rgb = "8A3B3B" },
    { name = "Orange", rgb = "8A5A2B" },
    { name = "Amber",  rgb = "85702A" },
    { name = "Green",  rgb = "3E6B3A" },
    { name = "Teal",   rgb = "2A6B5E" },
    { name = "Blue",   rgb = "35557A" },
    { name = "Purple", rgb = "5A4370" },
    { name = "Pink",   rgb = "7A3B55" },
    { name = "Grey",   rgb = "555B63" },
    { name = "Dark",   rgb = "2E3238" },
}

local WIN_MAIN = reaper.ImGui_WindowFlags_NoScrollbar()
local CHILD_WIN = reaper.ImGui_WindowFlags_NoScrollbar()
    + reaper.ImGui_WindowFlags_NoScrollWithMouse()+reaper.ImGui_WindowFlags_NoMove()
local MODAL_WIN = reaper.ImGui_WindowFlags_NoCollapse()

local CF_BORDERS = 0
if reaper.ImGui_ChildFlags_Borders then
    CF_BORDERS = reaper.ImGui_ChildFlags_Borders()
elseif reaper.ImGui_ChildFlags_Border then
    CF_BORDERS = reaper.ImGui_ChildFlags_Border()
end
local CF_AUTORESIZE_Y = reaper.ImGui_ChildFlags_AutoResizeY
    and reaper.ImGui_ChildFlags_AutoResizeY() or nil
local USE_CHILD = CF_AUTORESIZE_Y ~= nil

-- ------------------------------------------------------------------
-- Small helpers
-- ------------------------------------------------------------------
local function esc_fmt(s) -- Text/TextWrapped/SetTooltip are printf-style
    return (tostring(s):gsub("%%", "%%%%"))
end

local function trim_outer(s)
    return (tostring(s):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function split_lines(s)
    s = tostring(s):gsub("\r\n", "\n"):gsub("\r", "\n")
    local lines, start = {}, 1
    while true do
        local nl = s:find("\n", start, true)
        if nl then
            lines[#lines + 1] = s:sub(start, nl - 1)
            start = nl + 1
        else
            lines[#lines + 1] = s:sub(start)
            break
        end
    end
    if #lines > 0 and lines[#lines] == "" and s:sub(-1) == "\n" then
        table.remove(lines)
    end
    return lines
end

local function hex_to_rgba(hex, alpha)
    if not hex then return nil end
    local r = tonumber(hex:sub(1, 2), 16) or 0
    local g = tonumber(hex:sub(3, 4), 16) or 0
    local b = tonumber(hex:sub(5, 6), 16) or 0
    local a = alpha or 255
    return (r << 24) | (g << 16) | (b << 8) | a
end

local function mix_hex(hex1, hex2, t) -- t: 0 = hex1, 1 = hex2
    local function comp(hex, i) return tonumber(hex:sub(i, i + 1), 16) or 0 end
    local out = {}
    for _, i in ipairs({ 1, 3, 5 }) do
        local v = math.floor(comp(hex1, i) * (1 - t) + comp(hex2, i) * t + 0.5)
        out[#out + 1] = string.format("%02X", v)
    end
    return table.concat(out)
end

local function valid_hex(h)
    if h == "-" or h == nil or h == "" then return nil end
    if h:match("^%x%x%x%x%x%x$") then return h:upper() end
    return nil
end

local function point_in(r, x, y)
    return r and x >= r.x1 and x <= r.x2 and y >= r.y1 and y <= r.y2
end

local function text_size(s)
    local w, h = reaper.ImGui_CalcTextSize(ctx, s)
    return w or 0, h or 0
end

local function text_w(s)
    return (text_size(s))
end

-- ------------------------------------------------------------------
-- Timecode parsing: 4:14 / 04:14 / 4-14 / 4.14 / h:mm:ss / fractions
-- ------------------------------------------------------------------
-- Core single-timecode parser. mode: "any" | "pair" (mm:ss) | "triple" (h:mm:ss)
-- check_prev: reject when glued to a digit/letter/./:/- on the left.
-- check_follow: reject when glued to a digit/letter/:/_/- (or ".<digit>") on
-- the right. Range parsing disables these for its two components.
local function parse_tc_core(s, pos, mode, check_prev, check_follow)
    if check_prev and pos > 1 then
        local prev = s:sub(pos - 1, pos - 1)
        if prev:match("[0-9A-Za-z%.:%-]") then return nil end
    end
    local sub = s:sub(pos)

    local function follow_ok(len)
        if not check_follow then return true end
        local nxt = s:sub(pos + len, pos + len)
        if nxt == "" then return true end
        if nxt:match("[0-9A-Za-z:%_]") then return false end
        if nxt == "." then -- sentence-end period is fine, "1.2.3" is not
            return not s:sub(pos + len + 1, pos + len + 1):match("%d")
        end
        if nxt == "-" then return false end
        return true
    end

    local function frac_seconds(f)
        if not f then return 0 end
        return tonumber("0." .. f) or 0
    end

    if mode ~= "pair" then
        -- h:mm:ss(.frac)
        local hs, ms, ss, f = sub:match("^(%d+)[:%.%-%_](%d%d)[:%.%-%_](%d%d)%.(%d+)")
        if hs then
            local len = #hs + 1 + #ms + 1 + #ss + 1 + #f
            local hv, mv, sv = tonumber(hs), tonumber(ms), tonumber(ss)
            if hv <= 99 and mv < 60 and sv < 60 and follow_ok(len) then
                return len, hv * 3600 + mv * 60 + sv + frac_seconds(f)
            end
            return nil
        end
        local hs2, ms2, ss2 = sub:match("^(%d+)[:%.%-%_](%d%d)[:%.%-%_](%d%d)")
        if hs2 then
            local h2, m2, s2 = tonumber(hs2), tonumber(ms2), tonumber(ss2)
            local len = #hs2 + 1 + #ms2 + 1 + #ss2
            if h2 <= 99 and m2 < 60 and s2 < 60 and follow_ok(len) then
                return len, h2 * 3600 + m2 * 60 + s2
            end
            return nil -- looks like h:mm:ss but invalid; don't fall back to a pair
        end
    end

    if mode ~= "triple" then
        -- mm:ss.frac (colon form only, so "4.14.5" stays a version string)
        local a, b, f2 = sub:match("^(%d+):(%d%d)%.(%d+)")
        if a then
            local len = #a + 1 + #b + 1 + #f2
            local secv = tonumber(b)
            if secv < 60 and follow_ok(len) then
                return len, tonumber(a) * 60 + secv + frac_seconds(f2)
            end
            return nil
        end

        -- mm:ss with :, ., - or _
        local a2, b2 = sub:match("^(%d+)[:%.%-%_](%d%d)")
        if a2 then
            local len = #a2 + 1 + #b2
            local secv = tonumber(b2)
            if secv < 60 and follow_ok(len) then
                return len, tonumber(a2) * 60 + secv
            end
        end
    end
    return nil
end

-- After a first timecode at p0, try "- <second tc>" (dash may be -, en-dash
-- or em-dash, optionally surrounded by spaces). Returns tail length, sec2.
local function parse_range_tail(s, p0)
    local p = p0
    while s:sub(p, p) == " " or s:sub(p, p) == "\t" do p = p + 1 end
    local dash_len = 0
    if s:sub(p, p) == "-" then
        dash_len = 1
    elseif s:sub(p, p + 2) == "\226\128\147" -- en dash
        or s:sub(p, p + 2) == "\226\128\148" then -- em dash
        dash_len = 3
    end
    if dash_len == 0 then return nil end
    local q = p + dash_len
    while s:sub(q, q) == " " or s:sub(q, q) == "\t" do q = q + 1 end
    local l2, s2 = parse_tc_core(s, q, "any", false, true)
    if not l2 then return nil end
    return (q + l2) - p0, s2
end

-- Full timecode match at pos. A range (14.00-14-35 / 14:00 - 14:35 /
-- 1:00:00-1:05:00) is NOT merged into one token: only its first component
-- is returned here, so the dash stays plain text and the second component
-- tokenizes as its own separate link (each jumps to its own end).
local function parse_tc_at(s, pos)
    -- A timecode right after a dash is normally glued (dates etc.), EXCEPT
    -- as the second endpoint of a range: a complete timecode ends exactly
    -- before that dash (14.00|-14-35, 1:00:00|-1:05:00).
    local check_prev = true
    local dash_start = nil
    if pos > 1 then
        if s:sub(pos - 1, pos - 1) == "-" then
            dash_start = pos - 1
        elseif s:sub(pos - 3, pos - 1) == "\226\128\147"
            or s:sub(pos - 3, pos - 1) == "\226\128\148" then -- en/em dash
            dash_start = pos - 3
        end
    end
    if dash_start then
        for st = math.max(1, dash_start - 14), dash_start - 1 do
            for _, mode in ipairs({ "pair", "triple" }) do
                local l = parse_tc_core(s, st, mode, true, false)
                if l and st + l - 1 == dash_start - 1 then
                    check_prev = false
                end
            end
        end
    end

    for _, mode in ipairs({ "pair", "triple" }) do
        local l1, s1 = parse_tc_core(s, pos, mode, check_prev, false)
        if l1 and parse_range_tail(s, pos + l1) then
            return l1, s1
        end
    end
    return parse_tc_core(s, pos, "any", check_prev, true)
end

local function format_tc(sec)
    local s = math.floor(sec)
    local h = math.floor(s / 3600)
    local m = math.floor((s % 3600) / 60)
    local ss = s % 60
    if h > 0 then return string.format("%d:%02d:%02d", h, m, ss) end
    return string.format("%d:%02d", m, ss)
end

-- Project timeline may not start at 0:00 (e.g. START-marker projects set
-- projtimeoffs negative). Displayed time = internal time + projtimeoffs,
-- so a written timecode converts back with: internal = displayed - offset.
local function get_time_offset()
    if reaper.SNM_GetDoubleConfigVar then
        local ok, v = pcall(reaper.SNM_GetDoubleConfigVar, "projtimeoffs",0)
        if ok and type(v) == "number" then return v end
    end
    return 0
end

local function goto_time(sec)
    local internal = sec - get_time_offset()
    -- seekplay=true moves the play cursor along with the edit cursor
    if reaper.SetEditCurPos then
        reaper.SetEditCurPos(internal, true, true)
    elseif reaper.SetEditCursorPos then
        reaper.SetEditCursorPos(internal, true, true)
    elseif reaper.SetCursorPosition then
        reaper.SetCursorPosition(internal, true, true)
    end
end

-- Split note text into plain-text / timecode segments (cached per note)
local function get_segments(note)
    if note._segs_text == note.text and note._segs then return note._segs end
    local text = note.text
    local segs, plain_start, i = {}, 1, 1
    while i <= #text do
        local len, sec, sec2 = parse_tc_at(text, i)
        if len then
            if i > plain_start then
                segs[#segs + 1] = { type = "text", str = text:sub(plain_start, i - 1) }
            end
            segs[#segs + 1] = { type = "tc", str = text:sub(i, i + len - 1),
                sec = sec, sec2 = sec2 }
            i = i + len
            plain_start = i
        else
            i = i + 1
        end
    end
    if plain_start <= #text then
        segs[#segs + 1] = { type = "text", str = text:sub(plain_start) }
    end
    note._segs, note._segs_text = segs, text
    return segs
end

local function line_starts_with_timecode(line)
    local s = line:gsub("^%s+", ""):gsub("^\226\128\162%s*", ""):gsub("^[%-*]%s+", "")
    return parse_tc_at(s, 1) ~= nil
end

-- ------------------------------------------------------------------
-- Persistence via project extension state
-- ------------------------------------------------------------------
-- Same storage family as TK Workbench's Notes module: per-project data in
-- reaper.SetProjExtState/GetProjExtState instead of the native project notes
-- field. SetProjExtState marks the project dirty by itself. The data still
-- belongs to the project and is written to the .RPP only when the project is
-- saved, exactly like project notes / Workbench project notes.
local EXT_SECTION = "MISHA_NOTES"
local EXT_KEY = "PROJECT::notes"

-- Older versions stored the block inside the native project notes field.
-- On a project whose ext state is still empty, such a block is moved here
-- once and removed from the native notes; the rest of the native notes stays
-- untouched. Plain native notes (including ReaNotepad's format) are ignored.
local notes = {}          -- {text, done, col (hex|nil)}
local last_raw = nil
local next_poll = 0

local function escape_text(s)
    s = tostring(s):gsub("\\", "\\\\")
    s = s:gsub("\r\n", "\n"):gsub("\r", "\n")
    s = s:gsub("\n", "\\n"):gsub("\t", "\\t")
    return s
end

local function unescape_text(s)
    return (tostring(s):gsub("\\(.)", function(c)
        if c == "n" then return "\n" end
        if c == "t" then return "\t" end
        if c == "\\" then return "\\" end
        return "\\" .. c
    end))
end

local function extract_block(raw)
    local outside, inner = raw, nil
    while true do
        local b = outside:find(BLOCK_BEGIN, 1, true)
        if not b then break end
        local e = outside:find(BLOCK_END, b, true)
        if not e then
            if inner == nil then inner = "" end
            outside = outside:sub(1, b - 1)
            break
        end
        if inner == nil then inner = outside:sub(b + #BLOCK_BEGIN, e - 1) end
        outside = outside:sub(1, b - 1) .. outside:sub(e + #BLOCK_END)
    end
    return outside, inner
end

local function parse_block(inner)
    local list = {}
    for _, line in ipairs(split_lines(inner)) do
        local done, col, txt = line:match(
            "^" .. NOTE_TAG .. " done=(%d) col=(%S+) text=(.*)$")
        if not done then -- legacy two-color format: merge bg/chk into col
            local bg, chk
            done, bg, chk, txt = line:match(
                "^" .. NOTE_TAG .. " done=(%d) bg=(%S+) chk=(%S+) text=(.*)$")
            if done then col = valid_hex(bg) or valid_hex(chk) end
        end
        if done then
            list[#list + 1] = {
                text = unescape_text(txt),
                done = done == "1",
                col = valid_hex(col),
            }
        end
    end
    return list
end

local function read_state(proj)
    if not reaper.GetProjExtState then return "" end
    -- GetProjExtState returns two values: retval, value.
    local _, raw = reaper.GetProjExtState(proj, EXT_SECTION, EXT_KEY)
    return raw or ""
end

local function write_state(proj, raw)
    if not reaper.SetProjExtState then return false end
    reaper.SetProjExtState(proj, EXT_SECTION, EXT_KEY, raw)
    return true
end

local function serialize_notes()
    local parts = { BLOCK_BEGIN }
    for _, n in ipairs(notes) do
        parts[#parts + 1] = string.format(NOTE_TAG .. " done=%d col=%s text=%s",
            n.done and 1 or 0, n.col or "-", escape_text(n.text))
    end
    parts[#parts + 1] = BLOCK_END
    return table.concat(parts, "\n") .. "\n"
end

local function parse_state(raw)
    local _, inner = extract_block(raw)
    if inner ~= nil then
        notes = parse_block(inner)
    else
        notes = parse_block(raw)
    end
    last_raw = raw
end

local function SaveNotes()
    local raw = serialize_notes()
    local proj = reaper.EnumProjects(-1, '') or 0
    write_state(proj, raw)
    -- SetProjExtState marks the project dirty by itself; keep the explicit
    -- call so the project is still flagged on builds where it might not.
    if reaper.MarkProjectDirty then reaper.MarkProjectDirty(proj) end
    -- Remember what REAPER actually has, so the external-change poller does
    -- not mistake our own write for someone else's change.
    last_raw = read_state(proj)
    if last_raw == "" then last_raw = raw end
end

local function load_notes()
    local proj = reaper.EnumProjects(-1, '') or 0
    local raw = read_state(proj)
    if raw ~= "" then
        parse_state(raw)
        return
    end

    local native = reaper.GetSetProjectNotes(proj, false, "") or ""
    local outside, inner = extract_block(native)
    if inner == nil then
        notes = {}
        last_raw = ""
        return
    end
    notes = parse_block(inner)
    local migrated = serialize_notes()
    if write_state(proj, migrated) and read_state(proj) == migrated then
        if outside ~= native then
            reaper.GetSetProjectNotes(proj, true, outside)
        end
        if reaper.MarkProjectDirty then reaper.MarkProjectDirty(proj) end
        last_raw = migrated
    else
        -- Could not store the ext state: leave the legacy block in place so
        -- the next run can try again instead of losing the notes.
        last_raw = nil
    end
end

-- ------------------------------------------------------------------
-- Timecode markers
-- ------------------------------------------------------------------
local MARKERS_ON_KEY = "PROJECT::markers_on"
local MARKER_IDS_KEY = "PROJECT::marker_ids"
local MARKER_ID_BASE = 200
local MARKER_WORDS = 10
local MARKER_DEFAULT_COLOR = "3A8299" -- bluish, a bit brighter than "+ Add note" button
local MARKER_DONE_COLOR = "82C97B" -- green for completed notes

local markers_on = false
local note_marker_ids = {}

local function read_ext(key)
    if not reaper.GetProjExtState then return "" end
    local proj = reaper.EnumProjects(-1, '') or 0
    local _, val = reaper.GetProjExtState(proj, EXT_SECTION, key)
    return val or ""
end

local function write_ext(key, val)
    if not reaper.SetProjExtState then return end
    local proj = reaper.EnumProjects(-1, '') or 0
    reaper.SetProjExtState(proj, EXT_SECTION, key, val)
end

local function save_marker_state()
    local ids = {}
    for _, id in ipairs(note_marker_ids) do ids[#ids + 1] = tostring(id) end
    write_ext(MARKER_IDS_KEY, table.concat(ids, ","))
    write_ext(MARKERS_ON_KEY, markers_on and "1" or "0")
end

local function load_marker_state()
    markers_on = read_ext(MARKERS_ON_KEY) == "1"
    note_marker_ids = {}
    for tok in read_ext(MARKER_IDS_KEY):gmatch("%d+") do
        note_marker_ids[#note_marker_ids + 1] = tonumber(tok)
    end
end

local function hex_to_marker_color(hex)
    local r = tonumber(hex:sub(1, 2), 16) or 0
    local g = tonumber(hex:sub(3, 4), 16) or 0
    local b = tonumber(hex:sub(5, 6), 16) or 0
    if reaper.ColorToNative then
        return reaper.ColorToNative(r, g, b) | 0x1000000
    end
    return (r | (g << 8) | (b << 16)) | 0x1000000
end

-- Up to MARKER_WORDS words following a timecode, stopping at the end of
-- the line. A range's dash/second endpoint is skipped so the words after
-- the range name it. Non-ASCII words (Cyrillic etc.) count as words too.
local function extract_words_after(text, pos)
    local words = {}
    local i, n = pos, #text
    local tail_len = parse_range_tail(text, pos)
    if tail_len then i = pos + tail_len end
    while i <= n and #words < MARKER_WORDS do
        local c = text:sub(i, i)
        if c == "\n" or c == "\r" then break end
        if c == " " or c == "\t" then
            i = i + 1
        else
            local j = i
            while j <= n do
                local ch = text:sub(j, j)
                if ch == " " or ch == "\t" or ch == "\n" or ch == "\r" then
                    break
                end
                j = j + 1
            end
            local word = text:sub(i, j - 1)
            -- keep real words, skip punctuation-only tokens like a lone dash
            if word:find("[%w\128-\255]") then words[#words + 1] = word end
            i = j
        end
    end
    return table.concat(words, " ")
end

local function delete_note_markers()
    if #note_marker_ids == 0 then return end
    local proj = reaper.EnumProjects(-1, '') or 0
    local tracked = {}
    for _, id in ipairs(note_marker_ids) do tracked[id] = true end
    local to_delete = {}
    local total = reaper.CountProjectMarkers(proj) or 0
    for i = 0, total - 1 do
        local _, isrgn, pos, rgnend, name, idx = reaper.EnumProjectMarkers3(proj, i)
        if idx and tracked[idx] and not isrgn then
            to_delete[#to_delete + 1] = idx
        end
    end
    for _, idx in ipairs(to_delete) do
        reaper.DeleteProjectMarker(proj, idx, false)
    end
    note_marker_ids = {}
    if reaper.UpdateArrange then reaper.UpdateArrange() end
end

local function create_note_markers()
    local proj = reaper.EnumProjects(-1, '') or 0
    local max_id = 0
    local total = reaper.CountProjectMarkers(proj) or 0
    for i = 0, total - 1 do
        local _, isrgn, pos, rgnend, name, idx = reaper.EnumProjectMarkers3(proj, i)
        if idx and idx > max_id then max_id = idx end
    end
    local next_id = math.max(MARKER_ID_BASE, max_id + 1)
    local ids = {}
    for _, note in ipairs(notes) do
        local text = note.text or ""
        local color
        if note.done then
            color = hex_to_marker_color(MARKER_DONE_COLOR)
        elseif note.col then
            color = hex_to_marker_color(note.col)
        else
            color = hex_to_marker_color(MARKER_DEFAULT_COLOR)
        end
        local i, n = 1, #text
        while i <= n do
            local len, sec = parse_tc_at(text, i)
            if len then
                local name = extract_words_after(text, i + len)
                local pos = sec - get_time_offset()
                local want = next_id
                next_id = next_id + 1
                local ret = reaper.AddProjectMarker2(
                    proj, false, pos, 0, name, want, color, 0)
                local id = (type(ret) == "number" and ret > 0) and ret or want
                ids[#ids + 1] = id
                i = i + len
            else
                i = i + 1
            end
        end
    end
    note_marker_ids = ids
    if reaper.UpdateArrange then reaper.UpdateArrange() end
end

local function set_markers_enabled(on)
    if on then
        delete_note_markers()
        create_note_markers()
    else
        delete_note_markers()
    end
    markers_on = on
    save_marker_state()
end

-- Rebuild the note markers while the checkbox is on (note done state,
-- colors or text may have changed).
local function refresh_note_markers()
    if not markers_on then return end
    delete_note_markers()
    create_note_markers()
    save_marker_state()
end

-- ------------------------------------------------------------------
-- UI state
-- ------------------------------------------------------------------
local edit_idx = nil        -- index of note being edited (nil = none)
local edit_buf = ""
local edit_original = nil   -- text before editing (cancel restores it)
local edit_is_new = false
local edit_focus_pending = false
local last_edit_save = 0    -- throttled autosave while typing

local ctx_note = nil        -- note index the context popup belongs to
local pending_delete = nil
local scroll_bottom = false

local import_open = false
local import_requested = false
local import_modal_open = true
local import_text = ""
local import_dividers = {}  -- set: line index -> true (split BEFORE that line)
local import_replace = false

local frame_mx, frame_my = -1, -1
local frame_counter = 0 -- guards against stale hit-rects of culled notes

-- Note drag-to-reorder state. drag_armed is a press that has not moved far
-- enough yet (so plain clicks and double-clicks stay untouched); drag_note
-- is the note object being dragged after the threshold. The drop fields
-- describe the insertion line shown on the current frame.
local DRAG_THRESHOLD = 4
local drag_armed = nil       -- { note, x, y }
local drag_note = nil        -- note object being dragged
local drag_drop_before = nil -- insert before this index (1..#notes+1)
local drag_drop_y = nil
local drag_drop_x1, drag_drop_x2 = nil, nil

local function cancel_note_drag()
    drag_armed, drag_note, drag_drop_before = nil, nil, nil
    drag_drop_y, drag_drop_x1, drag_drop_x2 = nil, nil, nil
end

local function index_of_note(obj)
    for i, n in ipairs(notes) do if n == obj then return i end end
    return nil
end

local function finish_edit(save)
    if not edit_idx then return end
    local n = notes[edit_idx]
    if n then
        if save then
            n.text = trim_outer(edit_buf)
        else
            n.text = edit_original or n.text -- undo throttled autosaves
        end
        n._segs_text, n._lt_text = nil, nil
        if n.text:match("^%s*$") then table.remove(notes, edit_idx) end
    end
    edit_idx, edit_buf, edit_is_new, edit_original = nil, "", false, nil
    SaveNotes()
end

local function start_edit(i)
    cancel_note_drag()
    local target = notes[i]
    if not target then return end
    if edit_idx == i then return end
    if edit_idx then
        finish_edit(true)
        i = index_of_note(target)
        if not i then return end
    end
    edit_idx = i
    edit_buf = target.text
    edit_original = target.text
    edit_is_new = false
    edit_focus_pending = true
    last_edit_save = 0
end

local function add_note()
    if edit_idx then finish_edit(true) end
    notes[#notes + 1] = { text = "", done = false }
    edit_idx = #notes
    edit_buf, edit_original = "", ""
    edit_is_new, edit_focus_pending = true, true
    last_edit_save = 0
    scroll_bottom = true
    SaveNotes() -- persist immediately, even before any text is typed
end

local function delete_all_notes()
    if edit_idx then finish_edit(true) end
    notes = {}
    edit_idx, edit_buf, edit_is_new, edit_original = nil, "", false, nil
    edit_focus_pending, last_edit_save = false, 0
    ctx_note, pending_delete = nil, nil
    cancel_note_drag()
    SaveNotes()
end

local function delete_completed_notes()
    if edit_idx then finish_edit(true) end
    local kept = {}
    for _, n in ipairs(notes) do
        if not n.done then kept[#kept + 1] = n end
    end
    notes = kept
    ctx_note, pending_delete = nil, nil
    cancel_note_drag()
    SaveNotes()
end

local function poll_external()
    if edit_idx or import_open or drag_armed or drag_note then return end
    local now = reaper.time_precise()
    if now < next_poll then return end
    next_poll = now + 0.5
    local proj = reaper.EnumProjects(-1, '') or 0
    local raw = read_state(proj)
    -- Ignore an empty ext state: it means "not written yet" (the first save
    -- has not happened) rather than "notes were deleted".
    if raw ~= "" and raw ~= last_raw then parse_state(raw) end
end

-- ------------------------------------------------------------------
-- Theme (pushed every frame, popped after End)
-- ------------------------------------------------------------------
local theme_cols, theme_vars = 0, 0

local function push_col(col, val)
    reaper.ImGui_PushStyleColor(ctx, col, val)
    theme_cols = theme_cols + 1
end

local function push_var(var, a, b)
    if b ~= nil then
        reaper.ImGui_PushStyleVar(ctx, var, a, b)
    else
        reaper.ImGui_PushStyleVar(ctx, var, a)
    end
    theme_vars = theme_vars + 1
end

local function push_theme()
    theme_cols, theme_vars = 0, 0
    push_col(reaper.ImGui_Col_WindowBg(), 0x1F2125FF)
    push_col(reaper.ImGui_Col_ChildBg(), 0x1F2125FF)
    push_col(reaper.ImGui_Col_PopupBg(), 0x26292EFF)
    push_col(reaper.ImGui_Col_Border(), COL_BORDER)
    push_col(reaper.ImGui_Col_FrameBg(), 0x2C2F35FF)
    push_col(reaper.ImGui_Col_FrameBgHovered(), 0x34383FFF)
    push_col(reaper.ImGui_Col_FrameBgActive(), 0x3B4049FF)
    push_col(reaper.ImGui_Col_Button(), 0x30343BFF)
    push_col(reaper.ImGui_Col_ButtonHovered(), 0x3C424BFF)
    push_col(reaper.ImGui_Col_ButtonActive(), 0x474F5AFF)
    push_col(reaper.ImGui_Col_Header(), 0x30343BFF)
    push_col(reaper.ImGui_Col_HeaderHovered(), 0x3C424BFF)
    push_col(reaper.ImGui_Col_HeaderActive(), 0x474F5AFF)
    push_col(reaper.ImGui_Col_Separator(), 0x3B3F46FF)
    push_col(reaper.ImGui_Col_ScrollbarGrab(), 0x454B54FF)
    push_col(reaper.ImGui_Col_ScrollbarGrabHovered(), 0x59616CFF)
    push_col(reaper.ImGui_Col_ScrollbarGrabActive(), 0x6B7480FF)
    push_col(reaper.ImGui_Col_CheckMark(), COL_CHECKMARK)
    push_col(reaper.ImGui_Col_Text(), 0xE9EAEDFF)
    push_col(reaper.ImGui_Col_TextDisabled(), 0x8B9099FF)
    push_col(reaper.ImGui_Col_TitleBg(), 0x26292EFF)
    push_col(reaper.ImGui_Col_TitleBgActive(), 0x2E3238FF)

    push_var(reaper.ImGui_StyleVar_WindowPadding(), 12, 10)
    push_var(reaper.ImGui_StyleVar_FramePadding(), 7, 4)
    push_var(reaper.ImGui_StyleVar_ItemSpacing(), 8, 6)
    push_var(reaper.ImGui_StyleVar_ItemInnerSpacing(), 5, 4)
    push_var(reaper.ImGui_StyleVar_WindowRounding(), 8)
    push_var(reaper.ImGui_StyleVar_ChildRounding(), 6)
    push_var(reaper.ImGui_StyleVar_PopupRounding(), 8)
    push_var(reaper.ImGui_StyleVar_FrameRounding(), 6)
    push_var(reaper.ImGui_StyleVar_ScrollbarRounding(), 6)
    push_var(reaper.ImGui_StyleVar_TabRounding(), 6)
    push_var(reaper.ImGui_StyleVar_WindowBorderSize(), 1)
    push_var(reaper.ImGui_StyleVar_ChildBorderSize(), 1)
    push_var(reaper.ImGui_StyleVar_PopupBorderSize(), 1)
    push_var(reaper.ImGui_StyleVar_ScrollbarSize(), 10)
end

local function pop_theme()
    if theme_cols > 0 then reaper.ImGui_PopStyleColor(ctx, theme_cols) end
    if theme_vars > 0 then reaper.ImGui_PopStyleVar(ctx, theme_vars) end
    theme_cols, theme_vars = 0, 0
end

-- ------------------------------------------------------------------
-- Note rendering
-- ------------------------------------------------------------------
local function checkbox_bg(note, hovered)
    if note.col then
        return hex_to_rgba(
            mix_hex(note.col, "000000", hovered and 0.50 or 0.62), 255)
    end
    return hovered and 0x23262CFF or 0x1B1D21FF
end

local function note_bg(note, hovered)
    if note.done then
        -- completed notes use the same background as their checkbox frame
        return checkbox_bg(note, hovered)
    end
    if note.col then
        -- darkened, muted tint of the chosen color so light text stays readable
        local c = mix_hex(note.col, "14161A", 0.62)
        if hovered then c = mix_hex(c, "FFFFFF", 0.07) end
        return hex_to_rgba(c, 255)
    end
    if hovered then return 0x2B2E34FF end
    return 0x272A30FF
end

local function draw_edit_widget(i, note)
    local aw = reaper.ImGui_GetContentRegionAvail(ctx)
    if edit_focus_pending then
        reaper.ImGui_SetKeyboardFocusHere(ctx, 0)
        edit_focus_pending = false
    end
    local line_h = reaper.ImGui_GetTextLineHeight(ctx)
    local _, th = reaper.ImGui_CalcTextSize(
        ctx, edit_buf, nil, nil, false, math.max(aw - 14, 50))
    local h = math.max(th + 10, line_h * 2 + 8)
    h = math.min(h, line_h * 9 + 10)

    local changed, nb = reaper.ImGui_InputTextMultiline(ctx, "##edit", edit_buf, aw, h)
    if changed then
        edit_buf = nb
        -- throttled autosave into project ext state while typing; Cancel
        -- restores edit_original, so this can never lose the old text
        local now = reaper.time_precise()
        if now - last_edit_save >= 0.75 and edit_idx and notes[edit_idx] then
            notes[edit_idx].text = edit_buf
            SaveNotes()
            last_edit_save = now
        end
    end

    local aw2 = reaper.ImGui_GetContentRegionAvail(ctx)
    local line_h2 = reaper.ImGui_GetTextLineHeight(ctx)
    local btn_h = math.max(24, math.ceil(line_h2 + 10))
    local done_w = math.max(72, math.ceil(text_w("Done")) + 24)
    local cancel_w = math.max(72, math.ceil(text_w("Cancel")) + 24)
    local hint = "Enter = new line"
    local hint_w = text_w(hint)
    local row_w = done_w + 6 + cancel_w + 8 + hint_w
    reaper.ImGui_Dummy(ctx, math.max(0, aw2 - row_w), 1)
    reaper.ImGui_SameLine(ctx, 0, 0)
    if reaper.ImGui_Button(ctx, "Done##done_btn", done_w, btn_h) then
        finish_edit(true)
        return
    end
    reaper.ImGui_SameLine(ctx, 0, 6)
    if reaper.ImGui_Button(ctx, "Cancel##cancel_btn", cancel_w, btn_h) then
        finish_edit(false)
        return
    end
    reaper.ImGui_SameLine(ctx, 0, 8)
    reaper.ImGui_TextDisabled(ctx, hint)
end

-- Layout tokens for browser-like inline flow: words and timecodes in
-- reading order, each remembering whether whitespace/a newline precedes it.
local function tokenize_layout(note)
    if note._lt_text == note.text and note._lt then return note._lt end
    local text = note.text
    local tokens = {}
    local pending_space, pending_nl = false, 0
    local function push(tok)
        tok.space_before = pending_space
        tok.newlines_before = pending_nl
        pending_space, pending_nl = false, 0
        tokens[#tokens + 1] = tok
    end
    local i = 1
    while i <= #text do
        local c = text:sub(i, i)
        if c == "\n" then
            pending_nl = pending_nl + 1
            pending_space = false
            i = i + 1
        elseif c == " " or c == "\t" then
            pending_space = true
            i = i + 1
        else
            local len, sec, sec2 = parse_tc_at(text, i)
            if len then
                push({ type = "tc", str = text:sub(i, i + len - 1),
                    sec = sec, sec2 = sec2 })
                i = i + len
            else
                local j = i
                while j <= #text do
                    local ch = text:sub(j, j)
                    if ch == " " or ch == "\t" or ch == "\n" then break end
                    if parse_tc_at(text, j) then break end
                    j = j + 1
                end
                if j == i then j = i + 1 end -- safety, should not happen
                push({ type = "word", str = text:sub(i, j - 1) })
                i = j
            end
        end
    end
    note._lt, note._lt_text = tokens, text
    return tokens
end

-- Browser-like flow: words/timecodes are measured and placed one by one;
-- wrapped lines return to the text margin (not to a mid-line column).
-- Everything is drawn through the draw list at the same screen Y so words
-- and timecodes share the exact same glyph baseline (per-item ImGui
-- widgets such as buttons/invisible buttons can shift labels by a few px).
local function draw_display_text(i, note)
    note._tc = {}
    if note.text:match("^%s*$") then
        reaper.ImGui_TextDisabled(ctx, "(empty note - double-click to edit)")
        return
    end
    local text_col = note.done and COL_TEXT_DONE or 0xE9EAEDFF
    local tc_col = note.done and COL_TC_DONE or COL_TC
    local dl = reaper.ImGui_GetWindowDrawList(ctx)

    -- text block origin: cursor is just right of the checkbox, on its line
    local sx0, sy0 = reaper.ImGui_GetCursorScreenPos(ctx)
    local avail_w = reaper.ImGui_GetContentRegionAvail(ctx)
    local line_h = reaper.ImGui_GetTextLineHeightWithSpacing(ctx)
    local text_h = reaper.ImGui_GetTextLineHeight(ctx)
    local top_y = sy0 + math.max(0, (reaper.ImGui_GetFrameHeight(ctx) - text_h) / 2)
    local right_x = sx0 + avail_w
    local space_w = text_w(" ")

    local cur_x, cur_y = sx0, top_y
    local first_on_line = true
    local function newline()
        cur_y = cur_y + line_h
        cur_x = sx0
        first_on_line = true
    end

    local function place_tc(tok, place_x)
        local w, h = text_size(tok.str)
        if h <= 0 then h = text_h end
        reaper.ImGui_DrawList_AddText(dl, place_x, cur_y, tc_col, tok.str)
        local x1, y1 = place_x, cur_y
        local x2, y2 = place_x + w, cur_y + text_h
        note._tc[#note._tc + 1] = { x1 = x1, y1 = y1, x2 = x2, y2 = y2, sec = tok.sec }
        reaper.ImGui_DrawList_AddLine(dl,
            x1 + 1, y2 - 2, x2 - 1, y2 - 2, tc_col, 1.2)
        cur_x = x2
    end

    local function place_word(str, place_x)
        reaper.ImGui_DrawList_AddText(dl, place_x, cur_y, text_col, str)
        cur_x = place_x + text_w(str)
    end

    for _, tok in ipairs(tokenize_layout(note)) do
        for _ = 1, tok.newlines_before do newline() end

        if tok.type == "tc" then
            local w = text_w(tok.str)
            local adv = (tok.space_before and not first_on_line) and space_w or 0
            if not first_on_line and cur_x + adv + w > right_x + 0.5 then
                newline()
                adv = 0
            end
            place_tc(tok, cur_x + adv)
            first_on_line = false
        else
            local str = tok.str
            local adv = (tok.space_before and not first_on_line) and space_w or 0
            if not first_on_line and cur_x + adv + text_w(str) > right_x + 0.5 then
                newline()
                adv = 0
            end
            -- break a single word that is wider than a whole line
            while text_w(str) > (right_x - sx0) and #str > 1 do
                local maxw = right_x - sx0
                local k = 1
                while k < #str do
                    local nb = string.byte(str, k + 1)
                    if nb and nb >= 128 and nb < 192 then
                        k = k + 1 -- never cut inside a multi-byte character
                    elseif text_w(str:sub(1, k + 1)) <= maxw then
                        k = k + 1
                    else
                        break
                    end
                end
                if k >= #str then break end
                place_word(str:sub(1, k), cur_x)
                str = str:sub(k + 1)
                newline()
            end
            place_word(str, cur_x + adv)
            first_on_line = false
        end
    end

    -- reserve the full text-block extent (auto-height child / group bounds)
    reaper.ImGui_SetCursorScreenPos(ctx, sx0, top_y)
    reaper.ImGui_Dummy(ctx, avail_w, (cur_y - top_y) + line_h)
end

local function draw_note_body(i, note)
    -- checkbox frame uses the same helper as the note card, so a completed
    -- note's background matches this box; the visible border keeps the box
    -- readable against tinted/dark notes, and the checkmark colour comes from
    -- the theme (the "+ Add note" blue)
    local n_push = 0
    reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_FrameBg(), checkbox_bg(note, false))
    reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_FrameBgHovered(), checkbox_bg(note, true))
    n_push = 2
    reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_Border(), 0x707780FF)
    n_push = n_push + 1
    reaper.ImGui_PushStyleVar(ctx, reaper.ImGui_StyleVar_FrameBorderSize(), 1)
    local changed, val = reaper.ImGui_Checkbox(ctx, "##done", note.done)
    reaper.ImGui_PopStyleVar(ctx, 1)
    if n_push > 0 then reaper.ImGui_PopStyleColor(ctx, n_push) end
    if changed then
        note.done = val
        SaveNotes()
        refresh_note_markers()
    end
    do
        local x1, y1 = reaper.ImGui_GetItemRectMin(ctx)
        local x2, y2 = reaper.ImGui_GetItemRectMax(ctx)
        note._cb = { x1 = x1, y1 = y1, x2 = x2, y2 = y2 }
    end

    reaper.ImGui_SameLine(ctx, 0, 6)
    if edit_idx == i then
        draw_edit_widget(i, note)
    else
        draw_display_text(i, note)
    end
end

local function draw_note(i, note)
    reaper.ImGui_PushID(ctx, i)
    note._tc = nil -- refreshed by draw_display_text; also clears stale links while editing
    local hovered = point_in(note._rect, frame_mx, frame_my) or false

    local begun = true
    if USE_CHILD then
        reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_ChildBg(), note_bg(note, hovered))
        -- the list frame is transparent, so each note restores the visible
        -- border colour for its own child frame
        reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_Border(),
            note.done and COL_BORDER_DONE or COL_BORDER)
        reaper.ImGui_PushStyleVar(ctx, reaper.ImGui_StyleVar_WindowPadding(), 9, 7)
        begun = reaper.ImGui_BeginChild(ctx, "##note", 0, 0,
            CF_AUTORESIZE_Y + CF_BORDERS, CHILD_WIN)
        if begun then
            draw_note_body(i, note)
            reaper.ImGui_EndChild(ctx)
        end
        reaper.ImGui_PopStyleVar(ctx, 1)
        reaper.ImGui_PopStyleColor(ctx, 2)
    else
        -- fallback: paint last frame's rect behind the group
        if note._rect then
            local dl = reaper.ImGui_GetWindowDrawList(ctx)
            local r = note._rect
            reaper.ImGui_DrawList_AddRectFilled(dl,
                r.x1 - 2, r.y1 - 2, r.x2 + 2, r.y2 + 2, note_bg(note, hovered), 6)
            reaper.ImGui_DrawList_AddRect(dl,
                r.x1 - 2, r.y1 - 2, r.x2 + 2, r.y2 + 2,
                note.done and COL_BORDER_DONE or COL_BORDER, 6, 0, 1)
        end
        reaper.ImGui_BeginGroup(ctx)
        draw_note_body(i, note)
        reaper.ImGui_EndGroup(ctx)
    end

    if begun then
        local x1, y1 = reaper.ImGui_GetItemRectMin(ctx)
        local x2, y2 = reaper.ImGui_GetItemRectMax(ctx)
        note._rect = { x1 = x1, y1 = y1, x2 = x2, y2 = y2 }
        note._rect_frame = frame_counter
    else
        note._rect_frame = -1 -- culled this frame: ignore its stale rect
    end
    reaper.ImGui_PopID(ctx)

    if i < #notes then
        -- reaper.ImGui_Separator(ctx)
        -- reaper.ImGui_Dummy(ctx, 0, 2)
    end
end

-- mouse handling against rects captured last frame
local function on_tc_rect(note, x, y)
    if not note._tc then return false end
    for _, r in ipairs(note._tc) do if point_in(r, x, y) then return true end end
    return false
end

-- Timecodes are drawn as plain text (not as ImGui items), so clicks,
-- hover cursor and tooltip are resolved from the rects drawn this frame.
local function handle_tc_interaction()
    if import_open or drag_note then return end
    local mx, my = reaper.ImGui_GetMousePos(ctx)
    local clicked = reaper.ImGui_IsMouseClicked(
        ctx, reaper.ImGui_MouseButton_Left())
    for _, n in ipairs(notes) do
        if n._tc then
            for _, r in ipairs(n._tc) do
                if point_in(r, mx, my) then
                    if reaper.ImGui_SetMouseCursor and reaper.ImGui_MouseCursor_Hand then
                        reaper.ImGui_SetMouseCursor(ctx, reaper.ImGui_MouseCursor_Hand())
                    end
                    -- reaper.ImGui_SetTooltip(ctx, "Go to " .. format_tc(r.sec))
                    if clicked then goto_time(r.sec) end
                    return true
                end
            end
        end
    end
    return false
end

local function note_at_mouse(x, y)
    for i, n in ipairs(notes) do
        if i ~= edit_idx
            and n._rect_frame == frame_counter - 1
            and point_in(n._rect, x, y)
            and not point_in(n._cb, x, y)
            and not on_tc_rect(n, x, y) then
            return i, n
        end
    end
    return nil, nil
end

-- Work out where a drop would insert the dragged note. Only notes whose
-- rects belong to rect_frame are considered, so culled rows never become
-- invisible targets; the line falls back to the last visible row. Returns
-- the insertion index plus the screen rectangle for the indicator.
local function update_drop_target(my, rect_frame)
    if not drag_note then return end
    local drag_i = index_of_note(drag_note)
    local hit_before, hit_rect
    local last_i, last_rect
    for i, n in ipairs(notes) do
        if n ~= drag_note and n._rect_frame == rect_frame and n._rect then
            last_i, last_rect = i, n._rect
            if my < (n._rect.y1 + n._rect.y2) / 2 then
                hit_before, hit_rect = i, n._rect
                break
            end
        end
    end

    local before, line_y, line_rect
    if hit_before then
        before = hit_before
        line_y = hit_rect.y1
        line_rect = hit_rect
    elseif last_i then
        before = last_i + 1
        line_y = last_rect.y2
        line_rect = last_rect
    else
        before = drag_i or (#notes + 1)
    end

    drag_drop_before = before
    -- Dropping directly above or below the dragged note changes nothing.
    local no_change = drag_i and (before == drag_i or before == drag_i + 1)
    if no_change or not line_rect then
        drag_drop_y, drag_drop_x1, drag_drop_x2 = nil, nil, nil
    else
        drag_drop_y = line_y
        drag_drop_x1, drag_drop_x2 = line_rect.x1, line_rect.x2
    end
end

local function handle_note_mouse()
    frame_mx, frame_my = reaper.ImGui_GetMousePos(ctx)
    if import_open then
        cancel_note_drag()
        return
    end

    if reaper.ImGui_IsMouseClicked(ctx, reaper.ImGui_MouseButton_Right()) then
        for i, n in ipairs(notes) do
            if n._rect_frame == frame_counter - 1
                and point_in(n._rect, frame_mx, frame_my) then
                ctx_note = i
                reaper.ImGui_OpenPopup(ctx, "note_ctx")
                break
            end
        end
    end

    if reaper.ImGui_IsMouseDoubleClicked(ctx, reaper.ImGui_MouseButton_Left()) then
        for i, n in ipairs(notes) do
            if i ~= edit_idx
                and n._rect_frame == frame_counter - 1
                and point_in(n._rect, frame_mx, frame_my)
                and not point_in(n._cb, frame_mx, frame_my)
                and not on_tc_rect(n, frame_mx, frame_my) then
                start_edit(i)
                break
            end
        end
    end

    local left_clicked = reaper.ImGui_IsMouseClicked(
        ctx, reaper.ImGui_MouseButton_Left())
    local left_down = reaper.ImGui_IsMouseDown(
        ctx, reaper.ImGui_MouseButton_Left())
    local left_released = reaper.ImGui_IsMouseReleased(
        ctx, reaper.ImGui_MouseButton_Left())

    if drag_note then
        if index_of_note(drag_note) == nil then
            cancel_note_drag()
        elseif left_down or left_released then
            update_drop_target(frame_my, frame_counter - 1)
            if left_released or not left_down then
                local n = drag_note
                local from = index_of_note(n)
                local before = drag_drop_before or from
                if from and before ~= from and before ~= from + 1 then
                    table.remove(notes, from)
                    local to = before
                    if before > from then to = before - 1 end
                    table.insert(notes, to, n)
                    ctx_note = nil
                    SaveNotes()
                end
                cancel_note_drag()
            end
        else
            -- Mouse state was lost (window lost focus, etc.): never leave a
            -- stuck drag behind.
            cancel_note_drag()
        end
    else
        if left_clicked and not edit_idx and not ctx_note then
            local _, n = note_at_mouse(frame_mx, frame_my)
            if n then
                drag_armed = { note = n, x = frame_mx, y = frame_my }
            end
        end
        if drag_armed then
            if not left_down then
                drag_armed = nil -- plain click, not a drag
            else
                local dx = frame_mx - drag_armed.x
                local dy = frame_my - drag_armed.y
                if dx * dx + dy * dy >= DRAG_THRESHOLD * DRAG_THRESHOLD then
                    local n = drag_armed.note
                    if index_of_note(n) then
                        drag_note = n
                        drag_armed = nil
                        update_drop_target(frame_my, frame_counter - 1)
                    else
                        drag_armed = nil
                    end
                end
            end
        end
    end

    if drag_note and reaper.ImGui_SetMouseCursor
        and reaper.ImGui_MouseCursor_ResizeNS then
        reaper.ImGui_SetMouseCursor(ctx, reaper.ImGui_MouseCursor_ResizeNS())
    end
end

-- ------------------------------------------------------------------
-- Context popup: colors, edit, delete
-- ------------------------------------------------------------------
local function draw_swatch(hex, name, selected, on_pick)
    local face = hex and hex_to_rgba(hex, 255) or 0x2A2D31FF
    reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_Button(), face)
    reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_ButtonHovered(),
        hex and hex_to_rgba(mix_hex(hex, "FFFFFF", 0.18), 255) or 0x3A3E45FF)
    reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_ButtonActive(), face)
    if reaper.ImGui_Button(ctx, "##sw_" .. name:gsub("%s", "_"), 20, 20) then
        on_pick(hex)
    end
    reaper.ImGui_PopStyleColor(ctx, 3)
    local x1, y1 = reaper.ImGui_GetItemRectMin(ctx)
    local x2, y2 = reaper.ImGui_GetItemRectMax(ctx)
    if selected then
        reaper.ImGui_DrawList_AddRect(reaper.ImGui_GetWindowDrawList(ctx),
            x1 - 1, y1 - 1, x2 + 1, y2 + 1, 0xFFFFFFFF, 3, 0, 1.5)
    end
    if reaper.ImGui_IsItemHovered(ctx) then
        reaper.ImGui_SetTooltip(ctx, selected and (name .. " (current)") or name)
    end
end

local function draw_palette(current, on_pick)
    local in_row = 0
    local function swatch(hex, name, selected)
        if in_row > 0 then reaper.ImGui_SameLine(ctx, 0, 4) end
        draw_swatch(hex, name, selected, on_pick)
        in_row = in_row + 1
        if in_row >= 6 then in_row = 0 end
    end
    swatch(nil, "Default", current == nil)
    for _, p in ipairs(PALETTE) do
        swatch(p.rgb, p.name, current == p.rgb)
    end
end

local function draw_note_context_popup()
    if not ctx_note then return end
    local note = notes[ctx_note]
    if not note then
        ctx_note = nil
        return
    end

    if reaper.ImGui_BeginPopup(ctx, "note_ctx") then
        local i = ctx_note
        -- reaper.ImGui_TextDisabled(ctx, "Color (note + checkbox)")
        draw_palette(note.col, function(hex)
            note.col = hex
            SaveNotes()
            refresh_note_markers()
        end)
        -- reaper.ImGui_Separator(ctx)

        if i ~= edit_idx and reaper.ImGui_MenuItem(ctx, "Edit note") then
            start_edit(i)
            reaper.ImGui_CloseCurrentPopup(ctx)
        end
        if reaper.ImGui_MenuItem(ctx, "Reset color") then
            note.col = nil
            SaveNotes()
            refresh_note_markers()
            reaper.ImGui_CloseCurrentPopup(ctx)
        end
        reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_Text(), 0xE06C60FF)
        local del = reaper.ImGui_MenuItem(ctx, "Delete note")
        reaper.ImGui_PopStyleColor(ctx, 1)
        if del then
            pending_delete = i
            reaper.ImGui_CloseCurrentPopup(ctx)
        end
        reaper.ImGui_EndPopup(ctx)
    else
        ctx_note = nil
    end
end

-- ------------------------------------------------------------------
-- Bulk import popup
-- ------------------------------------------------------------------
local function apply_preset(mode, lines)
    import_dividers = {}
    for i = 2, #lines do
        local line, prev = lines[i], lines[i - 1]
        local is_blank = line:match("^%s*$") ~= nil
        local prev_blank = prev:match("^%s*$") ~= nil
        local tc_start = line_starts_with_timecode(line)
        local bullet_start = line:match("^%s*[%-%*]%s") ~= nil
            or line:match("^%s*%d+[%.%)]%s") ~= nil
        local take = false
        if mode == "auto" then
            take = tc_start
                or (prev_blank and not is_blank)
                or (bullet_start and not prev_blank and not is_blank)
        elseif mode == "blank" then
            take = prev_blank and not is_blank
        elseif mode == "timecode" then
            take = tc_start
        elseif mode == "everyline" then
            take = not is_blank
        end
        if take then import_dividers[i] = true end
    end
end

local function build_chunks(lines, dividers)
    local chunks, cur = {}, {}
    local function flush()
        local a, b = 1, #cur
        while a <= b and cur[a]:match("^%s*$") do a = a + 1 end
        while b >= a and cur[b]:match("^%s*$") do b = b - 1 end
        if a <= b then
            chunks[#chunks + 1] = trim_outer(table.concat(cur, "\n", a, b))
        end
        cur = {}
    end
    for i, line in ipairs(lines) do
        if dividers[i] and i > 1 then flush() end
        cur[#cur + 1] = line
    end
    flush()
    return chunks
end

local function draw_import_popup()
    if not import_open then return end
    if import_requested then
        reaper.ImGui_OpenPopup(ctx, "import_popup")
        import_requested = false
        import_modal_open = true
    end
    reaper.ImGui_SetNextWindowSize(ctx, 640, 540, reaper.ImGui_Cond_Appearing())
    local opened, want_open = reaper.ImGui_BeginPopupModal(
        ctx, "import_popup", import_modal_open, MODAL_WIN)
    if want_open ~= nil then import_modal_open = want_open end
    if not import_modal_open then import_open = false end
    if not opened then return end

    local lines = split_lines(import_text)
    for k in pairs(import_dividers) do
        if k > #lines then import_dividers[k] = nil end
    end

    reaper.ImGui_TextWrapped(ctx, esc_fmt(
        "Paste or type text below, then set where notes split. "
        .. "Click [+] on a line to start a new note there; "
        .. "click a divider line to remove it."))
    reaper.ImGui_Dummy(ctx, 0, 4)

    local aw = reaper.ImGui_GetContentRegionAvail(ctx)
    local was_empty = import_text == ""
    local changed, nb = reaper.ImGui_InputTextMultiline(
        ctx, "##import_text", import_text, aw, 110)
    if changed then
        import_text = nb
        if was_empty and nb:match("%S") then
            apply_preset("auto", split_lines(nb))
        end
    end

    -- reaper.ImGui_Separator(ctx)
    local presets = {
        { "Auto", "auto" }, { "Blank lines", "blank" },
        { "Timecode lines", "timecode" }, { "Every line", "everyline" },
        { "None", "none" },
    }
    for pi, p in ipairs(presets) do
        if pi > 1 then reaper.ImGui_SameLine(ctx, 0, 4) end
        if reaper.ImGui_SmallButton(ctx, p[1] .. "##preset_" .. p[2]) then
            apply_preset(p[2], lines)
        end
    end
    reaper.ImGui_Dummy(ctx, 0, 4)

    local chunks = build_chunks(lines, import_dividers)
    reaper.ImGui_TextDisabled(ctx, "Preview - " .. #chunks .. " note(s)")

    if reaper.ImGui_BeginChild(ctx, "##import_preview", 0, -46, CF_BORDERS) then
        for i, line in ipairs(lines) do
            reaper.ImGui_PushID(ctx, i)
            if import_dividers[i] and i > 1 then
                -- Pastel dark blue (the palette's Blue) instead of a
                -- transparent bar, so the split line reads as a button.
                reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_Button(), 0x35557AFF)
                reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_ButtonHovered(), 0x4A6E95FF)
                reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_ButtonActive(), 0x5A81AAFF)
                local dw = reaper.ImGui_GetContentRegionAvail(ctx)
                -- smaller label font so it is no longer clipped vertically
                local small_pushed = false
                if ui_font and reaper.ImGui_PushFont then
                    reaper.ImGui_PushFont(ctx, ui_font, FONT_SIZE_SMALL)
                    small_pushed = true
                end
                local div_h = math.max(18,
                    math.ceil(reaper.ImGui_GetTextLineHeight(ctx) + 6))
                if reaper.ImGui_Button(ctx,
                    "- - - split here - click to remove - - -##div", dw, div_h) then
                    import_dividers[i] = nil
                end
                if small_pushed then reaper.ImGui_PopFont(ctx) end
                reaper.ImGui_PopStyleColor(ctx, 3)
            end
            local has_div = import_dividers[i] and i > 1
            if reaper.ImGui_SmallButton(ctx, (has_div and "-" or "+") .. "##tog") then
                if i > 1 then
                    if has_div then import_dividers[i] = nil
                    else import_dividers[i] = true end
                end
            end
            if reaper.ImGui_IsItemHovered(ctx) then
                reaper.ImGui_SetTooltip(ctx, i == 1 and "First line"
                    or (has_div and "Remove split before this line"
                        or "Split before this line (start a new note here)"))
            end
            reaper.ImGui_SameLine(ctx, 0, 6)
            if line:match("^%s*$") then
                reaper.ImGui_TextDisabled(ctx, "(" .. i .. ") (blank)")
            else
                reaper.ImGui_TextWrapped(ctx, esc_fmt(i .. ".  " .. line))
            end
            reaper.ImGui_PopID(ctx)
        end
        reaper.ImGui_EndChild(ctx)
    end

    local r_changed, r_val = reaper.ImGui_Checkbox(
        ctx, "Replace existing notes", import_replace)
    if r_changed then import_replace = r_val end
    reaper.ImGui_SameLine(ctx, 0, 8)

    local aw2 = reaper.ImGui_GetContentRegionAvail(ctx)
    reaper.ImGui_Dummy(ctx, math.max(0, aw2 - 190), 1)
    reaper.ImGui_SameLine(ctx, 0, 0)
    if reaper.ImGui_Button(ctx, "Cancel##imp_cancel", 80, 24) then
        import_open = false
        reaper.ImGui_CloseCurrentPopup(ctx)
    end
    reaper.ImGui_SameLine(ctx, 0, 8)
    if #chunks == 0 then
        reaper.ImGui_PushStyleVar(ctx, reaper.ImGui_StyleVar_Alpha(), 0.45)
    end
    if reaper.ImGui_Button(ctx, "Import##imp_ok", 100, 24) and #chunks > 0 then
        if edit_idx then finish_edit(true) end
        if import_replace then notes = {} end
        for _, t in ipairs(chunks) do
            notes[#notes + 1] = { text = t, done = false }
        end
        SaveNotes()
        import_text, import_dividers, import_replace = "", {}, false
        import_open = false
        scroll_bottom = true
        reaper.ImGui_CloseCurrentPopup(ctx)
    end
    if #chunks == 0 then reaper.ImGui_PopStyleVar(ctx, 1) end

    reaper.ImGui_EndPopup(ctx)
end

-- ------------------------------------------------------------------
-- Main loop
-- ------------------------------------------------------------------
local function loop()
    frame_counter = frame_counter + 1
    poll_external()
    local font_pushed = false
    if ui_font and reaper.ImGui_PushFont then
        reaper.ImGui_PushFont(ctx, ui_font, FONT_SIZE)
        font_pushed = true
    end
    push_theme()
    reaper.ImGui_SetNextWindowSize(ctx, 520, 480, reaper.ImGui_Cond_FirstUseEver())

    local visible, open = reaper.ImGui_Begin(ctx, "Notes", true, WIN_MAIN)
    if visible then
        handle_note_mouse()
        draw_note_context_popup()

        -- header: import button (left), progress counter (right)
        if reaper.ImGui_Button(ctx, "Import bulk text...") then
            import_open, import_requested, import_modal_open = true, true, true
        end
        reaper.ImGui_SameLine(ctx, 0, 6)
        if reaper.ImGui_SmallButton(ctx, ":::##notes_more") then
            reaper.ImGui_OpenPopup(ctx, "notes_more")
        end
        if reaper.ImGui_IsItemHovered(ctx) then
            reaper.ImGui_SetTooltip(ctx, "More actions")
        end
        reaper.ImGui_SameLine(ctx, 0, 8)
        local m_changed, m_val = reaper.ImGui_Checkbox(
            ctx, "Markers##note_markers", markers_on)
        if m_changed then set_markers_enabled(m_val) end
        if reaper.ImGui_IsItemHovered(ctx) then
            reaper.ImGui_SetTooltip(ctx,
                "Create markers for all timecodes in the notes\n"
                .. "Uncheck to delete note markers")
        end
        if reaper.ImGui_BeginPopup(ctx, "notes_more") then
            if reaper.ImGui_MenuItem(ctx, "Delete all notes") then
                delete_all_notes()
                reaper.ImGui_CloseCurrentPopup(ctx)
            end
            if reaper.ImGui_MenuItem(ctx, "Delete completed notes") then
                delete_completed_notes()
                reaper.ImGui_CloseCurrentPopup(ctx)
            end
            reaper.ImGui_EndPopup(ctx)
        end
        local done_count, total_count = 0, #notes
        for _, n in ipairs(notes) do if n.done then done_count = done_count + 1 end end
        local progress_frac = total_count > 0 and (done_count / total_count) or 0
        local progress_col = hex_to_rgba(
            mix_hex(COL_PROGRESS_FROM, COL_PROGRESS_TO, progress_frac), 255)
        local count_label = done_count .. "/" .. total_count
        local tw = reaper.ImGui_CalcTextSize(ctx, count_label)
        reaper.ImGui_SameLine(ctx, 0, 0)
        -- Measure after SameLine: only the space left of the import button
        -- up to the right edge is available for the right-aligned counter.
        local haw = reaper.ImGui_GetContentRegionAvail(ctx)
        reaper.ImGui_Dummy(ctx, math.max(0, haw - tw), 1)
        reaper.ImGui_SameLine(ctx, 0, 0)
        reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_Text(), progress_col)
        reaper.ImGui_Text(ctx, count_label)
        reaper.ImGui_PopStyleColor(ctx, 1)

        -- narrow progress bar right above the notes list: width grows from
        -- left to right with the done share, colour follows the same
        -- blue -> green gradient as the counter
        do
            local bar_w = reaper.ImGui_GetContentRegionAvail(ctx)
            local bar_h = 5
            local bx, by = reaper.ImGui_GetCursorScreenPos(ctx)
            local dl = reaper.ImGui_GetWindowDrawList(ctx)
            local rounding = bar_h / 2
            reaper.ImGui_DrawList_AddRectFilled(dl,
                bx, by, bx + bar_w, by + bar_h, 0x2C2F35FF, rounding)
            if progress_frac > 0 then
                reaper.ImGui_DrawList_AddRectFilled(dl,
                    bx, by, bx + bar_w * progress_frac, by + bar_h,
                    progress_col, rounding)
            end
            reaper.ImGui_DrawList_AddRect(dl,
                bx, by, bx + bar_w, by + bar_h, 0x3B3F46FF, rounding, 0, 1)
            reaper.ImGui_Dummy(ctx, bar_w, bar_h + 4)
        end

        -- notes list: drop horizontal padding so note cards sit flush against
        -- the list border (vertical padding stays). Empty-state text keeps the
        -- normal padding so it does not touch the border.
        local flush_notes = #notes > 0
        if flush_notes then
            reaper.ImGui_PushStyleVar(ctx, reaper.ImGui_StyleVar_WindowPadding(), 3, 10)
        end
        -- transparent notes-list frame; note children restore the visible
        -- border colour above so only the outer list border disappears
        reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_Border(), COL_BORDER_CLEAR)
        local notes_visible = reaper.ImGui_BeginChild(
            ctx, "##notes_list", 0, -42, CF_BORDERS)
        if flush_notes then reaper.ImGui_PopStyleVar(ctx, 1) end
        if notes_visible then
            -- auto-scroll while a note is dragged near the list edges
            if drag_note and reaper.ImGui_GetScrollY and reaper.ImGui_SetScrollY then
                local _, list_top = reaper.ImGui_GetCursorScreenPos(ctx)
                local _, list_h = reaper.ImGui_GetContentRegionAvail(ctx)
                local list_bottom = list_top + list_h
                local _, my = reaper.ImGui_GetMousePos(ctx)
                local edge = 26
                if my >= list_top and my <= list_bottom then
                    local sy = reaper.ImGui_GetScrollY(ctx)
                    if my < list_top + edge then
                        local t = (list_top + edge - my) / edge
                        reaper.ImGui_SetScrollY(ctx, math.max(0, sy - (2 + t * 10)))
                    elseif my > list_bottom - edge then
                        local t = (my - (list_bottom - edge)) / edge
                        reaper.ImGui_SetScrollY(ctx, sy + 2 + t * 10)
                    end
                end
            end
            if #notes == 0 then
                reaper.ImGui_TextDisabled(ctx, esc_fmt(
                    "No notes yet."))
                reaper.ImGui_Dummy(ctx, 0, 4)
                reaper.ImGui_TextDisabled(ctx, esc_fmt(
                    "Tip: double-click a note to edit it. "
                    .. "\n" .. "Timecodes like 4:14 are clickable."))
            end
            -- manual index: finishing an emptied note removes it mid-draw
            local idx = 1
            while idx <= #notes do
                local before = #notes
                draw_note(idx, notes[idx])
                if #notes >= before then idx = idx + 1 end
            end
            -- Use this frame's rects (after any auto-scroll) for the drop line.
            if drag_note then
                update_drop_target(frame_my, frame_counter)
                if drag_drop_y then
                    local dl = reaper.ImGui_GetWindowDrawList(ctx)
                    local col = hex_to_rgba(COL_PROGRESS_FROM, 255)
                    reaper.ImGui_DrawList_AddRectFilled(dl,
                        drag_drop_x1, drag_drop_y - 1,
                        drag_drop_x2, drag_drop_y + 1, col, 1)
                end
            end
            if scroll_bottom then
                if reaper.ImGui_SetScrollHereY then
                    reaper.ImGui_SetScrollHereY(ctx, 1.0)
                end
                scroll_bottom = false
            end
            reaper.ImGui_EndChild(ctx)
        end
        reaper.ImGui_PopStyleColor(ctx, 1)

        handle_tc_interaction()

        if pending_delete then
            local pd = pending_delete
            pending_delete, ctx_note = nil, nil
            if edit_idx == pd then
                edit_idx, edit_buf, edit_is_new, edit_original = nil, "", false, nil
            elseif edit_idx and edit_idx > pd then
                edit_idx = edit_idx - 1
            end
            table.remove(notes, pd)
            SaveNotes()
        end

        -- footer: centered + button
        -- reaper.ImGui_Separator(ctx)
        local faw = reaper.ImGui_GetContentRegionAvail(ctx)
        local add_w = math.max(150, math.ceil(text_w("+ Add note")) + 32)
        local add_h = math.max(28, math.ceil(reaper.ImGui_GetTextLineHeight(ctx) + 12))
        reaper.ImGui_Dummy(ctx, math.max(0, (faw - add_w) / 2), 1)
        reaper.ImGui_SameLine(ctx, 0, 0)
        reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_Button(), COL_ADD_BUTTON)
        reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_ButtonHovered(), 0x3A8299FF)
        reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_ButtonActive(), 0x478FA6FF)
        if reaper.ImGui_Button(ctx, "+ Add note##add_note", add_w, add_h) then
            add_note()
        end
        reaper.ImGui_PopStyleColor(ctx, 3)
        if reaper.ImGui_IsItemHovered(ctx) then
            reaper.ImGui_SetTooltip(ctx, "Add a new note")
        end

        draw_import_popup()
        reaper.ImGui_End(ctx)
    end

    pop_theme()
    if font_pushed then reaper.ImGui_PopFont(ctx) end
    -- closing the window mid-edit still saves the note text
    if not open and edit_idx then finish_edit(true) end
    if open then reaper.defer(loop) end
end

load_notes()
load_marker_state()
loop()
