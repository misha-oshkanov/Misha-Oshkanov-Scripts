-- @description Insert or move START and END markers
-- @author Misha Oshkanov
-- @version 1.1
-- @about
--  Insert or move =START and =END markers at edit cursor
--
--  # Insert or move =START and =END markers
--
--  One action to define the render range of a project with the special `=START` and `=END` markers
--  that the other render range scripts rely on. Every run places the markers around the edit cursor:
--
--  1. No `=START` and no `=END`               -> insert `=START` at edit cursor
--  2. Only `=START`, cursor before `=START`   -> move `=START` to cursor
--  3. Only `=START`, cursor after `=START`    -> insert `=END` at cursor
--  4. `=START` and `=END`, cursor after range -> move `=END` to cursor
--  5. `=START` and `=END`, cursor before range -> move `=START` to cursor
--
--  Cursor inside the range: the nearest boundary marker is moved.
--  Only `=END` (no `=START`): insert `=START` at cursor.
--
--  Markers are named exactly `=START` and `=END` and colored light grey (RGB 230 230 230).
--  Duplicate `=START` / `=END` markers are removed on every run.
-- @changelog
--  initial version

local R = 230
local G = 230
local B = 230
local START_NAME = '=START'
local END_NAME = '=END'

local cur_pos = reaper.GetCursorPosition()
local color = reaper.ColorToNative(R, G, B) | 0x1000000
local _, num_markers, num_regions = reaper.CountProjectMarkers(0)

local start_idx, start_pos
local end_idx, end_pos
local duplicate_ids = {}

for i = 1, num_markers + num_regions do
  local _, isrgn, pos, _, name, number = reaper.EnumProjectMarkers3(0, i - 1)
  if not isrgn then
    if name == START_NAME then
      if start_idx == nil then
        start_idx, start_pos = number, pos
      else
        duplicate_ids[#duplicate_ids + 1] = number
      end
    elseif name == END_NAME then
      if end_idx == nil then
        end_idx, end_pos = number, pos
      else
        duplicate_ids[#duplicate_ids + 1] = number
      end
    end
  end
end

local function add_marker(name, pos)
  reaper.AddProjectMarker2(0, false, pos, 0, name, -1, color)
end

local function move_marker(idx, name, pos)
  reaper.DeleteProjectMarker(0, idx, false)
  add_marker(name, pos)
end

reaper.PreventUIRefresh(1)
reaper.Undo_BeginBlock()

for _, idx in ipairs(duplicate_ids) do
  reaper.DeleteProjectMarker(0, idx, false)
end

local undo_text = 'Insert or move =START and =END markers'

if start_idx == nil then
  -- 1. No =START marker (with or without =END): insert =START at cursor.
  add_marker(START_NAME, cur_pos)
  undo_text = 'Insert =START marker'
elseif end_idx == nil then
  if cur_pos < start_pos then
    -- 2. Cursor is before =START: move =START to cursor.
    move_marker(start_idx, START_NAME, cur_pos)
    undo_text = 'Move =START marker'
  else
    -- 3. Cursor is at/after =START: insert =END at cursor.
    add_marker(END_NAME, cur_pos)
    undo_text = 'Insert =END marker'
  end
else
  if cur_pos > end_pos then
    -- 4. Cursor is after the =START..=END range: move =END to cursor.
    move_marker(end_idx, END_NAME, cur_pos)
    undo_text = 'Move =END marker'
  elseif cur_pos < start_pos then
    -- 5. Cursor is before the =START..=END range: move =START to cursor.
    move_marker(start_idx, START_NAME, cur_pos)
    undo_text = 'Move =START marker'
  else
    -- Cursor is between the markers: move the nearest boundary marker.
    local dist_start = cur_pos - start_pos
    local dist_end = end_pos - cur_pos
    if dist_start < dist_end then
      if dist_start > 0 then
        move_marker(start_idx, START_NAME, cur_pos)
        undo_text = 'Move =START marker'
      else
        undo_text = 'No marker changes'
      end
    else
      if dist_end > 0 then
        move_marker(end_idx, END_NAME, cur_pos)
        undo_text = 'Move =END marker'
      else
        undo_text = 'No marker changes'
      end
    end
  end
end

reaper.Undo_EndBlock(undo_text, -1)
reaper.PreventUIRefresh(-1)
reaper.UpdateArrange()
