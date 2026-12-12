-- AuctionAuto.lua  (Luau, chạy trong executor có getgenv; firesignal là tùy chọn)
-- Quét tab SELL của Auction House, điền giá + thời gian, bấm START, spam tới khi đăng được.
local Players = game:GetService("Players")
local UIS = game:GetService("UserInputService")
local GuiService = game:GetService("GuiService")
local VIM = game:GetService("VirtualInputManager")

local env = (getgenv and getgenv()) or _G
if env.AuctionAuto then pcall(env.AuctionAuto.stop) end

local CONFIG = {
	DRY_RUN = true,            -- true: không bấm Start, chỉ in ra việc sẽ làm (một lượt rồi dừng)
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
	ACTION_DELAY = 0.4,
	CONFIRM_TIMEOUT = 6,
	MAX_CONSECUTIVE_FAILS = 3,

	SPAM = true,               -- true: bấm Start lặp lại tới khi đăng được; false: thử một lần
	SPAM_INTERVAL = 0.25,      -- giây giữa hai lần bấm; tăng lên nếu game bỏ qua hoặc chặn bấm quá nhanh
	SPAM_CONFIRM = 0.8,        -- giây chờ xác nhận sau mỗi lần bấm
	SPAM_MAX_SECONDS = math.huge, -- giới hạn thời gian spam cho mỗi món
	LOG_NEW_TEXT = true,       -- in ra chữ mới xuất hiện sau vài lần bấm đầu (để biết game báo gì khi sàn đầy)

	CLICK_MODE = "auto",       -- "auto" | "signal" | "mouse"
	MOUSE_OFFSET = Vector2.new(0, 0), -- chỉnh nếu click chuột lệch (inset thanh trên)
	STOP_KEY = Enum.KeyCode.End,

	-- Ghi đè khi heuristic sai; mỗi cái là function trả Instance. Ví dụ:
	-- tileContainer = function() return playerGui.<TênGui>.<...>.Grid end   (đường dẫn lấy từ DUMP_ONLY)
	SELECTORS = { root = nil, tileContainer = nil, priceBox = nil },
}

local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")
local running = true
local skipped = {}

local function log(...) print("[AuctionAuto]", ...) end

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

local function mouseClick(gui)
	local p, s = gui.AbsolutePosition, gui.AbsoluteSize
	local x, y = p.X + s.X / 2, p.Y + s.Y / 2
	local sg = gui:FindFirstAncestorOfClass("ScreenGui")
	local inset = Vector2.zero
	if not (sg and sg.IgnoreGuiInset) then inset = GuiService:GetGuiInset() end
	x += inset.X + CONFIG.MOUSE_OFFSET.X
	y += inset.Y + CONFIG.MOUSE_OFFSET.Y
	VIM:SendMouseButtonEvent(x, y, 0, true, game, 0)
	task.wait(0.05)
	VIM:SendMouseButtonEvent(x, y, 0, false, game, 0)
end

local function click(gui)
	if CONFIG.CLICK_MODE ~= "mouse" and gui:IsA("GuiButton") and firesignal then
		for _, n in { "MouseButton1Down", "MouseButton1Up", "MouseButton1Click", "Activated" } do
			pcall(firesignal, gui[n])
		end
	else
		mouseClick(gui)
	end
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

local function toNumber(s)
	if not s then return nil end
	return tonumber((s:gsub(",", "")))
end

local function readGems(root)
	for _, n in textNodes(root) do
		local g = U(n.Text):match("YOUR GEMS:?%s*([%d,]+)")
		if g then return toNumber(g) end
	end
end

local function readFee(root)
	for _, n in textNodes(root) do
		local t = U(n.Text)
		if t:find("LISTING FEE", 1, true) then
			local last
			for num in t:gmatch("[%d,]+") do last = num end
			return toNumber(last)
		end
	end
end

local function parseAbbrev(tok)
	tok = tok:gsub(",", "")
	local num, suf = tok:match("^([%d%.]+)([KMBT]?)$")
	local v = num and tonumber(num)
	if not v then return nil end
	return v * (({ K = 1e3, M = 1e6, B = 1e9, T = 1e12 })[suf] or 1)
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
	local parts, name, bestSize = {}, "?", -1
	for _, n in items do
		parts[#parts + 1] = clean(n.Text)
		if n.TextSize > bestSize then bestSize, name = n.TextSize, clean(n.Text) end
	end
	return table.concat(parts, " | "), name
end

-- ---------- quyết định giá ----------
local function matchesAny(hay, list)
	hay = hay:upper()
	for _, s in list do
		if hay:find(s:upper(), 1, true) then return true end
	end
	return false
end

local function decide(detail)
	if #CONFIG.ONLY_IF_CONTAINS > 0 and not matchesAny(detail, CONFIG.ONLY_IF_CONTAINS) then return nil end
	if matchesAny(detail, CONFIG.SKIP_IF_CONTAINS) then return nil end
	if CONFIG.PRICE_RULES then
		local p, d = CONFIG.PRICE_RULES(detail)
		return p, d or CONFIG.DURATION
	end
	return CONFIG.START_PRICE, CONFIG.DURATION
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
local function waitListed(root, container, usedBefore, tilesBefore, timeout)
	local t0 = os.clock()
	while os.clock() - t0 < (timeout or CONFIG.CONFIRM_TIMEOUT) do
		task.wait(0.15)
		local used = readSlots(root)
		if used and used > usedBefore then return true end
		if container.Parent and #getTiles(container) < tilesBefore then return true end
	end
	return false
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

local function spamList(root, container, name, price, dur, usedBefore, tilesBefore)
	local t0, attempts = os.clock(), 0
	local maxAttempts = CONFIG.SPAM and math.huge or 1
	local confirm = CONFIG.SPAM and CONFIG.SPAM_CONFIRM or CONFIG.CONFIRM_TIMEOUT
	while running and attempts < maxAttempts and os.clock() - t0 < CONFIG.SPAM_MAX_SECONDS do
		if not root.Parent or not isShown(root) then return "fail", "cửa sổ Auction House đã đóng" end
		local priceLabel = findPrefix(root, "PICK ANY STARTING PRICE")
		if not priceLabel then return "fail", "panel chi tiết đã biến mất" end

		-- game có thể reset form sau mỗi lần bị từ chối: kiểm tra lại trước khi bấm
		local p, d, node = readStart(root)
		local formOk = node and d == U(dur)
			and (price == "MIN" or (p and math.abs(p - price) <= math.max(0.5, price * 0.01)))
		if not formOk then
			local ok, info = fillAndVerify(root, container, priceLabel, price, dur)
			if not ok then return "fail", "điền lại form thất bại: " .. tostring(info) end
			_, _, node = readStart(root)
			if not node then return "fail", "mất nút START" end
		end

		local gems, fee = readGems(root), readFee(root)
		if gems and fee and gems < fee then return "stop", "không đủ gem trả phí đăng" end

		local before = (CONFIG.LOG_NEW_TEXT and attempts < 5) and visibleTexts() or nil
		click(clickableOf(node, root))
		attempts += 1

		if waitListed(root, container, usedBefore, tilesBefore, confirm) then
			return "listed", attempts
		end
		if before then
			for t in visibleTexts() do
				if not before[t] and not loggedMsgs[t] then
					loggedMsgs[t] = true
					log("chữ mới sau khi bấm Start:", t)
				end
			end
		end
		if attempts % 20 == 0 then log(("đang spam '%s': %d lần"):format(name, attempts)) end
		task.wait(CONFIG.SPAM_INTERVAL)
	end
	if not running then return "stop", "đã dừng bằng phím" end
	return "fail", name .. ": chưa đăng được sau " .. attempts .. " lần bấm"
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
			local price, dur = decide(detail)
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
					local usedBefore = readSlots(root) or 0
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

local conn = UIS.InputBegan:Connect(function(input, gpe)
	if not gpe and input.KeyCode == CONFIG.STOP_KEY then running = false end
end)

env.AuctionAuto = {
	stop = function() running = false conn:Disconnect() end,
	config = CONFIG,
}

task.spawn(main)
