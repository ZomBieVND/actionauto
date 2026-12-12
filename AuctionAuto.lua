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

local function make(class, parent, x, y, w, h, text)
    local obj = Instance.new(class)
    obj.Position = UDim2.new(0, x, 0, y)
    obj.Size = UDim2.new(0, w, 0, h)
    obj.BackgroundColor3 = Color3.fromRGB(45, 55, 95)
    obj.BorderSizePixel = 0
    if text then
        obj.Text = text
        obj.TextColor3 = Color3.new(1, 1, 1)
        obj.Font = Enum.Font.GothamBold
        obj.TextSize = 12
        obj.TextWrapped = true
    end
    obj.Parent = parent
    return obj
end

local panel = make("Frame", gui, 0, 0, 240, 256)
panel.Position = UDim2.new(1, -250, 0.25, 0)
panel.BackgroundColor3 = Color3.fromRGB(22, 22, 32)
panel.Active = true
panel.Draggable = true

local mini = make("TextButton", gui, 0, 0, 50, 36, "3x")
mini.Visible = false
mini.Active = true
mini.Draggable = true

make("TextLabel", panel, 4, 4, 164, 26, "TỐC ĐỘ 3x")
local hideButton = make("TextButton", panel, 172, 4, 30, 26, "—")
local closeButton = make("TextButton", panel, 206, 4, 30, 26, "X")
local mainButton = make("TextButton", panel, 4, 34, 232, 42, "BẬT 3x")
mainButton.BackgroundColor3 = Color3.fromRGB(40, 140, 70)
local nextButton = make("TextButton", panel, 4, 80, 114, 30, "REMOTE KHÁC")
local againButton = make("TextButton", panel, 122, 80, 114, 30, "BẮT LẠI")
local localButton = make("TextButton", panel, 4, 114, 114, 30, "CÁCH 2 (LOCAL)")
local copyButton = make("TextButton", panel, 122, 114, 114, 30, "COPY LOG")

local output = make("TextLabel", panel, 4, 148, 232, 104, "")
output.BackgroundTransparency = 1
output.Font = Enum.Font.Code
output.TextSize = 11
output.TextXAlignment = Enum.TextXAlignment.Left
output.TextYAlignment = Enum.TextYAlignment.Bottom
output.ClipsDescendants = true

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
        log("Executor thiếu hookmetamethod/getnamecallmethod/checkcaller. Thử CÁCH 2.")
        return
    end
    token = token + 1
    local mine = token
    S.calls = {}
    S.capturing = true
    log("Bấm nút tốc độ của game cho tới khi về lại 2x.")
    task.spawn(function()
        for left = CAPTURE_SECONDS, 1, -1 do
            if mine ~= token then return end
            mainButton.Text = "BẤM NÚT 2x CỦA GAME (" .. left .. ")"
            task.wait(1)
        end
        if mine == token then
            finishCapture()
            mainButton.Text = #candidates > 0 and "GỬI 3x" or "THỬ LẠI"
        end
    end)
end

local function sendTarget()
    local c = candidates[index]
    if not c then
        log("Chưa có remote. Bấm BẮT LẠI.")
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

mainButton.Activated:Connect(function()
    if S.capturing then return end
    if candidates[index] then sendTarget() else startCapture() end
end)
againButton.Activated:Connect(startCapture)
nextButton.Activated:Connect(nextCandidate)
localButton.Activated:Connect(toggleLocal)
copyButton.Activated:Connect(copyLog)
closeButton.Activated:Connect(close)
hideButton.Activated:Connect(function()
    mini.Position = panel.Position
    panel.Visible = false
    mini.Visible = true
end)
mini.Activated:Connect(function()
    panel.Position = mini.Position
    mini.Visible = false
    panel.Visible = true
end)

log("Vào raid rồi bấm BẬT 3x.")
