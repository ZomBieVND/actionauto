-- speed3x.lua: executor script (Luau), touch UI.
-- The remote used by the game's "2x" button is unknown, so it is captured at runtime.
local CURRENT, TARGET = 2, 3
local CAPTURE_SECONDS = 10
local MAX_CALLS = 200

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local player = Players.LocalPlayer

local env = (getgenv and getgenv()) or _G
env.SPEED3X = env.SPEED3X or {}
local S = env.SPEED3X -- survives re-runs so the hook is installed only once
if S.close then S.close() end
S.capturing = false
S.calls = {}

local candidates, index = {}, 0
local changed = {}
local history = {}
local token = 0

local gui = Instance.new("ScreenGui")
gui.Name = "Speed3x"
gui.ResetOnSpawn = false
gui.DisplayOrder = 999
local ok, hidden = pcall(function() return gethui() end)
gui.Parent = (ok and hidden) or player:WaitForChild("PlayerGui")

local panel = Instance.new("Frame")
panel.Size = UDim2.new(0, 260, 0, 250)
panel.Position = UDim2.new(1, -270, 0.28, 0)
panel.BackgroundColor3 = Color3.fromRGB(25, 25, 35)
panel.Active = true
panel.Draggable = true
panel.Parent = gui

local output = Instance.new("TextLabel")
output.Size = UDim2.new(1, -8, 0, 140)
output.Position = UDim2.new(0, 4, 0, 106)
output.BackgroundTransparency = 1
output.TextColor3 = Color3.new(1, 1, 1)
output.Font = Enum.Font.Code
output.TextSize = 11
output.TextWrapped = true
output.TextXAlignment = Enum.TextXAlignment.Left
output.TextYAlignment = Enum.TextYAlignment.Bottom
output.ClipsDescendants = true
output.Parent = panel

local function log(text)
    text = tostring(text)
    print("[speed3x] " .. text)
    table.insert(history, text)
    local first = math.max(1, #history - 5)
    output.Text = table.concat(history, "\n", first, #history)
end

local function pathOf(inst)
    local good, name = pcall(function() return inst:GetFullName() end)
    return good and name or "<?>"
end

local function describe(value, depth)
    local kind = typeof(value)
    if kind == "Instance" then return pathOf(value) end
    if kind == "string" then return string.format("%q", value) end
    if kind ~= "table" or depth >= 3 then return tostring(value) end
    local parts = {}
    for k, v in pairs(value) do
        table.insert(parts, tostring(k) .. "=" .. describe(v, depth + 1))
        if #parts >= 10 then break end
    end
    return "{" .. table.concat(parts, ", ") .. "}"
end

-- Returns a copy with the speed value replaced, plus the number of replacements.
local function replaceSpeed(value, depth)
    if value == CURRENT then return TARGET, 1 end
    if value == CURRENT .. "x" then return TARGET .. "x", 1 end
    if value == tostring(CURRENT) then return tostring(TARGET), 1 end
    if type(value) ~= "table" or depth >= 4 then return value, 0 end
    local copy, total = {}, 0
    for k, v in pairs(value) do
        local newValue, count = replaceSpeed(v, depth + 1)
        copy[k] = newValue
        total = total + count
    end
    return copy, total
end

local function ensureHook()
    if S.hooked then return true end
    if not (hookmetamethod and getnamecallmethod and checkcaller) then return false end
    local old
    local function handler(self, ...)
        if S.capturing and not checkcaller() then
            local method = getnamecallmethod()
            if (method == "FireServer" or method == "InvokeServer") and #S.calls < MAX_CALLS then
                table.insert(S.calls, { remote = self, method = method, args = table.pack(...) })
            end
        end
        return old(self, ...)
    end
    old = hookmetamethod(game, "__namecall", newcclosure and newcclosure(handler) or handler)
    S.hooked = true
    return true
end

local function showCandidate()
    local c = candidates[index]
    log(string.format("[%d/%d] %s:%s(%s)", index, #candidates, c.path, c.method, c.text))
end

local function finishCapture()
    S.capturing = false
    candidates, index = {}, 0
    local seen = {}
    for _, call in ipairs(S.calls) do
        local newArgs, total = { n = call.args.n }, 0
        local texts = {}
        for i = 1, call.args.n do
            local value, count = replaceSpeed(call.args[i], 0)
            newArgs[i] = value
            total = total + count
            texts[i] = describe(call.args[i], 0)
        end
        local path = pathOf(call.remote)
        local text = table.concat(texts, ", ")
        local key = path .. "|" .. text
        if not seen[key] then
            seen[key] = true
            print(string.format("[speed3x] captured %s:%s(%s)", path, call.method, text))
            -- Exactly one match, so an unrelated 2 (slot, id) is not rewritten together with it.
            if total == 1 then
                table.insert(candidates, {
                    remote = call.remote, method = call.method, args = newArgs,
                    path = path, text = text,
                    named = string.find(string.lower(path .. text), "speed", 1, true) ~= nil,
                })
            end
        end
    end
    table.sort(candidates, function(a, b) return a.named and not b.named end)
    if #candidates > 0 then
        index = 1
        showCandidate()
    else
        log(string.format("%d call, không call nào chứa đúng một giá trị 2. Xem console.", #S.calls))
    end
end

local function startCapture()
    if not ensureHook() then
        log("Executor thiếu hookmetamethod/getnamecallmethod/checkcaller.")
        return
    end
    token = token + 1
    local mine = token
    S.calls = {}
    S.capturing = true
    log("Đang bắt " .. CAPTURE_SECONDS .. "s: bấm nút tốc độ của game cho tới khi về 2x.")
    task.delay(CAPTURE_SECONDS, function()
        if mine == token then finishCapture() end
    end)
end

local function sendTarget()
    local c = candidates[index]
    if not c then
        log("Chưa có remote. Bấm BẮT trước.")
        return
    end
    if not c.remote.Parent then
        log("Remote không còn tồn tại, bắt lại.")
        return
    end
    task.spawn(function()
        local good, result = pcall(function()
            if c.method == "InvokeServer" then
                return c.remote:InvokeServer(table.unpack(c.args, 1, c.args.n))
            end
            c.remote:FireServer(table.unpack(c.args, 1, c.args.n))
        end)
        if not good then
            log("Lỗi: " .. tostring(result))
        elseif c.method == "InvokeServer" then
            log("Server trả về: " .. describe(result, 0))
        else
            log("Đã gửi " .. TARGET .. "x. Tự kiểm tra tốc độ trận đấu.")
        end
    end)
end

local function nextCandidate()
    if #candidates == 0 then
        log("Không có ứng viên.")
        return
    end
    index = index % #candidates + 1
    showCandidate()
end

local function restoreLocal()
    for _, entry in ipairs(changed) do
        pcall(function()
            if entry.attribute then
                entry.inst:SetAttribute(entry.attribute, CURRENT)
            else
                entry.inst.Value = CURRENT
            end
        end)
    end
    changed = {}
end

local function patchInstance(inst)
    for name, value in pairs(inst:GetAttributes()) do
        if value == CURRENT and string.find(string.lower(name), "speed", 1, true) then
            inst:SetAttribute(name, TARGET)
            table.insert(changed, { inst = inst, attribute = name })
            log("attr " .. pathOf(inst) .. " @" .. name)
        end
    end
    if (inst:IsA("NumberValue") or inst:IsA("IntValue")) and inst.Value == CURRENT
        and string.find(string.lower(inst.Name), "speed", 1, true) then
        inst.Value = TARGET
        table.insert(changed, { inst = inst })
        log("value " .. pathOf(inst))
    end
end

local function toggleLocal()
    if #changed > 0 then
        restoreLocal()
        log("Đã khôi phục giá trị local.")
        return
    end
    for _, root in ipairs({ player, ReplicatedStorage, workspace }) do
        pcall(patchInstance, root)
        for _, inst in ipairs(root:GetDescendants()) do
            pcall(patchInstance, inst)
        end
    end
    log("Đã đổi " .. #changed .. " giá trị speed local từ 2 sang 3.")
end

local function copyLog()
    if not setclipboard then
        log("Executor không có setclipboard.")
        return
    end
    local lines = { "PlaceId=" .. game.PlaceId .. " PlaceVersion=" .. game.PlaceVersion }
    for _, line in ipairs(history) do table.insert(lines, line) end
    for _, call in ipairs(S.calls) do
        local texts = {}
        for i = 1, call.args.n do texts[i] = describe(call.args[i], 0) end
        table.insert(lines, pathOf(call.remote) .. ":" .. call.method .. "(" .. table.concat(texts, ", ") .. ")")
    end
    setclipboard(table.concat(lines, "\n"))
    log("Đã copy log.")
end

local function close()
    token = token + 1
    S.capturing = false -- the hook stays installed as a pass-through
    restoreLocal()
    gui:Destroy()
    S.close = nil
end
S.close = close

local function button(label, column, row, action)
    local b = Instance.new("TextButton")
    b.Size = UDim2.new(0, 82, 0, 30)
    b.Position = UDim2.new(0, 4 + column * 85, 0, 4 + row * 34)
    b.BackgroundColor3 = Color3.fromRGB(60, 80, 160)
    b.TextColor3 = Color3.new(1, 1, 1)
    b.Font = Enum.Font.GothamBold
    b.TextSize = 12
    b.Text = label
    b.Parent = panel
    b.Activated:Connect(action)
end

button("BẮT", 0, 0, startCapture)
button("GỬI 3x", 1, 0, sendTarget)
button("KHÁC", 2, 0, nextCandidate)
button("LOCAL 3x", 0, 1, toggleLocal)
button("COPY LOG", 1, 1, copyLog)
button("ĐÓNG", 2, 1, close)

log("Sẵn sàng. PlaceId=" .. game.PlaceId)
