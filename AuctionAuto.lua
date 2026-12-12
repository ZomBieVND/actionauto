-- AuctionAuto.lua v6 (Luau, chạy trong executor có getgenv; firesignal là tùy chọn) - dùng được trên mobile
-- Quét tab SELL của Auction House, điền giá + thời gian, bấm START rồi bấm TAP AGAIN để đăng, lặp tới khi đăng được.
-- Menu cảm ứng: quét túi, tick món muốn bán, đặt giá. Đang chạy menu thu thành thanh mini ở đáy màn hình (chạm DỪNG để dừng).
-- PC: RightCtrl ẩn/hiện, phím End để dừng.
local Players = game:GetService("Players")
local UIS = game:GetService("UserInputService")
local GuiService = game:GetService("GuiService")
local VIM = game:GetService("VirtualInputManager")

local env = (getgenv and getgenv()) or _G
if env.AuctionAuto then pcall(env.AuctionAuto.stop) end

local CONFIG = {
	DRY_RUN = false,            -- true: không bấm Start, chỉ in ra việc sẽ làm (một lượt rồi dừng)
	DUMP_ONLY = false,         -- true: in cây GUI của cửa sổ Auction House rồi thoát

	START_PRICE = 1,           -- số, hoặc "MIN" để bấm nút MIN
	DURATION = "15M",          -- "15M" | "30M" | "1H" | "2H"
	ONLY_IF_CONTAINS = {},     -- rỗng = đăng mọi món; ví dụ {"KATANA", "MYTHIC"}
	SKIP_IF_CONTAINS = {},     -- ví dụ {"KEY", "TOKEN"}
	-- PRICE_RULES = function(detailText) return price, duration end  (trả nil = bỏ qua món)
	PRICE_RULES = nil,

	MAX_LISTINGS = math.huge,
	POLL_SECONDS = 2,
	REFRESH_EVERY = nil,       -- giây; nếu nhãn YOUR AUCTIONS không tự cập nhật, đặt ví dụ 20
	ACTION_DELAY = 0.3,
	CONFIRM_TIMEOUT = 6,
	MAX_CONSECUTIVE_FAILS = 3,

	SPAM = true,               -- true: bấm Start lặp lại tới khi đăng được; false: thử một lần
	SPAM_INTERVAL = 0.05,      -- giây tối thiểu giữa hai lần bấm START (nhỏ = nhanh hơn; nếu bị game chặn/kick thì tăng lên)
	POST_TAP_WAIT = 0.1,       -- giây ngóng nhãn YOUR AUCTIONS tăng sau lần bấm thứ 2 rồi quay lại spam (nhỏ = nhanh hơn)
	TAP_WAIT = 0.4,            -- giây chờ nút START đổi sang "TAP AGAIN" sau lần bấm đầu (không đổi = bấm trượt, đổi cách bấm)
	TAP_GAP = 0,               -- giây nghỉ giữa lần bấm 1 và lần bấm 2 (0 = bấm lần 2 ngay khi thấy TAP AGAIN)
	LISTED_BY_TILES = false,   -- true: coi là đã đăng khi ô món biến mất >1s (chỉ bật nếu nhãn YOUR AUCTIONS không tự cập nhật)
	CONFIRM_WORDS = { "TAP AGAIN", "TAP", "AGAIN", "CONFIRM", "SURE" }, -- chữ nhận ra nút đang chờ bấm lần 2
	SPAM_MAX_SECONDS = math.huge, -- giới hạn thời gian spam cho mỗi món
	LOG_NEW_TEXT = true,       -- in ra chữ mới xuất hiện sau vài lần bấm đầu (để biết game báo gì khi sàn đầy)

	CLICK_MODE = "auto",       -- "auto" (tự thử lần lượt) | "signal" | "conn" | "mouse" | "mouse_raw" | "touch" | "touch_raw"
	MOUSE_OFFSET = Vector2.new(0, 0), -- chỉnh nếu click chuột lệch (inset thanh trên)
	STOP_KEY = Enum.KeyCode.End,
	AUTO_START = false,        -- true: tự chạy ngay khi nạp script (không cần bấm nút trên menu)

	-- Ghi đè khi heuristic sai; mỗi cái là function trả Instance. Ví dụ:
	-- tileContainer = function() return playerGui.<TênGui>.<...>.Grid end   (đường dẫn lấy từ DUMP_ONLY)
	SELECTORS = { root = nil, tileContainer = nil, priceBox = nil },
}

local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")
local running = false
local skipped = {}
local picker = { scanned = false, list = {}, byName = {} } -- danh sách món người dùng chọn trên menu
local startMethod = nil -- cách bấm START đã chạy được (nhớ lại)

local setStatus = function() end -- được gán lại khi menu tạo xong
local function joinArgs(...)
	local t = table.pack(...)
	for i = 1, t.n do t[i] = tostring(t[i]) end
	return table.concat(t, " ", 1, t.n)
end
local function log(...)
	print("[AuctionAuto]", ...)
	setStatus(joinArgs(...))
end
local rawWarn = warn
local function warn(...)
	rawWarn(...)
	setStatus(joinArgs(...))
end

local function clean(s)
	s = tostring(s or "")
	s = s:gsub("<[^>]*>", "")
	s = s:gsub("%s+", " ")
	s = s:gsub("^ ", ""):gsub(" $", "")
	return s
end
local function U(s) return string.upper(clean(s)) end

local function isShown(obj)
	local cur = obj
	while cur and cur ~= playerGui do
		if cur:IsA("GuiObject") and not cur.Visible then return false end
		if cur:IsA("LayerCollector") and not cur.Enabled then return false end
		cur = cur.Parent
	end
	return true
end

local function textNodes(root)
	local out = {}
	for _, d in root:GetDescendants() do
		if (d:IsA("TextLabel") or d:IsA("TextButton") or d:IsA("TextBox")) and isShown(d) then
			out[#out + 1] = d
		end
	end
	return out
end

local function findExact(root, text)
	for _, n in textNodes(root) do
		if U(n.Text) == text then return n end
	end
end

local function findPrefix(root, prefix)
	for _, n in textNodes(root) do
		if U(n.Text):sub(1, #prefix) == prefix then return n end
	end
end

local rootCache
local function findRoot()
	if CONFIG.SELECTORS.root then return CONFIG.SELECTORS.root() end
	if rootCache and rootCache.Parent and isShown(rootCache) then return rootCache end
	rootCache = nil
	for _, n in textNodes(playerGui) do
		if U(n.Text) == "AUCTION HOUSE" then
			local cur = n.Parent
			while cur and cur ~= playerGui do
				if cur:IsA("GuiObject") or cur:IsA("ScreenGui") then
					for _, m in textNodes(cur) do
						if U(m.Text) == "BROWSE" then rootCache = cur return cur end
					end
				end
				cur = cur.Parent
			end
		end
	end
	return nil
end

-- ---------- click ----------
local function clickableOf(obj, root)
	local cur = obj
	for _ = 1, 4 do
		if not cur or cur == root.Parent then break end
		if cur:IsA("GuiButton") then return cur end
		cur = cur.Parent
	end
	return obj
end

local function centerOf(gui, withInset)
	local p, s = gui.AbsolutePosition, gui.AbsoluteSize
	local x, y = p.X + s.X / 2, p.Y + s.Y / 2
	if withInset then
		local sg = gui:FindFirstAncestorOfClass("ScreenGui")
		local inset = Vector2.zero
		if not (sg and sg.IgnoreGuiInset) then inset = GuiService:GetGuiInset() end
		x += inset.X
		y += inset.Y
	end
	return x + CONFIG.MOUSE_OFFSET.X, y + CONFIG.MOUSE_OFFSET.Y
end

local function mouseClick(gui, withInset)
	local x, y = centerOf(gui, withInset)
	VIM:SendMouseButtonEvent(x, y, 0, true, game, 0)
	task.wait(0.05)
	VIM:SendMouseButtonEvent(x, y, 0, false, game, 0)
end

-- chạm cảm ứng thật (mobile). VIM:SendTouchEvent có thể không có trên một số executor -> trả false để đổi cách khác
local touchId = 0
local function touchClick(gui, withInset)
	local x, y = centerOf(gui, withInset)
	touchId += 1
	local id = touchId
	if not pcall(function() VIM:SendTouchEvent(id, 0, x, y) end) then return false end
	task.wait(0.05)
	pcall(function() VIM:SendTouchEvent(id, 2, x, y) end)
	return true
end

local BUTTON_EVENTS = { "MouseButton1Down", "MouseButton1Up", "MouseButton1Click", "Activated" }

-- signal: firesignal | conn: gọi trực tiếp hàm đã nối vào nút | mouse/mouse_raw: chuột ảo (có/không bù thanh trên)
-- touch/touch_raw: chạm ảo (có/không bù thanh trên)
local function clickWith(method, gui)
	if method == "mouse" then mouseClick(gui, true) return true end
	if method == "mouse_raw" then mouseClick(gui, false) return true end
	if method == "touch" then return touchClick(gui, true) end
	if method == "touch_raw" then return touchClick(gui, false) end
	if not gui:IsA("GuiButton") then return false end
	local fired = false
	if method == "signal" and firesignal then
		for _, n in BUTTON_EVENTS do
			if pcall(firesignal, gui[n]) then fired = true end
		end
	elseif method == "conn" and getconnections then
		for _, n in BUTTON_EVENTS do
			local okC, list = pcall(getconnections, gui[n])
			if okC and type(list) == "table" then
				for _, c in list do
					if pcall(function() c:Fire() end) then fired = true end
				end
			end
		end
	end
	return fired
end

local function clickMethodsFor(gui)
	local m = {}
	if gui:IsA("GuiButton") then
		if firesignal then m[#m + 1] = "signal" end
		if getconnections then m[#m + 1] = "conn" end
	end
	m[#m + 1] = "mouse"
	m[#m + 1] = "mouse_raw"
	m[#m + 1] = "touch"
	m[#m + 1] = "touch_raw"
	return m
end

local function click(gui, method)
	if not method and CONFIG.CLICK_MODE ~= "auto" then method = CONFIG.CLICK_MODE end
	if method then
		if not clickWith(method, gui) then mouseClick(gui, true) end
		return
	end
	clickWith(clickMethodsFor(gui)[1], gui)
end

local function tileButton(tile)
	if tile:IsA("GuiButton") then return tile end
	for _, d in tile:GetDescendants() do
		if d:IsA("GuiButton") and d.Visible then return d end
	end
	return tile
end

-- ---------- lưới ô ----------
local function visibleChildren(inst)
	local n = 0
	for _, c in inst:GetChildren() do
		if c:IsA("GuiObject") and c.Visible then n += 1 end
	end
	return n
end

local function findTileContainer(root)
	if CONFIG.SELECTORS.tileContainer then return CONFIG.SELECTORS.tileContainer() end
	local best, bestN = nil, 5
	for _, d in root:GetDescendants() do
		if d:IsA("UIGridLayout") and d.Parent:IsA("GuiObject") and isShown(d.Parent) then
			local n = visibleChildren(d.Parent)
			if n > bestN then best, bestN = d.Parent, n end
		end
	end
	if best then return best end
	for _, d in root:GetDescendants() do
		if d:IsA("ScrollingFrame") and isShown(d) then
			local n = visibleChildren(d)
			if n > bestN then best, bestN = d, n end
		end
	end
	return best
end

local function normY(container, g)
	local y = g.AbsolutePosition.Y - container.AbsolutePosition.Y
	if container:IsA("ScrollingFrame") then y += container.CanvasPosition.Y end
	return y
end

local function getTiles(container)
	local tiles = {}
	for _, c in container:GetChildren() do
		if c:IsA("GuiObject") and c.Visible then tiles[#tiles + 1] = c end
	end
	table.sort(tiles, function(a, b)
		local ra, rb = math.floor(normY(container, a) / 8), math.floor(normY(container, b) / 8)
		if ra ~= rb then return ra < rb end
		return a.AbsolutePosition.X < b.AbsolutePosition.X
	end)
	return tiles
end

local function scrollIntoView(container, tile)
	if not container:IsA("ScrollingFrame") then return end
	local off = tile.AbsolutePosition.Y - container.AbsolutePosition.Y
	if off < 0 or off + tile.AbsoluteSize.Y > container.AbsoluteSize.Y then
		container.CanvasPosition = Vector2.new(container.CanvasPosition.X, math.max(0, container.CanvasPosition.Y + off - 8))
		task.wait(0.15)
	end
end

local function signature(tile)
	local parts = {}
	if tile:IsA("ImageButton") or tile:IsA("ImageLabel") then parts[1] = tile.Image end
	for _, d in tile:GetDescendants() do
		if d:IsA("ImageLabel") or d:IsA("ImageButton") then
			parts[#parts + 1] = d.Image
		elseif d:IsA("TextLabel") or d:IsA("TextButton") then
			parts[#parts + 1] = clean(d.Text)
		end
	end
	return table.concat(parts, "|")
end

-- ---------- đọc trạng thái ----------
local function readSlots(root)
	for _, n in textNodes(root) do
		local a, b = U(n.Text):match("YOUR AUCTIONS:?%s*(%d+)%s*/%s*(%d+)")
		if a then return tonumber(a), tonumber(b) end
	end
end

local function parseAbbrev(tok)
	tok = tok:gsub(",", "")
	local num, suf = tok:match("^([%d%.]+)([KMBT]?)$")
	local v = num and tonumber(num)
	if not v then return nil end
	return v * (({ K = 1e3, M = 1e6, B = 1e9, T = 1e12 })[suf] or 1)
end

local function readGems(root)
	for _, n in textNodes(root) do
		local g = U(n.Text):match("YOUR GEMS:?%s*([%d,%.]+%a?)")
		if g then return parseAbbrev(g) end
	end
end

local function readFee(root)
	for _, n in textNodes(root) do
		local t = U(n.Text)
		if t:find("LISTING FEE", 1, true) then
			local last
			for num in t:gmatch("%d[%d,%.]*%a?") do last = num end
			return last and parseAbbrev(last) or nil
		end
	end
end

local function readStart(root)
	for _, n in textNodes(root) do
		local p, d = U(n.Text):match("^START AT (%S+) FOR (%S+)$")
		if p then return parseAbbrev(p), d, n end
	end
end

local function readDetail(root, container, priceLabel)
	local rightX = container.AbsolutePosition.X + container.AbsoluteSize.X
	local topY = container.AbsolutePosition.Y - 20
	local items = {}
	for _, n in textNodes(root) do
		local t = U(n.Text)
		if not n:IsA("TextBox") and t ~= ""
			and n.AbsolutePosition.X >= rightX
			and n.AbsolutePosition.Y >= topY
			and n.AbsolutePosition.Y < priceLabel.AbsolutePosition.Y
			and not t:find("^YOUR GEMS") and not t:find("^YOUR AUCTIONS") then
			items[#items + 1] = n
		end
	end
	table.sort(items, function(a, b)
		local ra, rb = math.floor(a.AbsolutePosition.Y / 4), math.floor(b.AbsolutePosition.Y / 4)
		if ra ~= rb then return ra < rb end
		return a.AbsolutePosition.X < b.AbsolutePosition.X
	end)
	-- tên món = chữ to nhất trong số các dòng "giống tên" (bỏ ô cấp A/B, dòng chỉ số +74 ATK, 73%, +5, ...)
	local function looksLikeName(s)
		return #s >= 3 and not s:find("^[%+%-%d]") and not s:find("%%") and not s:find(":")
	end
	local parts, name, bestSize = {}, nil, -1
	local anyName, anySize = "?", -1
	for _, n in items do
		local c = clean(n.Text)
		parts[#parts + 1] = c
		if n.TextSize > anySize then anySize, anyName = n.TextSize, c end
		if looksLikeName(c) and n.TextSize > bestSize then bestSize, name = n.TextSize, c end
	end
	return table.concat(parts, " | "), name or anyName
end

-- ---------- quyết định giá ----------
local function matchesAny(hay, list)
	hay = hay:upper()
	for _, s in list do
		if hay:find(s:upper(), 1, true) then return true end
	end
	return false
end

local function decide(detail, name)
	local price, dur = CONFIG.START_PRICE, CONFIG.DURATION
	if picker.scanned then
		local e = picker.byName[U(name or "")]
		if not e or not e.selected then return nil end
		if e.price ~= nil then price = e.price end
	end
	if #CONFIG.ONLY_IF_CONTAINS > 0 and not matchesAny(detail, CONFIG.ONLY_IF_CONTAINS) then return nil end
	if matchesAny(detail, CONFIG.SKIP_IF_CONTAINS) then return nil end
	if CONFIG.PRICE_RULES then
		local p, d = CONFIG.PRICE_RULES(detail)
		return p, d or CONFIG.DURATION
	end
	return price, dur
end

-- ---------- điền form ----------
local function findInPanel(root, text, priceLabel, rightX)
	for _, n in textNodes(root) do
		if U(n.Text) == text and n.AbsolutePosition.Y > priceLabel.AbsolutePosition.Y and n.AbsolutePosition.X >= rightX then
			return n
		end
	end
end

local function findPriceBox(root, priceLabel)
	if CONFIG.SELECTORS.priceBox then return CONFIG.SELECTORS.priceBox() end
	local best, bestDy
	for _, n in textNodes(root) do
		if n:IsA("TextBox") then
			local dy = n.AbsolutePosition.Y - priceLabel.AbsolutePosition.Y
			if dy > -4 and (not bestDy or dy < bestDy) then best, bestDy = n, dy end
		end
	end
	return best
end

local function setBox(box, value)
	pcall(function() box:CaptureFocus() end)
	task.wait(0.05)
	box.Text = value
	task.wait(0.05)
	pcall(function() box:ReleaseFocus(true) end)
end

local function startMatches(root, price, dur)
	task.wait(CONFIG.ACTION_DELAY)
	local p, d = readStart(root)
	if not p then return false, "nút START AT … FOR … không đọc được" end
	if d ~= U(dur) then return false, ("thời gian trên nút là %s, cần %s"):format(tostring(d), dur) end
	if price ~= "MIN" and math.abs(p - price) > math.max(0.5, price * 0.01) then
		return false, ("giá trên nút là %s, cần %s"):format(tostring(p), tostring(price))
	end
	return true, p
end

local function fillAndVerify(root, container, priceLabel, price, dur)
	local rightX = container.AbsolutePosition.X + container.AbsoluteSize.X
	local durBtn = findInPanel(root, U(dur), priceLabel, rightX)
	if not durBtn then return false, "không thấy nút thời gian " .. dur end
	click(clickableOf(durBtn, root))
	task.wait(CONFIG.ACTION_DELAY)

	if price == "MIN" then
		local m = findInPanel(root, "MIN", priceLabel, rightX)
		if not m then return false, "không thấy nút MIN" end
		click(clickableOf(m, root))
		return startMatches(root, "MIN", dur)
	end

	local box = findPriceBox(root, priceLabel)
	if not box then return false, "không thấy TextBox giá (đặt SELECTORS.priceBox)" end
	setBox(box, tostring(price))
	local ok, info = startMatches(root, price, dur)
	if ok then return true, info end
	if firesignal then
		pcall(firesignal, box.FocusLost, true)
		ok, info = startMatches(root, price, dur)
	end
	return ok, info
end

-- ---------- đăng + spam ----------
-- Spam nhanh: không chờ cố định, cứ mỗi khung hình đọc chữ trên nút START rồi bấm theo trạng thái:
--   "START AT ..."  -> bấm;  "TAP AGAIN ..." -> bấm ngay lần 2;  nếu game từ chối (sàn đầy) nút quay lại START -> bấm tiếp.
-- Chỉ báo "đã đăng" khi nhãn YOUR AUCTIONS tăng (đọc 2 lần), không còn dựa vào việc ô món biến mất.
local SLOTS_PAT = "YOUR AUCTIONS:?%s*(%d+)%s*/%s*(%d+)"

-- đọc YOUR AUCTIONS nhanh: nhớ sẵn nhãn, không quét lại cả cây GUI mỗi lần
local function readSlotsFast(S)
	local n = S.slotsNode
	if n and n.Parent then
		local a, b = U(n.Text):match(SLOTS_PAT)
		if a then return tonumber(a), tonumber(b) end
	end
	for _, x in textNodes(S.root) do
		local a, b = U(x.Text):match(SLOTS_PAT)
		if a then
			S.slotsNode = x
			return tonumber(a), tonumber(b)
		end
	end
end

local function visibleTexts()
	local set = {}
	for _, n in textNodes(playerGui) do
		local t = clean(n.Text)
		if t ~= "" then set[t] = true end
	end
	return set
end

local loggedMsgs = {}

local function isConfirmText(t)
	for _, w in CONFIG.CONFIRM_WORDS do
		if t:find(w, 1, true) then return true end
	end
	return false
end

-- Nút đăng có 2 trạng thái:
--   "start"   : chữ "START AT <giá> FOR <thời gian>"
--   "confirm" : sau lần bấm đầu, chữ đổi thành "TAP AGAIN ..." -> phải bấm thêm lần nữa
-- trả về: state, node, giá, thời gian, chữ
local function findStartNode(root, priceLabel, container, known)
	if known and known.Parent and isShown(known) then
		local t = U(known.Text)
		local p, d = t:match("^START AT (%S+) FOR (%S+)$")
		if p then return "start", known, parseAbbrev(p), d, t end
		if t ~= "" then return "confirm", known, nil, nil, t end
	end
	local rightX = container.AbsolutePosition.X + container.AbsoluteSize.X
	local confirmNode, confirmText
	for _, n in textNodes(root) do
		local t = U(n.Text)
		local p, d = t:match("^START AT (%S+) FOR (%S+)$")
		if p then return "start", n, parseAbbrev(p), d, t end
		if not confirmNode and not n:IsA("TextBox")
			and n.AbsolutePosition.Y > priceLabel.AbsolutePosition.Y
			and n.AbsolutePosition.X >= rightX and isConfirmText(t) then
			confirmNode, confirmText = n, t
		end
	end
	if confirmNode then return "confirm", confirmNode, nil, nil, confirmText end
end

-- xác nhận đã đăng: YOUR AUCTIONS phải tăng so với trước khi bấm, và vẫn tăng sau 0.15s (tránh nhãn nhấp nháy)
local function listedConfirmed(S)
	local used = readSlotsFast(S)
	if used and used > S.usedBefore then
		task.wait(0.15)
		used = readSlotsFast(S)
		if used and used > S.usedBefore then return true end
	end
	-- dự phòng: ô món biến mất liên tục > 1s (chỉ tính là đã đăng nếu bật LISTED_BY_TILES)
	if os.clock() - S.lastTile > 0.3 then
		S.lastTile = os.clock()
		local gone = S.container.Parent and #getTiles(S.container) < S.tilesBefore
		if gone then S.tileGone = S.tileGone or os.clock() else S.tileGone = nil end
		if S.tileGone and os.clock() - S.tileGone > 1 then
			if CONFIG.LISTED_BY_TILES then return true end
			if not S.hintedTiles then
				S.hintedTiles = true
				log("ô món biến mất nhưng YOUR AUCTIONS chưa tăng → chưa tính là đã đăng (bật 'Xác nhận bằng ô món' nếu nhãn không tự cập nhật)")
			end
		end
	end
	return false
end

local function graceWait(S, secs)
	local t1 = os.clock()
	while running and os.clock() - t1 < secs do
		task.wait(0.03)
		if listedConfirmed(S) then return true end
	end
	return false
end

-- một bước của vòng spam. trả về nil (tiếp tục) | "listed" | "fail", lý do | "stop", lý do
local function step(S)
	local root, container = S.root, S.container
	if listedConfirmed(S) then return "listed" end

	if not (S.priceLabel.Parent and isShown(S.priceLabel)) then
		local pl = findPrefix(root, "PICK ANY STARTING PRICE")
		if pl then
			S.priceLabel, S.known = pl, nil
			return nil
		end
		-- panel biến mất có thể vì đã đăng xong: chờ nhãn cập nhật
		if graceWait(S, 1.5) then return "listed" end
		return "fail", "panel chi tiết đã biến mất"
	end

	local state, node, p, d, txt = findStartNode(root, S.priceLabel, container, S.known)
	if not state then
		S.missing += 1
		if S.missing > 60 then return "fail", "không thấy nút START / TAP AGAIN" end
		task.wait(0.05)
		return nil
	end
	S.missing = 0
	local now = os.clock()
	local forced = (CONFIG.CLICK_MODE ~= "auto") and CONFIG.CLICK_MODE or startMethod

	if state == "start" then
		S.known = node
		if S.pending then
			-- đã bấm START mà nút chưa đổi sang TAP AGAIN: chờ thêm tới TAP_WAIT rồi coi là bấm trượt
			if now - S.pendingAt < CONFIG.TAP_WAIT then return nil end
			S.pending = false
			if CONFIG.CLICK_MODE == "auto" then
				if startMethod == S.lastMethod then startMethod = nil end
				S.mIdx += 1
				S.switched = true
				forced = startMethod
			end
		end
		if now - S.lastTap < CONFIG.SPAM_INTERVAL then return nil end

		-- game có thể reset form sau mỗi lần bị từ chối: kiểm tra lại giá/thời gian trước khi bấm
		local formOk = d == U(S.dur)
			and (S.price == "MIN" or (p and math.abs(p - S.price) <= math.max(0.5, S.price * 0.01)))
		if not formOk then
			local ok, info = fillAndVerify(root, container, S.priceLabel, S.price, S.dur)
			if not ok then return "fail", "điền lại form thất bại: " .. tostring(info) end
			S.known = nil
			return nil
		end
		if not CONFIG.SPAM and S.taps >= 1 then
			if graceWait(S, CONFIG.CONFIRM_TIMEOUT) then return "listed" end
			return "fail", "chưa đăng được sau 1 lần thử (Spam đang tắt)"
		end
		if S.taps % 25 == 24 then
			local gems, fee = readGems(root), readFee(root)
			if gems and fee and gems < fee then return "stop", "không đủ gem trả phí đăng" end
		end

		local target = clickableOf(node, root)
		local methods = clickMethodsFor(target)
		local method = forced or methods[(S.mIdx - 1) % #methods + 1]
		if S.taps == 0 then
			log(("bấm Start: %s, cách bấm: %s"):format(target.ClassName, method))
			if CONFIG.LOG_NEW_TEXT then S.before = visibleTexts() end
		elseif S.switched then
			S.switched = false
			log("bấm Start chưa có phản hồi, đổi cách bấm →", method)
		end
		S.taps += 1
		S.lastMethod = method
		click(target, method)
		S.lastTap = os.clock()
		S.pending, S.pendingAt = true, S.lastTap
		if S.taps % 20 == 0 then log(("đang spam '%s': %d lần"):format(S.name, S.taps)) end
		return nil
	end

	-- state == "confirm" ("TAP AGAIN"): bấm lần 2 ngay
	local target = clickableOf(node, root)
	local methods = clickMethodsFor(target)
	local method = (S.pending and S.lastMethod) or forced or methods[(S.mIdx - 1) % #methods + 1]
	if S.pending then
		S.pending = false
		if CONFIG.CLICK_MODE == "auto" then startMethod = S.lastMethod end -- cách này bấm được, nhớ lại
		if not S.loggedConfirm then
			S.loggedConfirm = true
			log("nút START đổi thành:", txt or "?", "→ bấm lần 2")
		end
	end
	if now - S.lastTap < CONFIG.TAP_GAP then return nil end
	click(target, method)
	S.lastTap = os.clock()
	S.confirmTaps += 1

	-- ngắn thôi: chỉ đủ để nhận ra nhãn tăng, rồi quay lại spam
	if graceWait(S, CONFIG.POST_TAP_WAIT) then return "listed" end
	if S.before and S.confirmTaps <= 3 then
		for t in visibleTexts() do
			if not S.before[t] and not loggedMsgs[t] then
				loggedMsgs[t] = true
				log("chữ mới sau khi bấm Start:", t)
			end
		end
	end
	return nil
end

local function spamList(root, container, name, price, dur, usedBefore, tilesBefore)
	local priceLabel = findPrefix(root, "PICK ANY STARTING PRICE")
	if not priceLabel then return "fail", "panel chi tiết đã biến mất" end
	local gems, fee = readGems(root), readFee(root)
	if gems and fee and gems < fee then return "stop", "không đủ gem trả phí đăng" end

	local S = {
		root = root, container = container, priceLabel = priceLabel, name = name, price = price, dur = dur,
		usedBefore = usedBefore, tilesBefore = tilesBefore,
		taps = 0, confirmTaps = 0, mIdx = 1, missing = 0, lastTap = 0, lastTile = 0,
	}
	local t0 = os.clock()
	while running and os.clock() - t0 < CONFIG.SPAM_MAX_SECONDS do
		if not root.Parent or not isShown(root) then return "fail", "cửa sổ Auction House đã đóng" end
		local res, info = step(S)
		if res == "listed" then return "listed", S.taps end
		if res then return res, info end
		task.wait() -- 1 khung hình
	end
	if not running then return "stop", "đã dừng" end
	return "fail", name .. ": chưa đăng được sau " .. S.taps .. " lần bấm"
end

-- ---------- một lượt đăng ----------
local function pass(root)
	local container = findTileContainer(root)
	if not container then
		local sell = findExact(root, "SELL")
		if sell then click(clickableOf(sell, root)) task.wait(CONFIG.ACTION_DELAY * 2) end
		return "no_container"
	end
	local tiles = getTiles(container)
	for i, tile in tiles do
		local sig = signature(tile)
		if not skipped[sig] then
			scrollIntoView(container, tile)
			click(tileButton(tile))
			task.wait(CONFIG.ACTION_DELAY)

			local priceLabel = findPrefix(root, "PICK ANY STARTING PRICE")
			if not priceLabel then return "fail", "panel chi tiết không hiện sau khi bấm ô #" .. i end

			local detail, name = readDetail(root, container, priceLabel)
			local price, dur = decide(detail, name)
			if price == nil then
				skipped[sig] = true
				log("bỏ qua:", name)
			else
				local ok, info = fillAndVerify(root, container, priceLabel, price, dur)
				if not ok then return "fail", ("%s: %s"):format(name, tostring(info)) end
				if CONFIG.DRY_RUN then
					skipped[sig] = true
					log(("DRY_RUN: sẽ đăng '%s' giá %s trong %s | %s"):format(name, tostring(info), dur, detail))
				else
					local usedBefore = readSlots(root)
					if not usedBefore then return "fail", "không đọc được nhãn YOUR AUCTIONS" end
					local tilesBefore = #getTiles(container)
					local res, info2 = spamList(root, container, name, info, dur, usedBefore, tilesBefore)
					if res == "listed" then
						log(("đã đăng: %s | giá %s | %s | sau %d lần bấm"):format(name, tostring(info), dur, info2))
						return "listed"
					end
					return res, info2
				end
			end
		end
	end
	return "none"
end

-- ---------- dump GUI ----------
local function dump(root)
	local n = 0
	for _, d in root:GetDescendants() do
		n += 1
		if n > 1500 then print("... cắt ở 1500 dòng") break end
		if d:IsA("GuiObject") then
			local txt = (d:IsA("TextLabel") or d:IsA("TextButton") or d:IsA("TextBox")) and clean(d.Text) or ""
			print(("%s [%s] vis=%s pos=%d,%d size=%d,%d %s"):format(
				d:GetFullName(), d.ClassName, tostring(d.Visible),
				d.AbsolutePosition.X, d.AbsolutePosition.Y, d.AbsoluteSize.X, d.AbsoluteSize.Y, txt))
		elseif d:IsA("UIGridLayout") or d:IsA("UIListLayout") then
			print(d:GetFullName(), "[" .. d.ClassName .. "]")
		end
	end
end

-- ---------- vòng chính ----------
local function main()
	log("bắt đầu; DRY_RUN =", CONFIG.DRY_RUN, "| dừng bằng phím", CONFIG.STOP_KEY.Name)
	local fails, listed, lastRefresh = 0, 0, os.clock()
	while running do
		local root = findRoot()
		if not root then
			log("không thấy cửa sổ Auction House; hãy mở nó ở tab SELL")
			task.wait(CONFIG.POLL_SECONDS)
		elseif CONFIG.DUMP_ONLY then
			dump(root)
			break
		else
			if CONFIG.REFRESH_EVERY and os.clock() - lastRefresh >= CONFIG.REFRESH_EVERY then
				lastRefresh = os.clock()
				local my, sell = findExact(root, "MY AUCTIONS"), findExact(root, "SELL")
				if my and sell then
					click(clickableOf(my, root)) task.wait(0.6)
					click(clickableOf(sell, root)) task.wait(0.6)
				end
			end
			local used, max = readSlots(root)
			if not used and not CONFIG.DRY_RUN then
				warn("[AuctionAuto] không đọc được nhãn 'YOUR AUCTIONS n / m'; dừng để tránh đăng bừa")
				break
			end
			if CONFIG.DRY_RUN or (used and max and used < max) then
				local ok, res, info = pcall(pass, root)
				if not ok then res, info = "fail", res end
				if res == "listed" then
					listed += 1 fails = 0
					if listed >= CONFIG.MAX_LISTINGS then log("đạt MAX_LISTINGS") break end
					task.wait(CONFIG.ACTION_DELAY)
				elseif res == "fail" then
					fails += 1
					warn("[AuctionAuto] lỗi:", info)
					if fails >= CONFIG.MAX_CONSECUTIVE_FAILS then warn("[AuctionAuto] quá số lần lỗi liên tiếp, dừng") break end
					task.wait(CONFIG.POLL_SECONDS)
				elseif res == "stop" then
					warn("[AuctionAuto]", info) break
				elseif res == "none" and CONFIG.DRY_RUN then
					log("DRY_RUN xong một lượt") break
				else
					task.wait(CONFIG.POLL_SECONDS)
				end
			else
				task.wait(CONFIG.POLL_SECONDS)
			end
		end
	end
	running = false
	log("đã dừng; đăng được", listed, "món")
end

-- ---------- MENU (GUI) ----------
-- Tối ưu cảm ứng: nút to, cửa sổ vừa màn hình và cuộn được, khi chạy thu thành thanh mini ở đáy màn hình
-- (không che nút của game để chuột/chạm ảo không bị chặn).
local function guiParent()
	local ok, h = pcall(function() return gethui and gethui() end)
	if ok and h then return h end
	local ok2, cg = pcall(function() return game:GetService("CoreGui") end)
	if ok2 and cg then
		local probe = Instance.new("Folder")
		local okp = pcall(function() probe.Parent = cg end)
		probe:Destroy()
		if okp then return cg end
	end
	return playerGui
end

local function mk(class, props, parent)
	local o = Instance.new(class)
	for k, v in props do o[k] = v end
	o.Parent = parent
	return o
end

local DURATIONS = { "15M", "30M", "1H", "2H" }
local CLICK_MODES = { "auto", "signal", "conn", "mouse", "mouse_raw", "touch", "touch_raw" }
local C = {
	bg = Color3.fromRGB(28, 28, 34), field = Color3.fromRGB(45, 45, 54), check = Color3.fromRGB(75, 75, 88),
	text = Color3.fromRGB(235, 235, 240), dim = Color3.fromRGB(160, 160, 170),
	blue = Color3.fromRGB(60, 100, 190), green = Color3.fromRGB(40, 140, 80), red = Color3.fromRGB(170, 60, 60),
}

local parentGui = guiParent()
local oldGui = parentGui:FindFirstChild("AuctionAutoGui")
if oldGui then oldGui:Destroy() end

local cam = workspace.CurrentCamera
local VIEW = cam and cam.ViewportSize or Vector2.new(800, 400)
local FULL_W = math.clamp(VIEW.X - 24, 240, 380)
local FULL_H = math.clamp(VIEW.Y - 24, 200, 460)
local MINI_W = math.clamp(VIEW.X - 24, 240, 440)
local BTN_H = 40

local gui = mk("ScreenGui", { Name = "AuctionAutoGui", ResetOnSpawn = false, DisplayOrder = 999, IgnoreGuiInset = true }, nil)
pcall(function() if syn and syn.protect_gui then syn.protect_gui(gui) end end)
gui.Parent = parentGui

-- cửa sổ đầy đủ
local frame = mk("Frame", {
	AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5),
	Size = UDim2.fromOffset(FULL_W, FULL_H), BackgroundColor3 = C.bg, BorderSizePixel = 0, Active = true,
}, gui)
mk("UICorner", { CornerRadius = UDim.new(0, 10) }, frame)

local titleBar = mk("Frame", { Size = UDim2.new(1, 0, 0, 44), BackgroundTransparency = 1, Active = true }, frame)
mk("TextLabel", {
	Size = UDim2.new(1, -104, 1, 0), Position = UDim2.fromOffset(12, 0), BackgroundTransparency = 1,
	Text = "Auction Auto v6  (kéo thanh này để di chuyển)", TextColor3 = C.text, Font = Enum.Font.GothamBold,
	TextSize = 13, TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd,
}, titleBar)
local minBtn = mk("TextButton", {
	Size = UDim2.fromOffset(38, 34), Position = UDim2.new(1, -90, 0, 5), Text = "–",
	BackgroundColor3 = C.blue, TextColor3 = C.text, Font = Enum.Font.GothamBold, TextSize = 18, BorderSizePixel = 0,
}, titleBar)
mk("UICorner", { CornerRadius = UDim.new(0, 6) }, minBtn)
local closeBtn = mk("TextButton", {
	Size = UDim2.fromOffset(38, 34), Position = UDim2.new(1, -46, 0, 5), Text = "X",
	BackgroundColor3 = C.red, TextColor3 = C.text, Font = Enum.Font.GothamBold, TextSize = 15, BorderSizePixel = 0,
}, titleBar)
mk("UICorner", { CornerRadius = UDim.new(0, 6) }, closeBtn)

local body = mk("ScrollingFrame", {
	Position = UDim2.fromOffset(0, 46), Size = UDim2.new(1, 0, 1, -46), BackgroundTransparency = 1, BorderSizePixel = 0,
	ScrollBarThickness = 6, CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y,
	ScrollingDirection = Enum.ScrollingDirection.Y,
}, frame)
mk("UIPadding", {
	PaddingLeft = UDim.new(0, 10), PaddingRight = UDim.new(0, 12), PaddingTop = UDim.new(0, 2), PaddingBottom = UDim.new(0, 14),
}, body)
mk("UIListLayout", { Padding = UDim.new(0, 8), SortOrder = Enum.SortOrder.LayoutOrder }, body)

local order = 0
local function nextOrder() order += 1 return order end

local function label(text)
	return mk("TextLabel", {
		Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1, Text = text,
		TextColor3 = C.dim, Font = Enum.Font.Gotham, TextSize = 13, TextWrapped = true,
		TextXAlignment = Enum.TextXAlignment.Left, LayoutOrder = nextOrder(),
	}, body)
end

local function box(default, placeholder)
	local b = mk("TextBox", {
		Size = UDim2.new(1, 0, 0, BTN_H), BackgroundColor3 = C.field, Text = default, PlaceholderText = placeholder,
		ClearTextOnFocus = false, TextColor3 = C.text, PlaceholderColor3 = C.dim, Font = Enum.Font.Gotham,
		TextSize = 15, BorderSizePixel = 0, LayoutOrder = nextOrder(),
	}, body)
	mk("UICorner", { CornerRadius = UDim.new(0, 6) }, b)
	return b
end

local function button(text, color)
	local b = mk("TextButton", {
		Size = UDim2.new(1, 0, 0, BTN_H), BackgroundColor3 = color, Text = text, TextColor3 = C.text,
		Font = Enum.Font.GothamBold, TextSize = 14, BorderSizePixel = 0, AutoButtonColor = true, LayoutOrder = nextOrder(),
	}, body)
	mk("UICorner", { CornerRadius = UDim.new(0, 6) }, b)
	return b
end

local function toggle(name, key)
	local b = button("", C.field)
	local function paint()
		local on = CONFIG[key] and true or false
		b.Text = ("%s: %s"):format(name, on and "BẬT" or "TẮT")
		b.BackgroundColor3 = on and C.green or C.red
	end
	b.Activated:Connect(function()
		CONFIG[key] = not CONFIG[key]
		paint()
	end)
	paint()
end

local startBtn = button("▶ BẮT ĐẦU", C.green)
local statusLbl = mk("TextLabel", {
	Size = UDim2.new(1, 0, 0, 72), BackgroundColor3 = C.field, TextColor3 = C.text, Font = Enum.Font.Gotham,
	TextSize = 13, TextWrapped = true, TextXAlignment = Enum.TextXAlignment.Left, TextYAlignment = Enum.TextYAlignment.Top,
	Text = "Mở Auction House ở tab SELL, chạm 'Quét món trong túi', tick món muốn bán rồi chạm BẮT ĐẦU.",
	BorderSizePixel = 0, LayoutOrder = nextOrder(),
}, body)
mk("UICorner", { CornerRadius = UDim.new(0, 6) }, statusLbl)
mk("UIPadding", { PaddingLeft = UDim.new(0, 8), PaddingRight = UDim.new(0, 8), PaddingTop = UDim.new(0, 6), PaddingBottom = UDim.new(0, 6) }, statusLbl)

label("Giá khởi điểm chung (số, 1.5K, hoặc MIN)")
local priceBox = box(tostring(CONFIG.START_PRICE), "vd: 100")

local durIdx = table.find(DURATIONS, CONFIG.DURATION) or 1
local durBtn = button("Thời gian: " .. DURATIONS[durIdx] .. "  (chạm để đổi)", C.blue)
durBtn.Activated:Connect(function()
	durIdx = durIdx % #DURATIONS + 1
	durBtn.Text = "Thời gian: " .. DURATIONS[durIdx] .. "  (chạm để đổi)"
end)

-- ----- chọn món -----
local pickLabel = label("")
local scanBtn = button("Quét món trong túi", C.blue)

local row3 = mk("Frame", { Size = UDim2.new(1, 0, 0, 36), BackgroundTransparency = 1, LayoutOrder = nextOrder() }, body)
local function smallBtn(text, idx)
	local b = mk("TextButton", {
		Size = UDim2.new(1 / 3, -4, 1, 0), Position = UDim2.new((idx - 1) / 3, (idx - 1) * 2, 0, 0),
		BackgroundColor3 = C.field, Text = text, TextColor3 = C.text, Font = Enum.Font.Gotham, TextSize = 12, BorderSizePixel = 0,
	}, row3)
	mk("UICorner", { CornerRadius = UDim.new(0, 6) }, b)
	return b
end
local allBtn, noneBtn, clearBtn = smallBtn("Chọn hết", 1), smallBtn("Bỏ chọn hết", 2), smallBtn("Xoá danh sách", 3)

-- danh sách không tự cuộn riêng (tránh cuộn lồng nhau trên cảm ứng): cả cửa sổ cuộn chung
local listFrame = mk("Frame", {
	Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundColor3 = C.field,
	BorderSizePixel = 0, LayoutOrder = nextOrder(),
}, body)
mk("UICorner", { CornerRadius = UDim.new(0, 6) }, listFrame)
mk("UIListLayout", { Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder }, listFrame)
mk("UIPadding", { PaddingLeft = UDim.new(0, 4), PaddingTop = UDim.new(0, 4), PaddingRight = UDim.new(0, 4), PaddingBottom = UDim.new(0, 4) }, listFrame)

toggle("Chạy thử (không bấm Start)", "DRY_RUN")
toggle("Spam nút Start", "SPAM")

local modeBtn = button("", C.blue)
local function paintMode() modeBtn.Text = "Cách bấm: " .. CONFIG.CLICK_MODE .. "  (chạm để đổi)" end
modeBtn.Activated:Connect(function()
	local i = table.find(CLICK_MODES, CONFIG.CLICK_MODE) or 1
	CONFIG.CLICK_MODE = CLICK_MODES[i % #CLICK_MODES + 1]
	startMethod = nil
	paintMode()
end)
paintMode()

-- tốc độ spam: { tên, khoảng cách giữa hai lần bấm START, thời gian ngóng sau lần bấm 2 }
local SPEEDS = { { "Siêu nhanh", 0.02, 0.05 }, { "Nhanh", 0.05, 0.1 }, { "Vừa", 0.12, 0.2 }, { "Chậm", 0.3, 0.4 } }
local speedIdx = 2
for i, s in SPEEDS do
	if math.abs(s[2] - CONFIG.SPAM_INTERVAL) < 1e-6 then speedIdx = i end
end
local speedBtn = button("", C.blue)
local function paintSpeed()
	local s = SPEEDS[speedIdx]
	CONFIG.SPAM_INTERVAL, CONFIG.POST_TAP_WAIT = s[2], s[3]
	speedBtn.Text = ("Tốc độ spam: %s  (chạm để đổi)"):format(s[1])
end
speedBtn.Activated:Connect(function()
	speedIdx = speedIdx % #SPEEDS + 1
	paintSpeed()
end)
paintSpeed()
toggle("Xác nhận bằng ô món (dự phòng)", "LISTED_BY_TILES")

local dumpBtn = button("In cây GUI ra console (debug)", C.field)

-- thanh mini (hiện khi đang chạy / quét): nút BẮT ĐẦU-DỪNG + trạng thái + nút mở rộng
local mini = mk("Frame", {
	AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5, 0, 1, -6), Size = UDim2.fromOffset(MINI_W, 44),
	BackgroundColor3 = C.bg, BackgroundTransparency = 0.08, BorderSizePixel = 0, Visible = false, Active = true,
}, gui)
mk("UICorner", { CornerRadius = UDim.new(0, 8) }, mini)
local miniStart = mk("TextButton", {
	Size = UDim2.new(0, 104, 1, -8), Position = UDim2.fromOffset(4, 4), Text = "▶ BẮT ĐẦU", BackgroundColor3 = C.green,
	TextColor3 = C.text, Font = Enum.Font.GothamBold, TextSize = 13, BorderSizePixel = 0,
}, mini)
mk("UICorner", { CornerRadius = UDim.new(0, 6) }, miniStart)
local miniStatus = mk("TextLabel", {
	Position = UDim2.fromOffset(112, 0), Size = UDim2.new(1, -164, 1, 0), BackgroundTransparency = 1, Text = "",
	TextColor3 = C.text, Font = Enum.Font.Gotham, TextSize = 11, TextWrapped = true, TextTruncate = Enum.TextTruncate.AtEnd,
	TextXAlignment = Enum.TextXAlignment.Left, Active = true,
}, mini)
local miniExpand = mk("TextButton", {
	Size = UDim2.new(0, 40, 1, -8), Position = UDim2.new(1, -44, 0, 4), Text = "+", BackgroundColor3 = C.blue,
	TextColor3 = C.text, Font = Enum.Font.GothamBold, TextSize = 18, BorderSizePixel = 0,
}, mini)
mk("UICorner", { CornerRadius = UDim.new(0, 6) }, miniExpand)

setStatus = function(msg)
	msg = string.sub(msg, 1, 240)
	if statusLbl and statusLbl.Parent then statusLbl.Text = msg end
	if miniStatus and miniStatus.Parent then miniStatus.Text = msg end
end

local minimized = false
local function setMinimized(v)
	minimized = v and true or false
	frame.Visible = not minimized
	mini.Visible = minimized
end
minBtn.Activated:Connect(function() setMinimized(true) end)
miniExpand.Activated:Connect(function() setMinimized(false) end)

-- kéo cửa sổ (thanh tiêu đề) / thanh mini (vùng chữ trạng thái) bằng chuột hoặc ngón tay
local dragging, dragStart, startPos, dragTarget = false, nil, nil, nil
local function makeDraggable(handle, target)
	handle.InputBegan:Connect(function(i)
		if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then
			dragging, dragStart, startPos, dragTarget = true, i.Position, target.Position, target
			i.Changed:Connect(function()
				if i.UserInputState == Enum.UserInputState.End then dragging = false end
			end)
		end
	end)
end
makeDraggable(titleBar, frame)
makeDraggable(miniStatus, mini)
local dragConn = UIS.InputChanged:Connect(function(i)
	if dragging and dragTarget and (i.UserInputType == Enum.UserInputType.MouseMovement or i.UserInputType == Enum.UserInputType.Touch) then
		local d = i.Position - dragStart
		dragTarget.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X, startPos.Y.Scale, startPos.Y.Offset + d.Y)
	end
end)

-- ---------- danh sách món ----------
local function countSelected()
	local n = 0
	for _, e in picker.list do
		if e.selected then n += 1 end
	end
	return n
end

local function updatePickLabel()
	if picker.scanned then
		pickLabel.Text = ("Món muốn bán: chọn %d/%d loại  (ô bên phải = giá riêng, để trống = giá chung)"):format(countSelected(), #picker.list)
	else
		pickLabel.Text = "Món muốn bán: chưa quét (không quét = bán MỌI món)"
	end
end

local function rebuildList()
	for _, c in listFrame:GetChildren() do
		if c:IsA("Frame") then c:Destroy() end
	end
	for i, e in picker.list do
		local row = mk("Frame", { Size = UDim2.new(1, 0, 0, 38), BackgroundTransparency = 1, LayoutOrder = i }, listFrame)
		local chk = mk("TextButton", {
			Size = UDim2.fromOffset(34, 34), Position = UDim2.fromOffset(0, 2), Text = "", TextColor3 = C.text,
			Font = Enum.Font.GothamBold, TextSize = 16, BorderSizePixel = 0, BackgroundColor3 = C.check,
		}, row)
		mk("UICorner", { CornerRadius = UDim.new(0, 6) }, chk)
		local function paint()
			chk.Text = e.selected and "✓" or ""
			chk.BackgroundColor3 = e.selected and C.green or C.check
		end
		paint()
		local function flip()
			e.selected = not e.selected
			paint()
			updatePickLabel()
		end
		chk.Activated:Connect(flip)
		-- chạm vào tên cũng tick được (vùng chạm to hơn)
		local nameBtn = mk("TextButton", {
			Size = UDim2.new(1, -118, 1, 0), Position = UDim2.fromOffset(40, 0), BackgroundTransparency = 1, AutoButtonColor = false,
			Text = ("%s  x%d"):format(e.name, e.count), TextColor3 = C.text, Font = Enum.Font.Gotham, TextSize = 13,
			TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd,
		}, row)
		nameBtn.Activated:Connect(flip)
		local pb = mk("TextBox", {
			Size = UDim2.fromOffset(70, 32), Position = UDim2.new(1, -70, 0, 3), BackgroundColor3 = C.check,
			Text = e.priceText or "", PlaceholderText = "giá", PlaceholderColor3 = C.dim, TextColor3 = C.text,
			Font = Enum.Font.Gotham, TextSize = 13, ClearTextOnFocus = false, BorderSizePixel = 0,
		}, row)
		mk("UICorner", { CornerRadius = UDim.new(0, 6) }, pb)
		e.priceBox = pb
		pb.FocusLost:Connect(function() e.priceText = pb.Text end)
	end
	updatePickLabel()
end

allBtn.Activated:Connect(function()
	for _, e in picker.list do e.selected = true end
	rebuildList()
end)
noneBtn.Activated:Connect(function()
	for _, e in picker.list do e.selected = false end
	rebuildList()
end)
clearBtn.Activated:Connect(function()
	picker.scanned, picker.list, picker.byName = false, {}, {}
	rebuildList()
	setStatus("Đã xoá danh sách: script sẽ bán MỌI món (nếu bạn chạm BẮT ĐẦU).")
end)

local scanning, active, confirmAll = false, false, false

local function scanItems()
	if scanning then
		scanning = false
		setStatus("Đang dừng quét...")
		return
	end
	if active then setStatus("Đang chạy; hãy dừng trước khi quét.") return end
	local root = findRoot()
	if not root then setStatus("Không thấy cửa sổ Auction House. Mở nó ở tab SELL rồi quét lại.") return end
	local container = findTileContainer(root)
	if not container then
		local sell = findExact(root, "SELL")
		if sell then click(clickableOf(sell, root)) task.wait(CONFIG.ACTION_DELAY * 2) end
		container = findTileContainer(root)
	end
	if not container then
		setStatus("Không tìm thấy lưới món. Mở tab SELL; nếu vẫn lỗi, bấm 'In cây GUI' rồi gửi console cho mình.")
		return
	end
	scanning = true
	confirmAll = false
	scanBtn.Text = "Dừng quét"
	miniStart.Text, miniStart.BackgroundColor3 = "■ DỪNG", C.red
	setMinimized(true)
	task.spawn(function()
		local total = 0
		local ok, err = pcall(function()
			local tiles = getTiles(container)
			total = #tiles
			local groups, orderList = {}, {}
			for i, tile in tiles do
				if not scanning then break end
				setStatus(("Đang quét món %d/%d..."):format(i, #tiles))
				scrollIntoView(container, tile)
				click(tileButton(tile))
				task.wait(CONFIG.ACTION_DELAY)
				local priceLabel = findPrefix(root, "PICK ANY STARTING PRICE")
				if priceLabel then
					local _, name = readDetail(root, container, priceLabel)
					local key = U(name)
					local g = groups[key]
					if not g then
						g = { name = name, key = key, count = 0 }
						groups[key] = g
						orderList[#orderList + 1] = g
					end
					g.count += 1
				end
			end
			local newList, newBy = {}, {}
			for _, g in orderList do
				local old = picker.byName[g.key]
				local e = {
					name = g.name, key = g.key, count = g.count,
					selected = old and old.selected or false, priceText = old and old.priceText or "",
				}
				newList[#newList + 1] = e
				newBy[g.key] = e
			end
			picker.list, picker.byName, picker.scanned = newList, newBy, #newList > 0
			if container:IsA("ScrollingFrame") then container.CanvasPosition = Vector2.zero end
		end)
		scanning = false
		scanBtn.Text = "Quét món trong túi"
		miniStart.Text, miniStart.BackgroundColor3 = "▶ BẮT ĐẦU", C.green
		rebuildList()
		setMinimized(false)
		if ok then
			setStatus(("Quét xong: %d loại món (%d ô). Tick món muốn bán rồi bấm BẮT ĐẦU."):format(#picker.list, total))
		else
			warn("lỗi khi quét:", err)
		end
	end)
end
scanBtn.Activated:Connect(scanItems)

dumpBtn.Activated:Connect(function()
	local root = findRoot()
	if root then
		dump(root)
		setStatus("Đã in cây GUI ra console (F9 / dev console).")
	else
		setStatus("Không thấy cửa sổ Auction House để in.")
	end
end)

-- ---------- điều khiển ----------
local function applyConfig()
	local txt = (priceBox.Text:upper():gsub("%s", ""))
	if txt == "MIN" then
		CONFIG.START_PRICE = "MIN"
	else
		local v = parseAbbrev(txt)
		if not v or v <= 0 then
			setStatus("Giá chung không hợp lệ: nhập số (vd 100, 1.5K) hoặc MIN")
			return false
		end
		CONFIG.START_PRICE = v
	end
	CONFIG.DURATION = DURATIONS[durIdx]

	for _, e in picker.list do
		if e.priceBox and e.priceBox.Parent then e.priceText = e.priceBox.Text end
		local t = (tostring(e.priceText or ""):upper():gsub("%s", ""))
		if t == "" then
			e.price = nil
		elseif t == "MIN" then
			e.price = "MIN"
		else
			local v = parseAbbrev(t)
			if not v or v <= 0 then
				setStatus(("Giá riêng của '%s' không hợp lệ"):format(e.name))
				return false
			end
			e.price = v
		end
	end
	if picker.scanned and countSelected() == 0 then
		setStatus("Chưa tick món nào. Tick ít nhất một món trong danh sách.")
		return false
	end
	return true
end

local function paintStart()
	local txt = active and "■ DỪNG" or "▶ BẮT ĐẦU"
	local col = active and C.red or C.green
	for _, b in { startBtn, miniStart } do
		b.Text = txt
		b.BackgroundColor3 = col
	end
end

local function startRun()
	if active or scanning then return end
	if not applyConfig() then return end
	active = true
	running = true
	confirmAll = false
	skipped = {}
	setMinimized(true)
	paintStart()
	task.spawn(function()
		local ok, err = pcall(main)
		if not ok then warn("lỗi script:", err) end
		running = false
		active = false
		paintStart()
	end)
end

-- dùng chung cho nút BẮT ĐẦU/DỪNG ở cửa sổ và ở thanh mini
local function onStartPressed()
	if scanning then
		scanning = false
		setStatus("Đang dừng quét...")
		return
	end
	if active then
		running = false
		setStatus("Đang dừng...")
		return
	end
	startRun()
	if running and not picker.scanned and not CONFIG.DRY_RUN then
		setStatus("Chưa quét/chọn món nên đang bán MỌI món. Chạm DỪNG nếu không muốn.")
	end
end
startBtn.Activated:Connect(onStartPressed)
miniStart.Activated:Connect(onStartPressed)

local conn = UIS.InputBegan:Connect(function(input, gpe)
	if gpe then return end
	if input.KeyCode == CONFIG.STOP_KEY then
		running = false
		scanning = false
	elseif input.KeyCode == Enum.KeyCode.RightControl then
		setMinimized(not minimized)
	end
end)

local function shutdown()
	running = false
	scanning = false
	pcall(function() conn:Disconnect() end)
	pcall(function() dragConn:Disconnect() end)
	pcall(function() gui:Destroy() end)
end
closeBtn.Activated:Connect(shutdown)

env.AuctionAuto = { minimize = setMinimized, stop = shutdown, start = startRun, scan = scanItems, config = CONFIG, picker = picker }

updatePickLabel()
log("menu đã sẵn sàng. Nếu không thấy menu: bấm RightCtrl, hoặc xem console (F9).")
if CONFIG.AUTO_START then startRun() end
