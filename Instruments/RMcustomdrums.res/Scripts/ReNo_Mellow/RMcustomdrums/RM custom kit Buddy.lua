-- @noindex
-- RM custom kit Buddy (ReNo Mellow)
-- Builds a kit for the RMcustomdrums plug-in from a multitrack drum recording in REAPER:
--   * one track per mic, under a folder track (select the folder, or select the mic tracks);
--   * one region per articulation, named "Piece - Articulation" (e.g. "Snare - Rimshot", "HH - Open 2");
--   * the hits of each region are detected (markers named "hit", editable), then the kit is written to
--     REAPER/Data/RMcustomdrums/Kits/<kit name>/ (kit.txt + one WAV per articulation).
-- Kit format: see KIT_FORMAT in the RMcustomdrums documentation.

local VERSION = "1.0.5"
local SR = 48000
local EXT = "RMCD_KITBUDDY"
local MAX_PIECES, MAX_ARTS, MAX_GROUPS = 24, 128, 8
local MEM_SLOTS = 128000000 - 400000           -- mémoire du plug-in pour les échantillons
local CAP24, CAP16 = MEM_SLOTS * 2, MEM_SLOTS * 3

local M = {}            -- fonctions exposées pour les tests
local floor, abs, sqrt, max, min = math.floor, math.abs, math.sqrt, math.max, math.min

------------------------------------------------------------------------ outils
local function db(x) if x <= 1e-12 then return -240 end return 20 * math.log(x, 10) end
local function undb(d) return 10 ^ (d / 20) end
local function trim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end
local function norm(s) return (s:lower():gsub("[^%w]", "")) end
local function clamp(v, a, b) if v < a then return a elseif v > b then return b end return v end
local function round(x) return floor(x + 0.5) end
local function has(s, ...) s = " " .. s:lower() .. " " for _, p in ipairs({...}) do if s:find(p) then return true end end return false end
M.norm, M.db = norm, db

------------------------------------------------------------------------ réglages enregistrés dans le projet
local function ext_get(key, def)
  local ok, v = reaper.GetProjExtState(0, EXT, key)
  if ok == 1 and v ~= "" then return v end
  return def
end
local function ext_set(key, v) reaper.SetProjExtState(0, EXT, key, tostring(v)) end

------------------------------------------------------------------------ noms : pièces, articulations, rôles
-- "Snare - Rimshot", "HH: Open 2", "Crash 1 / Choke" -> pièce, articulation
local function split_region_name(name)
  local p, a = name:match("^(.-)%s+[%-:/]%s+(.+)$")
  if not p then p, a = name:match("^(.-)%s*[:/]%s*(.+)$") end
  if not p or trim(p) == "" then return trim(name), "Hit" end
  return trim(p), trim(a)
end
M.split_region_name = split_region_name

local function guess_piece_type(piece)
  local s = piece:lower()
  if has(s, "hh", "hat", "hihat", "hi%-hat", "charley", "charleston") then return 2 end
  if has(s, "crash", "ride", "china", "splash", "cymb", "cym ", "stack", "gong", "bell", "trash", "fx cym", "sizzle") then return 1 end
  return 0
end
-- rôle : 0 normal, 1 choke, 2 HH tight, 3 HH closed, 4 HH open, 5 HH pedal, 6 HH ching
local function guess_art_role(ptype, art)
  local s = art:lower()
  if has(s, "choke", "grab", "mute", "stop") and ptype ~= 0 then return 1, 0 end
  if ptype == 2 then
    if has(s, "tight") then return 2, 0 end
    if has(s, "ching", "splash") then return 6, 0 end
    if has(s, "pedal", "chick", "foot") then return 5, 0 end
    if has(s, "open", "half", "loose", "wash") then
      local n = tonumber(s:match("(%d+)")) or (has(s, "half") and 1 or 50)
      return 4, n
    end
    if has(s, "close", "closed", "shut", "tip", "edge", "hit") then return 3, 0 end
    return 3, 0
  end
  return 0, 0
end
M.guess_piece_type, M.guess_art_role = guess_piece_type, guess_art_role

local function is_center_name(a) return has(a, "center", "centre", "hit", "head", "main", "normal", "open hit") or norm(a) == norm("Hit") end
local function is_rimshot_name(a) local s = a:lower() return (s:find("rim") and not s:find("only") and not s:find("click")) or s:find("rimshot") end

------------------------------------------------------------------------ session : pistes
local function track_name(tr) local _, n = reaper.GetTrackName(tr) return n end
local function track_guid(tr) return reaper.GetTrackGUID(tr) end

-- pistes du dossier sélectionné (ou pistes sélectionnées)
local function collect_tracks()
  local out = {}
  local sel = reaper.GetSelectedTrack(0, 0)
  local nsel = reaper.CountSelectedTracks(0)
  if sel and nsel == 1 and reaper.GetMediaTrackInfo_Value(sel, "I_FOLDERDEPTH") == 1 then
    local idx = floor(reaper.GetMediaTrackInfo_Value(sel, "IP_TRACKNUMBER"))   -- 1-based ; l'enfant suivant = idx
    local depth = 1
    local i = idx
    while depth > 0 and i < reaper.CountTracks(0) do
      local tr = reaper.GetTrack(0, i)
      out[#out + 1] = tr
      depth = depth + floor(reaper.GetMediaTrackInfo_Value(tr, "I_FOLDERDEPTH"))
      i = i + 1
    end
    return out, track_name(sel)
  end
  for i = 0, nsel - 1 do out[#out + 1] = reaper.GetSelectedTrack(0, i) end
  return out, nil
end

local function track_is_stereo(tr)
  for i = 0, reaper.CountTrackMediaItems(tr) - 1 do
    local take = reaper.GetActiveTake(reaper.GetTrackMediaItem(tr, i))
    if take and not reaper.TakeIsMIDI(take) then
      local src = reaper.GetMediaItemTake_Source(take)
      if reaper.GetMediaSourceNumChannels(src) >= 2 then return true end
    end
  end
  return false
end

-- côté d'un nom : "OH L", "Room Right", "Crash_L" -> base, "left"/"right"/nil
local function lr_of(name)
  local s = trim(name)
  local patterns = {
    { "^(.-)[%s_%.%-%(]+[Ll]%)?$", "left" }, { "^(.-)[%s_%.%-%(]+[Rr]%)?$", "right" },
    { "^(.-)[%s_%.%-]*[Ll]eft$", "left" }, { "^(.-)[%s_%.%-]*[Rr]ight$", "right" },
  }
  for _, p in ipairs(patterns) do
    local b = s:match(p[1])
    if b and trim(b) ~= "" then return trim(b), p[2] end
  end
  return s, nil
end
M.lr_of = lr_of

local function norm_words(s) return (s:lower():gsub("[^%w]+", " ")) end

local GROUP_WORDS = { "oh", "overhead", "over", "room", "amb", "ambience", "ambiance", "chamber", "hall", "far",
  "mono", "trash", "crush", "plate", "spx", "verb", "reverb", "kit", "stereo", "mid", "side", "rear", "front", "ceiling", "top kit" }

-- rôle deviné d'une piste : {kind="close", piece=, slot="mic1|mic2|left|right|stereo"} | {kind="group", group=, slot="mono|left|right|stereo"} | {kind="ignore"}
local function guess_track_role(name, stereo, piece_names, taken)
  local base, side = lr_of(name)
  local words = " " .. norm_words(name) .. " "
  -- micro de proximité : le nom contient celui d'une pièce
  local best, bestlen = nil, 0
  for _, p in ipairs(piece_names) do
    local np = norm_words(p)
    if (" " .. norm_words(base) .. " "):find(" " .. np .. " ", 1, true) or norm(base):find(norm(p), 1, true) == 1 then
      if #np > bestlen then best, bestlen = p, #np end
    end
  end
  local is_group = false
  for _, w in ipairs(GROUP_WORDS) do if words:find(" " .. w .. " ", 1, true) then is_group = true end end
  if best and not (is_group and not norm(base):find(norm(best), 1, true)) then
    local slot
    if stereo then slot = "stereo" elseif side then slot = side
    else
      taken[best] = (taken[best] or 0) + 1
      slot = taken[best] == 1 and "mic1" or "mic2"
    end
    return { kind = "close", piece = best, slot = slot }
  end
  if is_group or side or stereo then
    local g = trim(base)
    if g == "" then g = name end
    return { kind = "group", group = g, slot = stereo and "stereo" or (side or "mono") }
  end
  return { kind = "ignore" }
end
M.guess_track_role = guess_track_role

local function role_str(r)
  if r.kind == "close" then return "close|" .. r.piece .. "|" .. r.slot end
  if r.kind == "group" then return "group|" .. r.group .. "|" .. r.slot end
  return "ignore"
end
local function role_parse(s)
  if not s then return nil end
  local k, a, b = s:match("^(%a+)|(.*)|(%a+%d?)$")
  if k == "close" then return { kind = "close", piece = a, slot = b } end
  if k == "group" then return { kind = "group", group = a, slot = b } end
  if s == "ignore" then return { kind = "ignore" } end
  return nil
end

------------------------------------------------------------------------ session : régions et marqueurs
local function collect_regions()
  local out = {}
  local _, nm, nr = reaper.CountProjectMarkers(0)
  for i = 0, nm + nr - 1 do
    local _, isrgn, pos, rend, name, idx = reaper.EnumProjectMarkers(i)
    if isrgn and name and trim(name) ~= "" then
      local p, a = split_region_name(name)
      out[#out + 1] = { name = name, piece = p, art = a, t0 = pos, t1 = rend, idx = idx }
    end
  end
  table.sort(out, function(x, y) return x.t0 < y.t0 end)
  return out
end

local HIT = "hit"
local function hit_markers(t0, t1)
  local out = {}
  local _, nm, nr = reaper.CountProjectMarkers(0)
  for i = 0, nm + nr - 1 do
    local _, isrgn, pos, _, name = reaper.EnumProjectMarkers(i)
    if not isrgn and name and name:lower() == HIT and pos >= t0 - 0.0005 and pos < t1 then out[#out + 1] = pos end
  end
  table.sort(out)
  return out
end
local function clear_hit_markers(t0, t1)
  local i = 0
  while true do
    local _, nm, nr = reaper.CountProjectMarkers(0)
    if i >= nm + nr then break end
    local _, isrgn, pos, _, name, idx = reaper.EnumProjectMarkers(i)
    if not isrgn and name and name:lower() == HIT and pos >= t0 - 0.0005 and pos < t1 then
      reaper.DeleteProjectMarkerByIndex(0, i)
    else
      i = i + 1
    end
  end
end
M.hit_markers = hit_markers

------------------------------------------------------------------------ lecture audio
local acc_cache = {}
local IN_JOB = false
local function take_accessor(take)
  local a = acc_cache[take]
  if not a then
    a = { acc = reaper.CreateTakeAudioAccessor(take) }
    a.t0 = reaper.GetAudioAccessorStartTime(a.acc)
    acc_cache[take] = a
  end
  return a
end
local function release_accessors()
  for _, a in pairs(acc_cache) do reaper.DestroyAudioAccessor(a.acc) end
  acc_cache = {}
end
M.release_accessors = release_accessors

-- audio d'une piste sur [t0, t0 + n / SR[ : L, R (R = L si tout est mono), stéréo ?
-- lecture d'un bloc : REAPER renvoie nil pour GetAudioAccessorSamples appelé dans une coroutine,
-- donc pendant une tâche de fond la lecture est demandée au fil principal (run_job) par un yield.
local function acc_block(acc, nc, t, m)
  local function rd()
    local buf = reaper.new_array(m * nc)
    reaper.GetAudioAccessorSamples(acc, SR, nc, t, m, buf)
    return buf.table()
  end
  if IN_JOB and coroutine.isyieldable() then return coroutine.yield({ read = rd }) end
  return rd()
end
local function read_track(tr, t0, n)
  local L, R = {}, {}
  for i = 1, n do L[i] = 0.0; R[i] = 0.0 end
  local stereo = false
  local t1 = t0 + n / SR
  for i = 0, reaper.CountTrackMediaItems(tr) - 1 do
    local item = reaper.GetTrackMediaItem(tr, i)
    local pos = reaper.GetMediaItemInfo_Value(item, "D_POSITION")
    local len = reaper.GetMediaItemInfo_Value(item, "D_LENGTH")
    local take = reaper.GetActiveTake(item)
    if take and not reaper.TakeIsMIDI(take) and pos < t1 and pos + len > t0
       and reaper.GetMediaItemInfo_Value(item, "B_MUTE") == 0 then
      local src = reaper.GetMediaItemTake_Source(take)
      local nc = min(2, max(1, reaper.GetMediaSourceNumChannels(src)))
      if nc == 2 then stereo = true end
      local a = max(t0, pos)
      local b = min(t1, pos + len)
      local k0 = round((a - t0) * SR)
      local cnt = min(n - k0, round((b - a) * SR))
      if cnt > 0 then
        -- lecture par blocs : reaper.new_array est limité à 4 194 304 valeurs
        -- (régions longues -> « invalid size »)
        local ac = take_accessor(take)
        local CH = 65536
        local done = 0
        while done < cnt do
          local m = min(CH, cnt - done)
          local t = acc_block(ac.acc, nc, ac.t0 + (a - pos) + done / SR, m)
          local o = k0 + done
          if nc == 2 then
            for j = 1, m do L[o + j] = L[o + j] + t[2 * j - 1]; R[o + j] = R[o + j] + t[2 * j] end
          else
            for j = 1, m do local v = t[j]; L[o + j] = L[o + j] + v; R[o + j] = R[o + j] + v end
          end
          done = done + m
        end
      end
    end
  end
  return L, R, stereo
end
M.read_track = read_track

------------------------------------------------------------------------ détection des coups
-- x : signal de référence (1 = premier échantillon) ; renvoie les indices d'attaque
local function detect_hits(x, sens_db, gap_ms)
  local n = #x
  local B = 48                                  -- blocs de 1 ms
  local nb = n // B
  local pk, gmax = {}, 0
  for b = 0, nb - 1 do
    local m = 0
    for i = b * B + 1, (b + 1) * B do local v = abs(x[i]) if v > m then m = v end end
    pk[b + 1] = m
    if m > gmax then gmax = m end
  end
  if gmax <= 0 then return {} end
  local thr = max(gmax * undb(-sens_db), undb(-70))
  local hits, last, bg = {}, -1e9, 0
  local rel = math.exp(-1 / 60)                -- suiveur de crête : 60 ms
  local gap = max(5, gap_ms)
  for b = 1, nb do
    local m = pk[b]
    if m >= thr and m >= bg * 2.8 and b - last >= gap then
      -- attaque : premier échantillon au-dessus de 15 % de la crête des 10 ms suivantes
      local p = 0
      for k = b, min(nb, b + 10) do if pk[k] > p then p = pk[k] end end
      local s0 = max(1, (b - 3) * B + 1)
      local s1 = min(n, (b + 10) * B)
      local at = (b - 1) * B + 1
      for i = s0, s1 do if abs(x[i]) >= 0.15 * p then at = i; break end end
      hits[#hits + 1] = at
      last = b
    end
    bg = max(m, bg * rel)
  end
  return hits
end
M.detect_hits = detect_hits

------------------------------------------------------------------------ analyse d'un segment
-- longueur utile d'un groupe de canaux (fin de la queue), et queue coupée ?
local function tail_len(chs, n)
  local W = 480                                 -- blocs de 10 ms
  local nb = n // W
  if nb < 1 then return 0, false end
  local env, pmax = {}, 0
  for b = 0, nb - 1 do
    local e = 0
    for _, c in ipairs(chs) do
      local s = 0
      for i = b * W + 1, (b + 1) * W do local v = c[i] s = s + v * v end
      if s > e then e = s end
    end
    e = sqrt(e / W); env[b + 1] = e
    if e > pmax then pmax = e end
  end
  local pdb = db(pmax)
  if pdb < -90 then return 0, false end
  local thr = undb(max(pdb - 60, -80))
  local last, below = 0, 0
  for b = 1, nb do
    if env[b] >= thr then
      last = b; below = 0
    else
      below = below + 1
      if last > 0 and below > 50 then break end   -- ce qui revient après 500 ms de silence : ignoré
    end
  end
  local len = min(n, last * W + W)              -- + 10 ms de fondu
  local cut = last >= nb - 1 and env[nb] >= undb(pdb - 40)
  return len, cut
end
M.tail_len = tail_len

local function rms_db(x, a, n)
  local s, c = 0, 0
  for i = a, min(#x, a + n - 1) do s = s + x[i] * x[i]; c = c + 1 end
  if c == 0 then return -240 end
  return db(sqrt(s / c))
end

------------------------------------------------------------------------ modèle du kit
-- ST : état complet (pistes, rôles, régions, pièces, articulations, groupes, réglages)
local ST = {
  tracks = {}, folder = nil, regions = {}, pieces = {}, arts = {}, groups = {},
  sens = 40, gap = 60, maxtail = 6, maxlayers = 32, kitname = "My kit",
  analysis = nil, report = {}, busy = nil, progress = 0, status = "",
}
M.ST = ST

local function piece_by_name(name)
  for i, p in ipairs(ST.pieces) do if norm(p.name) == norm(name) then return p, i end end
end
local function group_by_name(name)
  for i, g in ipairs(ST.groups) do if norm(g.name) == norm(name) then return g, i end end
end

-- notes General MIDI par défaut, puis notes libres
local function default_notes()
  local used = {}
  local function take(n) if n and not used[n] then used[n] = true return n end return nil end
  local toms, crashes = {}, {}
  for _, p in ipairs(ST.pieces) do
    local s = p.name:lower()
    if p.type == 0 and has(s, "tom", "floor", "rack") then toms[#toms + 1] = p end
    if p.type == 1 and has(s, "crash") then crashes[#crashes + 1] = p end
  end
  local TOMN = { 48, 47, 45, 43, 41, 39 }
  local CRN = { 49, 57 }
  for _, a in ipairs(ST.arts) do a.note = -1 end
  -- articulation principale de chaque pièce d'abord
  for _, a in ipairs(ST.arts) do
    local p = ST.pieces[a.piece]
    local s, an = p.name:lower(), a.name:lower()
    local n
    if a.role == 1 or a.velsplit then n = nil
    elseif has(s, "kick", "bass drum", "bd ") or norm(s) == "bd" then n = (is_center_name(a.name) or #p.arts == 1) and 36 or nil
    elseif has(s, "snare", "sd ") or norm(s) == "sd" then
      if has(an, "side", "cross", "xstick", "x stick", "stick") then n = 37
      elseif is_center_name(a.name) or #p.arts == 1 then n = 38 end
    elseif p.type == 0 and has(s, "tom", "floor", "rack") then
      for k, t in ipairs(toms) do if t == p and (is_center_name(a.name) or #p.arts == 1) then n = TOMN[k] end end
    elseif p.type == 2 then
      if a.role == 3 then n = 42 elseif a.role == 5 then n = 44
      elseif a.role == 2 and not p.has_closed then n = 42
      elseif a.role == 4 and a == p.mid_open then n = 46 end
    elseif has(s, "ride") then
      if has(an, "bell", "cup") then n = 53 elseif has(an, "crash", "edge") then n = 59 elseif not p.ride_main or p.ride_main == a then n = 51; p.ride_main = a end
    elseif has(s, "china") then n = 52
    elseif has(s, "splash") then n = 55
    elseif p.type == 1 and has(s, "crash") then
      for k, c in ipairs(crashes) do if c == p and k <= 2 then n = CRN[k] end end
    elseif has(s, "cowbell") then n = 56
    elseif has(s, "tamb") then n = 54
    end
    a.note = take(n) or -1
  end
  -- les autres : notes libres à partir de 21 (sous le clavier GM), puis 60
  local nxt = 21
  for _, a in ipairs(ST.arts) do
    if a.note < 0 and not a.velsplit then
      while used[nxt] and nxt < 127 do nxt = nxt + 1 if nxt == 35 then nxt = 60 end end
      if nxt <= 127 then a.note = nxt; used[nxt] = true end
    end
  end
end

-- reconstruit pièces / articulations / groupes depuis les régions et les rôles des pistes
local function rebuild_model(keep_settings)
  ST.regions = collect_regions()
  local pieces, arts = {}, {}
  for _, r in ipairs(ST.regions) do
    local p = nil
    for _, q in ipairs(pieces) do if norm(q.name) == norm(r.piece) then p = q end end
    if not p then
      if #pieces >= MAX_PIECES then goto continue end
      p = { name = r.piece, arts = {} }
      p.type = tonumber(ext_get("ptype|" .. norm(p.name), "")) or guess_piece_type(p.name)
      pieces[#pieces + 1] = p
    end
    if #arts >= MAX_ARTS then goto continue end
    do
      local a = { name = r.art, region = r, pobj = p }
      local key = "art|" .. norm(p.name) .. "|" .. norm(a.name)
      local rr, rk = guess_art_role(p.type, a.name)
      a.role = tonumber(ext_get(key .. "|role", "")) or rr
      a.rank = tonumber(ext_get(key .. "|rank", "")) or rk
      a.note_saved = tonumber(ext_get(key .. "|note", ""))
      a.vs_saved = ext_get(key .. "|vs", nil)
      p.arts[#p.arts + 1] = a
      arts[#arts + 1] = a
    end
    ::continue::
  end
  for i, p in ipairs(pieces) do for _, a in ipairs(p.arts) do a.piece = i end end
  ST.pieces, ST.arts = pieces, arts
  -- variantes de vélocité : Rimshot -> Center de la même pièce
  for _, p in ipairs(pieces) do
    local center = nil
    for _, a in ipairs(p.arts) do if is_center_name(a.name) and not center then center = a end end
    if not center and #p.arts >= 1 and not is_rimshot_name(p.arts[1].name) then center = p.arts[1] end
    for _, a in ipairs(p.arts) do
      local vs
      if a.vs_saved ~= nil then vs = a.vs_saved == "1" else vs = p.type == 0 and center and a ~= center and is_rimshot_name(a.name) and true or false end
      a.velsplit = vs and center or nil
    end
    -- charleston : y a-t-il un closed ? ouverture du milieu (note 46)
    if p.type == 2 then
      local opens = {}
      for _, a in ipairs(p.arts) do
        if a.role == 3 then p.has_closed = true end
        if a.role == 4 then opens[#opens + 1] = a end
      end
      table.sort(opens, function(x, y) return x.rank < y.rank end)
      p.mid_open = opens[max(1, (#opens + 1) // 2)]
    end
  end
  default_notes()
  for _, a in ipairs(arts) do if a.note_saved then a.note = a.note_saved end end
  -- rôles des pistes
  local names = {}
  for _, p in ipairs(pieces) do names[#names + 1] = p.name end
  local taken = {}
  for _, t in ipairs(ST.tracks) do
    local saved = role_parse(ext_get("track|" .. t.guid, nil))
    t.role = saved or guess_track_role(t.name, t.stereo, names, taken)
  end
  -- groupes d'ambiance, dans l'ordre des pistes
  local groups = {}
  for _, t in ipairs(ST.tracks) do
    if t.role.kind == "group" then
      local g = nil
      for _, q in ipairs(groups) do if norm(q.name) == norm(t.role.group) then g = q end end
      if not g and #groups < MAX_GROUPS then
        g = { name = t.role.group, tracks = {} }
        local d = ext_get("gdamp|" .. norm(g.name), "")
        if d ~= "" then g.damp = tonumber(d) else g.damp = has(g.name, "oh", "overhead", "over", "top", "cym") and 1 or 0 end
        groups[#groups + 1] = g
      end
      if g then g.tracks[#g.tracks + 1] = t end
    end
  end
  for _, g in ipairs(groups) do
    local slots = {}
    for _, t in ipairs(g.tracks) do slots[t.role.slot] = t end
    if slots.stereo then g.ch = { { tr = slots.stereo, side = "L" }, { tr = slots.stereo, side = "R" } }
    elseif slots.left and slots.right then g.ch = { { tr = slots.left, side = "M" }, { tr = slots.right, side = "M" } }
    else
      local t = slots.mono or slots.left or slots.right
      g.ch = { { tr = t, side = "M" } }
    end
  end
  ST.groups = groups
  -- micros de proximité par pièce
  for _, p in ipairs(pieces) do
    local slots = {}
    for _, t in ipairs(ST.tracks) do
      if t.role.kind == "close" and norm(t.role.piece) == norm(p.name) then slots[t.role.slot] = t end
    end
    if slots.stereo then p.close = { { tr = slots.stereo, side = "L" }, { tr = slots.stereo, side = "R" } }; p.mode = 0
    elseif slots.left and slots.right then p.close = { { tr = slots.left, side = "M" }, { tr = slots.right, side = "M" } }; p.mode = 0
    elseif slots.mic1 and slots.mic2 then p.close = { { tr = slots.mic1, side = "M" }, { tr = slots.mic2, side = "M" } }; p.mode = 1
    else
      local t = slots.mic1 or slots.mic2 or slots.left or slots.right
      p.close = t and { { tr = t, side = "M" } } or {}
      p.mode = 0
    end
  end
  ST.analysis = nil
end
M.rebuild_model = rebuild_model

local function load_tracks()
  local trs, folder = collect_tracks()
  ST.folder = folder
  ST.tracks = {}
  for _, tr in ipairs(trs) do
    ST.tracks[#ST.tracks + 1] = { tr = tr, name = track_name(tr), guid = track_guid(tr), stereo = track_is_stereo(tr) }
  end
end
M.load_tracks = load_tracks

------------------------------------------------------------------------ lecture des canaux d'un segment
-- canaux demandés : liste de {tr=, side="L"|"R"|"M"} -> tableaux
local function read_chans(list, t0, n, cache)
  local out = {}
  for k, c in ipairs(list) do
    local key = c.tr
    local e = cache[key]
    if not e then
      local L, R, st = read_track(c.tr.tr, t0, n)
      e = { L = L, R = R, st = st }; cache[key] = e
    end
    if c.side == "L" then out[k] = e.L
    elseif c.side == "R" then out[k] = e.R
    elseif e.st then
      local m = {}
      for i = 1, n do m[i] = (e.L[i] + e.R[i]) * 0.5 end
      out[k] = m
    else out[k] = e.L end
  end
  return out
end

-- signal de référence d'une pièce (micro de proximité 1, sinon somme des pistes utilisées)
local function reference(p, t0, n)
  local cache = {}
  if #p.close > 0 then return read_chans({ p.close[1] }, t0, n, cache)[1] end
  local sum = {}
  for i = 1, n do sum[i] = 0 end
  for _, g in ipairs(ST.groups) do
    for _, ch in ipairs(read_chans(g.ch, t0, n, cache)) do for i = 1, n do sum[i] = sum[i] + ch[i] end end
  end
  return sum
end

------------------------------------------------------------------------ détection (marqueurs)
local function detect_region(a)
  local r = a.region
  local p = ST.pieces[a.piece]
  local n = round((r.t1 - r.t0) * SR)
  if n < 480 then return 0 end
  local x = reference(p, r.t0, n)
  local gap = ST.gap
  local hits = detect_hits(x, ST.sens, gap)
  clear_hit_markers(r.t0, r.t1)
  local col = reaper.ColorToNative(108, 217, 199) | 0x1000000
  for _, h in ipairs(hits) do reaper.AddProjectMarker2(0, false, r.t0 + (h - 1) / SR, 0, HIT, -1, col) end
  a.nhits = #hits
  return #hits
end
M.detect_region = detect_region

------------------------------------------------------------------------ analyse (passe 1) et construction (passe 2)
-- segments d'une articulation : {t0, n}
local function segments(a)
  local r = a.region
  local hits = hit_markers(r.t0, r.t1)
  local segs = {}
  for k, h in ipairs(hits) do
    local s0 = max(r.t0, h - 0.001)
    local e = r.t1
    local capped = false
    if hits[k + 1] then e = min(e, hits[k + 1] - 0.002); capped = true end
    if e > s0 + ST.maxtail then e = s0 + ST.maxtail; capped = true end
    local n = round((e - s0) * SR)
    if n > 480 then segs[#segs + 1] = { t0 = s0, n = n, capped = capped } end
  end
  return segs
end

local function analyze_art(a)
  local p = ST.pieces[a.piece]
  local res = { layers = {}, cut = 0, clip = 0, peak = 0 }
  local segs = segments(a)
  res.nhits = #segs
  res.nomic = #p.close == 0 and #ST.groups == 0
  res.mics = {}
  for _, c in ipairs(p.close) do res.mics[#res.mics + 1] = c.tr.name .. (c.side ~= "M" and (" " .. c.side) or "") end
  for _, sg in ipairs(segs) do
    local cache = {}
    local L = { t0 = sg.t0, n = sg.n, lg = {} }
    local close = read_chans(p.close, sg.t0, sg.n, cache)
    local pk = 0
    local function scan(chs)
      for _, c in ipairs(chs) do for i = 1, sg.n do local v = abs(c[i]) if v > pk then pk = v end end end
    end
    scan(close)
    if #close > 0 then
      local len, cut = tail_len(close, sg.n)
      L.lc = len
      if cut and sg.capped then res.cut = res.cut + 1 end
      L.level = rms_db(close[1], 1, 2400)
    else
      L.lc = 0
    end
    local refsum = nil
    for g, gr in ipairs(ST.groups) do
      local chs = read_chans(gr.ch, sg.t0, sg.n, cache)
      scan(chs)
      local len, cut = tail_len(chs, sg.n)
      L.lg[g] = len
      if cut and sg.capped and #close == 0 then res.cut = res.cut + 1 end
      if #close == 0 then
        refsum = refsum or {}
        for i = 1, min(sg.n, 2400) do refsum[i] = (refsum[i] or 0) + chs[1][i] end
      end
    end
    if #close == 0 then L.level = refsum and rms_db(refsum, 1, 2400) or -240 end
    if pk >= 0.999 then res.clip = res.clip + 1 end
    if not res.first then
      -- diagnostic : premier coup, position et crête lue sur le micro de proximité
      local ck = 0
      for _, c in ipairs(close) do for i = 1, sg.n do local v = abs(c[i]) if v > ck then ck = v end end end
      res.first = string.format("%.3f s, close peak %.0f dB", sg.t0, db(ck))
    end
    if pk > res.peak then res.peak = pk end
    -- pan : image dans le premier groupe stéréo étouffé avec le proche (OH)
    for g, gr in ipairs(ST.groups) do
      if gr.damp == 1 and #gr.ch == 2 and not L.pan then
        local chs = read_chans(gr.ch, sg.t0, min(sg.n, 4800), cache)
        local l, r = rms_db(chs[1], 1, 4800), rms_db(chs[2], 1, 4800)
        local el, er = undb(l), undb(r)
        if el + er > 0 then L.pan = (er - el) / (er + el) end
      end
    end
    local used = L.lc * #p.close
    for g, gr in ipairs(ST.groups) do used = used + L.lg[g] * #gr.ch end
    L.size = used
    if used > 0 then res.layers[#res.layers + 1] = L end
  end
  -- tri du plus doux au plus fort, nombre de couches limité
  table.sort(res.layers, function(x, y) return x.level < y.level end)
  local nl = #res.layers
  if nl > ST.maxlayers then
    local keep = {}
    for k = 0, ST.maxlayers - 1 do keep[#keep + 1] = res.layers[1 + round(k * (nl - 1) / (ST.maxlayers - 1))] end
    res.layers = keep
  end
  local lmin, lmax = 1e9, -1e9
  for _, L in ipairs(res.layers) do lmin = min(lmin, L.level); lmax = max(lmax, L.level) end
  res.lmin, res.lmax = lmin, lmax
  res.pool = (#res.layers > 1 and lmax - lmin < 6) and 1 or 0
  res.scale = res.peak > 0 and min(16, 0.98 / res.peak) or 1
  res.size = 0
  for _, L in ipairs(res.layers) do res.size = res.size + L.size end
  return res
end
M.analyze_art = analyze_art

-- passe 1 sur toutes les articulations (coroutine)
local function analyze_all(yield)
  local A = { arts = {}, total = 0, cut = 0, clip = 0, nolayers = {} }
  for i, a in ipairs(ST.arts) do
    ST.status = "Analysing " .. ST.pieces[a.piece].name .. " - " .. a.name
    ST.progress = (i - 1) / max(1, #ST.arts)
    local r = analyze_art(a)
    A.arts[i] = r
    A.total = A.total + r.size
    A.cut = A.cut + r.cut
    A.clip = A.clip + r.clip
    if #r.layers == 0 then
      A.nolayers[#A.nolayers + 1] = a
      if r.nhits == 0 then A.nohit = (A.nohit or 0) + 1
      elseif r.nomic then A.nomic = (A.nomic or 0) + 1
      else A.silent = (A.silent or 0) + 1 end
    end
    if yield then yield() end
  end
  -- pan par pièce (moyenne des couches)
  for pi, p in ipairs(ST.pieces) do
    local s, c = 0, 0
    for i, a in ipairs(ST.arts) do
      if a.piece == pi then for _, L in ipairs(A.arts[i].layers) do if L.pan then s = s + L.pan; c = c + 1 end end end
    end
    p.pan = c > 0 and clamp(round(150 * s / c), -100, 100) or 0
  end
  A.bits = A.total <= 0.97 * CAP24 and 24 or (A.total <= 0.97 * CAP16 and 16 or 0)
  A.mem24 = A.total / CAP24
  A.mem16 = A.total / CAP16
  release_accessors()
  ST.analysis = A
  ST.progress = 1
  ST.status = A.bits == 0 and "Kit too large: lower the max layers or the max tail." or ""
  return A
end
M.analyze_all = analyze_all

------------------------------------------------------------------------ écriture
local function sep() return package.config:sub(1, 1) end
local function kits_dir() return reaper.GetResourcePath() .. "/Data/RMcustomdrums/Kits" end
local function safe_name(s)
  s = trim((s or ""):gsub("[\\/:%*%?\"<>|]", " "):gsub("%s+", " "))
  if s == "" then s = "My kit" end
  return s
end
M.safe_name = safe_name

local function wav_open(path, bits)
  local f = io.open(path, "wb")
  if not f then return nil end
  f:write("RIFF", string.pack("<I4", 0), "WAVE", "fmt ", string.pack("<I4I2I2I4I4I2I2", 16, 1, 1, SR, SR * bits // 8, bits // 8, bits), "data", string.pack("<I4", 0))
  return { f = f, bits = bits, n = 0 }
end
local function wav_write(w, x, a, b, gain, fade_from)
  -- x[a..b] * gain ; fondu linéaire de fade_from à b
  local bits = w.bits
  local fmt = bits == 24 and "i3" or "i2"
  local q = bits == 24 and 8388607 or 32767
  local CH = 256
  local buf = {}
  local i = a
  local fl = b - fade_from + 1
  while i <= b do
    local j = min(b, i + CH - 1)
    local cnt = 0
    for k = i, j do
      local v = x[k] * gain
      if k >= fade_from and fl > 0 then v = v * (b - k) / fl end
      v = floor(v * q + 0.5)
      if v > q then v = q elseif v < -q - 1 then v = -q - 1 end
      cnt = cnt + 1; buf[cnt] = v
    end
    w.f:write(string.pack("<" .. string.rep(fmt, cnt), table.unpack(buf, 1, cnt)))
    w.n = w.n + cnt
    i = j + 1
  end
end
local function wav_close(w)
  local bytes = w.n * w.bits // 8
  if bytes % 2 == 1 then w.f:write("\0") end
  w.f:seek("set", 4); w.f:write(string.pack("<I4", 36 + bytes + (bytes % 2)))
  w.f:seek("set", 40); w.f:write(string.pack("<I4", bytes))
  w.f:close()
end

local function write_kits_list()
  local base = reaper.GetResourcePath() .. "/Data/RMcustomdrums"
  local names = {}
  local i = 0
  while true do
    local d = reaper.EnumerateSubdirectories(kits_dir(), i)
    if not d then break end
    local f = io.open(kits_dir() .. "/" .. d .. "/kit.txt", "r")
    if f then f:close(); names[#names + 1] = d end
    i = i + 1
  end
  table.sort(names, function(x, y) return x:lower() < y:lower() end)
  local f = io.open(base .. "/kits.txt", "w")
  if f then f:write(table.concat(names, "\n") .. (#names > 0 and "\n" or "")); f:close() end
  return names
end
M.write_kits_list = write_kits_list

-- passe 2 : WAV + kit.txt
local function build_kit(yield)
  local A = ST.analysis
  if not A then A = analyze_all(yield) end
  if A.bits == 0 then ST.status = "Kit too large: lower the max layers or the max tail, then analyse again."; return false end
  local name = safe_name(ST.kitname)
  local dir = kits_dir() .. "/" .. name
  reaper.RecursiveCreateDirectory(dir, 0)
  -- index : articulations avec au moins une couche
  local keep, newidx = {}, {}
  for i, a in ipairs(ST.arts) do
    if #A.arts[i].layers > 0 then keep[#keep + 1] = i; newidx[a] = #keep - 1 end
  end
  if #keep == 0 then
    if (A.nomic or 0) > 0 then ST.status = "Hits found, but no mic for these pieces: assign the tracks in tab 1 (TRACKS)."
    elseif (A.silent or 0) > 0 then ST.status = "Hits found, but the assigned tracks are silent there: check tab 1 (TRACKS)."
    else ST.status = "No hit found: detect the hits (tab 3) first." end
    return false
  end
  -- pièces gardées : celles qui ont au moins une articulation
  local pkeep, pidx = {}, {}
  for _, i in ipairs(keep) do
    local pi = ST.arts[i].piece
    if not pidx[pi] then pkeep[#pkeep + 1] = pi; pidx[pi] = #pkeep - 1 end
  end
  table.sort(pkeep)
  for k, pi in ipairs(pkeep) do pidx[pi] = k - 1 end
  local L = {}
  local function w(v) L[#L + 1] = tostring(v) end
  local function wn(v) if math.type and math.type(v) == "integer" then w(v) else w(string.format("%.4f", v):gsub("%.?0+$", "")) end end
  w("RMCD"); w(2); w(A.bits); w(SR)
  w(#ST.groups)
  for _, g in ipairs(ST.groups) do w(g.name); w(#g.ch); w(g.damp) end
  w(#pkeep)
  for _, pi in ipairs(pkeep) do
    local p = ST.pieces[pi]
    w(p.name); w(p.type); w(#p.close); w(#p.close == 2 and p.mode or 0); w(p.pan or 0); w(1)
  end
  w(#keep)
  for n, i in ipairs(keep) do
    local a, r = ST.arts[i], A.arts[i]
    ST.status = "Writing " .. ST.pieces[a.piece].name .. " - " .. a.name
    ST.progress = (n - 1) / #keep
    local p = ST.pieces[a.piece]
    w(a.name); w(pidx[a.piece]); w(a.role); w(a.role == 4 and a.rank or 0)
    local alt = -1
    for _, b in ipairs(ST.arts) do if b.velsplit == a and newidx[b] then alt = newidx[b] end end
    w(alt); w(a.velsplit and -1 or (a.note or -1))
    w(#r.layers); w(r.pool); wn(r.lmin); wn(r.lmax); wn(r.scale)
    local wav = wav_open(dir .. "/" .. string.format("A%03d.wav", n), A.bits)
    if not wav then ST.status = "Cannot write in " .. dir; return false end
    local off = 0
    for _, ly in ipairs(r.layers) do
      wn(ly.level); w(off); w(ly.lc)
      for g = 1, #ST.groups do w(ly.lg[g]) end
      local cache = {}
      local close = read_chans(p.close, ly.t0, ly.n, cache)
      local fade = 480
      for _, c in ipairs(close) do wav_write(wav, c, 1, ly.lc, r.scale, ly.lc - fade + 1) end
      off = off + ly.lc * #close
      for g, gr in ipairs(ST.groups) do
        local chs = read_chans(gr.ch, ly.t0, ly.n, cache)
        for _, c in ipairs(chs) do wav_write(wav, c, 1, ly.lg[g], r.scale, ly.lg[g] - fade + 1) end
        off = off + ly.lg[g] * #chs
      end
      if yield then yield() end
    end
    wav_close(wav)
  end
  -- anciens fichiers en trop (kit reconstruit avec moins d'articulations)
  local k = #keep + 1
  while true do
    local pth = dir .. "/" .. string.format("A%03d.wav", k)
    local f = io.open(pth, "r")
    if not f then break end
    f:close(); os.remove(pth); k = k + 1
  end
  local f = io.open(dir .. "/kit.txt", "w")
  if not f then ST.status = "Cannot write kit.txt"; return false end
  f:write(table.concat(L, "\n") .. "\n"); f:close()
  release_accessors()
  write_kits_list()
  ST.progress = 1
  ST.status = string.format("Kit '%s' written: %d articulations, %d-bit. Open RMcustomdrums > KIT > RESCAN.", name, #keep, A.bits)
  return true
end
M.build_kit = build_kit

if RMCD_TEST then return M end

------------------------------------------------------------------------ interface (gfx, style Buddy)
local W, H = 1000, 640
local THEME = tonumber(reaper.GetExtState(EXT, "theme")) or 1
local tab = 1
local scroll = { 0, 0, 0, 0 }
local msg = ""
local mouse_prev = 0
local S, OX, OY = 1, 0, 0
local mx, my = 0, 0

local function acc_col(k)
  k = k or 1
  if THEME == 1 then gfx.set(0.424 * k, 0.851 * k, 0.780 * k, 1) else gfx.set(1.00 * k, 0.58 * k, 0.12 * k, 1) end
end
local function col(r, g, b) gfx.set(r, g, b, 1) end
local function R(x, y, w, h) gfx.rect(OX + x * S, OY + y * S, max(1, w * S), max(1, h * S), 1) end
local function font(i)
  local sz = ({ 14, 28, 12, 11 })[i]
  gfx.setfont(i, "Arial", floor(sz * S + 0.5), i == 2 and string.byte("b") or (i == 3 and string.byte("b") or 0))
end
local function T(x, y, s, align)
  local w, h = gfx.measurestr(s)
  gfx.x = OX + x * S - (align == "c" and w / 2 or (align == "r" and w or 0))
  gfx.y = OY + y * S - h / 2
  gfx.drawstr(s)
end
local function fit(s, wmax)
  if gfx.measurestr(s) <= wmax * S then return s end
  while #s > 1 and gfx.measurestr(s .. "…") > wmax * S do s = s:sub(1, -2) end
  return s .. "…"
end
local function inr(x, y, w, h) return mx >= x and mx < x + w and my >= y and my < y + h end
local clicked = false
local function button(x, y, w, h, label, on)
  if on then acc_col(1) else col(0.20, 0.21, 0.23) end
  R(x, y, w, h)
  if on then col(0.10, 0.06, 0.02) else col(0.78, 0.78, 0.80) end
  font(3); T(x + w / 2, y + h / 2, label, "c")
  if clicked and inr(x, y, w, h) then clicked = false; return true end
  return false
end

local function save_track_role(t) ext_set("track|" .. t.guid, role_str(t.role)) end
local function piece_key(p) return "ptype|" .. norm(p.name) end
local function art_key(a) return "art|" .. norm(ST.pieces[a.piece].name) .. "|" .. norm(a.name) end

local function refresh(keep)
  load_tracks()
  rebuild_model(keep)
end

-- menu à partir d'entrées {label, action, checked} ou {label, sub = {...}} (un seul niveau de sous-menu)
local function mlabel(s) return (s:gsub("|", "/"):gsub("^[!#<>]+", "")) end
local function popup(entries)
  local parts, acts = {}, {}
  for _, e in ipairs(entries) do
    if e.sub then
      parts[#parts + 1] = ">" .. mlabel(e.label)
      for i, f in ipairs(e.sub) do
        parts[#parts + 1] = (i == #e.sub and "<" or "") .. (f.checked and "!" or "") .. mlabel(f.label)
        acts[#acts + 1] = f.action
      end
    else
      parts[#parts + 1] = (e.checked and "!" or "") .. mlabel(e.label)
      acts[#acts + 1] = e.action
    end
  end
  gfx.x, gfx.y = gfx.mouse_x, gfx.mouse_y
  local r = gfx.showmenu(table.concat(parts, "|"))
  if r > 0 and acts[r] then acts[r]() end
end

local function role_label(t)
  local r = t.role
  if r.kind == "close" then
    local sl = ({ mic1 = "mic 1", mic2 = "mic 2", left = "left", right = "right", stereo = "stereo" })[r.slot] or r.slot
    return "CLOSE  " .. r.piece .. "  (" .. sl .. ")"
  elseif r.kind == "group" then
    return "AMBIENCE  " .. r.group .. "  (" .. r.slot .. ")"
  end
  return "IGNORED"
end

local function track_menu(t)
  local function set(role) t.role = role; save_track_role(t); rebuild_model(true) end
  local close = {}
  for _, p in ipairs(ST.pieces) do
    local slots = t.stereo and { "stereo", "mic1", "mic2" } or { "mic1", "mic2", "left", "right" }
    local sub = {}
    for _, sl in ipairs(slots) do
      sub[#sub + 1] = { label = ({ mic1 = "Mic 1", mic2 = "Mic 2 (second mono mic)", left = "Left of a pair", right = "Right of a pair", stereo = "Stereo" })[sl],
        checked = t.role.kind == "close" and norm(t.role.piece) == norm(p.name) and t.role.slot == sl,
        action = function() set({ kind = "close", piece = p.name, slot = sl }) end }
    end
    close[#close + 1] = { label = "Close mic: " .. p.name, sub = sub }
  end
  local amb = {}
  local gnames = {}
  for _, g in ipairs(ST.groups) do gnames[#gnames + 1] = g.name end
  local base = lr_of(t.name)
  local found = false
  for _, n in ipairs(gnames) do if norm(n) == norm(base) then found = true end end
  if not found then gnames[#gnames + 1] = base end
  for _, gn in ipairs(gnames) do
    local slots = t.stereo and { "stereo", "mono" } or { "mono", "left", "right" }
    local sub = {}
    for _, sl in ipairs(slots) do
      sub[#sub + 1] = { label = ({ mono = "Mono", left = "Left of a pair", right = "Right of a pair", stereo = "Stereo" })[sl],
        checked = t.role.kind == "group" and norm(t.role.group) == norm(gn) and t.role.slot == sl,
        action = function() set({ kind = "group", group = gn, slot = sl }) end }
    end
    amb[#amb + 1] = { label = "Ambience: " .. gn, sub = sub }
  end
  amb[#amb + 1] = { label = "Ambience: new group...", action = function()
    local ok, v = reaper.GetUserInputs("RM custom kit Buddy", 1, "Ambience group name,extrawidth=120", base)
    if ok and trim(v) ~= "" then set({ kind = "group", group = trim(v), slot = t.stereo and "stereo" or "mono" }) end
  end }
  local entries = {}
  for _, e in ipairs(close) do entries[#entries + 1] = e end
  for _, e in ipairs(amb) do entries[#entries + 1] = e end
  entries[#entries + 1] = { label = "Ignore this track", checked = t.role.kind == "ignore", action = function() set({ kind = "ignore" }) end }
  entries[#entries + 1] = { label = "Guess again from the name", action = function()
    reaper.SetProjExtState(0, EXT, "track|" .. t.guid, ""); rebuild_model(true) end }
  popup(entries)
end

local ROLE_NAMES = { [0] = "Normal", "Choke", "HH tight", "HH closed", "HH open", "HH pedal (chick)", "HH ching" }
local TYPE_NAMES = { [0] = "Shell", "Cymbal", "Hi-hat" }

local function art_role_label(a)
  if a.velsplit then return "Vel. split of " .. a.velsplit.name end
  local s = ROLE_NAMES[a.role] or "?"
  if a.role == 4 then s = s .. " " .. tostring(a.rank) end
  return s
end

local function art_menu(a)
  local p = ST.pieces[a.piece]
  local e = {}
  local roles = p.type == 2 and { 0, 2, 3, 4, 5, 6, 1 } or (p.type == 1 and { 0, 1 } or { 0 })
  for _, r in ipairs(roles) do
    e[#e + 1] = { label = ROLE_NAMES[r], checked = (not a.velsplit) and a.role == r, action = function()
      a.role = r; ext_set(art_key(a) .. "|role", r); ext_set(art_key(a) .. "|vs", "0")
      if r == 4 then
        local ok, v = reaper.GetUserInputs("RM custom kit Buddy", 1, "Opening (1 = least open),extrawidth=40", tostring(a.rank > 0 and a.rank or 1))
        if ok and tonumber(v) then a.rank = tonumber(v); ext_set(art_key(a) .. "|rank", a.rank) end
      end
      rebuild_model(true)
    end }
  end
  for _, b in ipairs(p.arts) do
    if b ~= a and not b.velsplit then
      e[#e + 1] = { label = "Velocity split of " .. b.name .. " (played from vel. 116)", checked = a.velsplit == b, action = function()
        ext_set(art_key(a) .. "|vs", "1"); a.velsplit = b; ext_set(art_key(a) .. "|role", 0); rebuild_model(true)
      end }
    end
  end
  popup(e)
end

local function type_menu(p)
  local e = {}
  for t = 0, 2 do
    e[#e + 1] = { label = TYPE_NAMES[t], checked = p.type == t, action = function()
      ext_set(piece_key(p), t)
      for _, a in ipairs(p.arts) do reaper.SetProjExtState(0, EXT, art_key(a) .. "|role", "") end
      rebuild_model(true)
    end }
  end
  popup(e)
end

local function note_name(n)
  if not n or n < 0 then return "--" end
  local nm = { "C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B" }
  return string.format("%d %s%d", n, nm[n % 12 + 1], n // 12 - 2)
end

-- tâche longue répartie sur plusieurs cycles
local job = nil
local function start_job(fn, done)
  job = { co = coroutine.create(function() local yield = function() coroutine.yield() end; return fn(yield) end), done = done }
end
local function run_job()
  if not job then return end
  local t = reaper.time_precise()
  while job and reaper.time_precise() - t < 0.06 do
    IN_JOB = true
    local ok, r = coroutine.resume(job.co, job.reply)
    IN_JOB = false
    job.reply = nil
    if ok and type(r) == "table" and r.read and coroutine.status(job.co) ~= "dead" then job.reply = r.read()
    elseif not ok then msg = "Error: " .. tostring(r); release_accessors(); job = nil; break end
    if coroutine.status(job.co) == "dead" then local d = job.done; job = nil; if d then d(r) end end
  end
end

local function region_under_cursor()
  local t = reaper.GetCursorPosition()
  for _, a in ipairs(ST.arts) do if t >= a.region.t0 and t < a.region.t1 then return a end end
end

------------------------------------------------------------------------ pages
local function page_tracks()
  font(3); col(0.62, 0.62, 0.64)
  T(30, 118, ST.folder and ("Folder: " .. ST.folder) or (#ST.tracks > 0 and "Selected tracks" or "Select the folder track of the drum recording (or the mic tracks)."))
  if button(W - 250, 106, 220, 24, "USE SELECTED FOLDER / TRACKS") then refresh(true); msg = #ST.tracks .. " tracks loaded." end
  font(4); col(0.55, 0.55, 0.57)
  T(30, 146, "Click a role to change it. Close mics are linked to the pieces of the regions; ambience tracks form groups (L/R pairs = one stereo group).")
  local y0, rh = 168, 26
  local rows = floor((H - 60 - y0) / rh)
  scroll[1] = clamp(scroll[1], 0, max(0, #ST.tracks - rows))
  for k = 1, rows do
    local t = ST.tracks[k + scroll[1]]
    if not t then break end
    local y = y0 + (k - 1) * rh
    col(0.095, 0.10, 0.108); R(30, y, W - 60, rh - 4)
    font(3); col(0.86, 0.86, 0.88); T(42, y + 11, fit(t.name, 330))
    font(4); col(0.55, 0.55, 0.57); T(390, y + 11, t.stereo and "stereo" or "mono")
    local lab = role_label(t)
    local on = t.role.kind ~= "ignore"
    if button(460, y + 1, W - 500, rh - 6, lab, on) then track_menu(t) end
  end
  if #ST.tracks == 0 then font(1); col(0.62, 0.62, 0.64); T(W / 2, 300, "No track: select the folder of your drum tracks, then click the button above.", "c") end
end

local function page_regions()
  font(3); col(0.62, 0.62, 0.64)
  T(30, 118, #ST.arts .. " articulations in " .. #ST.pieces .. " pieces (regions named  Piece - Articulation)")
  if button(W - 470, 106, 210, 24, "ADD REGION (TIME SEL.)") then
    local s, e = reaper.GetSet_LoopTimeRange(false, false, 0, 0, false)
    if e <= s then msg = "Make a time selection around the hits first."
    else
      local ok, v = reaper.GetUserInputs("RM custom kit Buddy", 1, "Region name (Piece - Articulation),extrawidth=160", "Snare - Center")
      if ok and trim(v) ~= "" then reaper.AddProjectMarker2(0, true, s, e, trim(v), -1, 0); rebuild_model(true) end
    end
  end
  if button(W - 250, 106, 220, 24, "RELOAD REGIONS") then rebuild_model(true) end
  font(4); col(0.55, 0.55, 0.57)
  T(30, 146, "PIECE TYPE: Shell / Cymbal / Hi-hat.   ROLE: choke, hi-hat zones (CC4) or velocity split.   NOTE: default MIDI note in the plug-in.")
  local y0, rh = 168, 24
  local rows = floor((H - 60 - y0) / rh)
  scroll[2] = clamp(scroll[2], 0, max(0, #ST.arts - rows))
  local lastp = nil
  for k = 1, rows do
    local a = ST.arts[k + scroll[2]]
    if not a then break end
    local p = ST.pieces[a.piece]
    local y = y0 + (k - 1) * rh
    col(0.095, 0.10, 0.108); R(30, y, W - 60, rh - 3)
    font(3); col(0.86, 0.86, 0.88); T(42, y + 10, fit(p.name, 150)); col(0.70, 0.70, 0.72); T(200, y + 10, fit(a.name, 190))
    if button(400, y + 1, 90, rh - 5, TYPE_NAMES[p.type], p.type > 0) then type_menu(p) end
    if button(500, y + 1, 220, rh - 5, art_role_label(a), a.role > 0 or a.velsplit ~= nil) then art_menu(a) end
    local nl = a.velsplit and "VEL" or note_name(a.note)
    if button(730, y + 1, 100, rh - 5, nl, false) and not a.velsplit then
      local ok, v = reaper.GetUserInputs("RM custom kit Buddy", 1, "MIDI note (0-127; empty = none),extrawidth=40", a.note >= 0 and tostring(a.note) or "")
      if ok then local n = tonumber(v); a.note = n and clamp(floor(n), 0, 127) or -1; ext_set(art_key(a) .. "|note", a.note) end
    end
    local nh = #hit_markers(a.region.t0, a.region.t1)
    font(4); if nh == 0 then col(1, 0.4, 0.35) else col(0.6, 0.6, 0.62) end
    T(W - 46, y + 10, nh .. " hits", "r")
  end
  if #ST.arts == 0 then font(1); col(0.62, 0.62, 0.64); T(W / 2, 300, "No region: create one region per articulation, e.g. 'Kick - Hit', 'Snare - Rimshot', 'HH - Open 1'.", "c") end
end

local function page_hits()
  font(3); col(0.62, 0.62, 0.64)
  T(30, 118, "Hits are project markers named 'hit' inside each region. Detect, then check them: move, delete or add markers ('hit') by hand.")
  local function knob(x, y, label, val, unit, step, lo, hi, key)
    font(4); col(0.58, 0.58, 0.60); T(x, y, label)
    if button(x + 120, y - 11, 24, 22, "-") then ST[key] = clamp(val - step, lo, hi); ext_set(key, ST[key]) end
    col(0.05, 0.05, 0.055); R(x + 148, y - 11, 80, 22); acc_col(1); font(3); T(x + 188, y, tostring(ST[key]) .. unit, "c")
    if button(x + 232, y - 11, 24, 22, "+") then ST[key] = clamp(val + step, lo, hi); ext_set(key, ST[key]) end
  end
  knob(30, 162, "SENSITIVITY", ST.sens, " dB", 5, 10, 70, "sens")
  knob(330, 162, "MIN GAP", ST.gap, " ms", 10, 10, 1000, "gap")
  knob(630, 162, "MAX TAIL", ST.maxtail, " s", 1, 1, 20, "maxtail")
  if button(30, 200, 200, 26, "DETECT ALL REGIONS") then
    reaper.Undo_BeginBlock()
    local tot = 0
    for _, a in ipairs(ST.arts) do tot = tot + detect_region(a) end
    release_accessors()
    reaper.Undo_EndBlock("RM custom kit Buddy: detect hits", -1)
    ST.analysis = nil
    msg = tot .. " hits marked in " .. #ST.arts .. " regions."
  end
  if button(240, 200, 240, 26, "DETECT REGION AT EDIT CURSOR") then
    local a = region_under_cursor()
    if a then
      reaper.Undo_BeginBlock(); local n = detect_region(a); release_accessors(); reaper.Undo_EndBlock("RM custom kit Buddy: detect hits", -1)
      ST.analysis = nil; msg = n .. " hits marked in " .. ST.pieces[a.piece].name .. " - " .. a.name .. "."
    else msg = "Put the edit cursor inside a region." end
  end
  if button(490, 200, 200, 26, "CLEAR ALL HIT MARKERS") then
    if reaper.MB("Delete every 'hit' marker inside the regions?", "RM custom kit Buddy", 4) == 6 then
      reaper.Undo_BeginBlock()
      for _, a in ipairs(ST.arts) do clear_hit_markers(a.region.t0, a.region.t1) end
      reaper.Undo_EndBlock("RM custom kit Buddy: clear hit markers", -1)
      ST.analysis = nil
    end
  end
  font(4); col(0.55, 0.55, 0.57)
  T(30, 246, "Sensitivity: how far below the loudest hit of a region a hit is still detected.  Min gap: shortest time between two hits (flams, rolls).")
  T(30, 262, "Max tail: longest sample kept per hit.  Leave each hit ring out before the next one: a tail cut by the next hit is reported in BUILD.")
  local y0, rh = 286, 22
  local rows = floor((H - 60 - y0) / rh)
  scroll[3] = clamp(scroll[3], 0, max(0, #ST.arts - rows))
  for k = 1, rows do
    local a = ST.arts[k + scroll[3]]
    if not a then break end
    local y = y0 + (k - 1) * rh
    col(0.095, 0.10, 0.108); R(30, y, W - 60, rh - 3)
    local nh = #hit_markers(a.region.t0, a.region.t1)
    font(3); col(0.86, 0.86, 0.88); T(42, y + 9, fit(ST.pieces[a.piece].name .. " - " .. a.name, 380))
    font(4); if nh == 0 then col(1, 0.4, 0.35) else acc_col(0.9) end; T(440, y + 9, nh .. " hits")
    col(0.55, 0.55, 0.57); T(520, y + 9, string.format("%.1f s", a.region.t1 - a.region.t0))
    if button(W - 140, y + 1, 100, rh - 5, "GO TO", false) then reaper.SetEditCurPos(a.region.t0, true, false) end
  end
end

local function page_build()
  font(3); col(0.62, 0.62, 0.64)
  T(30, 118, "KIT NAME")
  col(0.05, 0.05, 0.055); R(120, 106, 360, 24); acc_col(1); T(300, 118, fit(ST.kitname, 340), "c")
  if clicked and inr(120, 106, 360, 24) then
    clicked = false
    local ok, v = reaper.GetUserInputs("RM custom kit Buddy", 1, "Kit name,extrawidth=200", ST.kitname)
    if ok and trim(v) ~= "" then ST.kitname = safe_name(v); ext_set("kitname", ST.kitname) end
  end
  font(4); col(0.58, 0.58, 0.60); T(520, 118, "MAX LAYERS / ARTICULATION")
  if button(700, 107, 24, 22, "-") then ST.maxlayers = clamp(ST.maxlayers - 4, 2, 128); ext_set("maxlayers", ST.maxlayers); ST.analysis = nil end
  col(0.05, 0.05, 0.055); R(728, 107, 60, 22); acc_col(1); font(3); T(758, 118, tostring(ST.maxlayers), "c")
  if button(792, 107, 24, 22, "+") then ST.maxlayers = clamp(ST.maxlayers + 4, 2, 128); ext_set("maxlayers", ST.maxlayers); ST.analysis = nil end
  -- groupes : étouffés avec le proche au retrigger ?
  font(4); col(0.58, 0.58, 0.60); T(30, 152, "AMBIENCE GROUPS (lit = damped with the close mic on a retrigger, like overheads)")
  for i, g in ipairs(ST.groups) do
    if button(30 + (i - 1) * 118, 164, 112, 22, fit(g.name, 100) .. (#g.ch == 2 and "  ST" or "  M"), g.damp == 1) then
      g.damp = 1 - g.damp; ext_set("gdamp|" .. norm(g.name), g.damp)
    end
  end
  if #ST.groups == 0 then col(0.45, 0.45, 0.47); T(30, 175, "(none)") end
  if not job then
    if button(30, 204, 200, 30, "ANALYSE") then
      start_job(function(y) return analyze_all(y) end, function(A) msg = "Analysis done." end)
    end
    if button(240, 204, 200, 30, "BUILD KIT", true) then
      local dir = kits_dir() .. "/" .. safe_name(ST.kitname)
      local f = io.open(dir .. "/kit.txt", "r")
      local go = true
      if f then f:close(); go = reaper.MB("The kit '" .. safe_name(ST.kitname) .. "' already exists. Replace it?", "RM custom kit Buddy", 4) == 6 end
      if go then start_job(function(y) return build_kit(y) end, function(ok) msg = ST.status end) end
    end
  else
    col(0.05, 0.05, 0.055); R(30, 204, 410, 30); acc_col(0.8); R(30, 204, 410 * clamp(ST.progress, 0, 1), 30)
    col(0.95, 0.95, 0.95); font(3); T(235, 219, string.format("%.0f %%", 100 * ST.progress), "c")
  end
  font(4); col(0.62, 0.62, 0.64); T(460, 219, fit(ST.status or "", W - 500))
  local A = ST.analysis
  local y = 256
  if A then
    local nl = 0
    for _, r in ipairs(A.arts) do nl = nl + #r.layers end
    font(3); acc_col(1); T(30, y, "ANALYSIS")
    font(4); col(0.80, 0.80, 0.82)
    local mb = A.total * (A.bits == 24 and 3 or 2) / 1000000
    T(30, y + 22, string.format("%d articulations, %d layers, %.1f M samples  ->  %s", #ST.arts, nl, A.total / 1000000,
      A.bits == 0 and "TOO LARGE" or string.format("%d-bit kit, about %.0f MB", A.bits, mb)))
    -- jauge mémoire (capacité du plug-in en 24 bits et en 16 bits)
    local gw = 600
    col(0.05, 0.05, 0.055); R(30, y + 38, gw, 14)
    local f24 = clamp(A.mem24, 0, 1)
    if A.mem24 <= 0.97 then acc_col(0.9) else col(1, 0.55, 0.2) end
    R(30, y + 38, gw * f24, 14)
    col(0.85, 0.85, 0.87); T(gw + 40, y + 45, string.format("memory: %.0f %% of the 24-bit budget, %.0f %% of the 16-bit budget", 100 * A.mem24, 100 * A.mem16))
    col(0.62, 0.62, 0.64)
    local warn = {}
    if A.cut > 0 then warn[#warn + 1] = A.cut .. " tails cut by the next hit (or by MAX TAIL)" end
    if A.clip > 0 then warn[#warn + 1] = A.clip .. " clipped hits" end
    if (A.nohit or 0) > 0 then warn[#warn + 1] = A.nohit .. " articulations without hits (skipped)" end
    if (A.nomic or 0) > 0 then warn[#warn + 1] = A.nomic .. " articulations without mic: see tab 1 (skipped)" end
    if (A.silent or 0) > 0 then warn[#warn + 1] = A.silent .. " articulations silent on their tracks (skipped)" end
    if #warn > 0 then col(1, 0.6, 0.35); T(30, y + 70, "Check: " .. table.concat(warn, "   |   ")) else col(0.6, 0.8, 0.6); T(30, y + 70, "No problem found.") end
    local yy = y + 96
    font(4)
    for i, a in ipairs(ST.arts) do
      if yy > H - 70 then col(0.5, 0.5, 0.52); T(30, yy, "..."); break end
      local r = A.arts[i]
      local c = ((i - 1) % 2) * 480
      if (i - 1) % 2 == 0 and i > 1 then yy = yy + (((A.silent or 0) > 0) and 34 or 16) end
      col(0.75, 0.75, 0.77)
      T(30 + c, yy, fit(ST.pieces[a.piece].name .. " - " .. a.name, 220))
      col(0.55, 0.55, 0.57)
      if #r.layers == 0 then
        col(1, 0.6, 0.35)
        T(260 + c, yy, r.nhits == 0 and "no hit" or (r.nomic and (r.nhits .. " hits, no mic") or (r.nhits .. " hits, silent")))
        if r.nhits > 0 and not r.nomic then
          col(0.55, 0.55, 0.57)
          T(30 + c, yy + 15, fit("  mic: " .. (#r.mics > 0 and table.concat(r.mics, " + ") or "(ambience only)") .. "   first hit " .. (r.first or "?"), 440))
        end
      else
        T(260 + c, yy, string.format("%d %s%s%s", #r.layers, r.pool == 1 and "RR" or "VEL", r.cut > 0 and ("  cut " .. r.cut) or "", r.clip > 0 and ("  clip " .. r.clip) or ""))
      end
    end
  else
    font(4); col(0.55, 0.55, 0.57)
    T(30, y, "ANALYSE reads every hit and measures layers, tails and memory. BUILD KIT writes the kit (WAV files + kit.txt) for RMcustomdrums.")
  end
end

------------------------------------------------------------------------ boucle
local function draw()
  S = max(0.6, min(2.5, min(gfx.w / W, gfx.h / H)))
  OX = floor((gfx.w - W * S) / 2); OY = floor((gfx.h - H * S) / 2)
  mx, my = (gfx.mouse_x - OX) / S, (gfx.mouse_y - OY) / S
  clicked = (gfx.mouse_cap & 1) == 1 and (mouse_prev & 1) == 0
  col(0.07, 0.07, 0.075); gfx.rect(0, 0, gfx.w, gfx.h, 1)
  col(0.115, 0.12, 0.13); R(10, 10, W - 20, H - 20)
  col(0.25, 0.25, 0.27); R(18, 18, 6, 6); R(W - 24, 18, 6, 6); R(18, H - 24, 6, 6); R(W - 24, H - 24, 6, 6)
  font(2); acc_col(1); T(30, 40, "RM custom kit Buddy")
  local tw = gfx.measurestr("RM custom kit Buddy") / S
  if clicked and inr(30, 24, tw, 32) then
    local now = reaper.time_precise()
    if now - (ST.lastclick or 0) < 0.4 then THEME = 1 - THEME; reaper.SetExtState(EXT, "theme", THEME, true) end
    ST.lastclick = now
  end
  font(3); col(0.62, 0.62, 0.64); T(30 + tw + 14, 44, "K I T   B U I L D E R   F O R   R M c u s t o m d r u m s")
  font(1); col(0.62, 0.62, 0.64); T(W - 30, 34, "ReNo Mellow " .. VERSION, "r")
  acc_col(1); R(30, 62, W - 60, 2)
  local tabs = { "1  TRACKS", "2  REGIONS", "3  HITS", "4  BUILD" }
  for i, l in ipairs(tabs) do if button(30 + (i - 1) * 128, 72, 122, 24, l, tab == i) and not job then tab = i end end
  if tab == 1 then page_tracks() elseif tab == 2 then page_regions() elseif tab == 3 then page_hits() else page_build() end
  font(4); col(0.62, 0.62, 0.64); T(30, H - 30, fit(msg, W - 60))
  -- molette : défilement des listes
  if gfx.mouse_wheel ~= 0 then
    scroll[tab] = max(0, scroll[tab] - (gfx.mouse_wheel > 0 and 3 or -3))
    gfx.mouse_wheel = 0
  end
  mouse_prev = gfx.mouse_cap
  gfx.update()
end

local function loop()
  local c = gfx.getchar()
  if c < 0 or c == 27 then
    reaper.SetExtState(EXT, "wnd", string.format("%d %d", gfx.w, gfx.h), true)
    release_accessors()
    return
  end
  run_job()
  draw()
  reaper.defer(loop)
end

if RMCD_UITEST then
  return { draw = draw, set_tab = function(t) tab = t end, refresh = refresh, run_job = run_job,
    job = function() return job end, track_menu = track_menu, art_menu = art_menu, type_menu = type_menu, ST = ST }
end

-- démarrage
ST.sens = tonumber(ext_get("sens", "40")) or 40
ST.gap = tonumber(ext_get("gap", "60")) or 60
ST.maxtail = tonumber(ext_get("maxtail", "6")) or 6
ST.maxlayers = tonumber(ext_get("maxlayers", "32")) or 32
ST.kitname = ext_get("kitname", "My kit")
refresh(true)
local ww, hh = (reaper.GetExtState(EXT, "wnd") or ""):match("(%d+) (%d+)")
gfx.init("RM custom kit Buddy", tonumber(ww) or W, tonumber(hh) or H, 0)
gfx.ext_retina = 1
reaper.atexit(release_accessors)
loop()
