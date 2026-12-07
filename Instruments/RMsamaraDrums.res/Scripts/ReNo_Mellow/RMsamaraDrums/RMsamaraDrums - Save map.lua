-- @noindex
-- RMsamaraDrums - Save map (ReNo Mellow)
-- Saves the MIDI map of the RMsamaraDrums window that is open into
-- Data/RMsamaraDrums/Maps/MapN.txt (N = 1..8). The file is a REAPER note-name file:
-- RMsamaraDrums loads it with LOAD 1-8, and the MIDI editor can show it (Notes > Note names > Load).

local NS = "RMsamaraDrums"
local NAMES = {
  "Kick R", "Kick L", "Snare", "Snare Rimshot", "Snare X-Stick",
  "Tom A", "Tom A Rimshot", "Tom B", "Tom B Rimshot", "Tom C", "Tom C Rimshot", "Tom D", "Tom D Rimshot",
  "HH Tight", "HH Close", "HH Open 0", "HH Open 1", "HH Open 2", "HH Open 3", "HH Pedal Chick", "HH Pedal Ching",
  "Ride Tip", "Ride Bell", "Ride Crash",
  "Crash 1", "Crash 1 Choke", "Crash 2", "Crash 2 Choke", "China", "China Choke", "Splash", "Splash Choke",
}

reaper.gmem_attach(NS)
if reaper.gmem_read(0) ~= 1 then
  reaper.MB("Open the RMsamaraDrums window first (any page), then run this action again.", "RMsamaraDrums - Save map", 0)
  return
end

local ok, csv = reaper.GetUserInputs("RMsamaraDrums - Save map", 2, "Slot (1-8),Map name,extrawidth=120", "1,My map")
if not ok then return end
local slot, name = csv:match("^%s*(%d+)%s*,(.*)$")
slot = tonumber(slot)
if not slot or slot < 1 or slot > 8 then
  reaper.MB("The slot must be a number from 1 to 8.", "RMsamaraDrums - Save map", 0)
  return
end
name = (name or ""):gsub("^%s+", ""):gsub("%s+$", "")
if name == "" then name = "Map " .. slot end

local dir = reaper.GetResourcePath() .. "/Data/RMsamaraDrums/Maps"
reaper.RecursiveCreateDirectory(dir, 0)
local path = dir .. "/Map" .. slot .. ".txt"

local f = io.open(path, "r")
if f then
  f:close()
  if reaper.MB("Slot " .. slot .. " already holds a map. Replace it?", "RMsamaraDrums - Save map", 4) ~= 6 then return end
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
  reaper.MB("Could not write " .. path, "RMsamaraDrums - Save map", 0)
  return
end
f:write(table.concat(lines, "\n") .. "\n")
f:close()
reaper.MB(count .. " notes saved in slot " .. slot .. " (" .. name .. ").\n\nRMsamaraDrums shows it in MAPPING > LOAD within 2 seconds.", "RMsamaraDrums - Save map", 0)
