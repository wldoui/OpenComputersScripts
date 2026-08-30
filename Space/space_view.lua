--[[
  OPEN SPACE CONTROL // ORBITAL TERMINAL
  ---------------------------------------------------------------
  Standalone OpenComputers 1.8.9a script. No installer, no files
  written to disk, no HBM energy network, no reactors, no hologram
  projector, no voxel rendering in the world. Everything happens
  on a single GPU/Screen using text + block characters.

  API HONESTY NOTE:
  ntm_stardar (HBM's Nuclear Tech / HBM Space OC integration) only
  exposes:
      getCurrentPlanet()
      getPlanetStats(name)  -> name, parent, star, tidallyLockedTo,
                                axialTilt, landable, massKg,
                                processingLevel, radiusKm,
                                semiMajorAxisKm, sunPower,
                                surfaceGravity, rotationalPeriod,
                                orbitalPeriod
      getSatellites(name)   -> list of child body names
  There is NO getBodies()/getAllPlanets() call. This script never
  invents one. Instead it discovers the whole system honestly:
    1) start at getCurrentPlanet()
    2) climb up via .parent until a body with no parent is found
       (that is the root/star)
    3) walk back down recursively via getSatellites() to map
       every planet and moon that actually exists in this save

  Controls:
    UP/DOWN   - move selection in the body list
    ENTER     - focus selected body (updates orbit strip + info)
    TAB       - toggle orbit-strip panel size
    R         - rescan the system from ntm_stardar
    Q         - quit, restores the terminal
    mouse     - click a row in the left list to select it
]]--

local component   = require("component")
local event       = require("event")
local keyboard     = require("keyboard")
local unicode     = require("unicode")
local computer    = require("computer")
local term        = require("term")

-- ===================== SETUP =====================

if not component.isAvailable("gpu") then
  error("No GPU/Screen attached to this computer.")
end

local gpu = component.gpu
pcall(function()
  local mw, mh = gpu.maxResolution()
  gpu.setResolution(mw, mh)
end)

local W, H = gpu.getResolution()

local COL_BG        = 0x000000
local COL_FRAME     = 0x33CCCC
local COL_TITLE     = 0x55FFFF
local COL_TEXT      = 0xC0F0F0
local COL_DIM       = 0x336666
local COL_SELECT_BG = 0x114444
local COL_STATUS_OK = 0x55FF55
local COL_STATUS_ERR= 0xFF5555
local COL_ROCKY     = 0xFFAA33
local COL_GAS       = 0x77AAFF
local COL_STAR      = 0xFFFF55

-- ===================== STATE =====================

local bodies      = {}   -- name -> stats table
local order       = {}   -- discovery order
local rootName    = nil
local flatList    = {}   -- {name=, depth=}
local selected    = 1
local statusMsg   = "Idle. Press R to scan."
local statusColor = COL_TEXT
local frame       = 0
local orbitTall   = false

-- ===================== SMALL UTILS =====================

local function clamp(v, lo, hi)
  if v < lo then return lo end
  if v > hi then return hi end
  return v
end

local function padRight(s, len)
  s = s or ""
  local n = unicode.len(s)
  if n >= len then return unicode.sub(s, 1, len) end
  return s .. string.rep(" ", len - n)
end

local function hashName(str)
  local h = 5381
  for i = 1, #str do
    h = (h * 33 + string.byte(str, i)) % 2147483647
  end
  return h
end

local function fmtNum(n, decimals)
  if n == nil then return "?" end
  decimals = decimals or 2
  return string.format("%." .. decimals .. "f", n)
end

-- ===================== SAFE NTM_STARDAR API WRAPPER =====================
-- Every call is guarded: real API can throw (component absent/out of
-- range) or return (nil, "error string") on bad input. Both handled.

local stardar = nil

local function bindStardar()
  if component.isAvailable("ntm_stardar") then
    stardar = component.ntm_stardar
    return true
  end
  stardar = nil
  return false
end

local function apiGetCurrentPlanet()
  if not stardar then return nil, "ntm_stardar not attached" end
  local ok, name = pcall(stardar.getCurrentPlanet)
  if not ok then return nil, tostring(name) end
  if name == nil then return nil, "no current planet reported" end
  return name
end

local function apiGetPlanetStats(name)
  if not stardar then return nil, "ntm_stardar not attached" end
  local ok, r1, r2, r3, r4, r5, r6, r7, r8, r9, r10, r11, r12, r13, r14 =
    pcall(stardar.getPlanetStats, name)
  if not ok then return nil, tostring(r1) end
  if r1 == nil then return nil, r2 or "unknown body" end
  return {
    name             = r1,
    parent           = r2,
    star             = r3,
    tidallyLockedTo  = r4,
    axialTilt        = r5,
    landable         = r6,
    massKg           = r7,
    processingLevel  = r8,
    radiusKm         = r9,
    semiMajorAxisKm  = r10,
    sunPower         = r11,
    surfaceGravity   = r12,
    rotationalPeriod = r13,
    orbitalPeriod    = r14,
  }
end

local function apiGetSatellites(name)
  if not stardar then return {}, "ntm_stardar not attached" end
  local ok, packed = pcall(function() return table.pack(stardar.getSatellites(name)) end)
  if not ok then return {}, tostring(packed) end
  if packed.n == 0 or packed[1] == nil then
    return {}, packed[2] or "no satellites / unknown body"
  end
  local list = {}
  for i = 1, packed.n do
    if packed[i] ~= nil then list[#list + 1] = packed[i] end
  end
  return list
end

-- ===================== KNOWN SYSTEM ROSTER (STRUCTURE-ONLY FALLBACK) =====================
-- This is NOT invented API data. It's the static body/parent roster you
-- already provided (source: "NTM-Space 1.12.2-0.9.2 SolarSystem"). It is
-- used ONLY to know which names exist and who their parent is, so the
-- tree stays complete even if a live getSatellites() call on your build
-- returns a partial/contextual list (observed: getSatellites('kerbol')
-- only returned one moon instead of every planet). Every numeric stat
-- shown in the UI still comes from the LIVE getPlanetStats() call, never
-- from this table - if live stats aren't available for a name, that body
-- is shown as a stub and marked accordingly.

local STATIC_CHILDREN = {
  kerbol = { "moho", "eve", "kerbin", "duna", "dres", "jool", "sarnus", "urlum", "neidon", "plock" },
  eve    = { "gilly" },
  kerbin = { "mun", "minmus" },
  duna   = { "ike" },
  jool   = { "laythe", "vall", "tylo", "bop", "pol" },
  sarnus = { "hale", "ovok", "eeloo", "slate", "tekto" },
  urlum  = { "polta", "priax", "wal" },
  wal    = { "tal" },
  neidon = { "nissee", "thatmo" },
  plock  = { "karen" },
}

-- ===================== SYSTEM DISCOVERY (BFS/DFS, real API only) =====================

local lastError = nil

local function findRoot(startName)
  local seen = {}
  local current = startName
  for _ = 1, 64 do
    if seen[current] then return current end
    seen[current] = true
    local stats, err = apiGetPlanetStats(current)
    if not stats then
      lastError = string.format("getPlanetStats('%s') failed: %s", tostring(current), tostring(err))
      return current
    end
    if stats.parent == nil or stats.parent == "" then
      return current
    end
    current = stats.parent
  end
  return current
end

local staticOnlyNames = {}

local function visit(name, depth, visited)
  if visited[name] then return end
  visited[name] = true

  local stats, err = apiGetPlanetStats(name)
  local liveSats, satErr = apiGetSatellites(name)

  -- Union live satellites with the known static roster for this name,
  -- so the tree can't collapse to "just one moon" if the live call is
  -- contextual/partial. Anything ONLY present in the static list is
  -- flagged so the UI can show it's structural knowledge, not a live
  -- sensor reading.
  local liveSet = {}
  local sats = {}
  for _, s in ipairs(liveSats) do
    liveSet[s] = true
    sats[#sats + 1] = s
  end
  if STATIC_CHILDREN[name] then
    for _, s in ipairs(STATIC_CHILDREN[name]) do
      if not liveSet[s] then
        sats[#sats + 1] = s
        staticOnlyNames[s] = true
      end
    end
  end

  if not stats then
    -- getPlanetStats() failed for this name. This is expected for the
    -- root star in some builds (stats aren't queryable for the star
    -- itself). Keep a minimal stub instead of dropping the whole
    -- subtree, and keep walking its satellites via getSatellites().
    stats = {
      name = name,
      parent = nil,
      star = name,
      isStub = true,
      statsError = err,
    }
    lastError = string.format(
      "getPlanetStats('%s') unavailable (%s) - kept as root/star stub",
      tostring(name), tostring(err))
  end

  if satErr and #liveSats == 0 then
    lastError = string.format("getSatellites('%s') failed: %s", tostring(name), tostring(satErr))
  end

  stats.satellites = sats
  stats.depth = depth
  bodies[name] = stats
  order[#order + 1] = name

  for _, s in ipairs(sats) do
    visit(s, depth + 1, visited)
  end
end

local function scanSystem()
  bodies = {}
  order = {}
  rootName = nil
  lastError = nil
  staticOnlyNames = {}

  if not stardar then
    return false, "ntm_stardar not connected (attach via OC cable, no adapter needed)"
  end

  local current, err = apiGetCurrentPlanet()
  if not current then
    return false, "getCurrentPlanet failed: " .. tostring(err)
  end

  local root = findRoot(current)
  local visited = {}
  visit(root, 0, visited)
  rootName = root

  if #order == 0 then
    return false, "discovery produced no bodies. Last error: " .. tostring(lastError or "unknown")
  end
  return true
end

local function buildFlatList()
  flatList = {}
  if not rootName or not bodies[rootName] then return end
  local function walk(name, depth)
    flatList[#flatList + 1] = { name = name, depth = depth }
    local stats = bodies[name]
    if stats and stats.satellites then
      for _, s in ipairs(stats.satellites) do
        if bodies[s] then walk(s, depth + 1) end
      end
    end
  end
  walk(rootName, 0)
end

local function rescan()
  statusMsg, statusColor = "Scanning system via ntm_stardar...", COL_TEXT
  local ok, err = scanSystem()
  if ok then
    buildFlatList()
    selected = clamp(selected, 1, #flatList)
    statusMsg = string.format("Scan OK: %d bodies mapped from root '%s'", #order, tostring(rootName))
    statusColor = COL_STATUS_OK
  else
    statusMsg = "Scan failed: " .. tostring(err)
    statusColor = COL_STATUS_ERR
  end
end

-- ===================== BLOCKY PSEUDO-3D PLANET RENDERER =====================
-- Not a smooth sphere: quantized block texture (Minecraft-style),
-- animated by scrolling columns to fake rotation. No voxels, no
-- hologram, pure text-cell graphics.

local ART_W, ART_H = 23, 11
local SOLID_CHARS = { "█", "▓", "▒", "▓" }
local GAS_CHARS   = { "▓", "▒", "░", "▒" }
local STAR_CHARS  = { "█", "▓", "▒", "░" }

local function buildTexture(stats)
  local seed = hashName(stats.name)
  local w, h = ART_W, ART_H
  local cx, cy = w / 2, h / 2
  local rx, ry = w / 2 - 1, h / 2 - 0.6
  local tex = {}
  for r = 0, h - 1 do
    tex[r] = {}
    for c = 0, w - 1 do
      local nx = (c - cx) / rx
      local ny = (r - cy) / ry
      if nx * nx + ny * ny <= 1 then
        seed = (seed * 1103515245 + 12345) % 2147483648
        tex[r][c] = (seed % 4) + 1
      else
        tex[r][c] = 0
      end
    end
  end
  return tex
end

local function isStarBody(stats)
  return stats.name == rootName
end

local function renderPlanetArt(stats, frameNum)
  stats._tex = stats._tex or buildTexture(stats)
  local tex = stats._tex
  local palette, color
  if isStarBody(stats) then
    palette, color = STAR_CHARS, COL_STAR
  elseif stats.landable then
    palette, color = SOLID_CHARS, COL_ROCKY
  else
    palette, color = GAS_CHARS, COL_GAS
  end

  local shift = math.floor(frameNum / 2) % ART_W
  local lines = {}
  for r = 0, ART_H - 1 do
    local row = {}
    for c = 0, ART_W - 1 do
      local sc = (c + shift) % ART_W
      local idx = tex[r][sc]
      row[#row + 1] = (idx == 0) and " " or palette[idx]
    end
    lines[#lines + 1] = table.concat(row)
  end
  return lines, color
end

-- ===================== LAYOUT =====================

local LIST_X, LIST_Y = 2, 4
local LIST_W = math.max(20, math.floor(W * 0.34))
local LIST_H = H - 7

local INFO_X = LIST_X + LIST_W + 2
local INFO_W = W - INFO_X - 1
local ART_Y  = LIST_Y
local STATS_Y = ART_Y + ART_H + 2

-- ===================== DRAWING =====================

local function setC(fg, bg)
  gpu.setForeground(fg or COL_TEXT)
  if bg then gpu.setBackground(bg) end
end

local function box(x, y, w, h, title)
  setC(COL_FRAME, COL_BG)
  gpu.set(x, y, "╔" .. string.rep("═", w - 2) .. "╗")
  for i = 1, h - 2 do
    gpu.set(x, y + i, "║")
    gpu.set(x + w - 1, y + i, "║")
  end
  gpu.set(x, y + h - 1, "╚" .. string.rep("═", w - 2) .. "╝")
  if title then
    setC(COL_TITLE, COL_BG)
    gpu.set(x + 2, y, " " .. title .. " ")
  end
end

local function drawHeader()
  setC(COL_BG, COL_BG)
  gpu.fill(1, 1, W, H, " ")
  setC(COL_TITLE, COL_BG)
  gpu.set(2, 1, "OPEN SPACE CONTROL // ORBITAL TERMINAL")
  setC(COL_DIM, COL_BG)
  local link = stardar and "STARDAR: LINKED" or "STARDAR: NOT FOUND"
  gpu.set(W - unicode.len(link) - 1, 1, link)
end

local function drawList()
  box(LIST_X, LIST_Y, LIST_W, LIST_H, "SYSTEM BODIES")
  local innerH = LIST_H - 2
  local top = clamp(selected - math.floor(innerH / 2), 1, math.max(1, #flatList - innerH + 1))
  for row = 0, innerH - 1 do
    local idx = top + row
    local entry = flatList[idx]
    local y = LIST_Y + 1 + row
    if entry then
      local stats = bodies[entry.name]
      local marker = "."
      local fg = COL_TEXT
      if isStarBody(stats) then marker, fg = "*", COL_STAR
      elseif staticOnlyNames[entry.name] then marker, fg = "?", COL_DIM
      elseif stats.landable then marker, fg = "o", COL_ROCKY
      else marker, fg = "0", COL_GAS end
      local label = string.rep("  ", entry.depth) .. marker .. " " .. entry.name
      if idx == selected then
        setC(0x000000, COL_SELECT_BG)
        gpu.set(LIST_X + 1, y, padRight(label, LIST_W - 2))
      else
        setC(fg, COL_BG)
        gpu.set(LIST_X + 1, y, padRight(label, LIST_W - 2))
      end
    end
  end
end

local function drawArtAndInfo()
  local sel = flatList[selected]
  box(INFO_X, ART_Y, INFO_W, ART_H + 2, "VIEWPORT")
  if not sel then
    setC(COL_DIM, COL_BG)
    gpu.set(INFO_X + 2, ART_Y + 2, "No body selected. Press R to scan.")
    return
  end
  local stats = bodies[sel.name]
  local artLines, color = renderPlanetArt(stats, frame)
  local ox = INFO_X + math.floor((INFO_W - ART_W) / 2)
  setC(color, COL_BG)
  for i, line in ipairs(artLines) do
    gpu.set(ox, ART_Y + 1 + i, line)
  end
  setC(COL_TITLE, COL_BG)
  gpu.set(INFO_X + 2, ART_Y + ART_H + 1, string.upper(stats.name))

  -- stats panel
  box(INFO_X, STATS_Y, INFO_W, H - STATS_Y - 3, "TELEMETRY")
  local lines
  if stats.isStub then
    lines = {
      "ROOT / STAR",
      "",
      string.format("SATELLITES  %d", stats.satellites and #stats.satellites or 0),
      "",
      "getPlanetStats() is not queryable for",
      "this body on your build (treated as",
      "the system's root/star).",
    }
  else
    lines = {
      string.format("PARENT      %s", tostring(stats.parent or "-")),
      string.format("STAR        %s", tostring(stats.star or "-")),
      string.format("LOCKED TO   %s", tostring(stats.tidallyLockedTo or "-")),
      string.format("LANDABLE    %s", tostring(stats.landable)),
      string.format("RADIUS      %s km", fmtNum(stats.radiusKm, 1)),
      string.format("MASS        %s kg", tostring(stats.massKg)),
      string.format("GRAVITY     %s m/s^2", fmtNum(stats.surfaceGravity, 3)),
      string.format("SEMI-MAJOR  %s km", fmtNum(stats.semiMajorAxisKm, 0)),
      string.format("SUN POWER   %s %%", fmtNum((stats.sunPower or 0) * 100, 2)),
      string.format("ORBIT PER.  %s days", fmtNum(stats.orbitalPeriod, 2)),
      string.format("ROT PERIOD  %s ticks", fmtNum(stats.rotationalPeriod, 0)),
      string.format("SATELLITES  %d", stats.satellites and #stats.satellites or 0),
    }
  end
  setC(COL_TEXT, COL_BG)
  for i, l in ipairs(lines) do
    if STATS_Y + i < H - 2 then
      gpu.set(INFO_X + 2, STATS_Y + i, padRight(l, INFO_W - 4))
    end
  end
end

local function drawOrbitStrip()
  local sel = flatList[selected]
  if not sel then return end
  local stats = bodies[sel.name]
  local parentName = stats.parent
  local siblings = {}
  if parentName and bodies[parentName] and bodies[parentName].satellites then
    siblings = bodies[parentName].satellites
  elseif isStarBody(stats) and stats.satellites then
    siblings = stats.satellites
  end

  local y = H - 2
  setC(COL_DIM, COL_BG)
  gpu.fill(2, y, W - 2, 1, "─")
  local x = 3
  setC(COL_TITLE, COL_BG)
  local label = parentName and ("ORBIT OF " .. parentName .. ": ") or "ROOT SYSTEM: "
  gpu.set(x, y, label)
  x = x + unicode.len(label)
  for _, s in ipairs(siblings) do
    local marker = (s == sel.name) and "●" or "·"
    local fg = (s == sel.name) and COL_STATUS_OK or COL_DIM
    setC(fg, COL_BG)
    local chunk = marker .. s .. "  "
    if x + unicode.len(chunk) < W - 2 then
      gpu.set(x, y, chunk)
      x = x + unicode.len(chunk)
    end
  end
end

local function drawStatusBar()
  setC(statusColor, COL_BG)
  gpu.set(2, H - 1, padRight(statusMsg, W - 4))
  setC(COL_DIM, COL_BG)
  gpu.set(2, H, "UP/DOWN select | R rescan | M map | D diagnostics | Q quit")
end

-- ===================== SYSTEM MAP (star + orbits, pseudo-3D motion) =====================
-- Real data used: hierarchy (parent/child), semiMajorAxisKm (ring order),
-- orbitalPeriod (relative angular speed). NOT real: absolute orbital
-- phase/position - ntm_stardar's documented API doesn't expose live
-- coordinates, so starting angle is arbitrary and motion is illustrative,
-- scaled for visibility, not 1:1 with in-game time.

local MAP_ANIM_SCALE = 0.15

local function sortedChildrenByDistance(names)
  local list = {}
  for _, n in ipairs(names) do if bodies[n] then list[#list + 1] = n end end
  table.sort(list, function(a, b)
    local sa = bodies[a].semiMajorAxisKm or 1e18
    local sb = bodies[b].semiMajorAxisKm or 1e18
    return sa < sb
  end)
  return list
end

local function drawSystemMap()
  local x, y, w, h = INFO_X, ART_Y, INFO_W, H - ART_Y - 3
  box(x, y, w, h, "SYSTEM MAP // relative orbits (illustrative motion)")
  if not rootName or not bodies[rootName] then
    setC(COL_DIM, COL_BG)
    gpu.set(x + 2, y + 2, "No system scanned yet. Press R.")
    return
  end

  local cx, cy = x + math.floor(w / 2), y + math.floor(h / 2)
  local rootStats = bodies[rootName]
  local planets = sortedChildrenByDistance(rootStats.satellites or {})
  local n = math.max(1, #planets)
  local maxR = math.min(math.floor(w / 2) - 3, math.floor(h / 2) - 2)
  if maxR < 2 then maxR = 2 end

  local t = computer.uptime()
  local selName = flatList[selected] and flatList[selected].name or nil

  -- star
  setC(COL_STAR, COL_BG)
  gpu.set(cx, cy, "★")

  for i, pname in ipairs(planets) do
    local pstats = bodies[pname]
    local ringR = 2 + math.floor((i / n) * (maxR - 2))
    local speed = 1 / (pstats.orbitalPeriod and pstats.orbitalPeriod > 0 and pstats.orbitalPeriod or 50)
    local angle = (i - 1) * (2 * math.pi / n) + t * speed * MAP_ANIM_SCALE
    local px = cx + math.floor(math.cos(angle) * ringR * 2)
    local py = cy + math.floor(math.sin(angle) * ringR)

    local marker = pstats.landable and "o" or "O"
    local color = pstats.landable and COL_ROCKY or COL_GAS
    if staticOnlyNames[pname] then marker, color = "?", COL_DIM end
    if pname == selName then color = COL_STATUS_OK end

    if px > x and px < x + w - 1 and py > y and py < y + h - 1 then
      setC(color, COL_BG)
      gpu.set(px, py, marker)
      if pname == selName or n <= 6 then
        setC(COL_DIM, COL_BG)
        local lbl = string.upper(pname)
        if px + unicode.len(lbl) + 1 < x + w - 1 then
          gpu.set(px + 1, py, lbl)
        end
      end

      -- moons: small ring around the planet's current position
      local moons = sortedChildrenByDistance(pstats.satellites or {})
      for j, mname in ipairs(moons) do
        local mstats = bodies[mname]
        local mSpeed = 1 / (mstats.orbitalPeriod and mstats.orbitalPeriod > 0 and mstats.orbitalPeriod or 10)
        local mAngle = (j - 1) * (2 * math.pi / math.max(1, #moons)) + t * mSpeed * MAP_ANIM_SCALE * 3
        local mx = px + math.floor(math.cos(mAngle) * 2 * 2)
        local my = py + math.floor(math.sin(mAngle) * 2)
        if mx > x and mx < x + w - 1 and my > y and my < y + h - 1 then
          local mColor = (mname == selName) and COL_STATUS_OK or COL_DIM
          if staticOnlyNames[mname] then mColor = COL_DIM end
          setC(mColor, COL_BG)
          gpu.set(mx, my, ".")
        end
      end
    end
  end
end

-- ===================== DIAGNOSTICS =====================
-- Dumps real component list + raw stardar call results, since
-- different NTM/HBM Space builds sometimes differ from the wiki.

local diagMode = false
local mapMode = false
local diagLines = {}
local diagScroll = 0

local function runDiagnostics()
  diagLines = {}
  local function add(s) diagLines[#diagLines + 1] = s end

  add("COMPONENT LIST (address / type):")
  for address, ctype in component.list() do
    add(string.format("  %s...  %s", address:sub(1, 8), ctype))
  end
  add("")

  if not stardar then
    add("ntm_stardar: NOT bound. Component not present under this address")
    add("space. Check: is Star Dar block connected by OC cable directly")
    add("(no adapter needed per docs), and is it in a loaded chunk?")
    return
  end

  add("ntm_stardar: bound. Raw calls:")
  local ok1, cur = pcall(stardar.getCurrentPlanet)
  add(string.format("getCurrentPlanet() ok=%s -> %s (%s)", tostring(ok1), tostring(cur), type(cur)))

  if ok1 and cur ~= nil then
    local ok2, a, b, c, d, e, f, g, h, i, j, k, l, m, n =
      pcall(stardar.getPlanetStats, cur)
    add(string.format("getPlanetStats('%s') ok=%s", tostring(cur), tostring(ok2)))
    local vals = { a, b, c, d, e, f, g, h, i, j, k, l, m, n }
    for idx, v in ipairs(vals) do
      add(string.format("  [%d] = %s  (%s)", idx, tostring(v), type(v)))
    end

    local ok3, packed = pcall(function() return table.pack(stardar.getSatellites(cur)) end)
    add(string.format("getSatellites('%s') ok=%s", tostring(cur), tostring(ok3)))
    if ok3 then
      for idx = 1, packed.n do
        add(string.format("  [%d] = %s", idx, tostring(packed[idx])))
      end
    end
  end
end

local function drawDiagnostics()
  local x, y, w, h = 2, 3, W - 2, H - 4
  box(x, y, w, h, "DIAGNOSTICS  (D to close, UP/DOWN to scroll)")
  setC(COL_TEXT, COL_BG)
  local innerH = h - 2
  diagScroll = clamp(diagScroll, 0, math.max(0, #diagLines - innerH))
  for row = 0, innerH - 1 do
    local line = diagLines[diagScroll + row + 1]
    if line then
      gpu.set(x + 2, y + 1 + row, padRight(line, w - 4))
    end
  end
end

local function drawFrame()
  drawHeader()
  if diagMode then
    drawDiagnostics()
  else
    drawList()
    if mapMode then
      drawSystemMap()
    else
      drawArtAndInfo()
      drawOrbitStrip()
    end
  end
  drawStatusBar()
end

-- ===================== MAIN LOOP =====================

local function restoreTerminal()
  gpu.setBackground(0x000000)
  gpu.setForeground(0xFFFFFF)
  term.clear()
  term.setCursor(1, 1)
end

bindStardar()
rescan()

local running = true
while running do
  local ok, drawErr = pcall(drawFrame)
  if not ok then
    statusMsg, statusColor = "Render error: " .. tostring(drawErr), COL_STATUS_ERR
  end

  local e = { event.pull(0.2) }
  local ev = e[1]

  if ev == "key_down" then
    local code = e[4]
    if code == keyboard.keys.d then
      diagMode = not diagMode
      if diagMode then
        bindStardar()
        runDiagnostics()
        diagScroll = 0
      end
    elseif diagMode then
      if code == keyboard.keys.up then
        diagScroll = math.max(0, diagScroll - 1)
      elseif code == keyboard.keys.down then
        diagScroll = diagScroll + 1
      elseif code == keyboard.keys.q then
        running = false
      end
    elseif code == keyboard.keys.up then
      selected = clamp(selected - 1, 1, math.max(1, #flatList))
    elseif code == keyboard.keys.down then
      selected = clamp(selected + 1, 1, math.max(1, #flatList))
    elseif code == keyboard.keys.enter or code == keyboard.keys.numpadenter then
      -- selection already drives info/orbit panels; enter just forces redraw
    elseif code == keyboard.keys.tab then
      orbitTall = not orbitTall
    elseif code == keyboard.keys.m then
      mapMode = not mapMode
    elseif code == keyboard.keys.r then
      bindStardar()
      rescan()
    elseif code == keyboard.keys.q then
      running = false
    end
  elseif ev == "touch" then
    local x, y = e[3], e[4]
    if x >= LIST_X + 1 and x <= LIST_X + LIST_W - 2 then
      local row = y - (LIST_Y + 1)
      local innerH = LIST_H - 2
      local top = clamp(selected - math.floor(innerH / 2), 1, math.max(1, #flatList - innerH + 1))
      local idx = top + row
      if flatList[idx] then selected = idx end
    end
  elseif ev == "interrupted" then
    running = false
  end

  frame = frame + 1
end

restoreTerminal()
print("Open Space Control terminated.")