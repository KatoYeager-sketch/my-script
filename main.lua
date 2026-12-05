Commit changes local ENV = (getgenv and getgenv()) or shared
if ENV.BF_Monitor and type(ENV.BF_Monitor.Destroy) == "function" then
    pcall(ENV.BF_Monitor.Destroy)
end
ENV.BF_Monitor = nil

local CONFIG = {
    FPS_MODES        = { LOW = 30, SUPER = 15 },
    DEFAULT_FPS_MODE = "DEFAULT",
    DEFAULT_CUSTOM   = 45,
    CUSTOM_MIN       = 5,
    CUSTOM_MAX       = 240,
    RESTORE_FPS      = 60,
    FPS_SAMPLE       = 0.5,

    RAM_LEVELS    = { L1 = 1800, L2 = 2400, L3 = 3200 },
    DEFAULT_LEVEL = "L3",

    CLEAN = { WINDOW = 8, MAX_WINDOW = 30, COOLDOWN = 30 },

    LOW = {
        BUDGET = 500,
        FAINT = 0.3,
        FAINT_RADIUS = 150,
        INCLUDE_PLAYERS = true,
        INCLUDE_SELF = false,
        ENFORCE_SECONDS = 10,
    },
}

local USE_EXTERNAL_RAM = false

local Players          = game:GetService("Players")
local RunService       = game:GetService("RunService")
local Stats            = game:GetService("Stats")
local HttpService      = game:GetService("HttpService")
local UserInputService = game:GetService("UserInputService")
local GuiService       = game:GetService("GuiService")
local Lighting         = game:GetService("Lighting")
local CoreGui          = game:GetService("CoreGui")

if not game:IsLoaded() then game.Loaded:Wait() end
local LocalPlayer = Players.LocalPlayer
while not LocalPlayer do task.wait(0.2); LocalPlayer = Players.LocalPlayer end

local alive = true
local connections = {}
local function track(c) connections[#connections + 1] = c; return c end

local HAS_FPSCAP = (typeof(setfpscap) == "function")

if not ENV.BF_OrigFps then
    local ok, v = pcall(function() return getfpscap() end)
    ENV.BF_OrigFps = (ok and tonumber(v) and tonumber(v) > 0) and tonumber(v) or CONFIG.RESTORE_FPS
end

local function copyLevels()
    return { L1 = CONFIG.RAM_LEVELS.L1, L2 = CONFIG.RAM_LEVELS.L2, L3 = CONFIG.RAM_LEVELS.L3 }
end

local State = {
    enabled = true,
    render3d = true,
    lowGfx = true,
    level = CONFIG.DEFAULT_LEVEL,
    fpsMode = CONFIG.DEFAULT_FPS_MODE,
    customFps = CONFIG.DEFAULT_CUSTOM,
    levels = copyLevels(),
    counts = { L1 = 0, L2 = 0, L3 = 0 },
    freed = { L1 = 0, L2 = 0, L3 = 0 },
    lastClean = {},
    uiHidden = false,
    fps = 0,
    overSince = nil,
    stripped = 0,
    faint = 0,
    parts = 0,
    pending = 0,
}

local Clean = { active = false, level = nil, base = 0, gain = 0, before = 0, start = 0, nextAllowed = 0 }

local LowGfx = {
    queue = {}, head = 1, tail = 0, active = false,
}
local Mods = {}
local Missing = {}
local Done = {}
local Counted = {}

local EFFECT = {
    ParticleEmitter = true, Trail = true, Beam = true, Smoke = true, Fire = true,
    Sparkles = true, PointLight = true, SpotLight = true, SurfaceLight = true, Highlight = true,
}
local STRIP = {
    Decal = { "Transparency", 1 },
    Texture = { "Transparency", 1 },
    Shirt = { "ShirtTemplate", "" },
    Pants = { "PantsTemplate", "" },
    ShirtGraphic = { "Graphic", "" },
    SurfaceAppearance = { "Parent", nil },
}

local function isShaderObject(inst)
    local p = inst
    for _ = 1, 3 do
        if not p then return false end
        if p.Name:sub(1, 4) == "BFS_" or p.Name:sub(1, 5) == "KATO_" then return true end
        p = p.Parent
    end
    return false
end

local function setFpsCap(n)
    if HAS_FPSCAP then pcall(setfpscap, n) end
end

local function targetFps()
    if State.fpsMode == "DEFAULT" then return ENV.BF_OrigFps end
    if State.fpsMode == "CUSTOM" then return State.customFps end
    return CONFIG.FPS_MODES[State.fpsMode]
end

local function applyFps()
    setFpsCap(State.enabled and targetFps() or ENV.BF_OrigFps)
end

local function setFpsMode(mode)
    State.fpsMode = mode
    applyFps()
end

local function setRender3D(v)
    State.render3d = v and true or false
    pcall(function() RunService:Set3dRenderingEnabled(State.render3d) end)
end

local function readStatsRam()
    local ok, v = pcall(function() return Stats:GetTotalMemoryUsageMb() end)
    return ok and tonumber(v) or 0
end

local function readExternalRam()
    local f = ENV.BF_ProcessRamReader
    if type(f) ~= "function" then return nil end
    local ok, v = pcall(f)
    return ok and tonumber(v) or nil
end

local function currentRam()
    local statsRam = readStatsRam()
    local extRam = readExternalRam()
    return (USE_EXTERNAL_RAM and extRam) or statsRam, extRam
end

local function readProp(obj, name)
    local ok, v = pcall(function() return obj[name] end)
    if ok then return true, v, false end
    if type(gethiddenproperty) == "function" then
        local ok2, v2 = pcall(gethiddenproperty, obj, name)
        if ok2 then return true, v2, true end
    end
    return false
end

local function writeProp(obj, name, value, hidden)
    if hidden then
        if type(sethiddenproperty) == "function" then pcall(sethiddenproperty, obj, name, value) end
    elseif not pcall(function() obj[name] = value end) and type(sethiddenproperty) == "function" then
        pcall(sethiddenproperty, obj, name, value)
    end
end

local function same(a, b)
    if a == b then return true end
    return typeof(a) == "NumberSequence" and typeof(b) == "NumberSequence" and tostring(a) == tostring(b)
end

local function setProp(obj, name, value)
    local ok, current, hidden = readProp(obj, name)
    if not ok then return end
    local props = Mods[obj]
    if not props then
        props = {}
        Mods[obj] = props
    end
    local rec = props[name]
    if not rec then
        rec = { orig = current, hidden = hidden }
        props[name] = rec
    elseif not same(current, rec.set) then
        rec.orig = current
    end
    writeProp(obj, name, value, rec.hidden)
    local okAfter, after = readProp(obj, name)
    if okAfter then rec.set = after else rec.set = value end
end

local function restoreAllMods()
    for obj, props in pairs(Mods) do
        for name, rec in pairs(props) do
            local ok, current = readProp(obj, name)
            if ok and same(current, rec.set) then
                if name ~= "Parent" or (rec.orig and rec.orig:IsDescendantOf(game)) then
                    writeProp(obj, name, rec.orig, rec.hidden)
                end
            end
        end
    end
    Mods, Missing, Done, Counted = {}, {}, {}, {}
end

local function pruneMods()
    local nextMissing = {}
    for obj, props in pairs(Mods) do
        if typeof(obj) == "Instance" and obj ~= game and not obj.Parent and not props.Parent then
            if Missing[obj] then
                Mods[obj], Done[obj], Counted[obj] = nil, nil, nil
            else
                nextMissing[obj] = true
            end
        end
    end
    Missing = nextMissing
end

local function renderingSettings()
    local ok, s = pcall(function() return settings().Rendering end)
    if ok then return s end
    return nil
end

local function muteLightingChild(e)
    if isShaderObject(e) then return end
    if e:IsA("PostEffect") then
        setProp(e, "Enabled", false)
    elseif e:IsA("Atmosphere") then
        setProp(e, "Density", 0)
        setProp(e, "Haze", 0)
        setProp(e, "Glare", 0)
    end
end

local function applyLowEnv()
    setProp(Lighting, "GlobalShadows", false)
    setProp(Lighting, "EnvironmentDiffuseScale", 0)
    setProp(Lighting, "EnvironmentSpecularScale", 0)

    for _, e in ipairs(Lighting:GetChildren()) do
        pcall(muteLightingChild, e)
    end

    local terrain = workspace:FindFirstChildOfClass("Terrain")
    if terrain then
        setProp(terrain, "WaterWaveSize", 0)
        setProp(terrain, "WaterWaveSpeed", 0)
        setProp(terrain, "WaterReflectance", 0)
        setProp(terrain, "Decoration", false)
    end

    local rs = renderingSettings()
    if rs then
        setProp(rs, "QualityLevel", Enum.QualityLevel.Level01)
        setProp(rs, "MeshPartDetailLevel", Enum.MeshPartDetailLevel.Level04)
    end
end

local function charModel(inst)
    local p = inst.Parent
    while p and p ~= workspace do
        if p:IsA("Model") and p:FindFirstChildOfClass("Humanoid") then return p end
        p = p.Parent
    end
    return nil
end

local function skipObject(inst)
    if not CONFIG.LOW.INCLUDE_SELF then
        local c = LocalPlayer.Character
        if c and inst:IsDescendantOf(c) then return true end
    end
    if not CONFIG.LOW.INCLUDE_PLAYERS then
        local m = charModel(inst)
        if m and Players:GetPlayerFromCharacter(m) then return true end
    end
    return false
end

local function fadeSeq(seq, k)
    local pts = {}
    for _, kp in ipairs(seq.Keypoints) do
        pts[#pts + 1] = NumberSequenceKeypoint.new(kp.Time, 1 - (1 - kp.Value) * k)
    end
    return NumberSequence.new(pts)
end

local function fade(inst)
    local k = CONFIG.LOW.FAINT
    local cls = inst.ClassName
    if cls == "ParticleEmitter" then
        setProp(inst, "Transparency", fadeSeq(inst.Transparency, k))
        setProp(inst, "Rate", inst.Rate * k)
        setProp(inst, "LightEmission", 0)
    elseif cls == "Beam" or cls == "Trail" then
        setProp(inst, "Transparency", fadeSeq(inst.Transparency, k))
        setProp(inst, "LightEmission", 0)
    elseif cls == "Smoke" then
        setProp(inst, "Opacity", inst.Opacity * k)
    elseif cls == "Fire" then
        setProp(inst, "Size", math.max(2, inst.Size * 0.5))
    elseif cls == "Sparkles" then
        setProp(inst, "Enabled", false)
    elseif cls == "Highlight" then
        setProp(inst, "FillTransparency", 1 - (1 - inst.FillTransparency) * k)
        setProp(inst, "OutlineTransparency", 1 - (1 - inst.OutlineTransparency) * k)
    else
        setProp(inst, "Brightness", inst.Brightness * 0.25)
        setProp(inst, "Range", inst.Range * 0.5)
    end
end

local function hideEffect(inst)
    local cls = inst.ClassName
    if cls == "ParticleEmitter" or cls == "Beam" or cls == "Trail" then
        setProp(inst, "Transparency", NumberSequence.new(1))
    elseif cls == "Smoke" then
        setProp(inst, "Opacity", 0)
    elseif cls == "Fire" or cls == "Sparkles" then
        setProp(inst, "Enabled", false)
    elseif cls == "Highlight" then
        setProp(inst, "FillTransparency", 1)
        setProp(inst, "OutlineTransparency", 1)
    else
        setProp(inst, "Brightness", 0)
    end
end

local function effectPosition(inst)
    local par = inst.Parent
    if par then
        if par:IsA("BasePart") then return par.Position end
        if par:IsA("Attachment") then return par.WorldPosition end
    end
    if inst:IsA("Beam") or inst:IsA("Trail") then
        local a = inst.Attachment0
        if a then return a.WorldPosition end
    end
    return nil
end

local function nearPlayer(inst)
    local char = LocalPlayer.Character
    local root = char and char:FindFirstChild("HumanoidRootPart")
    if not root then return true end
    local pos = effectPosition(inst)
    if not pos then return false end
    return (pos - root.Position).Magnitude <= CONFIG.LOW.FAINT_RADIUS
end

local function reduce(inst)
    if not LowGfx.active or isShaderObject(inst) then return end
    local cls = inst.ClassName
    if EFFECT[cls] then
        if Done[inst] then return end
        Done[inst] = true
        hideEffect(inst)
        State.stripped += 1
        return
    end
    local rule = STRIP[cls]
    if rule then
        if skipObject(inst) then return end
        if not Done[inst] then
            Done[inst] = true
            State.stripped += 1
        end
        setProp(inst, rule[1], rule[2])
        return
    end
    if inst:IsA("BasePart") and not inst:IsA("Terrain") then
        if skipObject(inst) then return end
        if inst.Material ~= Enum.Material.SmoothPlastic then setProp(inst, "Material", Enum.Material.SmoothPlastic) end
        if inst.Reflectance ~= 0 then setProp(inst, "Reflectance", 0) end
        if inst.CastShadow then setProp(inst, "CastShadow", false) end
        if inst:IsA("MeshPart") and inst.TextureID ~= "" then setProp(inst, "TextureID", "") end
        if inst.Transparency < 1 and inst:FindFirstAncestorOfClass("Accessory") and charModel(inst) then
            setProp(inst, "Transparency", 1)
        end
        if not Counted[inst] then
            Counted[inst] = true
            State.parts += 1
        end
    end
end

local function push(inst)
    LowGfx.tail += 1
    LowGfx.queue[LowGfx.tail] = inst
end

local function clearQueue()
    LowGfx.queue, LowGfx.head, LowGfx.tail = {}, 1, 0
    State.pending = 0
end

local function sweep()
    clearQueue()
    for _, inst in ipairs(workspace:GetDescendants()) do
        push(inst)
    end
end

local function processQueue()
    local q, n = LowGfx.queue, 0
    while n < CONFIG.LOW.BUDGET and LowGfx.head <= LowGfx.tail do
        local inst = q[LowGfx.head]
        q[LowGfx.head] = nil
        LowGfx.head += 1
        n += 1
        if inst and inst.Parent then pcall(reduce, inst) end
    end
    if LowGfx.head > LowGfx.tail then
        LowGfx.head, LowGfx.tail = 1, 0
    end
    State.pending = math.max(0, LowGfx.tail - LowGfx.head + 1)
end

local function onAdded(inst)
    if not LowGfx.active or isShaderObject(inst) then return end
    if EFFECT[inst.ClassName] then
        if Done[inst] then return end
        Done[inst] = true
        if nearPlayer(inst) then
            fade(inst)
            State.faint += 1
        else
            hideEffect(inst)
            State.stripped += 1
        end
    else
        push(inst)
    end
end

local function startClean(ram)
    local key = State.level
    Clean.active = true
    Clean.level = key
    Clean.base = ram
    Clean.gain = 0
    Clean.before = State.freed[key]
    Clean.start = tick()
    State.counts[key] += 1
    State.lastClean[key] = os.date("%H:%M:%S")
    sweep()
end

local function updateClean(ram)
    if not Clean.active then return end
    Clean.gain = math.max(Clean.gain, Clean.base - ram)
    State.freed[Clean.level] = Clean.before + Clean.gain
    local elapsed = tick() - Clean.start
    if (elapsed >= CONFIG.CLEAN.WINDOW and State.pending == 0) or elapsed >= CONFIG.CLEAN.MAX_WINDOW then
        Clean.active = false
        Clean.nextAllowed = tick() + CONFIG.CLEAN.COOLDOWN
    end
end

local function startLow()
    if LowGfx.active then return end
    LowGfx.active = true
    applyLowEnv()
    sweep()
end

local function stopLow()
    LowGfx.active = false
    clearQueue()
    restoreAllMods()
    State.stripped, State.faint, State.parts = 0, 0, 0
end

local function setLowGfx(on)
    State.lowGfx = on and true or false
    if State.lowGfx and State.enabled then
        startLow()
    else
        Clean.active = false
        stopLow()
    end
end

local function applyEnabled(on)
    State.enabled = on and true or false
    if State.enabled then
        applyFps()
        if State.lowGfx then startLow() end
    else
        applyFps()
        setRender3D(true)
        State.overSince = nil
        Clean.active = false
        stopLow()
    end
end

local gui

local function destroy()
    if not alive then return end
    alive = false
    for _, c in ipairs(connections) do pcall(function() c:Disconnect() end) end
    table.clear(connections)
    Clean.active = false
    pcall(stopLow)
    setRender3D(true)
    setFpsCap(ENV.BF_OrigFps)
    if gui then pcall(function() gui:Destroy() end) end
    ENV.BF_Monitor = nil
end

local function onExit()
    destroy()
end

ENV.BF_Monitor = { Destroy = destroy, State = State }

track(workspace.DescendantAdded:Connect(function(inst)
    pcall(onAdded, inst)
end))

track(Lighting.ChildAdded:Connect(function(e)
    if LowGfx.active then task.defer(function()
        if LowGfx.active then pcall(muteLightingChild, e) end
    end) end
end))

do
    local frames, last = 0, tick()
    track(RunService.Heartbeat:Connect(function()
        frames += 1
        local now = tick()
        if now - last >= CONFIG.FPS_SAMPLE then
            State.fps = frames / (now - last)
            frames, last = 0, now
        end
        if LowGfx.active then processQueue() end
    end))
end

pcall(function()
    track(Players.PlayerRemoving:Connect(function(p)
        if p == LocalPlayer then onExit() end
    end))
end)

pcall(function()
    track(LocalPlayer.AncestryChanged:Connect(function(_, parent)
        if not parent then onExit() end
    end))
end)

pcall(function()
    track(LocalPlayer.OnTeleport:Connect(function(state)
        if state == Enum.TeleportState.Started or state == Enum.TeleportState.InProgress then
            onExit()
        end
    end))
end)

pcall(function()
    track(game.Close:Connect(onExit))
end)

pcall(function()
    track(GuiService.ErrorMessageChanged:Connect(function(msg)
        if tostring(msg) ~= "" then onExit() end
    end))
end)

pcall(function()
    track(game:GetService("NetworkClient").ChildRemoved:Connect(onExit))
end)

task.spawn(function()
    pcall(function()
        local overlay = CoreGui:WaitForChild("RobloxPromptGui", 5):WaitForChild("promptOverlay", 5)
        if not alive then return end
        track(overlay.ChildAdded:Connect(function(child)
            if child.Name == "ErrorPrompt" then onExit() end
        end))
    end)
end)

local C = {
    bg = Color3.fromRGB(18, 19, 26), bar = Color3.fromRGB(28, 30, 40),
    btn = Color3.fromRGB(44, 48, 64), on = Color3.fromRGB(34, 120, 76),
    off = Color3.fromRGB(150, 50, 56), sel = Color3.fromRGB(52, 96, 190),
    text = Color3.fromRGB(230, 232, 240), dim = Color3.fromRGB(160, 165, 185),
}
local FONT = Enum.Font.SourceSansSemibold
local PANEL_W, PANEL_H = 590, 340
local START_POS = UDim2.fromOffset(60, 40)
local MINI_POS = UDim2.fromOffset(8, 64)

local function new(class, props, parent)
    local o = Instance.new(class)
    for k, v in pairs(props) do o[k] = v end
    o.Parent = parent
    return o
end

gui = Instance.new("ScreenGui")
gui.Name = "BFM_" .. HttpService:GenerateGUID(false):sub(1, 6)
gui.ResetOnSpawn = false
gui.IgnoreGuiInset = true
gui.DisplayOrder = 1000
gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling

do
    pcall(function() if syn and syn.protect_gui then syn.protect_gui(gui) end end)
    local mounted = false
    if type(gethui) == "function" then
        mounted = pcall(function() gui.Parent = gethui() end) and gui.Parent ~= nil
    end
    if not mounted then
        mounted = pcall(function() gui.Parent = CoreGui end) and gui.Parent ~= nil
    end
    if not mounted then gui.Parent = LocalPlayer:WaitForChild("PlayerGui") end
end

local function isPointer(t)
    return t == Enum.UserInputType.Touch or t == Enum.UserInputType.MouseButton1
end

local function place(target, x, y)
    local screen = gui.AbsoluteSize
    local s = target:FindFirstChildOfClass("UIScale")
    local k = s and s.Scale or 1
    if screen.X > 0 and screen.Y > 0 then
        x = math.clamp(x, 0, math.max(0, screen.X - target.Size.X.Offset * k))
        y = math.clamp(y, 0, math.max(0, screen.Y - target.Size.Y.Offset * k))
    end
    target.Position = UDim2.fromOffset(x, y)
end

local function makeDraggable(handle, target, onTap)
    local active, dragStart, startPos, moved = nil, nil, nil, false
    local function mine(i, mouseType)
        if i == active then return true end
        return active.UserInputType == Enum.UserInputType.MouseButton1 and i.UserInputType == mouseType
    end
    track(handle.InputBegan:Connect(function(i)
        if not isPointer(i.UserInputType) then return end
        active, dragStart, startPos, moved = i, i.Position, target.Position, false
    end))
    track(UserInputService.InputChanged:Connect(function(i)
        if not active or not mine(i, Enum.UserInputType.MouseMovement) then return end
        local dx, dy = i.Position.X - dragStart.X, i.Position.Y - dragStart.Y
        if not moved and math.abs(dx) + math.abs(dy) < 10 then return end
        moved = true
        place(target, startPos.X.Offset + dx, startPos.Y.Offset + dy)
    end))
    track(UserInputService.InputEnded:Connect(function(i)
        if not active or not mine(i, Enum.UserInputType.MouseButton1) then return end
        active = nil
        if onTap and not moved then pcall(onTap) end
    end))
end

local function onClick(b, scroller, fn)
    local startY
    if scroller then
        track(b.InputBegan:Connect(function(i)
            if isPointer(i.UserInputType) then startY = scroller.CanvasPosition.Y end
        end))
    end
    track(b.Activated:Connect(function()
        if startY and math.abs(scroller.CanvasPosition.Y - startY) > 6 then return end
        pcall(fn)
    end))
end

local main = new("TextButton", {
    Name = "Main", Size = UDim2.fromOffset(PANEL_W, PANEL_H), Position = START_POS,
    BackgroundColor3 = C.bg, BorderSizePixel = 0, Text = "", AutoButtonColor = false, Active = true,
}, gui)
new("UICorner", { CornerRadius = UDim.new(0, 8) }, main)
new("UIStroke", { Color = Color3.fromRGB(70, 74, 96), Thickness = 1 }, main)
local mainScale = new("UIScale", { Scale = 1 }, main)

local titleBar = new("TextButton", {
    Size = UDim2.new(1, 0, 0, 36), BackgroundColor3 = C.bar, BorderSizePixel = 0,
    Font = FONT, TextSize = 17, TextColor3 = C.text, AutoButtonColor = false,
    Text = "  KATO MONITOR AFK  (kéo để di chuyển)", TextXAlignment = Enum.TextXAlignment.Left,
}, main)
new("UICorner", { CornerRadius = UDim.new(0, 8) }, titleBar)

local function column(x, w)
    return new("ScrollingFrame", {
        Position = UDim2.fromOffset(x, 42), Size = UDim2.fromOffset(w, PANEL_H - 50),
        BackgroundTransparency = 1, BorderSizePixel = 0, Active = true,
        ScrollBarThickness = 6, ScrollBarImageColor3 = Color3.fromRGB(118, 132, 174),
        CanvasSize = UDim2.fromOffset(0, 0), AutomaticCanvasSize = Enum.AutomaticSize.Y,
        ScrollingDirection = Enum.ScrollingDirection.Y,
    }, main)
end
local left = column(8, 298)
local right = column(314, PANEL_W - 322)

local function label(y, h, text, color)
    return new("TextLabel", {
        Position = UDim2.fromOffset(2, y), Size = UDim2.fromOffset(284, h),
        BackgroundTransparency = 1, Font = FONT, TextSize = 15,
        RichText = true, TextColor3 = color or C.text, TextXAlignment = Enum.TextXAlignment.Left,
        TextYAlignment = Enum.TextYAlignment.Center, Text = text,
    }, left)
end

local info = new("TextLabel", {
    Size = UDim2.new(1, -10, 0, 0), AutomaticSize = Enum.AutomaticSize.Y,
    BackgroundTransparency = 1, Font = FONT, TextSize = 15, RichText = true, TextWrapped = true,
    TextColor3 = C.text, TextXAlignment = Enum.TextXAlignment.Left,
    TextYAlignment = Enum.TextYAlignment.Top, Text = "",
}, right)

local function makeButton(text, x, y, w, h, fn)
    local b = new("TextButton", {
        Position = UDim2.fromOffset(x, y), Size = UDim2.fromOffset(w, h),
        BackgroundColor3 = C.btn, BorderSizePixel = 0, Font = FONT, TextSize = 15,
        TextWrapped = true, TextColor3 = C.text, Text = text, AutoButtonColor = true,
    }, left)
    new("UICorner", { CornerRadius = UDim.new(0, 6) }, b)
    onClick(b, left, fn)
    return b
end

local mini
local function setHidden(v)
    State.uiHidden = v
    main.Visible = not v
end
local function actToggle() applyEnabled(not State.enabled) end
local function actRender() setRender3D(not State.render3d) end
local function actLow() setLowGfx(not State.lowGfx) end

local levelBoxes = {}
local fpsBox

local function actReset()
    applyEnabled(false)
    State.level = CONFIG.DEFAULT_LEVEL
    State.fpsMode = CONFIG.DEFAULT_FPS_MODE
    State.customFps = CONFIG.DEFAULT_CUSTOM
    fpsBox.Text = tostring(State.customFps)
    State.levels = copyLevels()
    State.counts = { L1 = 0, L2 = 0, L3 = 0 }
    State.freed = { L1 = 0, L2 = 0, L3 = 0 }
    State.lastClean = {}
    State.stripped, State.faint, State.parts = 0, 0, 0
    State.lowGfx = true
    Clean.nextAllowed = 0
    for key, box in pairs(levelBoxes) do box.Text = tostring(State.levels[key]) end
    place(main, START_POS.X.Offset, START_POS.Y.Offset)
    place(mini, MINI_POS.X.Offset, MINI_POS.Y.Offset)
    setHidden(false)
    setRender3D(true)
    applyEnabled(true)
end

local btnToggle = makeButton("", 0, 0, 142, 40, actToggle)
makeButton("Ẩn UI", 146, 0, 142, 40, function() setHidden(true) end)
local btnRender = makeButton("", 0, 46, 142, 40, actRender)
local btnLow    = makeButton("", 146, 46, 142, 40, actLow)

label(92, 20, "CHẾ ĐỘ FPS", C.dim)

local fpsButtons = {}
for i, item in ipairs({
    { "DEFAULT", "Mặc định" },
    { "LOW", "Low " .. CONFIG.FPS_MODES.LOW },
    { "SUPER", "Super Low " .. CONFIG.FPS_MODES.SUPER },
    { "CUSTOM", "Tùy chỉnh" },
}) do
    local mode = item[1]
    fpsButtons[mode] = makeButton(item[2], ((i - 1) % 2) * 146, 114 + math.floor((i - 1) / 2) * 46, 142, 40,
        function() setFpsMode(mode) end)
end

label(208, 36, "FPS tùy chỉnh (gõ số):", C.dim)
fpsBox = new("TextBox", {
    Position = UDim2.fromOffset(198, 208), Size = UDim2.fromOffset(90, 36),
    BackgroundColor3 = C.bar, BorderSizePixel = 0, Font = FONT, TextSize = 16,
    TextColor3 = C.text, ClearTextOnFocus = false, Text = tostring(State.customFps),
}, left)
new("UICorner", { CornerRadius = UDim.new(0, 6) }, fpsBox)
track(fpsBox.FocusLost:Connect(function(enterPressed)
    local n = tonumber(fpsBox.Text)
    if n then
        n = math.clamp(math.floor(n), CONFIG.CUSTOM_MIN, CONFIG.CUSTOM_MAX)
        local edited = n ~= State.customFps
        State.customFps = n
        if enterPressed or edited then setFpsMode("CUSTOM") end
    end
    fpsBox.Text = tostring(State.customFps)
end))

label(250, 20, "RAM WARNING  (ngưỡng cảnh báo)", C.dim)

local levelButtons = {}
for i, key in ipairs({ "L1", "L2", "L3" }) do
    local x = (i - 1) * 97
    levelButtons[key] = makeButton(key, x, 272, 94, 40, function()
        if State.level == key then return end
        State.level = key
        State.overSince = nil
        Clean.nextAllowed = 0
    end)
    local box = new("TextBox", {
        Position = UDim2.fromOffset(x, 316), Size = UDim2.fromOffset(94, 36),
        BackgroundColor3 = C.bar, BorderSizePixel = 0, Font = FONT, TextSize = 16,
        TextColor3 = C.text, ClearTextOnFocus = false, Text = tostring(State.levels[key]),
    }, left)
    new("UICorner", { CornerRadius = UDim.new(0, 6) }, box)
    track(box.FocusLost:Connect(function()
        local n = tonumber(box.Text)
        if n then
            State.levels[key] = math.clamp(math.floor(n), 200, 64000)
            State.overSince = nil
        end
        box.Text = tostring(State.levels[key])
    end))
    levelBoxes[key] = box
end

label(356, 20, "chọn ngưỡng cảnh báo", C.dim)
makeButton("RESET cài đặt đã thay đổi", 0, 380, 288, 40, actReset)

mini = new("TextButton", {
    Name = "Mini", Position = MINI_POS, Size = UDim2.fromOffset(46, 46),
    BackgroundColor3 = C.sel, BorderSizePixel = 0, Font = FONT, TextSize = 15,
    TextColor3 = C.text, Text = "AFK", AutoButtonColor = true, Active = true, ZIndex = 10,
}, gui)
new("UICorner", { CornerRadius = UDim.new(1, 0) }, mini)

makeDraggable(titleBar, main)
makeDraggable(mini, mini, function()
    setHidden(not State.uiHidden)
    if not State.uiHidden then
        ENV.Kato_Z = (ENV.Kato_Z or 1000) + 1
        gui.DisplayOrder = ENV.Kato_Z
    end
end)

local function fit()
    local screen = gui.AbsoluteSize
    if screen.X <= 0 or screen.Y <= 0 then return end
    mainScale.Scale = math.clamp(math.min((screen.X - 72) / PANEL_W, (screen.Y - 16) / PANEL_H), 0.4, 1)
    place(main, main.Position.X.Offset, main.Position.Y.Offset)
    place(mini, mini.Position.X.Offset, mini.Position.Y.Offset)
end
track(gui:GetPropertyChangedSignal("AbsoluteSize"):Connect(fit))
fit()

local function col(hex, text) return ('<font color="%s">%s</font>'):format(hex, text) end
local GREEN, RED, YELLOW, GRAY, BLUE = "#4ade80", "#f87171", "#fbbf24", "#9ca3af", "#93c5fd"

local function refreshUI(ram, threshold, extRam)
    if State.uiHidden then return end

    local capText
    if not HAS_FPSCAP then capText = col(YELLOW, "executor không hỗ trợ")
    elseif State.enabled and State.fpsMode == "DEFAULT" then capText = col(GREEN, "theo game")
    elseif State.enabled then capText = col(GREEN, targetFps() .. " (khóa)")
    else capText = col(GRAY, "đã nhả") end

    local ramLine = ("RAM: %s MB\nNgưỡng %s: %d MB"):format(
        col(ram >= threshold and RED or GREEN, ("%d"):format(ram)), State.level, threshold)
    if extRam then ramLine = ramLine .. ("\nTiến trình: %d MB"):format(extRam) end

    local holdLine
    if Clean.active then
        holdLine = col(YELLOW, ("ĐANG DỌN (%s)"):format(Clean.level))
    elseif State.overSince and not LowGfx.active then
        holdLine = col(RED, ("VƯỢT NGƯỠNG %s (bật Giảm đồ họa để dọn)"):format(State.level))
    elseif State.overSince then
        holdLine = col(RED, ("ĐANG VƯỢT NGƯỠNG %s (%.0fs)"):format(State.level, tick() - State.overSince))
    else
        holdLine = col(GREEN, "Ổn định")
    end

    local key = State.level
    local cleanLine = ("Tổng MB đã dọn: %s\nSố lần dọn (%s): %s\nLúc: %s"):format(
        col(GREEN, ("%.1f"):format(State.freed[key])), key,
        col(BLUE, State.counts[key]), State.lastClean[key] or "--:--:--")

    local lowOn = State.lowGfx and State.enabled
    info.Text = table.concat({
        col(GREEN, "HIỆU NĂNG"),
        "Hệ thống: " .. (State.enabled and col(GREEN, "ĐANG BẬT") or col(RED, "TẠM DỪNG")),
        ("FPS thực: %s\nKhóa FPS: %s"):format(col(BLUE, ("%.0f"):format(State.fps)), capText),
        "Render 3D: " .. (State.render3d and col(GREEN, "ON") or col(RED, "OFF")),
        ramLine,
        "RAM WARNING: " .. holdLine,
        cleanLine,
        "Kết nối: " .. col(GREEN, "Bình thường"),
        "Giảm đồ họa: " .. (lowOn and col(GREEN, "ON") or col(RED, "OFF")) ..
            ("\nHàng chờ: %s"):format(col(State.pending > 0 and YELLOW or GREEN, State.pending)),
        ("Đã ẩn: %s\nChiêu nhạt: %s\nPart: %s"):format(
            col(BLUE, State.stripped), col(BLUE, State.faint), col(BLUE, State.parts)),
    }, "\n")

    btnToggle.Text = "Hệ thống: " .. (State.enabled and "BẬT" or "TẮT")
    btnToggle.BackgroundColor3 = State.enabled and C.on or C.off
    btnRender.Text = "Render 3D: " .. (State.render3d and "ON" or "OFF")
    btnRender.BackgroundColor3 = State.render3d and C.on or C.off
    btnLow.Text = "Giảm đồ họa: " .. (State.lowGfx and "ON" or "OFF")
    btnLow.BackgroundColor3 = State.lowGfx and C.on or C.off
    for mode, b in pairs(fpsButtons) do
        b.BackgroundColor3 = (State.fpsMode == mode) and C.sel or C.btn
    end
    for k, b in pairs(levelButtons) do
        b.BackgroundColor3 = (State.level == k) and C.sel or C.btn
    end
end

task.spawn(function()
    local lastCap, lastEnforce, lastPrune = 0, tick(), tick()
    while alive do
        local threshold = State.levels[State.level]
        local ram, extRam = currentRam()

        if State.enabled and State.fpsMode ~= "DEFAULT" and tick() - lastCap >= 10 then
            applyFps()
            lastCap = tick()
        end

        if State.enabled and State.lowGfx and LowGfx.active and tick() - lastEnforce >= CONFIG.LOW.ENFORCE_SECONDS then
            lastEnforce = tick()
            pcall(applyLowEnv)
        end

        if tick() - lastPrune >= 60 then
            lastPrune = tick()
            pcall(pruneMods)
        end

        updateClean(ram)

        if State.enabled and ram >= threshold then
            State.overSince = State.overSince or tick()
            if LowGfx.active and not Clean.active and tick() >= Clean.nextAllowed then
                pcall(startClean, ram)
            end
        else
            State.overSince = nil
        end

        pcall(refreshUI, ram, threshold, extRam)
        task.wait(0.5)
    end
end)

applyEnabled(true)
