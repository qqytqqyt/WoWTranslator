-- Addon: WoWeuCN-Tooltips
-- Author: qqytqqyt
--
-- Search by Chinese name: a window with three tabs (items, spells, NPCs), opened from a minimap
-- button or with /wcns. Two characters or more list what this client knows under a Chinese name
-- that holds them, with the client's own name beside it. A click on an item or a spell puts its
-- link into the chat line.
--
-- Memory comes first here. There is no index: a search is string.find over the text blocks the
-- data files hold anyway (DataBlocks.lua), a few milliseconds per frame until the store is
-- through. Only a line with the phrase in its name is looked at closer, and no more than
-- MAX_RESULTS names are kept per rank. At login nothing is built but the minimap button; the
-- window is built when it is first opened, and its results are dropped when it closes.

local _, Data = ...

local find, sub, byte, gsub, match, format = string.find, string.sub, string.byte, string.gsub, string.match, string.format
local tonumber, type, pairs, sort, floor = tonumber, type, pairs, table.sort, math.floor

local MAX_RESULTS = 200          -- names listed for a search, and kept per rank while it runs
local MIN_CHARACTERS = 2
local FRAME_MS = 8               -- what a search may take of one frame
local TYPING_DELAY = 0.3         -- seconds without typing before the phrase is searched for
local NAME_RETRY, NAME_RETRIES = 0.5, 10   -- client names the server has to send are asked for again

local ROWS, ROW_HEIGHT = 14, 20
local WIDTH, HEIGHT = 520, 414
local NAME_WIDTH, CLIENT_WIDTH, ID_WIDTH = 214, 176, 52

local TEXT = {
  title       = "WoWeuCN 中文搜索",
  placeholder = "输入中文名称，至少两个字",
  tooShort    = "请输入至少两个字",
  searching   = "搜索中…",
  none        = "没有找到",
  found       = "找到 %d 个",
  more        = "找到 %d 个，仅显示前 %d 个，可多输入几个字",
  clickLink   = "点击：链接放入聊天输入框",
  clickName   = "点击：名称放入聊天输入框",
  minimapUse  = "左键：按中文名称搜索物品、法术、NPC",
  minimapDrag = "拖动：移动按钮",
  minimapHide = "/wcns minimap：隐藏或显示此按钮",
  hidden      = "小地图搜索按钮已隐藏。输入 /wcns 打开搜索，/wcns minimap 重新显示按钮。",
  shown       = "小地图搜索按钮已显示。",
}

----------------------------------------------------------------------------------------------
-- The client's side of a name: is the id known here, what is it called, how is it linked
----------------------------------------------------------------------------------------------

local GetItemInfo = C_Item and C_Item.GetItemInfo or GetItemInfo
local GetItemInfoInstant = C_Item and C_Item.GetItemInfoInstant or GetItemInfoInstant
local GetItemIcon = C_Item and C_Item.GetItemIconByID or GetItemIcon

local function ItemExists(id)
  return GetItemInfoInstant(id) ~= nil
end

local function SpellName(id)
  if C_Spell and C_Spell.GetSpellName then
    return C_Spell.GetSpellName(id)
  end
  return (GetSpellInfo(id))
end

local function SpellIcon(id)
  if C_Spell and C_Spell.GetSpellTexture then
    return (C_Spell.GetSpellTexture(id))
  end
  return (GetSpellTexture(id))
end

local function SpellLink(id)
  if C_Spell and C_Spell.GetSpellLink then
    return C_Spell.GetSpellLink(id)
  end
  return (GetSpellLink(id))
end

local function SpellExists(id)
  if C_Spell and C_Spell.DoesSpellExist then
    return C_Spell.DoesSpellExist(id)
  end
  return SpellName(id) ~= nil
end

-- The client has no call for the name of an NPC, but it fills a tooltip for a creature link. The
-- name is there once the server has sent it; until then this gives nil.
local scanTip

local function CreatureName(id)
  local link = "unit:Creature-0-0-0-0-" .. id .. "-0000000000"
  local text
  if C_TooltipInfo and C_TooltipInfo.GetHyperlink then
    local data = C_TooltipInfo.GetHyperlink(link)
    local line = data and data.lines and data.lines[1]
    text = line and line.leftText
  else
    if not scanTip then
      scanTip = CreateFrame("GameTooltip", "WoWeuCN_Tooltips_SearchScanTip", nil, "GameTooltipTemplate")
    end
    scanTip:SetOwner(WorldFrame, "ANCHOR_NONE")
    scanTip:SetHyperlink(link)
    local line = WoWeuCN_Tooltips_SearchScanTipTextLeft1
    text = line and line:GetText()
  end
  if issecretvalue and issecretvalue(text) then
    return nil
  end
  if type(text) == "string" and text ~= "" then
    return text
  end
  return nil
end

local function InsertLink(text)
  if ChatFrameUtil and ChatFrameUtil.InsertLink then
    return ChatFrameUtil.InsertLink(text)
  end
  return ChatEdit_InsertLink(text)
end

local function OpenChat(text)
  if ChatFrameUtil and ChatFrameUtil.OpenChat then
    ChatFrameUtil.OpenChat(text)
  else
    ChatFrame_OpenChat(text)
  end
end

local TABS = {
  { kind = "Item", label = "物品", exists = ItemExists },
  { kind = "Spell", label = "法术", exists = SpellExists, coded = true },
  { kind = "Unit", label = "NPC", titled = true },
}

----------------------------------------------------------------------------------------------
-- The search
----------------------------------------------------------------------------------------------

local SEP = "£"                  -- between the texts of a record; the name is the first one
local NAMELESS = "材料："         -- a few recipe spells were scanned without a name: their reagents come first

local Now = debugprofilestop or function() return GetTime() * 1000 end

local results                    -- what the window lists: { kind, total, [1..3] = names by rank }
local search                     -- the search under way; nil once its store is through

-- rank 1: the name is the phrase, 2: it starts with it, 3: it holds it
local function NewResults(kind)
  local new = { kind = kind, total = 0 }
  for rank = 1, 3 do
    new[rank] = { n = 0, id = {}, label = {}, extra = {} }
  end
  return new
end

local function Trim(text)
  return (match(text, "^[ \t\r\n]*(.-)[ \t\r\n]*$"))
end

local function Characters(text)
  local _, count = gsub(text, "[^\128-\191]", "")
  return count
end

local unescape = { n = "", r = "", t = " ", s = " ", ["\\"] = "\\" }

-- A name as it is stored, made readable: coded words written out, escapes, colours and inline
-- pictures taken out.
local function Clean(raw, coded)
  local name = raw
  if coded and find(name, "\195", 1, true) and type(ReplaceText) == "function" then
    name = ReplaceText(name)
  end
  if find(name, "\\", 1, true) then
    name = gsub(name, "\\(.)", unescape)
  end
  if find(name, "|", 1, true) then
    name = gsub(name, "|[cC]%x%x%x%x%x%x%x%x", "")
    name = gsub(name, "|[AT].-|[at]", "")
    name = gsub(name, "|[rRn]", "")
  end
  return (match(name, "^[ \t]*(.-)[ \t]*$"))
end

-- Spell texts store some frequent words as one character, and ReplaceText in the main file writes
-- them out again. A phrase that holds such a word is looked for in that form as well. The words
-- are asked from ReplaceText itself, so the two cannot disagree.
local codedWords

local function Coded(phrase)
  if type(ReplaceText) ~= "function" then
    return nil
  end
  if not codedWords then
    codedWords = {}
    for code = 128, 152 do                                       -- À to Ø
      local character = "\195" .. string.char(code)
      local word = ReplaceText(character)
      if word ~= character and not find(word, "|", 1, true) then   -- the others stand for colour codes
        codedWords[word] = character
      end
    end
  end
  local coded = phrase
  for word, character in pairs(codedWords) do
    coded = gsub(coded, word, character)
  end
  if coded ~= phrase then
    return coded
  end
  return nil
end

-- Adds to found the start of every line of a block whose name holds the needle. A line is
-- "id <tab> name £ more texts"; all of this is string.find from a position on, so no line is cut
-- out of the block and nothing is allocated.
local function ScanBlock(text, needle, found)
  local hit, hitEnd = find(text, needle, 1, true)
  if not hit then
    return
  end
  local lineStart, lineEnd = 1, find(text, "\n", 1, true)
  local sepAt = 0                -- the first separator at or after the last name looked at
  while hit and lineEnd do
    while lineEnd < hit do
      lineStart = lineEnd + 1
      lineEnd = find(text, "\n", lineStart, true)
      if not lineEnd then
        return
      end
    end
    local from = lineEnd + 1
    local tab = find(text, "\t", lineStart, true)
    if tab and tab < lineEnd then
      local first = tab + 1
      local b1, b2 = byte(text, first, first + 1)
      if b1 == 124 and (b2 == 99 or b2 == 67) then
        first = first + 10       -- "|cffrrggbb" in front of a coloured name
      end
      if hit < first then
        from = first             -- in the id or the colour code: look again in this line
      else
        if sepAt < first then
          sepAt = find(text, SEP, first, true) or #text + 1
        end
        if hitEnd < lineEnd and hitEnd < sepAt then
          found[#found + 1] = lineStart
        end
      end
    end
    hit, hitEnd = find(text, needle, from, true)
  end
end

-- A line ScanBlock found: its name is read as the player would, and kept if the phrase is still
-- in it and the client knows the id.
local function Evaluate(text, lineStart)
  local tab = find(text, "\t", lineStart, true)
  local lineEnd = find(text, "\n", tab, true)
  local nameEnd = find(text, SEP, tab, true)
  if not nameEnd or nameEnd > lineEnd then
    nameEnd = lineEnd
  end

  local b1, b2 = byte(text, tab + 1, tab + 2)
  if b1 == 194 and b2 == 191 then
    return                       -- "¿id": a spell that shares the text of another, found under that one
  end
  local raw = sub(text, tab + 1, nameEnd - 1)
  local name = Clean(raw, search.coded)
  local phrase = search.phrase
  local at = find(name, phrase, 1, true)
  if not at or find(name, NAMELESS, 1, true) == 1 then
    return
  end
  local id = tonumber(sub(text, lineStart, tab - 1))
  if not id or (search.exists and not search.exists(id)) then
    return
  end

  local into = search.results
  into.total = into.total + 1
  local bucket = into[(at > 1 and 3) or (#name == #phrase and 1) or 2]
  local n = bucket.n
  if n >= MAX_RESULTS then
    return
  end
  n = n + 1
  bucket.n, bucket.id[n] = n, id

  -- an item name keeps the colour of its quality
  local colour = match(raw, "^|[cC]%x%x%x%x%x%x%x%x")
  bucket.label[n] = colour and (colour .. name .. "|r") or name

  if search.titled and nameEnd < lineEnd then
    local titleEnd = find(text, SEP, nameEnd + #SEP, true)
    if not titleEnd or titleEnd > lineEnd then
      titleEnd = lineEnd
    end
    local title = Clean(sub(text, nameEnd + #SEP, titleEnd - 1))
    if title ~= "" then
      bucket.extra[n] = title
    end
  end
end

-- Goes on with the search for a few milliseconds, from the highest ids down so that what is new
-- in the game comes first; true once the store is through.
local function Advance()
  local blocks, needles, found = search.blocks, search.needles, search.found
  local number = search.number
  local stopAt = Now() + FRAME_MS
  local scanned = 0
  while number >= 0 do
    local text = blocks[number]
    number = number - 1
    if text then
      for i = 1, #needles do
        ScanBlock(text, needles[i], found)
      end
      local count = #found
      if count > 0 then
        if count > 1 and #needles > 1 then
          sort(found)
        end
        local last
        for i = count, 1, -1 do
          local lineStart = found[i]
          found[i] = nil
          if lineStart ~= last then
            last = lineStart
            Evaluate(text, lineStart)
          end
        end
      end
      scanned = scanned + 1
      if scanned >= 8 then
        scanned = 0
        if Now() > stopAt then
          break
        end
      end
    end
  end
  search.number = number
  return number < 0
end

-- Sets up the search for a phrase in the store of a tab; nil when there is nothing to look through.
local function NewSearch(tab, phrase)
  local blocks = Data.Raw(tab.kind)
  if not blocks then
    return nil
  end
  local last = -1
  for number in pairs(blocks) do
    if number > last then
      last = number
    end
  end
  local needles = { (gsub(phrase, "\\", "\\\\")) }             -- the data files write a backslash twice
  if tab.coded then
    needles[2] = Coded(needles[1])
  end
  return { phrase = phrase, needles = needles, blocks = blocks, number = last, found = {},
           coded = tab.coded, titled = tab.titled, exists = tab.exists, results = NewResults(tab.kind) }
end

----------------------------------------------------------------------------------------------
-- The window
----------------------------------------------------------------------------------------------

local frame, box, placeholder, list, slider, statusText, hintText
local rows, tabButtons = {}, {}
local tab = 1                    -- the tab shown
local phrase = ""                -- what is in the box, trimmed
local offset = 0                 -- rows scrolled past
local wait                       -- seconds until the phrase is searched for
local retries, retryIn           -- rows still waiting for the client's name
local OnUpdate

local function Wake()
  if frame and frame:IsShown() then
    frame:SetScript("OnUpdate", OnUpdate)
  end
end

local function ResultCount()
  if not results then
    return 0
  end
  local count = results[1].n + results[2].n + results[3].n
  if count > MAX_RESULTS then
    count = MAX_RESULTS
  end
  return count
end

local function Result(index)
  for rank = 1, 3 do
    local bucket = results[rank]
    if index <= bucket.n then
      return bucket.id[index], bucket.label[index], bucket.extra[index]
    end
    index = index - bucket.n
  end
end

-- A line of Chinese in the game tooltip, in the addon font where the client has no Chinese font
local function TipLine(text, r, g, b)
  GameTooltip:AddLine(text, r, g, b)
  WoWeuCN_Tooltips_ApplyTooltipLineFont(GameTooltip, GameTooltip:NumLines())
end

local function RowEnter(self)
  GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
  if self.kind == "Item" then
    GameTooltip:SetHyperlink("item:" .. self.id)
  elseif self.kind == "Spell" then
    if GameTooltip.SetSpellByID then
      GameTooltip:SetSpellByID(self.id)
    else
      GameTooltip:SetHyperlink("spell:" .. self.id)
    end
  else
    TipLine(self.label, 1, 0.82, 0)
    if self.extra then
      TipLine("<" .. self.extra .. ">", 1, 1, 1)
    end
    if self.clientName then
      GameTooltip:AddLine(self.clientName, 1, 1, 1)
    end
    GameTooltip:AddLine("NPC ID " .. self.id, 0.6, 0.6, 0.6)
  end
  GameTooltip:Show()
end

local function RowLeave()
  GameTooltip:Hide()
end

-- The row the game tooltip belongs to, if any
local function HoveredRow()
  for index = 1, ROWS do
    if GameTooltip:IsOwned(rows[index]) then
      return rows[index]
    end
  end
end

-- Fills the rows from the results; true when a row still waits for its name from the server.
local function FillRows()
  local count = ResultCount()
  local kind = results and results.kind
  local waiting = false
  for index = 1, ROWS do
    local row = rows[index]
    local at = offset + index
    if at <= count then
      local id, label, extra = Result(at)
      local icon, client
      if kind == "Item" then
        icon = GetItemIcon(id)
        client = GetItemInfo(id)
      elseif kind == "Spell" then
        icon = SpellIcon(id)
        client = SpellName(id)
      else
        client = CreatureName(id)
      end
      if not client and kind ~= "Spell" then
        waiting = true
      end
      row.kind, row.id, row.label, row.extra, row.clientName = kind, id, label, extra, client
      row.icon:SetTexture(icon)
      row.icon:SetShown(icon ~= nil)
      row.name:SetPoint("LEFT", row, "LEFT", icon and 24 or 4, 0)
      row.name:SetText(extra and (label .. " |cff8f8f8f<" .. extra .. ">|r") or label)
      row.client:SetText(client or "")
      row.number:SetText(id)
      row:Show()
    else
      row:Hide()
    end
  end
  return waiting
end

local function ShowRows()
  if FillRows() then
    retries, retryIn = NAME_RETRIES, NAME_RETRY
    Wake()
  else
    retries = nil
  end
  -- the row under the mouse may hold another name now
  local hovered = HoveredRow()
  if hovered then
    if hovered:IsShown() then
      RowEnter(hovered)
    else
      GameTooltip:Hide()
    end
  end
end

local function ShowStatus()
  local text
  local total = results and results.total or 0
  if Characters(phrase) < MIN_CHARACTERS then
    text = TEXT.tooShort
  elseif search or wait then
    text = TEXT.searching
  elseif total == 0 then
    text = TEXT.none
  elseif total > ResultCount() then
    text = format(TEXT.more, total, ResultCount())
  else
    text = format(TEXT.found, total)
  end
  statusText:SetText(text)
  hintText:SetText(TABS[tab].kind == "Unit" and TEXT.clickName or TEXT.clickLink)
end

-- Rows, scroll bar and status line after the results or the phrase changed
local function Refresh()
  local most = ResultCount() - ROWS
  if most < 0 then
    most = 0
  end
  if offset > most then
    offset = most
  end
  slider:SetMinMaxValues(0, most)
  slider:SetValue(offset)
  slider:SetShown(most > 0)
  ShowRows()
  ShowStatus()
end

-- The phrase or the tab changed: what is listed stays until the new search is through, unless
-- there is nothing to search for.
local function Changed(delay)
  search = nil
  if Characters(phrase) < MIN_CHARACTERS then
    wait, results, offset = nil, nil, 0
    Refresh()
    return
  end
  wait = delay
  ShowStatus()
  Wake()
end

OnUpdate = function(self, elapsed)
  if wait then
    wait = wait - elapsed
    if wait > 0 then
      return
    end
    wait = nil
    search = NewSearch(TABS[tab], phrase)
    if not search then
      results, offset = nil, 0
      Refresh()
    end
  end
  if search then
    if Advance() then
      results, search, offset = search.results, nil, 0
      Refresh()
    end
    return
  end
  if retries then
    retryIn = retryIn - elapsed
    if retryIn <= 0 then
      retries, retryIn = retries - 1, NAME_RETRY
      if not FillRows() or retries <= 0 then
        retries = nil
      end
    end
    return
  end
  self:SetScript("OnUpdate", nil)
end

local function SelectTab(index)
  tab = index
  for i, button in pairs(tabButtons) do
    if i == index then
      button.back:SetColorTexture(0.9, 0.7, 0.1, 0.35)
      button.label:SetTextColor(1, 0.82, 0)
    else
      button.back:SetColorTexture(1, 1, 1, 0.07)
      button.label:SetTextColor(0.8, 0.8, 0.8)
    end
  end
  Changed(0)
end

-- An item or a spell goes to the chat line as its link, an NPC as its name. With no chat line open
-- one is opened; shift and ctrl clicks do what they do on any item in the game.
local function RowClick(self)
  local text
  if self.kind == "Item" then
    local _, link = GetItemInfo(self.id)
    text = link
  elseif self.kind == "Spell" then
    text = SpellLink(self.id)
  else
    text = self.clientName or self.label
  end
  if not text then
    return
  end
  if self.kind ~= "Unit" and HandleModifiedItemClick and HandleModifiedItemClick(text) then
    return
  end
  if not InsertLink(text) then
    OpenChat(text)
  end
end

local function Build()
  local font = WoWeuCN_Tooltips_Font1

  frame = CreateFrame("Frame", "WoWeuCN_Tooltips_SearchFrame", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
  frame:Hide()
  frame:SetSize(WIDTH, HEIGHT)
  frame:SetFrameStrata("HIGH")
  frame:SetToplevel(true)
  frame:SetClampedToScreen(true)
  frame:EnableMouse(true)
  frame:SetMovable(true)
  frame:RegisterForDrag("LeftButton")
  if frame.SetBackdrop then
    frame:SetBackdrop({
      bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background-Dark",
      edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
      tile = true, tileSize = 16, edgeSize = 16,
      insets = { left = 4, right = 4, top = 4, bottom = 4 },
    })
  end
  local saved = WoWeuCN_Tooltips_N_PS
  if type(saved["searchx"]) == "number" and type(saved["searchy"]) == "number" then
    frame:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", saved["searchx"], saved["searchy"])
  else
    frame:SetPoint("CENTER", UIParent, "CENTER", 0, 40)
  end
  frame:SetScript("OnDragStart", frame.StartMoving)
  frame:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    saved["searchx"], saved["searchy"] = self:GetLeft(), self:GetTop()
  end)
  tinsert(UISpecialFrames, "WoWeuCN_Tooltips_SearchFrame")      -- Escape closes it

  local title = frame:CreateFontString(nil, "ARTWORK", "GameFontNormal")
  title:SetFont(font, 15, "")
  title:SetPoint("TOPLEFT", frame, "TOPLEFT", 14, -12)
  title:SetText(TEXT.title)

  local close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
  close:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -2, -2)
  close:SetScript("OnClick", function() frame:Hide() end)

  for index, info in ipairs(TABS) do
    local button = CreateFrame("Button", nil, frame)
    button:SetSize(72, 22)
    button:SetPoint("TOPLEFT", frame, "TOPLEFT", 14 + (index - 1) * 76, -38)
    button.back = button:CreateTexture(nil, "BACKGROUND")
    button.back:SetAllPoints()
    local highlight = button:CreateTexture(nil, "HIGHLIGHT")
    highlight:SetAllPoints()
    highlight:SetColorTexture(1, 1, 1, 0.1)
    button.label = button:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    button.label:SetFont(font, 13, "")
    button.label:SetPoint("CENTER", button, "CENTER", 0, 0)
    button.label:SetText(info.label)
    button:SetScript("OnClick", function() SelectTab(index) end)
    tabButtons[index] = button
  end

  box = CreateFrame("EditBox", "WoWeuCN_Tooltips_SearchBox", frame, "InputBoxTemplate")
  box:SetAutoFocus(false)
  box:SetSize(WIDTH - 40, 22)
  box:SetPoint("TOPLEFT", frame, "TOPLEFT", 22, -66)
  box:SetMaxLetters(40)
  box:SetFont(font, 14, "")
  placeholder = box:CreateFontString(nil, "ARTWORK", "GameFontDisable")
  placeholder:SetFont(font, 13, "")
  placeholder:SetPoint("LEFT", box, "LEFT", 2, 0)
  placeholder:SetText(TEXT.placeholder)
  box:SetScript("OnTextChanged", function(self)
    local text = Trim(self:GetText() or "")
    placeholder:SetShown(text == "")
    if text ~= phrase then
      phrase = text
      Changed(TYPING_DELAY)
    end
  end)
  box:SetScript("OnEnterPressed", function()
    if wait then
      wait = 0
    end
  end)
  box:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)

  list = CreateFrame("Frame", nil, frame)
  list:SetSize(WIDTH - 24, ROWS * ROW_HEIGHT)
  list:SetPoint("TOPLEFT", frame, "TOPLEFT", 12, -96)
  list:EnableMouseWheel(true)
  list:SetScript("OnMouseWheel", function(_, delta) slider:SetValue(offset - delta * 3) end)

  for index = 1, ROWS do
    local row = CreateFrame("Button", nil, list)
    row:SetSize(WIDTH - 24 - 16, ROW_HEIGHT)
    row:SetPoint("TOPLEFT", list, "TOPLEFT", 0, -(index - 1) * ROW_HEIGHT)
    row:RegisterForClicks("LeftButtonUp")
    local highlight = row:CreateTexture(nil, "HIGHLIGHT")
    highlight:SetAllPoints()
    highlight:SetColorTexture(1, 1, 1, 0.12)
    row.icon = row:CreateTexture(nil, "ARTWORK")
    row.icon:SetSize(16, 16)
    row.icon:SetPoint("LEFT", row, "LEFT", 4, 0)
    row.name = row:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    row.name:SetFont(font, 13, "")
    row.name:SetJustifyH("LEFT")
    row.name:SetWordWrap(false)
    row.name:SetSize(NAME_WIDTH, ROW_HEIGHT)
    row.name:SetPoint("LEFT", row, "LEFT", 24, 0)
    row.number = row:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
    row.number:SetJustifyH("RIGHT")
    row.number:SetSize(ID_WIDTH, ROW_HEIGHT)
    row.number:SetPoint("RIGHT", row, "RIGHT", -4, 0)
    row.client = row:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    row.client:SetJustifyH("LEFT")
    row.client:SetWordWrap(false)
    row.client:SetSize(CLIENT_WIDTH, ROW_HEIGHT)
    row.client:SetPoint("RIGHT", row.number, "LEFT", -4, 0)
    row.client:SetTextColor(0.78, 0.78, 0.78)
    row:SetScript("OnEnter", RowEnter)
    row:SetScript("OnLeave", RowLeave)
    row:SetScript("OnClick", RowClick)
    row:Hide()
    rows[index] = row
  end

  slider = CreateFrame("Slider", nil, frame)
  slider:EnableMouse(true)
  slider:SetOrientation("VERTICAL")
  slider:SetSize(12, ROWS * ROW_HEIGHT)
  slider:SetPoint("TOPRIGHT", list, "TOPRIGHT", 0, 0)
  local track = slider:CreateTexture(nil, "BACKGROUND")
  track:SetAllPoints()
  track:SetColorTexture(0, 0, 0, 0.35)
  local thumb = slider:CreateTexture(nil, "ARTWORK")
  thumb:SetSize(12, 36)
  thumb:SetColorTexture(0.8, 0.68, 0.3, 0.9)
  slider:SetThumbTexture(thumb)
  slider:SetMinMaxValues(0, 0)
  slider:SetValueStep(1)
  if slider.SetObeyStepOnDrag then
    slider:SetObeyStepOnDrag(true)
  end
  slider:SetValue(0)
  slider:SetScript("OnValueChanged", function(_, value)
    value = floor(value + 0.5)
    if value ~= offset then
      offset = value
      ShowRows()
    end
  end)

  statusText = frame:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
  statusText:SetFont(font, 13, "")
  statusText:SetJustifyH("LEFT")
  statusText:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 14, 12)
  hintText = frame:CreateFontString(nil, "ARTWORK", "GameFontDisable")
  hintText:SetFont(font, 12, "")
  hintText:SetJustifyH("RIGHT")
  hintText:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -14, 12)

  -- the phrase stays in the box while the window is closed, and is searched for again when it opens
  frame:SetScript("OnShow", function()
    box:SetFocus()
    Changed(0)
  end)
  frame:SetScript("OnHide", function(self)
    search, results, wait, retries, codedWords, offset = nil, nil, nil, nil, nil, 0
    self:SetScript("OnUpdate", nil)
    if HoveredRow() then
      GameTooltip:Hide()
    end
    for index = 1, ROWS do
      rows[index]:Hide()
    end
  end)

  SelectTab(tab)
end

local function Open(text)
  if not frame then
    Build()
  end
  frame:Show()
  if text then
    box:SetText(text)
    wait = wait and 0
  end
end

local function Toggle()
  if frame and frame:IsShown() then
    frame:Hide()
  else
    Open()
  end
end

----------------------------------------------------------------------------------------------
-- The minimap button and /wcns
----------------------------------------------------------------------------------------------

local minimapButton

local function Say(text)
  print("|cffffff00WoWeuCN-Tooltips - " .. text .. "|r")
end

local function PlaceMinimapButton()
  local angle = math.rad(tonumber(WoWeuCN_Tooltips_N_PS["minimapangle"]) or 200)
  local radius = (Minimap:GetWidth() or 140) / 2 + 5
  minimapButton:ClearAllPoints()
  minimapButton:SetPoint("CENTER", Minimap, "CENTER", math.cos(angle) * radius, math.sin(angle) * radius)
end

local function DragMinimapButton()
  local mx, my = Minimap:GetCenter()
  local cx, cy = GetCursorPosition()
  local scale = Minimap:GetEffectiveScale()
  if not (mx and my and cx and cy and scale and scale > 0) then
    return
  end
  WoWeuCN_Tooltips_N_PS["minimapangle"] = math.deg(math.atan2(cy / scale - my, cx / scale - mx))
  PlaceMinimapButton()
end

local function ShowMinimapButton()
  if minimapButton then
    minimapButton:Show()
    return
  end
  minimapButton = CreateFrame("Button", "WoWeuCN_Tooltips_MinimapButton", Minimap)
  minimapButton:SetSize(31, 31)
  minimapButton:SetFrameStrata("MEDIUM")
  minimapButton:SetFrameLevel(8)
  minimapButton:RegisterForClicks("LeftButtonUp")
  minimapButton:RegisterForDrag("LeftButton")
  minimapButton:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")
  local overlay = minimapButton:CreateTexture(nil, "OVERLAY")
  overlay:SetSize(53, 53)
  overlay:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
  overlay:SetPoint("TOPLEFT", minimapButton, "TOPLEFT", 0, 0)
  local background = minimapButton:CreateTexture(nil, "BACKGROUND")
  background:SetSize(20, 20)
  background:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
  background:SetPoint("TOPLEFT", minimapButton, "TOPLEFT", 7, -5)
  local icon = minimapButton:CreateTexture(nil, "ARTWORK")
  icon:SetSize(19, 19)
  icon:SetTexture("Interface\\AddOns\\WoWeuCN_Tooltips\\icon.tga")
  icon:SetPoint("CENTER", minimapButton, "CENTER", 0, 1)
  minimapButton:SetScript("OnClick", Toggle)
  minimapButton:SetScript("OnDragStart", function(self) self:SetScript("OnUpdate", DragMinimapButton) end)
  minimapButton:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)
  minimapButton:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    TipLine(TEXT.title, 1, 0.82, 0)
    TipLine(TEXT.minimapUse, 1, 1, 1)
    TipLine(TEXT.minimapDrag, 1, 1, 1)
    TipLine(TEXT.minimapHide, 0.6, 0.6, 0.6)
    GameTooltip:Show()
  end)
  minimapButton:SetScript("OnLeave", RowLeave)
  PlaceMinimapButton()
end

local function ToggleMinimapButton()
  local saved = WoWeuCN_Tooltips_N_PS
  if saved["minimap"] == "0" then
    saved["minimap"] = "1"
    ShowMinimapButton()
    Say(TEXT.shown)
  else
    saved["minimap"] = "0"
    if minimapButton then
      minimapButton:Hide()
    end
    Say(TEXT.hidden)
  end
end

-- Called by the main file once the saved options are there
function WoWeuCN_Tooltips_InitSearch()
  local saved = WoWeuCN_Tooltips_N_PS
  if type(saved) ~= "table" then
    return
  end
  if (not saved["minimap"]) then
    saved["minimap"] = "1"
  end

  SlashCmdList["WOWEUCN_SEARCH"] = function(message)
    message = Trim(message or "")
    if message == "minimap" then
      ToggleMinimapButton()
    elseif message == "" then
      Toggle()
    else
      Open(message)
    end
  end
  SLASH_WOWEUCN_SEARCH1 = "/wcns"
  SLASH_WOWEUCN_SEARCH2 = "/woweucn-search"

  if saved["minimap"] ~= "0" then
    ShowMinimapButton()
  end
end
