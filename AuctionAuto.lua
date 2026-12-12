-- speed3x.lua (Luau, executor)
local CONFIG = {
    -- Source: capture log from your client, 2026-12-12:
    -- ReplicatedStorage.Remotes.Setting:FireServer("speed", 2)
    REMOTE_FOLDER = "Remotes",
    REMOTE_NAME = "Setting",
    SETTING = "speed",
    NORMAL = 2,
    TARGET = 3,
}
local MAX_PATCHES = 50

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local player = Players.LocalPlayer

local env = (getgenv and getgenv()) or _G
env.SPEED3X = env.SPEED3X or {}
local S = env.SPEED3X
if S.close then S.close() end
S.capturing = false -- leaves an older capture hook inert

local changed, history = {}, {}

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

local panel = make("Frame", gui, 0, 0, 230, 220)
panel.Position = UDim2.new(1, -240, 0.28, 0)
panel.BackgroundColor3 = Color3.fromRGB(22, 22, 32)
panel.Active = true
panel.Draggable = true

local mini = make("TextButton", gui, 0, 0, 50, 36, "3x")
mini.Visible = false
mini.Active = true
mini.Draggable = true

make("TextLabel", panel, 4, 4, 154, 26, "TỐC ĐỘ")
local hideButton = make("TextButton", panel, 162, 4, 30, 26, "—")
local closeButton = make("TextButton", panel, 196, 4, 30, 26, "X")
local oneButton = make("TextButton", panel, 4, 34, 71, 36, "1x")
local twoButton = make("TextButton", panel, 79, 34, 72, 36, "2x")
local threeButton = make("TextButton", panel, 155, 34, 71, 36, "3x")
threeButton.BackgroundColor3 = Color3.fromRGB(40, 140, 70)
local clientButton = make("TextButton", panel, 4, 74, 109, 30, "3x CLIENT")
local copyButton = make("TextButton", panel, 117, 74, 109, 30, "COPY LOG")

local output = make("TextLabel", panel, 4, 108, 222, 108, "")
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
    output.Text = table.concat(history, "\n", math.max(1, #history - 5), #history)
end

local function describe(value, depth)
    local kind = typeof(value)
    if kind == "string" then return string.format("%q", value) end
    if kind ~= "table" or depth >= 3 then return tostring(value) end
    local parts = {}
    for k, v in pairs(value) do
        table.insert(parts, tostring(k) .. "=" .. describe(v, depth + 1))
        if #parts >= 20 then break end
    end
    return "{" .. table.concat(parts, ", ") .. "}"
end

local function send(value)
    local folder = ReplicatedStorage:FindFirstChild(CONFIG.REMOTE_FOLDER)
    local remote = folder and folder:FindFirstChild(CONFIG.REMOTE_NAME)
    if not (remote and remote:IsA("RemoteEvent")) then
        log("Không thấy Remotes.Setting. Sai game hoặc game đã đổi.")
        return
    end
    -- Listen briefly for any server reply that mentions the setting.
    local connections, heard = {}, 0
    for _, event in ipairs(folder:GetChildren()) do
        if event:IsA("RemoteEvent") then
            table.insert(connections, event.OnClientEvent:Connect(function(...)
                local text = describe({ ... }, 0)
                if heard < 3 and string.find(string.lower(text), CONFIG.SETTING, 1, true) then
                    heard = heard + 1
                    log("Server " .. event.Name .. ": " .. string.sub(text, 1, 200))
                end
            end))
        end
    end
    remote:FireServer(CONFIG.SETTING, value)
    log("Đã gửi speed=" .. value .. " (chưa chắc server nhận).")
    task.delay(3, function()
        for _, connection in ipairs(connections) do connection:Disconnect() end
        if heard == 0 then log("Không thấy phản hồi nào có chữ speed.") end
    end)
end

local function restoreClient()
    for _, entry in ipairs(changed) do
        pcall(function()
            if rawget(entry.t, entry.k) == CONFIG.TARGET then
                rawset(entry.t, entry.k, CONFIG.NORMAL)
            end
        end)
    end
    changed = {}
end

local function toggleClient()
    if #changed > 0 then
        restoreClient()
        clientButton.Text = "3x CLIENT"
        log("Đã khôi phục client.")
        return
    end
    if not getgc then
        log("Executor không có getgc.")
        return
    end
    local names = {}
    for _, t in ipairs(getgc(true)) do
        if #changed >= MAX_PATCHES then break end
        if type(t) == "table" and not (table.isfrozen and table.isfrozen(t)) then
            pcall(function()
                local keys = {}
                for k, v in next, t do
                    if type(k) == "string" and v == CONFIG.NORMAL
                        and string.find(string.lower(k), CONFIG.SETTING, 1, true) then
                        table.insert(keys, k)
                    end
                end
                for _, k in ipairs(keys) do
                    rawset(t, k, CONFIG.TARGET)
                    table.insert(changed, { t = t, k = k })
                    names[k] = (names[k] or 0) + 1
                end
            end)
        end
    end
    if #changed == 0 then
        log("Không có bảng nào giữ speed = 2.")
        return
    end
    clientButton.Text = "TẮT CLIENT"
    local parts = {}
    for k, count in pairs(names) do table.insert(parts, k .. " x" .. count) end
    log("Đã sửa client: " .. table.concat(parts, ", "))
end

local function copyLog()
    if not setclipboard then
        log("Executor không có setclipboard.")
        return
    end
    setclipboard("PlaceId=" .. game.PlaceId .. " PlaceVersion=" .. game.PlaceVersion
        .. "\n" .. table.concat(history, "\n"))
    log("Đã copy log.")
end

local function close()
    restoreClient()
    gui:Destroy()
    S.close = nil
end
S.close = close

oneButton.Activated:Connect(function() send(1) end)
twoButton.Activated:Connect(function() send(CONFIG.NORMAL) end)
threeButton.Activated:Connect(function() send(CONFIG.TARGET) end)
clientButton.Activated:Connect(toggleClient)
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

log("Sẵn sàng. Thử 1x trước, rồi 3x.")
