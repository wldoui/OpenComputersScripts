-- ============================================================
--  OPEN SPACE CONTROL // ORBITAL TERMINAL  v5
--  OpenComputers 1.8.x + HBM Space CE   (component: ntm_stardar)
--  Standalone: ничего не пишет на диск, один GPU + Screen.
--  Иерархия строится ТОЛЬКО из API (getCurrentPlanet / getPlanetStats /
--  getSatellites). Карта (M) - визуальный оверлей по скриншоту.
--  Клавиши: UP/DOWN PGUP/PGDN HOME/END  TAB вид  M карта  D диагностика
--           R пересканировать  Q выход.   Мышь: клик по списку/карте.
-- ============================================================
local component = require("component")
local computer  = require("computer")
local event     = require("event")
local unicode   = require("unicode")
local keyboard  = require("keyboard")
local term      = require("term")

local gpu = component.isAvailable("gpu") and component.gpu or nil
if not gpu then io.stderr:write("GPU not found\n") return end
local sd = component.isAvailable("ntm_stardar") and component.ntm_stardar or nil

local floor, sqrt, sin, cos, abs, max, min = math.floor, math.sqrt, math.sin, math.cos, math.abs, math.max, math.min
local asin, PI = math.asin, math.pi
local atan2 = math.atan2 or function(y, x) return math.atan(y, x) end
local ulen, usub = unicode.len, unicode.sub

-- ---------- экран ----------
local oldW, oldH = gpu.getResolution()
local maxW, maxH = gpu.maxResolution()
pcall(gpu.setResolution, min(maxW, 160), min(maxH, 50))
local W, H = gpu.getResolution()
local DEPTH = gpu.getDepth()

local C = {bg=0x05070D, panel=0x0B1626, line=0x1E3A5F, text=0xB8C7D9, dim=0x5C6B80,
           hi=0x00E5FF, ok=0x3DDC84, warn=0xFFB300, err=0xFF4D4D, sel=0x12304F, title=0x7FDBFF}

local TOP      = 2
local BOT      = H - 3
local MAIN_H   = BOT - TOP + 1
local LIST_W   = 30
local RX       = LIST_W + 2
local RW       = W - RX + 1
local VP_W     = floor(RW * 0.46)
local TL_X     = RX + VP_W
local TL_W     = W - TL_X + 1
local CV_X, CV_Y, CV_W = RX + 1, TOP + 1, VP_W - 2
local CV_H     = max(6, min(MAIN_H - 2 - 6, 24))
local RMAX     = 20          -- максимум радиуса сферы в пикселях (меньше = быстрее)

local curFg, curBg
local function fg(c) if c ~= curFg then gpu.setForeground(c); curFg = c end end
local function bg(c) if c ~= curBg then gpu.setBackground(c); curBg = c end end
local function put(x, y, s, f, b)
  if y < 1 or y > H or x > W then return end
  if f then fg(f) end
  if b then bg(b) end
  gpu.set(x, y, s)
end
local function pad(s, n)
  s = tostring(s)
  local l = ulen(s)
  if l > n then return usub(s, 1, max(0, n)) end
  return s .. string.rep(" ", n - l)
end
local function box(x, y, w, h, title)
  bg(C.bg); gpu.fill(x + 1, y + 1, w - 2, h - 2, " ")
  fg(C.line)
  gpu.set(x, y, "┌" .. string.rep("─", w - 2) .. "┐")
  for i = 1, h - 2 do gpu.set(x, y + i, "│"); gpu.set(x + w - 1, y + i, "│") end
  gpu.set(x, y + h - 1, "└" .. string.rep("─", w - 2) .. "┘")
  if title then put(x + 2, y, " " .. title .. " ", C.title, C.bg) end
end

-- ---------- форматирование ----------
local function commas(s)
  local r = s:reverse():gsub("(%d%d%d)", "%1 "):reverse()
  return (r:gsub("^ ", ""))
end
local function fnum(v)
  if type(v) ~= "number" then return "—" end
  if v ~= v then return "nan" end
  local a = abs(v)
  if a ~= 0 and (a >= 1e9 or a < 0.01) then return string.format("%.3e", v) end
  if a >= 1000 then return commas(string.format("%d", floor(v + 0.5))) end
  local s = string.format("%.2f", v):gsub("0+$", ""):gsub("%.$", "")
  return s
end
local function bar(f, n)
  f = max(0, min(1, f or 0))
  local k = floor(f * n + 0.5)
  return string.rep("█", k) .. string.rep("░", n - k)
end

-- ---------- имена ----------
-- ВАЖНО: unicode.lower (string.lower не понижает кириллицу)
local function norm(s)
  if s == nil then return "" end
  return (unicode.lower(tostring(s)):gsub("[%s_%.%-:]", ""))
end
local function stripPrefix(s)
  s = tostring(s)
  return s:match("([^%.:]+)$") or s
end
local function capFirst(s) return s:sub(1, 1):upper() .. s:sub(2) end
local function pretty(s)
  s = stripPrefix(s)
  local c = s:byte(1)
  if c and c < 128 then s = capFirst(s) end
  return s
end

local ROSTER = {"Kerbol","Moho","Eve","Gilly","Earth","Moon","Minmus","Duna","Ike","Dres",
                "Jool","Laythe","Vall","Tylo","Bop","Pol","Eeloo"}
local UNVERIFIED = {"Taydon","Nissee","Flock","Karen","Mal","Urlium","Titan"}

local ALIAS_SRC = {
  ["солнце"]="kerbol", ["кербол"]="kerbol", ["sun"]="kerbol", ["sol"]="kerbol",
  ["мохо"]="moho", ["ева"]="eve", ["эва"]="eve", ["гилли"]="gilly", ["отис"]="gilly",
  ["земля"]="earth", ["кербин"]="earth", ["kerbin"]="earth", ["луна"]="moon", ["мун"]="moon",
  ["минмус"]="minmus", ["минус"]="minmus", ["дуна"]="duna", ["дона"]="duna",
  ["айк"]="ike", ["аик"]="ike", ["дрес"]="dres", ["джоол"]="jool", ["джул"]="jool",
  ["лейт"]="laythe", ["лайте"]="laythe", ["валл"]="vall", ["вал"]="vall",
  ["тайло"]="tylo", ["тило"]="tylo", ["титан"]="titan", ["боп"]="bop", ["пол"]="pol",
  ["илу"]="eeloo", ["элу"]="eeloo", ["тайдон"]="taydon", ["татион"]="taydon",
  ["нисси"]="nissee", ["ниссе"]="nissee", ["флок"]="flock", ["карен"]="karen",
  ["мал"]="mal", ["дал"]="mal", ["урлиум"]="urlium",
}
local ALIAS = {}
for k, v in pairs(ALIAS_SRC) do ALIAS[norm(k)] = v end

local function keyOf(name)
  if name == nil then return "" end
  local n = norm(stripPrefix(name))
  return ALIAS[n] or n
end

-- ---------- лог / вызовы API ----------
local logLines, logDropped, apiErrors = {}, 0, 0
local function log(level, text)
  if #logLines < 400 then logLines[#logLines + 1] = {level, text} else logDropped = logDropped + 1 end
end
local function short(v)
  local t = type(v)
  if t == "string" then return '"' .. v .. '"' end
  if t == "table" then return "{table}" end
  return tostring(v)
end
local function packStr(r, from)
  local t = {}
  for i = from, r.n do
    t[#t + 1] = short(r[i])
    if #t >= 14 then t[#t + 1] = "…"; break end
  end
  return table.concat(t, ", ")
end

local function callApi(method, ...)
  if not sd then return false, {n = 0} end
  local args = table.pack(...)
  local f = sd[method]
  if f == nil then
    apiErrors = apiErrors + 1
    log(2, method .. " отсутствует в компоненте")
    return false, {n = 0}
  end
  local r = table.pack(pcall(f, ...))
  local out = {n = r.n - 1}
  for i = 2, r.n do out[i - 1] = r[i] end
  local a = {}
  for i = 1, args.n do a[i] = short(args[i]) end
  local head = method .. "(" .. table.concat(a, ", ") .. ")"
  if not r[1] then
    apiErrors = apiErrors + 1
    log(2, head .. " ERR " .. tostring(out[1]))
    return false, out, head
  end
  return true, out, head
end

-- ---------- подбор написаний имён ----------
local RESOLVED, FORMAT, anyHit = {}, nil, false
local PREFIXES = {"hbmspace.", "space.", "planet.", "hbm."}

local function applyFormat(e)
  if not FORMAT then return nil end
  local body = (FORMAT.case == "upper" and e:upper()) or (FORMAT.case == "cap" and capFirst(e)) or e
  return FORMAT.prefix .. body
end
local function learn(raw, c)
  if FORMAT then return end
  local e = keyOf(raw)
  if e == "" or #c < #e then return end
  if unicode.lower(c):sub(-#e) ~= e then return end
  local body = c:sub(#c - #e + 1)
  local case = (body == e and "lower") or (body == e:upper() and "upper") or (body == capFirst(e) and "cap") or nil
  if case then
    FORMAT = {prefix = c:sub(1, #c - #e), case = case}
    log(0, "FORMAT learned: prefix='" .. FORMAT.prefix .. "' case=" .. case)
  end
end
local function candidates(raw, quick)
  local out, seen = {}, {}
  local function add(s) if s and s ~= "" and not seen[s] then seen[s] = true; out[#out + 1] = s end end
  local k = keyOf(raw)
  add(RESOLVED[k])
  if not tostring(raw):find("[\128-\255]") then add(tostring(raw)) end
  add(applyFormat(k))
  if not k:find("[\128-\255]") then
    add(k); add(capFirst(k)); add(k:upper())
    if not quick then for _, p in ipairs(PREFIXES) do add(p .. k) end end
  end
  if quick then while #out > 4 do out[#out] = nil end end
  return out
end

local function nz(v) if v == nil or v == "" then return nil end return v end
local function parseStats(r)
  local s = (type(r[1]) == "table") and r[1] or r
  return {name = s[1], parent = nz(s[2]), star = nz(s[3]), lockedTo = nz(s[4]), tilt = s[5],
          landable = s[6], mass = s[7], proc = s[8], radius = s[9], sma = s[10], sun = s[11],
          grav = s[12], rot = s[13], orb = s[14]}
end

local FALLBACK = nil
local function detectFallback()
  FALLBACK = nil
  local ok, out, head = callApi("getPlanetStats", "__no_such_body__")
  if ok and type(out[1]) == "string" then
    FALLBACK = norm(stripPrefix(out[1]))
    log(1, head .. " -> '" .. out[1] .. "' (API подставляет это тело вместо неизвестных, такие ответы отбрасываются)")
  else
    log(0, head .. " -> miss, подстановки нет")
  end
end

local function queryStats(raw, quick)
  for _, c in ipairs(candidates(raw, quick)) do
    local ok, out, head = callApi("getPlanetStats", c)
    if ok then
      local s = (type(out[1]) == "table") and out[1] or out
      if type(s[1]) == "string" then
        local got = norm(stripPrefix(s[1]))
        if FALLBACK and got == FALLBACK and norm(stripPrefix(c)) ~= FALLBACK then
          log(1, head .. " -> REJECT (подстановка, пришло '" .. s[1] .. "')")
        else
          log(0, head .. " -> n=" .. out.n .. " " .. packStr(out, 1))
          learn(raw, c)
          RESOLVED[keyOf(raw)] = c
          anyHit = true
          return parseStats(out), c
        end
      else
        log(1, head .. " -> MISS " .. packStr(out, 1))
      end
    end
  end
  return nil
end

local function fetchSats(raw, quick)
  for _, c in ipairs(candidates(raw, quick)) do
    local ok, out, head = callApi("getSatellites", c)
    if ok then
      if out[1] == nil and out.n >= 2 then
        log(1, head .. " -> MISS " .. packStr(out, 1))
      else
        local list = {}
        local function take(v)
          if type(v) == "string" then list[#list + 1] = v
          elseif type(v) == "table" then
            if type(v.name) == "string" then list[#list + 1] = v.name
            else for _, x in ipairs(v) do take(x) end end
          end
        end
        for i = 1, out.n do take(out[i]) end
        log(0, head .. " -> n=" .. #list .. " " .. packStr(out, 1))
        return list, c
      end
    end
  end
  return nil
end

-- ---------- шум / стили планет ----------
local function h3(x, y, z, s)
  local v = sin(x * 127.1 + y * 311.7 + z * 74.7 + s * 53.3) * 43758.5453
  return v - floor(v)
end
local function sm(t) return t * t * (3 - 2 * t) end
local function vnoise(x, y, z, s)
  local xi, yi, zi = floor(x), floor(y), floor(z)
  local xf, yf, zf = sm(x - xi), sm(y - yi), sm(z - zi)
  local a = h3(xi, yi, zi, s)         local b = h3(xi + 1, yi, zi, s)
  local c = h3(xi, yi + 1, zi, s)     local d = h3(xi + 1, yi + 1, zi, s)
  local e = h3(xi, yi, zi + 1, s)     local f = h3(xi + 1, yi, zi + 1, s)
  local g = h3(xi, yi + 1, zi + 1, s) local h = h3(xi + 1, yi + 1, zi + 1, s)
  local x1 = a + (b - a) * xf; local x2 = c + (d - c) * xf
  local x3 = e + (f - e) * xf; local x4 = g + (h - g) * xf
  local y1 = x1 + (x2 - x1) * yf; local y2 = x3 + (x4 - x3) * yf
  return y1 + (y2 - y1) * zf
end
local function fbm(x, y, z, s, oct)
  local a, f, sum, nrm = 1, 1, 0, 0
  for i = 1, oct do
    sum = sum + a * vnoise(x * f, y * f, z * f, s + i * 7)
    nrm = nrm + a
    a = a * 0.5; f = f * 2.03
  end
  return sum / nrm
end
local function ramp(S, t)
  if t <= S[1][1] then local s = S[1]; return s[2], s[3], s[4] end
  for i = 2, #S do
    local b = S[i]
    if t <= b[1] then
      local a = S[i - 1]
      local u = (t - a[1]) / (b[1] - a[1])
      return a[2] + (b[2] - a[2]) * u, a[3] + (b[3] - a[3]) * u, a[4] + (b[4] - a[4]) * u
    end
  end
  local s = S[#S]; return s[2], s[3], s[4]
end
local function blend(r, g, b, tr, tg, tb, a) return r + (tr - r) * a, g + (tg - g) * a, b + (tb - b) * a end

local R_STAR   = {{0,255,110,20},{.5,255,185,55},{1,255,245,170}}
local R_GAS    = {{0,150,100,60},{.3,210,170,110},{.6,238,214,165},{1,170,120,80}}
local R_STORM  = {{0,50,100,45},{.35,100,165,70},{.7,170,205,115},{1,70,125,60}}
local R_RING   = {{0,185,150,105},{.5,232,208,152},{1,205,172,125}}
local R_TOXIC  = {{0,62,26,100},{.35,115,55,155},{.7,170,100,190},{1,215,160,215}}
local R_DESERT = {{0,150,88,48},{.4,205,145,82},{.7,230,185,112},{1,172,112,70}}
local R_BARREN = {{0,62,58,54},{.5,118,108,98},{1,168,156,142}}
local R_MOON   = {{0,70,72,78},{.5,128,130,136},{1,184,186,190}}
local R_LAND   = {{0,38,118,48},{.35,88,140,58},{.65,132,112,80},{1,205,205,205}}
local R_JUNGLE = {{0,14,66,34},{.4,30,108,44},{.75,72,150,58},{1,128,176,84}}
local R_VENUS  = {{0,196,150,70},{.4,234,196,112},{.75,246,226,160},{1,208,166,88}}
local R_PLUTO  = {{0,112,74,56},{.5,188,158,128},{1,228,214,194}}
local R_CRYS   = {{0,110,196,184},{.35,166,230,220},{.7,196,186,240},{1,146,166,230}}
local R_ICE    = {{0,170,205,235},{.5,214,232,246},{1,244,250,255}}
local R_LAVA   = {{0,255,70,10},{.5,255,150,30},{1,255,230,90}}
local R_BASALT = {{0,38,32,34},{.5,70,60,58},{1,98,86,80}}

-- tex(x,y,z,seed,lat,lon) -> r,g,b, spec(0..1), emission(0..1)
-- atm = {r,g,b, rim, glowWidth}
local STY = {}
STY.star = {emit = true, atm = {255,170,60,0,0.30}, tex = function(x,y,z,s)
  local r,g,b = ramp(R_STAR, fbm(x*3,y*3,z*3,s,4))
  local sp = fbm(x*2.2+9,y*2.2,z*2.2,s+5,3)
  if sp > 0.64 then local k = max(0.35, 1-(sp-0.64)*3.5); r,g,b = r*k, g*k*0.85, b*k*0.6 end
  return r,g,b,0,0 end}
STY.gas = {atm = {255,200,140,0.5,0.08}, tex = function(x,y,z,s,lat)
  local w = fbm(x*1.5,y*4,z*1.5,s,3)
  local t = sin(lat*9+w*3.2)*0.5+0.5
  local f = fbm(x*5,y*14,z*5,s+3,3)
  local r,g,b = ramp(R_GAS, t*0.8+f*0.2)
  return r,g,b,0,0 end}
STY.storm = {atm = {150,255,150,0.6,0.08}, tex = function(x,y,z,s,lat,lon)
  local w = fbm(x*1.5,y*4,z*1.5,s,3)
  local t = sin(lat*8+w*3.5)*0.5+0.5
  local r,g,b = ramp(R_STORM, t*0.85+fbm(x*5,y*14,z*5,s+3,3)*0.15)
  local dl, dt = lon-0.8, lat+0.35
  local d = dl*dl/0.25 + dt*dt/0.03
  if d < 1 then r,g,b = blend(r,g,b,235,235,205,(1-d)*0.85) end
  return r,g,b,0,0 end}
STY.ringed = {rings = true, atm = {255,230,170,0.4,0.05}, tex = function(x,y,z,s,lat)
  local w = fbm(x*1.5,y*4,z*1.5,s,3)
  local r,g,b = ramp(R_RING, sin(lat*6+w*2.2)*0.4+0.5+fbm(x*4,y*12,z*4,s+2,2)*0.2)
  return r,g,b,0,0 end}
STY.earth = {atm = {90,150,255,0.95,0.11}, tex = function(x,y,z,s,lat)
  local h = fbm(x*2.2,y*2.2,z*2.2,s,5)
  local r,g,b,m
  if h < 0.5 then
    local d = h/0.5
    r,g,b,m = 8+d*30, 34+d*76, 96+d*76, 1
  else
    local e = (h-0.5)/0.5
    r,g,b = ramp(R_LAND, e)
    if fbm(x*3+17,y*3,z*3,s+11,3) < 0.42 and e < 0.6 and abs(lat) < 1.0 then
      r,g,b = 200-e*50, 164-e*50, 98-e*30
    end
    m = 0
  end
  if abs(lat) > 1.22 + (fbm(x*4,y*4,z*4,s+3,2)-0.5)*0.35 then r,g,b,m = 238,243,250,0.12 end
  local c = fbm(x*3.2+5,y*3.2,z*3.2+2,s+99,4)
  if c > 0.56 then r,g,b = blend(r,g,b,250,250,252,min(1,(c-0.56)*4.5)); m = m*0.2 end
  return r,g,b,m,0 end}
STY.ocean = {atm = {70,140,255,0.95,0.11}, tex = function(x,y,z,s,lat)
  local h = fbm(x*2,y*2,z*2,s,5)
  local r,g,b,m
  if h < 0.64 then local d = h/0.64; r,g,b,m = 6+d*26, 40+d*80, 110+d*86, 1
  else r,g,b = ramp(R_LAND, 0.2 + (h-0.64)*1.2); m = 0 end
  if abs(lat) > 1.38 then r,g,b,m = 236,242,250,0.1 end
  local c = fbm(x*3+5,y*3,z*3+2,s+99,4)
  if c > 0.57 then r,g,b = blend(r,g,b,250,250,252,min(1,(c-0.57)*4.5)); m = m*0.2 end
  return r,g,b,m,0 end}
STY.jungle = {atm = {120,255,150,0.7,0.09}, tex = function(x,y,z,s,lat)
  local h = fbm(x*2.4,y*2.4,z*2.4,s,5)
  local r,g,b,m
  if h < 0.36 then r,g,b,m = 18,92,112,1
  else r,g,b = ramp(R_JUNGLE, (h-0.36)/0.64); m = 0 end
  local c = fbm(x*3+8,y*3,z*3,s+40,4)
  if c > 0.6 then r,g,b = blend(r,g,b,235,248,235,min(0.8,(c-0.6)*4)); m = 0 end
  return r,g,b,m,0 end}
STY.desert = {atm = {255,170,110,0.5,0.07}, tex = function(x,y,z,s,lat)
  local n = fbm(x*2.4,y*2.4,z*2.4,s,5)
  local dn = sin(lat*14+n*7)*0.5+0.5
  local r,g,b = ramp(R_DESERT, n*0.65+dn*0.35)
  if abs(lat) > 1.38 then r,g,b = blend(r,g,b,240,235,230,min(1,(abs(lat)-1.38)*5)) end
  return r,g,b,0,0 end}
STY.barren = {tex = function(x,y,z,s)
  local n = fbm(x*3,y*3,z*3,s,5)
  local r,g,b = ramp(R_BARREN, n)
  if abs(vnoise(x*5,y*5,z*5,s+2)-0.5) < 0.03 then r,g,b = r*0.7,g*0.7,b*0.7 end
  return r,g,b,0,0 end}
STY.moon = {tex = function(x,y,z,s)
  local n = fbm(x*2,y*2,z*2,s,4)
  local r,g,b = ramp(R_MOON, n*0.8+0.1)
  if n < 0.42 then r,g,b = r*0.78,g*0.8,b*0.86 end
  local c = vnoise(x*6.5,y*6.5,z*6.5,s+3)
  if c < 0.20 then local k = 0.62+c; r,g,b = r*k,g*k,b*k
  elseif c < 0.26 then r,g,b = r*1.25,g*1.25,b*1.25 end
  return r,g,b,0,0 end}
STY.ice = {atm = {170,210,255,0.5,0.06}, tex = function(x,y,z,s)
  local n = fbm(x*2.5,y*2.5,z*2.5,s,4)
  local r,g,b = ramp(R_ICE, n)
  local c = abs(fbm(x*4,y*4,z*4,s+6,3)-0.5)
  if c < 0.03 then r,g,b = 110,150,195 end
  return r,g,b,0.55,0 end}
STY.toxic = {atm = {190,110,255,0.8,0.09}, tex = function(x,y,z,s)
  local w = fbm(x*2,y*2,z*2,s,3)
  local r,g,b = ramp(R_TOXIC, fbm(x*3+w*2,y*3-w*2,z*3+w,s+4,4))
  if fbm(x*5,y*5,z*5,s+8,2) > 0.72 then r,g,b = blend(r,g,b,150,230,120,0.6) end
  return r,g,b,0,0 end}
STY.lava = {atm = {255,90,30,0.7,0.08}, tex = function(x,y,z,s)
  local n = fbm(x*2.6,y*2.6,z*2.6,s,5)
  local c = abs(n-0.5)
  if c < 0.055 then local k = 1-c/0.055; local r,g,b = ramp(R_LAVA, k); return r,g,b,0,k end
  local d = 0.5+n*0.5
  return 34*d,16*d,10*d,0,0 end}
STY.volcanic = {atm = {255,110,50,0.5,0.06}, tex = function(x,y,z,s)
  local n = fbm(x*3,y*3,z*3,s,4)
  local r,g,b = ramp(R_BASALT, n)
  local c = abs(vnoise(x*4+3,y*4,z*4,s+9)-0.5)
  if c < 0.028 then local k = 1-c/0.028; local lr,lg,lb = ramp(R_LAVA, k); return lr,lg,lb,0,k end
  return r,g,b,0,0 end}
STY.venus = {atm = {255,210,120,1.0,0.10}, tex = function(x,y,z,s,lat)
  local w = fbm(x*1.6,y*3.2,z*1.6,s,3)
  local n = fbm(x*2+w*1.5,y*5,z*2-w*1.5,s+2,4)
  local r,g,b = ramp(R_VENUS, n*0.5+(sin(lat*7+w*5)*0.5+0.5)*0.5)
  return r,g,b,0,0 end}
STY.plutoid = {atm = {180,170,200,0.25,0.05}, tex = function(x,y,z,s,lat,lon)
  local n = fbm(x*3,y*3,z*3,s,4)
  local r,g,b = ramp(R_PLUTO, n)
  if abs(lat) < 0.35 and n < 0.45 then r,g,b = r*0.8,g*0.65,b*0.6 end
  local dl, dt = lon-0.7, lat-0.15
  local d = dl*dl/0.35 + dt*dt/0.12
  if d < 1 then r,g,b = blend(r,g,b,236,226,210,(1-d)*0.8) end
  return r,g,b,0,0 end}
STY.crystal = {atm = {160,255,235,0.6,0.07}, tex = function(x,y,z,s)
  local n = fbm(x*3,y*3,z*3,s,4)
  local r,g,b = ramp(R_CRYS, floor(n*7)/7)
  if (n*7) % 1 < 0.08 then r,g,b = r*1.2+20,g*1.2+20,b*1.2+20 end
  return r,g,b,0.75,0 end}

local HINTS = {kerbol="star", moho="volcanic", eve="toxic", gilly="barren", kerbin="earth",
  mun="moon", minmus="crystal", duna="desert", ike="moon", dres="plutoid", jool="storm",
  laythe="ocean", vall="ice", tylo="barren", bop="moon", pol="desert", eeloo="ice", titan="venus"}
local ALL_STYLES = {"gas","storm","ringed","earth","ocean","jungle","desert","barren","moon",
  "ice","toxic","lava","volcanic","venus","plutoid","crystal"}

local function seedInt(s)
  local h = 7
  for i = 1, #s do h = (h * 31 + s:byte(i)) % 9973 end
  return h
end
local function styleFor(b)
  if HINTS[b.key] then return HINTS[b.key] end
  local st, seed = b.st, seedInt(b.key)
  if st then
    if not st.parent and st.star and keyOf(st.star) == b.key then return "star" end
    if st.landable == false and (st.radius or 0) > 6000 then
      local o = {"gas","storm","ringed"}; return o[seed % 3 + 1]
    end
    local sun, pool = st.sun or 1, nil
    if sun > 20 then sun = sun / 100 end
    if sun > 1.5 then pool = {"lava","volcanic","desert","venus"}
    elseif sun > 0.6 then pool = {"earth","ocean","jungle","desert","venus","barren"}
    elseif sun > 0.25 then pool = {"desert","barren","moon","toxic","plutoid"}
    else pool = {"ice","plutoid","crystal","moon"} end
    return pool[seed % #pool + 1]
  end
  return ALL_STYLES[seed % #ALL_STYLES + 1]
end

-- ---------- данные системы ----------
local B, ghosts, rootKey = {}, {}, nil
local rows, sel, listTop = {}, 1, 1
local currentKey
local view, diagTop = "view", 1
local mapHits = {}
local dirty, vpForce, running = true, true, true
local texCache, pT, pB = {}, {}, {}

local function splash(msg)
  put(3, floor(H / 2), pad("▒ " .. msg, W - 4), C.hi, C.bg)
end

local function newBody(k, used, st)
  local b = {key = k, api = used, st = st, sats = {}, stub = (st == nil)}
  b.name = pretty((st and st.name) or used)
  B[k] = b
  b.style = styleFor(b)
  return b
end

local function findRoot(start)
  local name, seen, best = start, {}, nil
  for _ = 1, 16 do
    local k = keyOf(name)
    if seen[k] then break end
    seen[k] = true
    local st, used = queryStats(name)
    if not st then
      local sats = fetchSats(name)
      if sats and #sats > 0 then best = {name = name, stub = true} end
      break
    end
    best = {name = used, st = st}
    local nxt = st.parent or st.star
    if not nxt or keyOf(nxt) == k then break end
    name = nxt
  end
  return best
end

local function visit(name, parentKey, depth)
  local k = keyOf(name)
  if B[k] then return B[k] end
  if depth > 12 then return nil end
  splash("scan " .. tostring(name))
  local st, used = queryStats(name)
  local list, sc = fetchSats(used or name)
  if not st and not (list and #list > 0) then return nil end
  local b = newBody(k, used or sc or name, st)
  b.parent = parentKey
  if list then
    for _, s in ipairs(list) do
      local c = visit(s, k, depth + 1)
      if c then
        local dup = false
        for _, x in ipairs(b.sats) do if x == c.key then dup = true end end
        if not dup then b.sats[#b.sats + 1] = c.key end
      end
    end
  end
  return b
end

local function probeRoster()
  local list = {}
  for _, n in ipairs(ROSTER) do list[#list + 1] = n end
  for _, n in ipairs(UNVERIFIED) do list[#list + 1] = n end
  local misses = 0
  for _, n in ipairs(list) do
    local k = keyOf(n)
    if not B[k] then
      local st, used
      if anyHit or misses < 3 then
        splash("probe " .. n)
        st, used = queryStats(n, true)
      end
      if st then
        local b = newBody(k, used, st)
        local pk = st.parent and keyOf(st.parent) or (st.star and keyOf(st.star)) or nil
        if pk and pk ~= k and B[pk] then
          b.parent = pk
          table.insert(B[pk].sats, k)
        end
      else
        misses = misses + 1
        ghosts[#ghosts + 1] = {key = k, name = pretty(n)}
      end
    end
  end
end

local function buildRows()
  rows = {}
  local inTree = {}
  local function add(k, depth)
    if inTree[k] or not B[k] then return end
    inTree[k] = true
    rows[#rows + 1] = {t = "body", key = k, depth = depth}
    for _, c in ipairs(B[k].sats) do add(c, depth + 1) end
  end
  if rootKey then add(rootKey, 0) end
  local orph = {}
  for k in pairs(B) do if not inTree[k] then orph[#orph + 1] = k end end
  table.sort(orph)
  if #orph > 0 then
    rows[#rows + 1] = {t = "hdr", text = "UNLINKED (в API есть, связи нет)"}
    for _, k in ipairs(orph) do add(k, 1) end
  end
  if #ghosts > 0 then
    rows[#rows + 1] = {t = "hdr", text = "~? UNVERIFIED (API не знает)"}
    for _, g in ipairs(ghosts) do rows[#rows + 1] = {t = "ghost", key = g.key, name = g.name, depth = 1} end
  end
  sel, listTop = 1, 1
  for i, r in ipairs(rows) do
    if r.t == "body" and r.key == currentKey then sel = i; break end
  end
  if not rows[sel] or rows[sel].t == "hdr" then
    for i, r in ipairs(rows) do if r.t ~= "hdr" then sel = i; break end end
  end
end

local function adoptStar()
  local todo = {}
  for k, b in pairs(B) do
    local st = b.st
    if st and st.star and not st.parent and keyOf(st.star) ~= k then todo[#todo + 1] = {k, st.star} end
  end
  table.sort(todo, function(a, c) return a[1] < c[1] end)
  for _, t in ipairs(todo) do
    local k, starName = t[1], t[2]
    local sk = keyOf(starName)
    local sb = B[sk]
    if not sb then sb = newBody(sk, starName, nil); sb.style = "star" end
    if not B[k].parent then
      B[k].parent = sk
      local dup = false
      for _, x in ipairs(sb.sats) do if x == k then dup = true end end
      if not dup then sb.sats[#sb.sats + 1] = k end
    end
    if rootKey == nil or rootKey == k then rootKey = sk end
  end
end

local function scan()
  B, ghosts, rootKey = {}, {}, nil
  logLines, logDropped, apiErrors = {}, 0, 0
  texCache = {}
  detectFallback()
  splash("getCurrentPlanet()")
  local ok, out = callApi("getCurrentPlanet")
  local cur
  if ok then
    if type(out[1]) == "string" then cur = out[1] end
    log(cur and 0 or 1, "getCurrentPlanet() -> " .. packStr(out, 1))
  end
  currentKey = cur and keyOf(cur) or nil
  local root = findRoot(cur or "Kerbol")
  if not root and cur then root = findRoot("Kerbol") end
  if root then
    log(0, "ROOT = " .. tostring(root.name) .. (root.stub and " (stub)" or ""))
    local b = visit(root.name, nil, 0)
    if b then rootKey = b.key end
  else
    log(2, "ROOT = none (ни одно имя не дало ответа)")
  end
  probeRoster()
  adoptStar()
  for _, b in pairs(B) do
    table.sort(b.sats, function(a, c)
      local sa = B[a] and B[a].st and B[a].st.sma or math.huge
      local sc = B[c] and B[c].st and B[c].st.sma or math.huge
      return sa < sc
    end)
  end
  buildRows()
  local n = 0; for _ in pairs(B) do n = n + 1 end
  if apiErrors > 0 or n == 0 then view = "diag" end
end

-- ---------- рендер сферы ----------
local AMB = 0.10
local LX, LY, LZ = -0.62, 0.38, 0.68
do local l = sqrt(LX*LX + LY*LY + LZ*LZ); LX, LY, LZ = LX/l, LY/l, LZ/l end
local HX, HY, HZ = LX, LY, LZ + 1
do local l = sqrt(HX*HX + HY*HY + HZ*HZ); HX, HY, HZ = HX/l, HY/l, HZ/l end
local BAYER = {-0.375, 0.125, 0.375, -0.125}

local function qcol(r, g, b, px, py)
  if r < 0 then r = 0 elseif r > 255 then r = 255 end
  if g < 0 then g = 0 elseif g > 255 then g = 255 end
  if b < 0 then b = 0 elseif b > 255 then b = 255 end
  if DEPTH >= 8 then
    local t = BAYER[(px % 2) + (py % 2) * 2 + 1]
    local ri = floor(r / 51 + 0.5 + t);       if ri < 0 then ri = 0 elseif ri > 5 then ri = 5 end
    local gi = floor(g / 36.4286 + 0.5 + t);  if gi < 0 then gi = 0 elseif gi > 7 then gi = 7 end
    local bi = floor(b / 63.75 + 0.5 + t);    if bi < 0 then bi = 0 elseif bi > 4 then bi = 4 end
    return floor(ri * 51 + 0.5) * 65536 + floor(gi * 36.4286 + 0.5) * 256 + floor(bi * 63.75 + 0.5)
  end
  return floor(r) * 65536 + floor(g) * 256 + floor(b)
end

local function getTex(b)
  local key = b.key .. ":" .. b.style
  local t = texCache[key]
  if t then return t end
  local sty, seed = STY[b.style], seedInt(b.key) * 0.137
  local TW, TH = 64, 32
  t = {w = TW, h = TH, r = {}, g = {}, b = {}, m = {}, e = {}}
  for j = 0, TH - 1 do
    local lat = PI / 2 - (j + 0.5) * PI / TH
    local cl, sl = cos(lat), sin(lat)
    for i = 0, TW - 1 do
      local lon = (i + 0.5) * 2 * PI / TW - PI
      local r, g, bb, m, e = sty.tex(cl * cos(lon), sl, cl * sin(lon), seed, lat, lon)
      local idx = j * TW + i + 1
      t.r[idx], t.g[idx], t.b[idx], t.m[idx], t.e[idx] = r, g, bb, m or 0, e or 0
    end
  end
  texCache[key] = t
  return t
end

local function emitRun(x, y, t, bt, n)
  fg(t); bg(bt)
  gpu.set(x, y, string.rep("▀", n))
end

local function drawSphere(b, force)
  local sty, tex = STY[b.style], getTex(b)
  local st = b.st
  local pw, ph = CV_W, CV_H * 2
  local cx, cy = pw / 2, ph / 2
  local atm, emit, rings = sty.atm, sty.emit, sty.rings
  local ext = rings and 2.1 or (1 + (atm and atm[5] or 0.1) + 0.02)
  local R = min(cx, cy) / ext
  if R > RMAX then R = RMAX end

  local locked = st and st.lockedTo
  local theta = 0.9
  if not locked then
    local spd = 0.6 / (1 + ((st and st.rot) or 24000) / 24000) + 0.04
    theta = computer.uptime() * spd
  end
  local tilt = (st and type(st.tilt) == "number") and st.tilt or 0
  tilt = ((tilt + 180) % 360) - 180
  if tilt > 90 then tilt = 180 - tilt elseif tilt < -90 then tilt = -180 - tilt end
  tilt = max(-40, min(40, tilt))
  local trad = math.rad(tilt) + (rings and 0.2 or 0)
  local ct, snt = cos(trad), sin(trad)
  local cs, sn = cos(theta), sin(theta)
  local TW, TH = tex.w, tex.h
  local tR, tG, tB, tM, tE = tex.r, tex.g, tex.b, tex.m, tex.e

  local function pixel(px, py)
    local u = (px + 0.5 - cx) / R
    local v = -(py + 0.5 - cy) / R
    local d2 = u * u + v * v
    local r, g, bl
    local ra, rr, rg, rb
    if rings then
      local bu = u * ct + v * snt
      local bv = -u * snt + v * ct
      local ry = bv / 0.30
      local rho = sqrt(bu * bu + ry * ry)
      if rho > 1.28 and rho < 2.05 and (bv < 0 or d2 > 1) then
        local band = 0.62 + 0.28 * sin(rho * 46) + 0.10 * sin(rho * 113)
        if rho > 1.62 and rho < 1.70 then band = band * 0.12 end
        if band > 0 then
          ra = min(1, band) * 0.92
          local cr, cg, cb = ramp(R_RING, (rho - 1.28) / 0.77)
          rr, rg, rb = cr * 0.8, cg * 0.8, cb * 0.8
        end
      end
    end
    if d2 <= 1 then
      local nz = sqrt(1 - d2)
      local bx = u * ct + v * snt
      local by = -u * snt + v * ct
      local x2 = bx * cs - nz * sn
      local z2 = bx * sn + nz * cs
      if by > 1 then by = 1 elseif by < -1 then by = -1 end
      local lon, lat = atan2(z2, x2), asin(by)
      local i = floor((lon + PI) * TW / (2 * PI)) % TW
      local j = floor((PI / 2 - lat) * TH / PI)
      if j >= TH then j = TH - 1 elseif j < 0 then j = 0 end
      local idx = j * TW + i + 1
      local cr, cg, cb = tR[idx], tG[idx], tB[idx]
      if emit then
        local k = 0.50 + 0.50 * sqrt(nz)
        r, g, bl = cr * k, cg * k, cb * k
      else
        local dif = u * LX + v * LY + nz * LZ
        if dif < 0 then dif = 0 end
        local lit = AMB + (1 - AMB) * dif
        r, g, bl = cr * lit, cg * lit, cb * lit
        local e = tE[idx]
        if e > 0 then
          r = r * (1 - e) + cr * 1.1 * e; g = g * (1 - e) + cg * 1.1 * e; bl = bl * (1 - e) + cb * 1.1 * e
        end
        local m = tM[idx]
        if m > 0 and dif > 0 then
          local hd = u * HX + v * HY + nz * HZ
          if hd > 0 then local sp = (hd ^ 36) * m * 210; r = r + sp; g = g + sp; bl = bl + sp end
        end
        if atm and atm[4] > 0 then
          local a = ((1 - nz) ^ 2.4) * atm[4] * (0.25 + 0.75 * min(1, dif * 1.6))
          if a > 0.9 then a = 0.9 end
          r, g, bl = blend(r, g, bl, atm[1], atm[2], atm[3], a)
        end
      end
      if ra then r, g, bl = blend(r, g, bl, rr, rg, rb, ra) end
    else
      local sh, sv = h3(px, py, 0, 3.3), 0
      if sh > 0.984 then sv = min(220, 80 + (sh - 0.984) * 9000) end
      r, g, bl = 4 + sv, 6 + sv, 12 + sv
      if atm and atm[5] > 0 then
        local d = sqrt(d2)
        if d < 1 + atm[5] then
          local t = (1 + atm[5] - d) / atm[5]
          local a
          if emit then a = (t ^ 1.8) * 0.95
          else
            local side = 0.15 + 0.85 * max(0, (u * LX + v * LY) / d * 0.9 + 0.3)
            a = (t ^ 2.6) * side * min(1, atm[4] * 0.9 + 0.15)
          end
          if a > 1 then a = 1 end
          r, g, bl = blend(r, g, bl, atm[1], atm[2], atm[3], a)
        end
      end
      if ra then r, g, bl = blend(r, g, bl, rr, rg, rb, ra) end
    end
    return qcol(r, g, bl, px, py)
  end

  for cyy = 0, CV_H - 1 do
    local rs, rt, rb2, rn
    for cxx = 0, CV_W - 1 do
      local idx = cyy * CV_W + cxx + 1
      local t = pixel(cxx, cyy * 2)
      local bt = pixel(cxx, cyy * 2 + 1)
      if force or pT[idx] ~= t or pB[idx] ~= bt then
        pT[idx], pB[idx] = t, bt
        if rs and rt == t and rb2 == bt and rs + rn == cxx then
          rn = rn + 1
        else
          if rs then emitRun(CV_X + rs, CV_Y + cyy, rt, rb2, rn) end
          rs, rt, rb2, rn = cxx, t, bt, 1
        end
      end
    end
    if rs then emitRun(CV_X + rs, CV_Y + cyy, rt, rb2, rn) end
  end
end

-- ---------- панели ----------
local function drawHeader()
  local n = 0; for _ in pairs(B) do n = n + 1 end
  local left = " OPEN SPACE CONTROL // ORBITAL TERMINAL  v5  ·  HBM SPACE CE"
  local right = string.format("bodies %d  ~? %d  api-err %d ", n, #ghosts, apiErrors)
  put(1, 1, pad(left, W - ulen(right)) .. right, C.hi, C.panel)
end

local function drawList()
  box(1, TOP, LIST_W, MAIN_H, "SYSTEM TREE")
  local inner, iw = MAIN_H - 2, LIST_W - 2
  if #rows == 0 then
    put(3, TOP + 1, pad("нет данных API", iw - 2), C.err, C.bg)
    put(3, TOP + 2, pad("нажми D (диагностика)", iw - 2), C.dim, C.bg)
    return
  end
  if sel < listTop then listTop = sel end
  if sel > listTop + inner - 1 then listTop = sel - inner + 1 end
  for i = 0, inner - 1 do
    local r = rows[listTop + i]
    local y = TOP + 1 + i
    if not r then
      put(2, y, string.rep(" ", iw), C.text, C.bg)
    else
      local isSel = (listTop + i == sel)
      local bgc = isSel and C.sel or C.bg
      local text, col
      if r.t == "hdr" then
        text, col = "── " .. r.text, C.dim
      elseif r.t == "ghost" then
        text, col = string.rep("  ", r.depth) .. "~? " .. r.name, 0xA07A20
      else
        local b = B[r.key]
        local sym = (b.style == "star" and "☼") or ((#b.sats > 0 or r.depth == 1) and "●" or "○")
        if b.stub then sym = "~" end
        local lf = (b.st and b.st.landable == true and " ▼") or (b.st and b.st.landable == false and " ×") or ""
		text = string.rep("  ", r.depth) .. sym .. " " .. b.name .. lf
        if r.key == currentKey then text = pad(text, iw - 2) .. "◄" end
        col = b.stub and C.warn or C.text
        if r.key == currentKey then col = C.ok end
      end
      put(2, y, pad(text, iw), isSel and C.hi or col, bgc)
    end
  end
end

local function drawViewportFrame(r, b)
  box(RX, TOP, VP_W, MAIN_H, "VIEWPORT")
  local y = CV_Y + CV_H + 1
  if r and r.t == "ghost" then
    put(RX + 2, y,     pad(r.name .. "  ~?", VP_W - 4), C.warn, C.bg)
    put(RX + 2, y + 1, pad("НЕ ПОДТВЕРЖДЕНО API", VP_W - 4), C.err, C.bg)
    put(RX + 2, y + 2, pad("нет телеметрии, родителя и связей", VP_W - 4), C.dim, C.bg)
  elseif b then
    local st = b.st
    put(RX + 2, y,     pad(b.name:upper(), VP_W - 4), C.hi, C.bg)
    put(RX + 2, y + 1, pad("CLASS  " .. b.style:upper() .. (b.stub and "  (stub: статов нет)" or ""), VP_W - 4), C.text, C.bg)
    local tags = {}
    if b.key == currentKey then tags[#tags + 1] = "CURRENT" end
    if st and st.landable == true then tags[#tags + 1] = "LANDABLE" elseif st and st.landable == false then tags[#tags + 1] = "NOT LANDABLE" end
    if st and st.lockedTo then tags[#tags + 1] = "LOCKED→" .. pretty(st.lockedTo) end
    put(RX + 2, y + 2, pad(table.concat(tags, " · "), VP_W - 4), C.ok, C.bg)
    put(RX + 2, y + 3, pad("api id: " .. tostring(b.api), VP_W - 4), C.dim, C.bg)
  end
end

local function drawCanvas(r, b)
  if r and r.t == "ghost" then
    if vpForce then
      bg(0x03050A); gpu.fill(CV_X, CV_Y, CV_W, CV_H, " ")
      put(CV_X + floor(CV_W / 2) - 1, CV_Y + floor(CV_H / 2), "~?", C.warn, 0x03050A)
    end
  elseif b then
    drawSphere(b, vpForce)
  end
  vpForce = false
end

local function drawTelemetry(r, b)
  local x, y, w, h = TL_X, TOP, TL_W, MAIN_H
  box(x, y, w, h, "TELEMETRY")
  local ix, n = x + 2, 0
  local lw, vw = 18, w - 4 - 18
  local function line(label, val, col, frac, fmax)
    if n >= h - 2 then return end
    put(ix, y + 1 + n, pad(label, lw), C.dim, C.bg)
    if frac then
      put(ix + lw, y + 1 + n, pad(val, 18), col or C.text, C.bg)
      local bw = max(0, min(20, vw - 19))
      if bw > 0 then put(ix + lw + 18, y + 1 + n, bar(frac / fmax, bw), C.line, C.bg) end
    else
      put(ix + lw, y + 1 + n, pad(val, vw), col or C.text, C.bg)
    end
    n = n + 1
  end
  if r and r.t == "ghost" then
    line("STATUS", "~? NOT CONFIRMED", C.warn)
    line("SOURCE", "JSON / screenshot only", C.dim)
    line("API", "getPlanetStats → MISS", C.err)
    line("PARENT", "—", C.dim)
    line("LINKS", "—", C.dim)
    return
  end
  if not b then line("STATUS", "no body selected", C.dim) return end
  local st = b.st
  local function pname(s) if not s then return "—" end local k = keyOf(s); return B[k] and B[k].name or pretty(s) end
  line("BODY", b.name, C.hi)
  line("API ID", tostring(b.api), C.dim)
  line("CLASS", b.style:upper(), C.text)
  if not st then
    line("TELEMETRY", "STUB: getPlanetStats не ответил", C.warn)
    line("SATELLITES", tostring(#b.sats), C.text)
    return
  end
  line("PARENT", pname(st.parent), C.text)
  line("STAR", pname(st.star), C.text)
  line("TIDAL LOCK", st.lockedTo and pname(st.lockedTo) or "none", st.lockedTo and C.warn or C.dim)
  line("LANDABLE", st.landable == true and "yes" or (st.landable == false and "no" or "—"),
       st.landable and C.ok or C.err)
  line("RADIUS", fnum(st.radius) .. " km")
  line("MASS", fnum(st.mass) .. " kg")
  line("GRAVITY", fnum(st.grav) .. " m/s2", C.text, st.grav or 0, 20)
  line("SEMI-MAJOR AXIS", fnum(st.sma) .. " km")
  line("ORBITAL PERIOD", fnum(st.orb) .. " d")
  local hrs = type(st.rot) == "number" and string.format("  (%.1f h)", st.rot / 1000) or ""
  line("ROTATION", fnum(st.rot) .. " t" .. hrs)
  line("AXIAL TILT", fnum(st.tilt) .. " deg")
  local sp = st.sun
  if type(sp) == "number" and sp > 20 then sp = sp / 100 end
  line("SUN POWER", type(sp) == "number" and (fnum(sp * 100) .. " %") or "—", C.text, sp or 0, 2)
  line("PROCESSING LVL", fnum(st.proc))
  local names = {}
  for _, k in ipairs(b.sats) do if B[k] then names[#names + 1] = B[k].name end end
  line("SATELLITES", #b.sats .. (#names > 0 and ("  " .. table.concat(names, ", ")) or ""))
end

-- карта: визуальный оверлей по скриншоту (позиции приблизительные)
local MAP = {
  {id="sun",   lab="Солнце", key="kerbol", x=.50, y=.46},
  {id="moho",  lab="Мохо",   key="moho",   x=.42, y=.50, link="sun"},
  {id="eve",   lab="Ева",    key="eve",    x=.62, y=.54, link="sun"},
  {id="gilly", lab="Отис",   key="gilly",  x=.72, y=.63, link="eve", unc=true},
  {id="duna",  lab="Дона",   key="duna",   x=.34, y=.38, link="sun"},
  {id="ike",   lab="Айк",    key="ike",    x=.22, y=.30, link="duna"},
  {id="dres",  lab="Дрес",   key="dres",   x=.70, y=.34, link="sun"},
  {id="earth", lab="Земля",  key="kerbin",  x=.38, y=.70, link="sun", unc=true},
  {id="moon",  lab="Луна",   key="mun",   x=.26, y=.80, link="earth"},
  {id="minmus",lab="Минус",  key="minmus", x=.50, y=.82, link="earth", unc=true},
  {id="mal",   lab="Дал",    key="mal",    x=.64, y=.84},
  {id="urlium",lab="Urlium", key="urlium", x=.80, y=.90, link="mal", unc=true},
  {id="titan", lab="Титан",  key="titan",  x=.50, y=.12},
  {id="taydon",lab="Татион", key="taydon", x=.06, y=.10},
  {id="nissee",lab="Nissee", key="nissee", x=.20, y=.18},
  {id="flock", lab="Flock",  key="flock",  x=.80, y=.10},
  {id="karen", lab="Karen",  key="karen",  x=.90, y=.22},
}

local function drawMap()
  local x0, y0, w, h = RX, TOP, RW, MAIN_H
  box(x0, y0, w, h, "MAP // оверлей по скриншоту, НЕ источник иерархии")
  local ix1, iy1, ix2, iy2 = x0 + 1, y0 + 1, x0 + w - 2, y0 + h - 3
  local iw, ih = ix2 - ix1 + 1, iy2 - iy1 + 1
  local P = {}
  for _, o in ipairs(MAP) do
    local px = ix1 + floor(o.x * (iw - 1))
    local py = iy1 + floor(o.y * (ih - 1))
    local need = ulen(o.lab) + 8
    if px + need > ix2 then px = ix2 - need end
    if px < ix1 then px = ix1 end
    P[o.id] = {x = px, y = py}
  end
  local drawn = {}
  local function dot(x, y, col)
    if x < ix1 or x > ix2 or y < iy1 or y > iy2 then return end
    local k = y * 1000 + x
    if drawn[k] then return end
    drawn[k] = true
    put(x, y, "·", col, C.bg)
  end
  for _, o in ipairs(MAP) do
    if o.link and P[o.link] then
      local p, c = P[o.link], P[o.id]
      local dx, dy = c.x - p.x, (c.y - p.y) * 2
      local rad = sqrt(dx * dx + dy * dy)
      local steps = floor(PI * 2 * rad / 2.5) + 8
      local col = o.unc and 0x1B2F47 or 0x2F5C8F
      for i = 0, steps - 1 do
        local a = i * 2 * PI / steps
        dot(floor(p.x + rad * cos(a) + 0.5), floor(p.y + rad * sin(a) / 2 + 0.5), col)
      end
    end
  end
  mapHits = {}
  for _, o in ipairs(MAP) do
    local p, b = P[o.id], B[o.key]
    local col, sym
    if b and not b.stub then col, sym = C.ok, (o.key == "kerbol" and "☼" or "●")
    elseif b then col, sym = C.warn, "◐"
    else col, sym = 0xA07A20, "?" end
    local isSel = rows[sel] and rows[sel].key == o.key
    local label = (b and "" or "~? ") .. o.lab .. (o.unc and " ?" or "")
    put(p.x, p.y, sym, isSel and C.hi or col, C.bg)
    put(p.x + 2, p.y, label, isSel and C.hi or (b and C.text or C.dim), isSel and C.sel or C.bg)
    mapHits[#mapHits + 1] = {x1 = p.x, x2 = p.x + 2 + ulen(label), y = p.y, key = o.key}
  end
  put(x0 + 2, y0 + h - 2, pad("● подтверждено API   ◐ stub   ~? нет в API   · пунктир/? = связь неясна", w - 4), C.dim, C.bg)
end

local function drawDiag()
  local x0, y0, w, h = RX, TOP, RW, MAIN_H
  box(x0, y0, w, h, "DIAGNOSTICS // сырой лог API  (UP/DOWN/PGUP/PGDN)")
  local n = 0; for _ in pairs(B) do n = n + 1 end
  local sum = {
    "ntm_stardar: " .. (sd and sd.address or "NOT FOUND"),
    string.format("bodies=%d  ghosts=%d  api-errors=%d  log=%d(+%d dropped)  FORMAT=%s",
      n, #ghosts, apiErrors, #logLines, logDropped,
      FORMAT and ("'" .. FORMAT.prefix .. "'/" .. FORMAT.case) or "n/a"),
    string.rep("─", w - 4),
  }
  for i, s in ipairs(sum) do put(x0 + 2, y0 + i, pad(s, w - 4), C.title, C.bg) end
  local avail = h - 2 - #sum
  if diagTop > max(1, #logLines - avail + 1) then diagTop = max(1, #logLines - avail + 1) end
  if diagTop < 1 then diagTop = 1 end
  local cols = {[0] = C.ok, [1] = C.warn, [2] = C.err}
  for i = 0, avail - 1 do
    local e = logLines[diagTop + i]
    if e then
      put(x0 + 2, y0 + #sum + 1 + i, pad(string.format("%3d ", diagTop + i) .. e[2], w - 4), cols[e[1]] or C.text, C.bg)
    end
  end
end

local function drawOrbit(b)
  bg(C.bg); gpu.fill(1, H - 2, W, 2, " ")
  put(2, H - 2, "ORBIT", C.dim, C.bg)
  if not b then return end
  local pb = b.parent and B[b.parent] or nil
  local set = pb and pb.sats or b.sats
  local center = pb or b
  if not set or #set == 0 then put(10, H - 2, "нет орбитальных данных", C.dim, C.bg) return end
  local x1, x2 = 12, W - 4
  put(x1 - 2, H - 2, center.style == "star" and "☼" or "●", C.warn, C.bg)
  put(x1, H - 2, string.rep("─", x2 - x1 + 1), C.line, C.bg)
  local logs, lo, hi, okAll = {}, nil, nil, true
  for i, k in ipairs(set) do
    local s = B[k] and B[k].st and B[k].st.sma
    if s and s > 0 then
      local l = math.log(s) / math.log(10)
      logs[i] = l; lo = lo and min(lo, l) or l; hi = hi and max(hi, l) or l
    else okAll = false end
  end
  local lastEnd = 0
  for i, k in ipairs(set) do
    local x
    if okAll and hi > lo then x = x1 + 2 + floor((logs[i] - lo) / (hi - lo) * (x2 - x1 - 12))
    else x = x1 + 2 + floor((i - 1) / max(1, #set - 1) * (x2 - x1 - 12)) end
    local isMe = (k == b.key)
    put(x, H - 2, "●", isMe and C.hi or C.text, C.bg)
    local nm = B[k] and B[k].name or k
    local lab = usub(nm, 1, 10)
    if x > lastEnd then
      put(x, H - 1, lab, isMe and C.hi or C.dim, C.bg)
      lastEnd = x + ulen(lab) + 1
    end
  end
end

local function drawStatus()
  local r = rows[sel]
  local info = r and (r.t == "ghost" and ("~? " .. r.name) or (B[r.key] and B[r.key].name or "")) or ""
  local left = " ↑↓ выбор  PgUp/PgDn  TAB вид  M карта  D диагностика  R рескан  Q выход"
  local right = "[" .. view:upper() .. "] " .. info .. " "
  put(1, H, pad(left, W - ulen(right)) .. right, C.text, C.panel)
end

local function redrawAll()
  dirty = false
  bg(C.bg); gpu.fill(1, 1, W, H, " ")
  drawHeader()
  drawList()
  local r = rows[sel]
  local b = (r and r.t == "body") and B[r.key] or nil
  if view == "view" then
    drawViewportFrame(r, b)
    drawTelemetry(r, b)
    vpForce = true
    drawCanvas(r, b)
  elseif view == "map" then drawMap()
  else drawDiag() end
  drawOrbit(b)
  drawStatus()
end

-- ---------- ввод ----------
local K = keyboard.keys
local function move(dir)
  if #rows == 0 then return end
  local i = sel
  repeat
    i = i + dir
    if i < 1 or i > #rows then return end
  until rows[i].t ~= "hdr"
  sel = i; dirty = true
end
local function selectKey(key)
  for i, r in ipairs(rows) do
    if r.key == key and r.t ~= "hdr" then sel = i; dirty = true; return end
  end
end

local function onKey(code)
  if code == K.q then running = false
  elseif code == K.up then if view == "diag" then diagTop = diagTop - 1 else move(-1) end dirty = true
  elseif code == K.down then if view == "diag" then diagTop = diagTop + 1 else move(1) end dirty = true
  elseif code == K.pageUp then if view == "diag" then diagTop = diagTop - 15 else for _ = 1, 10 do move(-1) end end dirty = true
  elseif code == K.pageDown then if view == "diag" then diagTop = diagTop + 15 else for _ = 1, 10 do move(1) end end dirty = true
  elseif code == K.home then if view == "diag" then diagTop = 1 else sel = 1; move(0 + 1); move(-1) end dirty = true
  elseif code == K["end"] then if view == "diag" then diagTop = 9999 else sel = #rows + 1; move(-1) end dirty = true
  elseif code == K.tab then view = (view == "view" and "map") or (view == "map" and "diag") or "view"; dirty = true
  elseif code == K.m then view = (view == "map") and "view" or "map"; dirty = true
  elseif code == K.d then view = (view == "diag") and "view" or "diag"; dirty = true
  elseif code == K.r then scan(); dirty = true
  end
end

local function onTouch(x, y)
  if x <= LIST_W and y >= TOP + 1 and y <= BOT - 1 then
    local r = rows[listTop + (y - TOP - 1)]
    if r and r.t ~= "hdr" then sel = listTop + (y - TOP - 1); dirty = true end
  elseif view == "map" then
    for _, h in ipairs(mapHits) do
      if y == h.y and x >= h.x1 and x <= h.x2 then selectKey(h.key); return end
    end
  end
end

local function loop()
  local lastAnim = 0
  redrawAll()
  while running do
    local ev = table.pack(event.pull(0.25))
    local name = ev[1]
    if name == "key_down" then onKey(ev[4])
    elseif name == "touch" then onTouch(ev[3], ev[4])
    elseif name == "scroll" then
      if view == "diag" then diagTop = diagTop - ev[5] * 3 else move(-ev[5]) end
      dirty = true
    end
    if dirty then redrawAll() end
    local now = computer.uptime()
    if view == "view" and now - lastAnim >= 0.45 then
      lastAnim = now
      local r = rows[sel]
      if r and r.t == "body" and B[r.key] then drawCanvas(r, B[r.key]) end
    end
  end
end

local function main()
  bg(C.bg); fg(C.text); gpu.fill(1, 1, W, H, " ")
  if not sd then
    put(3, 3, "ntm_stardar не найден: подключи Stardar к компьютеру (адаптер/кабель).", C.err, C.bg)
    put(3, 5, "Нажми любую клавишу...", C.dim, C.bg)
    event.pull("key_down")
    return
  end
  scan()
  loop()
end

local ok, err = pcall(main)
gpu.setBackground(0x000000); gpu.setForeground(0xFFFFFF)
pcall(gpu.setResolution, oldW, oldH)
term.clear()
if not ok and tostring(err):find("interrupted") == nil then io.stderr:write(tostring(err) .. "\n") end