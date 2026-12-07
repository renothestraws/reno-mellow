-- @noindex
-- RM90sRockDrums - Save map (ReNo Mellow)
-- Saves the MIDI map of the RM90sRockDrums window that is open into
-- Data/RM90sRockDrums/Maps/MapN.txt (N = 1..8). The file is a REAPER note-name file:
-- RM90sRockDrums loads it with LOAD 1-8, and the MIDI editor can show it (Notes > Note names > Load).

local NS = "RM90sRockDrums"
local NAMES = {
  "Kick", "Snare", "Snare Rimshot", "Snare Side Stick", "Tom 1", "Tom 1 Rimshot",
  "Tom 1 Rim Only", "Tom 2", "Tom 2 Rimshot", "Tom 2 Rim Only", "Tom 3", "Tom 3 Rimshot",
  "Tom 3 Rim Only", "Tom 4", "Tom 4 Rimshot", "Tom 4 Rim Only", "HH Tight", "HH Close",
  "HH Open 1", "HH Open 2", "HH Open 3", "HH Open 4", "HH Open 5", "HH Pedal",
  "HH Ching", "Ride Tip", "Ride Bell", "Ride Crash", "Crash 1", "Crash 1 Choke",
  "Crash 2", "Crash 2 Choke", "China", "China Choke", "Splash", "Splash Choke",
}

reaper.gmem_attach(NS)
if reaper.gmem_read(0) ~= 1 then
  reaper.MB("Open the RM90sRockDrums window first (any page), then run this action again.", "RM90sRockDrums - Save map", 0)
  return
end

local ok, csv = reaper.GetUserInputs("RM90sRockDrums - Save map", 2, "Slot (1-8),Map name,extrawidth=120", "1,My map")
if not ok then return end
local slot, name = csv:match("^%s*(%d+)%s*,(.*)$")
slot = tonumber(slot)
if not slot or slot < 1 or slot > 8 then
  reaper.MB("The slot must be a number from 1 to 8.", "RM90sRockDrums - Save map", 0)
  return
end
name = (name or ""):gsub("^%s+", ""):gsub("%s+$", "")
if name == "" then name = "Map " .. slot end

local dir = reaper.GetResourcePath() .. "/Data/RM90sRockDrums/Maps"
reaper.RecursiveCreateDirectory(dir, 0)
local path = dir .. "/Map" .. slot .. ".txt"

local f = io.open(path, "r")
if f then
  f:close()
  if reaper.MB("Slot " .. slot .. " already holds a map. Replace it?", "RM90sRockDrums - Save map", 4) ~= 6 then return end
end

local lines, count = { "# " .. name, "# MIDI note/CC name map" }, 0
if reaper.gmem_read(199) == 2 then
  -- 2 notes par articulation : NOTE 1 puis NOTE 2 (l'ordre est relu tel quel par LOAD)
  for a = 0, #NAMES - 1 do
    for _, base in ipairs({ 200, 300 }) do
      local n = math.floor(reaper.gmem_read(base + a) + 0.5)
      if n >= 0 and n < 128 then
        lines[#lines + 1] = n .. " " .. NAMES[a + 1]
        count = count + 1
      end
    end
  end
else
  for n = 127, 0, -1 do
    local a = math.floor(reaper.gmem_read(1 + n) + 0.5)
    if a >= 0 and a < #NAMES then
      lines[#lines + 1] = n .. " " .. NAMES[a + 1]
      count = count + 1
    end
  end
end

f = io.open(path, "w")
if not f then
  reaper.MB("Could not write " .. path, "RM90sRockDrums - Save map", 0)
  return
end
f:write(table.concat(lines, "\n") .. "\n")
f:close()
reaper.MB(count .. " notes saved in slot " .. slot .. " (" .. name .. ").\n\nRM90sRockDrums shows it in MAPPING > LOAD within 2 seconds.", "RM90sRockDrums - Save map", 0)
