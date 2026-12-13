// auto-generated: MLBB collection / showcase-wall spoof module
#pragma once
static const char* kGalleryLua = R"NLLUA(
local next, type, rawget, rawset, tostring, getmetatable, setmetatable =
  next, type, rawget, rawset, tostring, getmetatable, setmetatable
local S = rawget(_G, "__nl_sp")
if type(S) ~= "table" then
  S = {real = {}, wrote = {}, ours = setmetatable({}, {__mode = "k"})}
  rawset(_G, "__nl_sp", S)
end
S.cfg = CFG
local BIM = rawget(_G, "BasicInfoManager")
if type(BIM) ~= "table" then return "" end
local log = {}

local function copyList(t)
  local r = {}
  if type(t) == "table" then
    for i = 1, #t do r[i] = t[i] end
    local mt = getmetatable(t)
    if type(mt) == "table" then setmetatable(r, mt) end
  end
  return r
end

local function fakeOf(f)
  local c = S.cfg
  if not c or not c.on then return nil end
  if f == "uiRankLevel" or f == "uiHistoryRankLevel" then return c.rank > 0 and c.rank or nil end
  if f == "bMythEvaled" then return (c.rank >= 136) and true or nil end
  return nil
end

local function titleOn() local c = S.cfg; return c and c.on and c.title > 0 end

-- Copy of the real title with only the id changed (vParams only matter for template titles,
-- which the menu does not offer).
local function makeTitle(realT)
  local t = {}
  if type(realT) == "table" then
    for k, v in next, realT do t[k] = v end
    local mt = getmetatable(realT)
    if type(mt) == "table" then setmetatable(t, mt) end
  end
  rawset(t, "uiTitleConfigID", S.cfg.title)
  if rawget(t, "uiTitleID") == nil then rawset(t, "uiTitleID", 0) end
  if rawget(t, "uiTitleTime") == nil then rawset(t, "uiTitleTime", 0) end
  rawset(t, "vParams", copyList(type(realT) == "table" and rawget(realT, "vParams") or nil))
  S.ours[t] = true
  return t
end

-- Brings one PlayerBaseInfo table `b` in line with the config. `fresh` = b just came from the
-- server (its values are all real).
local function sync(b, fresh)
  if fresh then S.wrote = {} end
  local W, R = S.wrote, S.real
  for _, f in ipairs({"uiRankLevel", "uiHistoryRankLevel", "bMythEvaled", "iMythPoint"}) do
    local cur, fake = rawget(b, f), fakeOf(f)
    if cur ~= nil and cur ~= W[f] and cur ~= fake then R[f] = cur end
    if fake ~= nil then
      if cur ~= fake then rawset(b, f, fake) end
      W[f] = fake
    elseif W[f] ~= nil then
      if cur == W[f] and R[f] ~= nil then rawset(b, f, R[f]) end
      W[f] = nil
    end
  end
  -- vMedal / vAchieveShow: only older builds replaced them; put the real ones back.
  for _, f in ipairs({"stCurTitle", "vAchieveShow", "vMedal"}) do
    local cur = rawget(b, f)
    if cur ~= nil and not S.ours[cur] then
      if R[f] ~= cur then R[f] = cur; S.made = nil end
    end
    if f == "stCurTitle" and titleOn() then
      local sig = S.cfg.sig
      if not S.made or S.made.sig ~= sig then S.made = {sig = sig, t = makeTitle(R[f])} end
      if cur ~= S.made.t then rawset(b, f, S.made.t) end
    elseif cur ~= nil and S.ours[cur] and R[f] ~= nil then
      rawset(b, f, R[f])
    end
  end
end

-- Collector badge: PlayerCollection tables (self BaseData.stPlayerCollection and the
-- Collection module's copy). S.cw / S.cr work like S.wrote / S.real. Only the scores change:
-- the badge is GetLvByPoint(score), while uiCollectionLv* also drive level-reward claims.
local COLF = {"uiTotalScoreAllType", "uiTotalScore"}

local function colFake(f)
  local c = S.cfg
  if not c or not c.on or (c.col or 0) <= 0 then return nil end
  if S.colSig ~= c.col then
    -- Rows are CData_CollectionLevel_Element (C# userdata).
    local ok, v = pcall(function()
      return DyModules.UICollection.m_Main:GetLevelConfigList()[c.col].m_Value
    end)
    if not ok or type(v) ~= "number" then return nil end
    S.colSig, S.colScore = c.col, v
  end
  return S.colScore
end

-- `fresh` = every table in `tabs` just came from the server.
local function colSync(tabs, fresh)
  if #tabs == 0 then return end
  S.cw = S.cw or {}
  S.cr = S.cr or {}
  local W, R = S.cw, S.cr
  for _, f in ipairs(COLF) do
    local fake = colFake(f)
    for _, t in ipairs(tabs) do
      local cur = rawget(t, f)
      if cur ~= nil and cur ~= fake and (fresh or cur ~= W[f]) then R[f] = cur end
    end
    for _, t in ipairs(tabs) do
      local cur = rawget(t, f)
      if fake ~= nil then
        if cur ~= nil and cur ~= fake then rawset(t, f, fake) end
      elseif W[f] ~= nil and cur == W[f] and R[f] ~= nil then
        rawset(t, f, R[f])
      end
    end
    W[f] = fake
  end
end

local function colTables(bd)
  local r = {}
  local pc = bd and rawget(bd, "stPlayerCollection")
  if type(pc) == "table" then r[#r + 1] = pc end
  local ok, cd = pcall(function() return DyModules.UICollection:GetData():GetCollectData() end)
  if ok and type(cd) == "table" and cd ~= pc then r[#r + 1] = cd end
  return r
end

local function selfData()
  local md = rawget(BIM, "m_SelfData")
  local bd = type(md) == "table" and rawget(md, "BaseData") or nil
  return type(bd) == "table" and bd or nil
end

local function isSelfMsg(a)
  if type(a) ~= "table" or rawget(a, "uiRankLevel") == nil then return false end
  local uid = rawget(a, "ulUid")
  return uid ~= nil and S.uid ~= nil and tostring(uid) == S.uid
end

local bd = selfData()
if bd then S.uid = tostring(rawget(bd, "ulUid")) end

-- Incoming profile replies: patch our own before the UI sees them.
local cur = rawget(BIM, "On_Role_GetPlayerBaseInfo")
local want = S.cfg.on
if want and type(cur) == "function" and cur ~= S.wrapper then
  S.orig = cur
  S.wrapper = function(...)
    if S.cfg and S.cfg.on then
      for i = 1, select("#", ...) do
        local a = select(i, ...)
        if type(a) == "table" then
          local st = rawget(a, "stBase")
          for _, b in ipairs({a, st}) do
            if isSelfMsg(b) then
              pcall(sync, b, true)
              local pc = rawget(b, "stPlayerCollection")
              if type(pc) == "table" then pcall(colSync, {pc}, true) end
            end
          end
        end
      end
    end
    return S.orig(...)
  end
  rawset(BIM, "On_Role_GetPlayerBaseInfo", S.wrapper)
  log[#log + 1] = "handler wrapped"
elseif not want and S.wrapper and cur == S.wrapper and S.orig then
  rawset(BIM, "On_Role_GetPlayerBaseInfo", S.orig)
  S.wrapper = nil
  log[#log + 1] = "handler restored"
end

colSync(colTables(bd), false)

-- The Collection module rewrites its copy from the server (UpdateCollectData) right before it
-- tells the Showcase page to redraw, so the fake score goes back in at once, not on the next tick.
local CD = rawget(package.loaded, "mlf/modules/UICollection/UICollection_Datas")
S.own = S.own or setmetatable({}, {__mode = "k"})
if type(CD) == "table" then
  local curC = rawget(CD, "UpdateCollectData")
  if want and type(curC) == "function" and curC ~= S.colUpd and not S.own[curC] then
    S.colUpdOrig = curC
    S.colUpd = function(...)
      local r = S.colUpdOrig(...)
      pcall(function() colSync(colTables(selfData()), false) end)
      return r
    end
    S.own[S.colUpd] = true
    rawset(CD, "UpdateCollectData", S.colUpd)
  elseif not want and S.colUpd and curC == S.colUpd then
    rawset(CD, "UpdateCollectData", S.colUpdOrig)
    S.colUpd = nil
  end
end

-- Showcase counts (Skin / Non-Match / In-Match): UpdateCollectInfo builds each label as
-- "[c]owned[-][c]/total[-]" from the real item lists, so the owned part is rewritten after it
-- runs: 90-95% of the total, fixed per account, never below the real count. Only with a fake
-- collector level, and only on our own page.
local PV = rawget(package.loaded, "mlf/modules/UIBasicInfomation/UIBasicInfomation_View_CollectionPageV2")
if type(PV) == "table" then
  local curU = rawget(PV, "UpdateCollectInfo")
  local cntWant = want and (S.cfg.col or 0) > 0
  S.own = S.own or setmetatable({}, {__mode = "k"})
  if cntWant and type(curU) == "function" and curU ~= S.cntWrap and not S.own[curU] then
    local function fakeCount(lbl, i)
      local t = lbl.text
      if type(t) ~= "string" then return end
      local a, n, b, tot, c = t:match("^(.-)(%d+)(.-/)(%d+)(.*)$")
      if not n then return end
      n, tot = tonumber(n), tonumber(tot)
      local h, u = 5381 + i * 7919, S.uid or ""
      for k = 1, #u do h = (h * 33 + u:byte(k)) % 2147483647 end
      local v = math.floor(tot * (0.90 + (h % 501) / 10000))
      if v < n then v = n end
      if v > tot then v = tot end
      lbl.text = a .. v .. b .. tot .. c
    end
    local function post(self)
      local c = S.cfg
      if not c or not c.on or (c.col or 0) <= 0 or self.m_bOtherInfo then return end
      for i, name in ipairs({"m_Label_Count_Skin", "m_Label_Count_Juwai", "m_Label_Count_Junei"}) do
        local lbl = self[name]
        if lbl then pcall(fakeCount, lbl, i) end
      end
    end
    local function tail(self, ...)
      pcall(post, self)
      return ...
    end
    S.cntOrig = curU
    S.cntWrap = function(self, ...) return tail(self, S.cntOrig(self, ...)) end
    S.own[S.cntWrap] = true
    rawset(PV, "UpdateCollectInfo", S.cntWrap)
    log[#log + 1] = "counts wrapped"
  elseif not cntWant and S.cntWrap and curU == S.cntWrap and S.cntOrig then
    rawset(PV, "UpdateCollectInfo", S.cntOrig)
    S.cntWrap = nil
    log[#log + 1] = "counts restored"
  end

  -- Showcase wall: while UpdateNormalGalleryInfoV2 draws our own wall, GetMsgGalleryData returns
  -- 8 fake skin cards instead of the real ones. The draw is synchronous; xpcall makes sure the
  -- flag is cleared even if it fails. Edit, Save and CheckSkinValid can send
  -- CmdId_Collection_SetWallSkin_CS, so they always get the real list. The mix follows the badge
  -- tier (m_BigLevel): World Collector shows only Supreme ("LEGEND") skins, lower tiers fewer
  -- Supreme and more lower qualities. Picks are fixed per account and tier.
  -- S.own marks our wrappers so a re-wrap never takes one of them as the original.
  local curG, curD = rawget(PV, "GetMsgGalleryData"), rawget(PV, "UpdateNormalGalleryInfoV2")
  if cntWant and type(curG) == "function" and type(curD) == "function"
      and (curG ~= S.wallGet or curD ~= S.wallDraw) and not S.own[curG] and not S.own[curD] then
    -- {collect quality, count}: 6 Supreme, 5 Grand, 4 Exquisite, 3 Deluxe, 2 Exceptional.
    local MIX = {
      {{6, 1}, {5, 1}, {4, 2}, {3, 2}, {2, 2}},
      {{6, 1}, {5, 2}, {4, 3}, {3, 2}},
      {{6, 2}, {5, 3}, {4, 2}, {3, 1}},
      {{6, 3}, {5, 3}, {4, 2}},
      {{6, 4}, {5, 3}, {4, 1}},
      {{6, 5}, {5, 3}},
      {{6, 6}, {5, 2}},
      {{6, 8}},
    }
    local function bigLevel(lv)
      if lv >= 36 then return 8 end
      return math.floor((lv - 1) / 5) + 1
    end
    local function picks()
      local big = bigLevel(S.cfg.col)
      local key = tostring(S.uid) .. ":" .. big
      if S.wallKey == key and S.wallIds then return S.wallIds end
      local ok, dic = pcall(function()
        local d = DyModules.UICollection:GetData()
        return d:GetQualityDic() or d.m_CollectionQualityDic
      end)
      if not ok or type(dic) ~= "table" then return nil end
      local seed = 5381
      for k = 1, #key do seed = (seed * 33 + key:byte(k)) % 2147483647 end
      if seed == 0 then seed = 1 end
      local function rnd(n)
        seed = (seed * 16807) % 2147483647
        return seed % n + 1
      end
      local ids, seen = {}, {}
      for _, m in ipairs(MIX[big] or MIX[8]) do
        local pool = {}
        for _, id in pairs(dic[m[1]] or {}) do
          if type(id) == "number" and not seen[id] then pool[#pool + 1] = id end
        end
        table.sort(pool)
        for _ = 1, m[2] do
          if #pool == 0 then break end
          local j = rnd(#pool)
          local id = pool[j]
          pool[j] = pool[#pool]
          pool[#pool] = nil
          seen[id] = true
          ids[#ids + 1] = id
        end
      end
      if #ids == 0 then return nil end
      S.wallKey, S.wallIds = key, ids
      return ids
    end
    local function fakeWall(self)
      local wp, td = self.WallPosDataList, self.WallItemTypeDic
      if type(wp) ~= "table" or type(td) ~= "table" or #wp == 0 then return nil end
      local ids = picks()
      if not ids then return nil end
      local n, cols = #wp, 0
      for i = 1, n do if wp[i].posY == wp[1].posY then cols = cols + 1 end end
      if cols == 0 then return nil end
      local rows = math.floor(n / cols)
      local t = td[0] or {width = 1, height = 2}
      local busy, r, k = {}, {}, 1
      for pos = 1, n do
        local r0, c0 = math.floor((pos - 1) / cols), (pos - 1) % cols
        if c0 + t.width <= cols and r0 + t.height <= rows then
          local cs, free = {}, true
          for dr = 0, t.height - 1 do
            for dc = 0, t.width - 1 do
              local c = (r0 + dr) * cols + c0 + dc + 1
              cs[#cs + 1] = c
              if busy[c] then free = false end
            end
          end
          if free then
            local id = ids[k]
            if not id then break end
            k = k + 1
            for _, c in ipairs(cs) do busy[c] = true end
            r[#r + 1] = {uiType = 0, uiId = id, uiParam = 0, iPos = pos, bSmartMagicUnlock = false,
              uiStarVipRank = 0, vDragonCrystalId = {}}
          end
        end
      end
      return #r > 0 and r or nil
    end
    local DENY = {"OnClickSave", "OnClickEdit", "CheckSkinValid", "CheckGalleryAutoSave",
      "CheckGalleryEditForSave"}
    S.wallGetOrig, S.wallDrawOrig = curG, curD
    S.wallDrawing = false
    S.wallDraw = function(self, ...)
      local c = S.cfg
      S.wallDrawing = c and c.on and (c.col or 0) > 0 and not self.m_bOtherInfo or false
      local args, n = {...}, select("#", ...)
      local ok, e = xpcall(function() return S.wallDrawOrig(self, unpack(args, 1, n)) end,
        debug.traceback)
      S.wallDrawing = false
      if not ok then error(e, 0) end
    end
    S.wallGet = function(self, ...)
      -- The original also resets the draw's LEGEND-card state (iShowTopSkinNum vs
      -- iShowTopSkinMax); without that reset the count piles up and the draw aborts after a card.
      local real = S.wallGetOrig(self, ...)
      if S.wallDrawing then
        local caller = debug.getinfo(2, "f")
        local deny = false
        for _, name in ipairs(DENY) do
          if caller and caller.func == rawget(PV, name) then deny = true end
        end
        if not deny then
          local ok, r = pcall(fakeWall, self)
          if ok and r then return r end
        end
      end
      return real
    end
    S.own[S.wallGet], S.own[S.wallDraw] = true, true
    rawset(PV, "GetMsgGalleryData", S.wallGet)
    rawset(PV, "UpdateNormalGalleryInfoV2", S.wallDraw)
    log[#log + 1] = "wall wrapped"
  elseif not cntWant and S.wallGet and curG == S.wallGet and curD == S.wallDraw then
    rawset(PV, "GetMsgGalleryData", S.wallGetOrig)
    rawset(PV, "UpdateNormalGalleryInfoV2", S.wallDrawOrig)
    S.wallGet, S.wallDraw = nil, nil
    log[#log + 1] = "wall restored"
  end
end

if bd then
  local fresh = bd ~= S.bd
  S.bd = bd
  sync(bd, fresh)
  local pc = rawget(bd, "stPlayerCollection")
  local score = type(pc) == "table" and rawget(pc, "uiTotalScoreAllType") or nil
  local key = string.format("%s|%s|%s", tostring(rawget(bd, "uiRankLevel")),
    tostring(rawget(bd, "stCurTitle")), tostring(score))
  if key ~= S.lastKey then
    S.lastKey = key
    local t = rawget(bd, "stCurTitle")
    log[#log + 1] = string.format("self rank=%s title=%s collector=%s real rank=%s collector=%s",
      tostring(rawget(bd, "uiRankLevel")),
      tostring(type(t) == "table" and rawget(t, "uiTitleConfigID") or nil),
      tostring(score), tostring(S.real.uiRankLevel), tostring(S.cr and S.cr.uiTotalScoreAllType))
  end
end
-- Remove trace wrappers left by older builds of this script.
if type(S.traceOrig) == "table" then
  for _, e in ipairs(S.traceOrig) do
    if rawget(e[1], e[2]) == e[4] then rawset(e[1], e[2], e[3]) end
  end
  S.traceOrig = nil
end

return table.concat(log, "; ")
)NLLUA";
