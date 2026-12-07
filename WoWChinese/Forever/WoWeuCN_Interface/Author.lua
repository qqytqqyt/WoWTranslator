local ADDON = ...
local PREFIX = "WoWeuCN"
local REGIONS = { "US", "KR", "EU", "TW", "CN" }
local NOT_FOUND = "No player named '%s' is currently playing."
local KEY = "authorreached"
local DELAY, RETRY, CONFIRM, SHORT, LONG = 8, 15, 10, 5, 120
local PERIOD = 7 * 24 * 60 * 60

local messages = _G[ADDON .. "_Messages"]
local patterns = {}
local frame, watch

local function Shared()
  local shared = _G.WoWeuCN_Author
  if type(shared) ~= "table" then
    shared = { names = {}, count = 0, notFound = ERR_CHAT_PLAYER_NOT_FOUND_S }
    _G.WoWeuCN_Author = shared
  end
  return shared
end

local function Loose(text)
  return (string.gsub(string.lower(text), "[%s%-]", ""))
end

local function Region()
  local region = GetCurrentRegionName and GetCurrentRegionName()
  if type(region) ~= "string" or region == "" then
    region = REGIONS[GetCurrentRegion and GetCurrentRegion() or 0]
  end
  return region
end

local function Active(rule)
  local id = Enum and Enum.GameRule and Enum.GameRule[rule]
  return id ~= nil and C_GameRules ~= nil and C_GameRules.IsGameRuleActive ~= nil
    and C_GameRules.IsGameRuleActive(id) == true
end

local function Ruleset()
  if RegionalUniqueNamesEnabled and RegionalUniqueNamesEnabled() then
    local pvp, rp = Active("PvPRuleset"), Active("RPRuleset")
    if pvp and rp then
      return "RPPVP"
    elseif pvp then
      return "PVP"
    elseif rp then
      return "RP"
    elseif Active("HardcoreRuleset") then
      return "HARDCORE"
    end
    return "PVE"
  end
  local realm = GetRealmName and GetRealmName()
  if type(realm) == "string" and realm ~= "" then
    return string.upper(realm)
  end
end

local function Author()
  local authors = type(messages) == "table" and messages.authors
  if type(authors) ~= "table" then
    return
  end
  local region, ruleset = Region(), Ruleset()
  local faction = UnitFactionGroup and UnitFactionGroup("player")
  if not (region and ruleset and type(faction) == "string") then
    return
  end
  local key = ruleset .. " (" .. string.upper(region) .. ")"
  for label, names in pairs(authors) do
    if type(label) == "string" and type(names) == "table" and string.upper(label) == key then
      local name = names[faction]
      if type(name) == "string" and name ~= "" then
        return name, label
      end
    end
  end
end

local function Credit()
  local name, label = Author()
  if name then
    messages.author = label .. " - " .. name
  end
end

local function Me()
  local name, second = (UnitNameUnmodified or UnitName)("player")
  if type(name) ~= "string" or name == "" then
    return
  end
  if RegionalUniqueNamesEnabled and RegionalUniqueNamesEnabled() then
    if type(second) == "string" and second ~= "" then
      return name .. " " .. second
    end
    return name
  end
  local realm = GetRealmName and GetRealmName()
  if type(realm) == "string" and realm ~= "" then
    return name .. "-" .. realm
  end
  return name
end

local function Recent(name)
  local saved, me = _G[ADDON .. "_N_PS"], Me()
  local reached = type(saved) == "table" and saved[KEY]
  local entry = me and type(reached) == "table" and reached[me]
  if type(entry) ~= "table" or entry.to ~= name or type(entry.at) ~= "number" then
    return false
  end
  local age = time() - entry.at
  return age >= 0 and age < PERIOD
end

local function Remember(name)
  local saved, me = _G[ADDON .. "_N_PS"], Me()
  if type(saved) ~= "table" or not me then
    return
  end
  if type(saved[KEY]) ~= "table" then
    saved[KEY] = {}
  end
  saved[KEY][me] = { to = name, at = time() }
end

local function Forget()
  local saved, me = _G[ADDON .. "_N_PS"], Me()
  if me and type(saved) == "table" and type(saved[KEY]) == "table" then
    saved[KEY][me] = nil
  end
end

local function Named(text, format)
  if type(format) ~= "string" then
    return
  end
  local pattern = patterns[format]
  if not pattern then
    pattern = string.gsub(format, "[%(%)%.%%%+%-%*%?%[%]%^%$]", "%%%0")
    pattern = string.gsub(pattern, "%%%%1%%%$s", "(.+)")
    pattern = "^" .. string.gsub(pattern, "%%%%s", "(.+)") .. "$"
    patterns[format] = pattern
  end
  return string.match(text, pattern)
end

local function Missing(text, format, wanted)
  local found = Named(text, format)
  return type(found) == "string" and Loose(found) == wanted
end

local function Unreachable(text, name, age)
  if age <= SHORT and string.find(text, name, 1, true) then
    return true
  end
  local wanted = Loose(name)
  return Missing(text, Shared().notFound, wanted) or Missing(text, ERR_CHAT_PLAYER_NOT_FOUND_S, wanted)
    or Missing(text, NOT_FOUND, wanted)
end

local function Quiet(_, _, text)
  local shared = Shared()
  if not shared.sent then
    return false
  end
  if (issecretvalue and issecretvalue(text)) or type(text) ~= "string" then
    return false
  end
  local age = GetTime() - shared.sent
  if age < 0 or age > LONG then
    return false
  end
  for name in pairs(shared.names) do
    if Unreachable(text, name, age) then
      return true
    end
  end
  return false
end

local function Hello(name, attempt)
  local version = C_AddOns and C_AddOns.GetAddOnMetadata and C_AddOns.GetAddOnMetadata(ADDON, "Version")
  if not (version and C_ChatInfo and C_ChatInfo.SendAddonMessage) then
    return
  end
  local shared = Shared()
  if Recent(name) then
    shared.result = "recent"
    return
  end
  if not shared.filter then
    local add = (ChatFrameUtil and ChatFrameUtil.AddMessageEventFilter) or ChatFrame_AddMessageEventFilter
    if not add then
      return
    end
    add("CHAT_MSG_SYSTEM", Quiet)
    shared.filter = true
  end
  shared.names[name] = true
  shared.sent = GetTime()
  local run = { name = name, sent = shared.sent }
  watch = run
  frame:RegisterEvent("CHAT_MSG_SYSTEM")
  local title = string.gsub(ADDON, "_", "-")
  local ok, result = pcall(C_ChatInfo.SendAddonMessage, PREFIX, title .. " ver. " .. version .. " Loaded", "WHISPER", name)
  shared.result = result
  local results = Enum and Enum.SendAddonMessageResult
  local success, throttled = results and results.Success or 0, results and results.AddonMessageThrottle
  if ok and (result == nil or result == true or result == success) then
    C_Timer.After(CONFIRM, function()
      if watch == run and not run.failed then
        run.kept = true
        pcall(Remember, name)
      end
    end)
  elseif ok and throttled ~= nil and result == throttled and attempt < 2 then
    C_Timer.After(RETRY, function() pcall(Hello, name, attempt + 1) end)
  end
  C_Timer.After(LONG, function()
    if watch == run then
      watch = nil
      frame:UnregisterEvent("CHAT_MSG_SYSTEM")
    end
  end)
end

frame = CreateFrame("Frame", ADDON .. "_Author")
frame:RegisterEvent("PLAYER_LOGIN")
frame:RegisterEvent("PLAYER_ENTERING_WORLD")
frame:SetScript("OnEvent", function(self, event, first, second)
  if event == "PLAYER_LOGIN" then
    pcall(Credit)
    return
  end
  if event == "CHAT_MSG_SYSTEM" then
    local run = watch
    if run and not (issecretvalue and issecretvalue(first)) and type(first) == "string" then
      local age = GetTime() - run.sent
      if age >= 0 and age <= LONG and Unreachable(first, run.name, age) then
        run.failed = true
        if run.kept then
          pcall(Forget)
        end
      end
    end
    return
  end
  if not (first or second) then
    return
  end
  self:UnregisterEvent(event)
  local ok, name = pcall(Author)
  local shared = Shared()
  shared.author = ok and name or false
  if ok and name and C_Timer and C_Timer.After then
    shared.count = shared.count + 1
    C_Timer.After(DELAY + shared.count, function() pcall(Hello, name, 0) end)
  end
end)

Shared()
pcall(Credit)
