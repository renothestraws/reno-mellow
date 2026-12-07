-- @noindex
-- RMcustomdrums - Save map (ReNo Mellow)
-- Saves the MIDI map of the RMcustomdrums window that is open into
-- Data/RMcustomdrums/Maps/MapN.txt (N = 1..8). The file is a REAPER note-name file:
-- RMcustomdrums loads it with LOAD 1-8, and the MIDI editor can show it (Notes > Note names > Load).
-- Articulation names come from the kit loaded in the plug-in ("Piece Articulation").

local NS = "RMcustomdrums"
local TITLE = "RMcustomdrums - Save map"
local base = reaper.GetResourcePath() .. "/Data/RMcustomdrums"

reaper.gmem_attach(NS)
if reaper.gmem_read(0) ~= 1 then
  reaper.MB("Open the RMcustomdrums window first (any page), then run this action again.", TITLE, 0)
  return
end

-- kit chargé : index dans kits.txt (gmem[200]), puis noms des pièces et articulations dans kit.txt
local kit_idx = math.floor(reaper.gmem_read(200) + 0.5)
local kits = {}
local f = io.open(base .. "/kits.txt", "r")
if f then for l in f:lines() do l = l:gsub("%s+$", "") if l ~= "" then kits[#kits + 1] = l end end f:close() end
local kit = kits[kit_idx + 1]
if not kit then
  reaper.MB("No kit is loaded in RMcustomdrums.", TITLE, 0)
  return
end

local names = {}
f = io.open(base .. "/Kits/" .. kit .. "/kit.txt", "r")
if not f then reaper.MB("Cannot read the kit '" .. kit .. "'.", TITLE, 0) return end
local lines = {}
for l in f:lines() do lines[#lines + 1] = (l:gsub("[\r\n]+$", "")) end
f:close()
local p = 1
local function nxt() local v = lines[p]; p = p + 1; return v end
local function num() return tonumber(nxt()) or 0 end
if nxt() ~= "RMCD" then reaper.MB("Unknown kit format.", TITLE, 0) return end
num(); num(); num()                     -- version, bits, sample rate
local ng = num()
for _ = 1, ng do nxt(); num(); num() end
local np = num()
local pieces = {}
for i = 1, np do pieces[i] = nxt(); num(); num(); num(); num(); num() end
local na = num()
for a = 1, na do
  local an = nxt()
  local piece = num()
  num(); num(); num(); num()             -- rôle, ouverture, variante, note
  local nl = num()
  num(); num(); num(); num()             -- pool, niveaux min / max, échelle
  for _ = 1, nl do for _ = 1, 3 + ng do nxt() end end
  names[a - 1] = (pieces[piece + 1] or "?") .. " " .. an
end

local ok, csv = reaper.GetUserInputs(TITLE, 2, "Slot (1-8),Map name,extrawidth=120", "1," .. kit)
if not ok then return end
local slot, name = csv:match("^%s*(%d+)%s*,(.*)$")
slot = tonumber(slot)
if not slot or slot < 1 or slot > 8 then
  reaper.MB("The slot must be a number from 1 to 8.", TITLE, 0)
  return
end
name = (name or ""):gsub("^%s+", ""):gsub("%s+$", "")
if name == "" then name = "Map " .. slot end

local dir = base .. "/Maps"
reaper.RecursiveCreateDirectory(dir, 0)
local path = dir .. "/Map" .. slot .. ".txt"
f = io.open(path, "r")
if f then
  f:close()
  if reaper.MB("Slot " .. slot .. " already holds a map. Replace it?", TITLE, 4) ~= 6 then return end
end

local out, count = { "# " .. name, "# MIDI note/CC name map" }, 0
if reaper.gmem_read(199) == 2 then
  -- 2 notes par articulation : NOTE 1 puis NOTE 2 (l'ordre est relu tel quel par LOAD)
  for a = 0, 127 do
    if names[a] then
      for _, base in ipairs({ 1000, 1200 }) do
        local n = math.floor(reaper.gmem_read(base + a) + 0.5)
        if n >= 0 and n < 128 then
          out[#out + 1] = n .. " " .. names[a]
          count = count + 1
        end
      end
    end
  end
else
  for n = 127, 0, -1 do
    local a = math.floor(reaper.gmem_read(1 + n) + 0.5)
    if a >= 0 and names[a] then
      out[#out + 1] = n .. " " .. names[a]
      count = count + 1
    end
  end
end
f = io.open(path, "w")
if not f then reaper.MB("Could not write " .. path, TITLE, 0) return end
f:write(table.concat(out, "\n") .. "\n")
f:close()
reaper.MB(count .. " notes saved in slot " .. slot .. " (" .. name .. ").\n\nRMcustomdrums shows it in MAPPING > LOAD within 2 seconds.", TITLE, 0)
