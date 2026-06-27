--[[
    AmmoPerClick Auto Farm  ::  [2x] +1 Ammo Per Click   (PlaceId 139907538117897)
    -------------------------------------------------------------------------------
    Knit-based game. All remotes live under:
        ReplicatedStorage.Packages._Index["sleitnick_knit@1.7.0"].knit.Services.<Service>.RF/RE.<Remote>

    IMPORTANT — why naive spam fails:
        AddKick / HitWall / OpenEgg are RemoteFUNCTIONS. InvokeServer YIELDS for the full
        server round-trip (~0.3s). Spamming them sequentially (or on RenderStepped/Heartbeat)
        self-throttles to ~3 calls/sec AND stalls those events -> lag, no speed gain.
        FIX: fire each call in its own thread (non-blocking), paced to the server's 0.1s
        throttle (KickBagConstants.CheckInterval). Measured ~230M ammo/sec on Emerald (3x).

    Core loop:
        AddKick(targetName) -> gains Ammo. Target arg applies its multiplier (Emerald = 3x base).
        Rebirth()           -> resets Ammo, +multiplier, unlocks better targets.
        OpenEgg(egg)        -> single hatch (free). OpenEggMulti(egg,3) = TRIPLE, gamepass-locked.
        Spin()+ClaimReward()-> free wheel spins.

    WINS (trophies):
        Raw HitWall() spam earns NOTHING -- the server only credits Wins when the character
        legitimately WALKS to the current wall (lowest-HP first) and then claims each stage's
        trophy pad. The game already ships an AFK system that does all of this, exposed as the
        "AutoWinsButton" in the top bar. So "Auto Farm Wins" just drives that button.

    Hotkey: RightShift toggles the GUI.
]]

--// Services
local Players     = game:GetService("Players")
local UIS         = game:GetService("UserInputService")
local Rep         = game:GetService("ReplicatedStorage")
local Marketplace = game:GetService("MarketplaceService")

local LocalPlayer = Players.LocalPlayer

--// Remote roots
local Services = Rep:WaitForChild("Packages")._Index["sleitnick_knit@1.7.0"].knit.Services
local function RF(service, name) return Services[service].RF[name] end

local AddKick      = RF("KickService",       "AddKick")
local HitWall      = RF("BreakWallService",  "HitWall")
local Rebirth      = RF("RebirthService",    "Rebirth")
local OpenEgg      = RF("EggService",        "OpenEgg")
local OpenEggMulti = RF("EggService",        "OpenEggMulti")
local SpinWheel    = RF("SpinWheelService",  "Spin")
local SpinClaim    = RF("SpinWheelService",  "ClaimReward")
local RollTitle    = RF("TitleService",      "Roll")          -- ~5 Wins per roll, gacha
local EquipTitle   = RF("TitleService",      "Equip")         -- Equip(titleName)
local SetEquipped  = RF("PetsService",       "SetEquipped")   -- SetEquipped({petIndices})
local ResetWalls   = RF("BreakWallService",  "ResetWalls")    -- ResetWalls(world) -> re-arms walls

local TRIPLE_EGG_GAMEPASS = 1861556167   -- owning this unlocks OpenEggMulti(egg, 3)

-- Fire a RemoteFunction WITHOUT blocking the caller (the yield happens in its own thread).
local function fire(remote, ...)
    local args = table.pack(...)
    task.spawn(function()
        pcall(function() remote:InvokeServer(table.unpack(args, 1, args.n)) end)
    end)
end

----------------------------------------------------------------------
-- Built-in AFK "Auto Wins" button driver (the real Wins farm)
----------------------------------------------------------------------
local function getAutoWinsButton()
    local pg = LocalPlayer:FindFirstChild("PlayerGui")
    local newgui = pg and pg:FindFirstChild("NewGui")
    local top = newgui and newgui:FindFirstChild("TopFrame")
    return top and top:FindFirstChild("AutoWinsButton")
end

local function autoWinsIsOn()
    local btn = getAutoWinsButton()
    local lbl = btn and btn:FindFirstChild("100qa")   -- "ON" / "OFF" label inside the button
    return lbl ~= nil and lbl.Text == "ON"
end

-- Toggle the game's AFK button until its state matches `want`.
local function setAutoWins(want)
    local btn = getAutoWinsButton()
    if not btn then return end
    if autoWinsIsOn() ~= want then
        if type(firesignal) == "function" then
            firesignal(btn.MouseButton1Click)
        elseif getconnections then
            for _, c in ipairs(getconnections(btn.MouseButton1Click)) do
                if c.Function then pcall(c.Function) end
            end
        end
    end
end

--// Bag table. Higher multiplier = more ammo per click.
local Bags = {
    { Name = "Basic Target",      Multiplier = 1,    Rebirths = 0 },
    { Name = "Blue Target",       Multiplier = 1.5,  Rebirths = 1 },
    { Name = "Noob Target",       Multiplier = 2,    Rebirths = 2 },
    { Name = "Emerald Target",    Multiplier = 3,    Rebirths = 5 },
    { Name = "Dark Target",       Multiplier = 4,    Rebirths = 10 },
    { Name = "Frost Target",      Multiplier = 5,    Rebirths = 15 },
    { Name = "Meteor Target",     Multiplier = 6,    Rebirths = 20 },
    { Name = "Moon Target",       Multiplier = 7.5,  Rebirths = 25 },
    { Name = "Galaxy Target",     Multiplier = 9,    Rebirths = 30 },
    { Name = "Fire Target",       Multiplier = 5,    Gamepass = 1849876687 },
    { Name = "Shadow Target",     Multiplier = 10,   Gamepass = 1851166685 },
    { Name = "Crystal Target",    Multiplier = 15,   Gamepass = 1882918423 },
    { Name = "Hacker Target",     Multiplier = 25,   Gamepass = 1849198776 },
    { Name = "Azure Fire Target", Multiplier = 100,  Gamepass = 1849750674 },
    { Name = "VIP Target",        Multiplier = 1000, Gamepass = 1851064619 },
}

--// Gamepass-ownership cache
local ownsPass = {}
local function OwnsPass(id)
    if ownsPass[id] == nil then
        local ok, res = pcall(function()
            return Marketplace:UserOwnsGamePassAsync(LocalPlayer.UserId, id)
        end)
        ownsPass[id] = ok and res or false
    end
    return ownsPass[id]
end

local function GetRebirths()
    local ls = LocalPlayer:FindFirstChild("leaderstats")
    local r  = ls and ls:FindFirstChild("Rebirths")
    return r and tonumber(r.Value) or 0
end

-- Best bag the player can actually use right now (auto mode)
local function BestBag()
    local myReb = GetRebirths()
    local best = Bags[1]
    for _, b in ipairs(Bags) do
        local accessible = (b.Rebirths ~= nil and myReb >= b.Rebirths) or (b.Gamepass and OwnsPass(b.Gamepass))
        if accessible and b.Multiplier > best.Multiplier then best = b end
    end
    return best.Name
end

-- DataController (precise live data) + Title/Pet configs for "best" selection
local Knit = require(Rep:WaitForChild("Packages"):WaitForChild("Knit"))
local DataCtrl = Knit.GetController("DataController")
local function getData(key) local ok, v = DataCtrl:get(key):await(); return ok and v or nil end

local TitleConfig = select(2, pcall(function() return require(Rep.Shared.TitleConfig) end))
local PetConfig   = select(2, pcall(function() return require(Rep.Shared.PetConfig) end))

-- Highest-multiplier title the player owns
local function bestOwnedTitle()
    if not TitleConfig then return nil end
    local owned = getData("OwnedTitles") or {}
    local best, bestMult = nil, -1
    for _, name in ipairs(owned) do
        local cfg = TitleConfig.get(name)
        local m = cfg and cfg.Multiplier or 0
        if m > bestMult then bestMult = m; best = name end
    end
    return best
end

-- Equip the top-N pets by multiplier (N = your pet slots, capped at 10)
local function equipBestPets()
    if not PetConfig then return end
    local pets = getData("Pets") or {}
    local slots = math.min(getData("PetSlots") or 1, 10)
    local arr = {}
    for i, pet in ipairs(pets) do arr[#arr+1] = { idx = i, mult = PetConfig.getPetMultiplier(pet) } end
    table.sort(arr, function(a, b) return a.mult > b.mult end)
    local list = {}
    for i = 1, math.min(slots, #arr) do list[#list+1] = arr[i].idx end
    if #list > 0 then pcall(function() SetEquipped:InvokeServer(list) end) end
end

--// State
local State = {
    AutoKick       = false,
    AutoWins       = false,   -- drives the built-in AFK button
    AutoRebirth    = false,
    AutoEgg        = false,
    AutoSpin       = false,
    AutoRollTitles = false,   -- roll titles fast + equip best
    AutoEquipPet   = false,   -- equip best pets
    SelectedBag    = nil,     -- nil = auto-pick best target
    SelectedEgg    = "Basic",
}

----------------------------------------------------------------------
-- GUI
----------------------------------------------------------------------
local ScreenGui = Instance.new("ScreenGui")
ScreenGui.Name = "AmmoAutoFarm"
ScreenGui.ResetOnSpawn = false
ScreenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
ScreenGui.Parent = (gethui and gethui()) or game:GetService("CoreGui")

local Frame = Instance.new("Frame", ScreenGui)
Frame.Size = UDim2.new(0, 300, 0, 560)
Frame.Position = UDim2.new(0.5, -150, 0.5, -280)
Frame.BackgroundColor3 = Color3.fromRGB(25, 25, 25)
Frame.BorderSizePixel = 0
Frame.Active = true
Frame.Draggable = true
Instance.new("UICorner", Frame).CornerRadius = UDim.new(0, 8)

local Title = Instance.new("TextLabel", Frame)
Title.Size = UDim2.new(1, -40, 0, 34)
Title.Position = UDim2.new(0, 10, 0, 6)
Title.BackgroundTransparency = 1
Title.Text = "Ammo Auto Farm"
Title.Font = Enum.Font.GothamBold
Title.TextSize = 16
Title.TextColor3 = Color3.fromRGB(255, 255, 255)
Title.TextXAlignment = Enum.TextXAlignment.Left

local Quit = Instance.new("TextButton", Frame)
Quit.Size = UDim2.new(0, 28, 0, 28)
Quit.Position = UDim2.new(1, -34, 0, 6)
Quit.BackgroundColor3 = Color3.fromRGB(150, 50, 50)
Quit.Text = "X"
Quit.Font = Enum.Font.GothamBold
Quit.TextSize = 14
Quit.TextColor3 = Color3.fromRGB(255, 255, 255)
Instance.new("UICorner", Quit).CornerRadius = UDim.new(0, 6)
Quit.MouseButton1Click:Connect(function() ScreenGui:Destroy() end)

local Container = Instance.new("Frame", Frame)
Container.Size = UDim2.new(1, -20, 1, -50)
Container.Position = UDim2.new(0, 10, 0, 44)
Container.BackgroundTransparency = 1
local Layout = Instance.new("UIListLayout", Container)
Layout.Padding = UDim.new(0, 6)
Layout.SortOrder = Enum.SortOrder.LayoutOrder

local order = 0
local function nextOrder() order = order + 1; return order end

local function MakeToggle(label, key)
    local btn = Instance.new("TextButton", Container)
    btn.Size = UDim2.new(1, 0, 0, 38)
    btn.LayoutOrder = nextOrder()
    btn.Font = Enum.Font.GothamSemibold
    btn.TextSize = 14
    btn.TextColor3 = Color3.fromRGB(255, 255, 255)
    btn.AutoButtonColor = true
    Instance.new("UICorner", btn).CornerRadius = UDim.new(0, 6)
    local function refresh()
        btn.Text = label .. ": " .. (State[key] and "ON" or "OFF")
        btn.BackgroundColor3 = State[key] and Color3.fromRGB(45, 130, 60) or Color3.fromRGB(55, 55, 55)
    end
    btn.MouseButton1Click:Connect(function() State[key] = not State[key]; refresh() end)
    refresh()
end

local function MakeCycler(prefix, getText, onClick)
    local btn = Instance.new("TextButton", Container)
    btn.Size = UDim2.new(1, 0, 0, 38)
    btn.LayoutOrder = nextOrder()
    btn.BackgroundColor3 = Color3.fromRGB(60, 60, 75)
    btn.Font = Enum.Font.GothamSemibold
    btn.TextSize = 14
    btn.TextColor3 = Color3.fromRGB(255, 255, 255)
    Instance.new("UICorner", btn).CornerRadius = UDim.new(0, 6)
    local function refresh() btn.Text = prefix .. ": " .. getText() end
    btn.MouseButton1Click:Connect(function() onClick(); refresh() end)
    refresh()
end

local function targetAccessible(b)
    return (b.Rebirths ~= nil and GetRebirths() >= b.Rebirths) or (b.Gamepass and OwnsPass(b.Gamepass))
end

-- ===== Target training: ON/OFF toggle + target picker =====
-- The server throttle is PER TARGET NAME, so firing every target you can access each
-- tick credits each one independently (~2.9x faster than one target, and it scales as
-- you unlock more). "All accessible" does exactly that and is the default = fastest.
MakeToggle("Auto Train Target", "AutoKick")

local targetOptions = { false }      -- false = All accessible (fastest)
for _, b in ipairs(Bags) do table.insert(targetOptions, b) end
local targetIndex = 1                -- default: All
State.SelectedBag = false            -- false = train all accessible targets
MakeCycler("Target",
    function()
        local sel = targetOptions[targetIndex]
        if not sel then return "All accessible (fastest)" end
        local lock = ""
        if not targetAccessible(sel) then
            lock = sel.Gamepass and "  [gamepass]" or ("  [need " .. sel.Rebirths .. " reb]")
        end
        return sel.Name:gsub(" Target", "") .. " " .. sel.Multiplier .. "x" .. lock
    end,
    function()
        targetIndex = targetIndex % #targetOptions + 1
        local sel = targetOptions[targetIndex]
        State.SelectedBag = sel and sel.Name or false
    end)

-- ===== Auto Farm Wins (drives the game's built-in AFK button) =====
State.AutoWins = autoWinsIsOn()                 -- reflect the game's current AFK state
MakeToggle("Auto Farm Wins \u{1F3C6}", "AutoWins")

-- Egg selector (built live from EggConfig so prices stay accurate; cheapest first)
local NumberAbbreviate
do
    local ok, m = pcall(function() return require(Rep.Shared.NumberAbbreviate) end)
    NumberAbbreviate = ok and m or function(n) return tostring(n) end
end

local Eggs = {}   -- array of { name, cost, robux, label }
do
    local ok, EggConfig = pcall(function() return require(Rep.Shared.EggConfig) end)
    if ok and EggConfig and EggConfig.Eggs then
        for name, cfg in pairs(EggConfig.Eggs) do
            local isRobux = cfg.RobuxProductId ~= nil
            local price = isRobux and "Robux" or (NumberAbbreviate(cfg.WinCost or 0) .. " Wins")
            table.insert(Eggs, {
                name  = name,
                cost  = cfg.WinCost or 0,
                robux = isRobux,
                label = name .. " (" .. price .. ")",
            })
        end
        table.sort(Eggs, function(a, b)
            if a.robux ~= b.robux then return not a.robux end  -- Wins eggs before Robux eggs
            return a.cost < b.cost
        end)
    end
    if #Eggs == 0 then Eggs = { { name = "Basic", label = "Basic" } } end
end

-- ===== Egg hatching: ON/OFF toggle + egg picker (with prices) =====
MakeToggle("Auto Hatch Eggs", "AutoEgg")
State.SelectedEgg = Eggs[1].name
local eggIndex = 1
MakeCycler("Egg",
    function() return Eggs[eggIndex].label end,
    function() eggIndex = eggIndex % #Eggs + 1; State.SelectedEgg = Eggs[eggIndex].name end)

-- ===== Other farms =====
MakeToggle("Auto Spin Wheel",      "AutoSpin")
MakeToggle("Auto Rebirth",         "AutoRebirth")
MakeToggle("Auto Roll Titles",     "AutoRollTitles")
MakeToggle("Auto Equip Best Pet",  "AutoEquipPet")

-- WalkSpeed box
local walkBox = Instance.new("TextBox", Container)
walkBox.Size = UDim2.new(1, 0, 0, 38)
walkBox.LayoutOrder = nextOrder()
walkBox.BackgroundColor3 = Color3.fromRGB(60, 60, 60)
walkBox.Font = Enum.Font.GothamSemibold
walkBox.TextSize = 14
walkBox.TextColor3 = Color3.fromRGB(255, 255, 255)
walkBox.PlaceholderText = "WalkSpeed (16 default)"
walkBox.Text = ""
walkBox.ClearTextOnFocus = false
Instance.new("UICorner", walkBox).CornerRadius = UDim.new(0, 6)
local function applyWalkSpeed()
    local char = LocalPlayer.Character
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    if not hum then return end
    local v = tonumber(walkBox.Text)
    hum.WalkSpeed = (v and v > 0) and v or 16
end
walkBox.FocusLost:Connect(applyWalkSpeed)
LocalPlayer.CharacterAdded:Connect(function() task.wait(0.3); applyWalkSpeed() end)

----------------------------------------------------------------------
-- Farm loops  (all calls non-blocking via fire())
----------------------------------------------------------------------

-- Auto Click: 0.1s = the server's per-target throttle. When "All" is selected we fire
-- every accessible target each tick (each credits independently -> much faster).
task.spawn(function()
    while ScreenGui.Parent do
        if State.AutoKick then
            if State.SelectedBag == false then
                for _, b in ipairs(Bags) do
                    if targetAccessible(b) then fire(AddKick, b.Name) end
                end
            else
                fire(AddKick, State.SelectedBag)
            end
        end
        task.wait(0.1)
    end
end)

-- Auto Farm Wins: keep the game's built-in AFK button matching our toggle.
-- (The AFK system stops itself on manual movement/rebirth; while ON we re-enable it.)
task.spawn(function()
    while ScreenGui.Parent do
        if State.AutoWins then
            if not autoWinsIsOn() then setAutoWins(true) end
        elseif autoWinsIsOn() then
            setAutoWins(false)
        end
        task.wait(1)
    end
end)

-- Reset walls right after each trophy is claimed (Wins go up) while Auto Farm Wins is on,
-- so the AFK can immediately re-break and re-claim. The game's own reset (on zone-exit)
-- is unreliable -- ResetWalls(world) re-arms the walls and clears the claimed state.
do
    local lastWins
    DataCtrl:subscribe("Wins", function(newWins)
        newWins = tonumber(newWins) or 0
        -- a trophy claim makes Wins go up; reset the walls so the farm re-arms and re-claims
        if lastWins and newWins > lastWins and (State.AutoWins or autoWinsIsOn()) then
            local char = LocalPlayer.Character
            local hrp = char and char:FindFirstChild("HumanoidRootPart")
            local world = (hrp and hrp.Position.X < -350) and "world2" or "world1"
            fire(ResetWalls, world)
        end
        lastWins = newWins
    end)
end

-- Auto Rebirth (server rejects if unaffordable)
task.spawn(function()
    while ScreenGui.Parent do
        if State.AutoRebirth then fire(Rebirth) end
        task.wait(1)
    end
end)

-- Auto Hatch Eggs: single OpenEgg (free); use triple only if the gamepass is owned
task.spawn(function()
    while ScreenGui.Parent do
        if State.AutoEgg then
            local egg = State.SelectedEgg
            if OwnsPass(TRIPLE_EGG_GAMEPASS) then
                fire(OpenEggMulti, egg, 3)
            else
                fire(OpenEgg, egg)
            end
        end
        task.wait(0.2)
    end
end)

-- Auto Spin Wheel (spin then claim)
task.spawn(function()
    while ScreenGui.Parent do
        if State.AutoSpin then
            task.spawn(function()
                pcall(function()
                    SpinWheel:InvokeServer()
                    task.wait(0.2)
                    SpinClaim:InvokeServer()
                end)
            end)
        end
        task.wait(2)
    end
end)

-- Auto Roll Titles: roll fast (skips the in-game ~2s spin animation) and keep the
-- best owned title equipped. Each roll costs ~5 Wins; server stops crediting when broke.
task.spawn(function()
    local lastEquip = 0
    while ScreenGui.Parent do
        if State.AutoRollTitles then
            for _ = 1, 3 do fire(RollTitle) end       -- ~30 rolls/sec, non-blocking
            if os.clock() - lastEquip > 1.5 then
                lastEquip = os.clock()
                task.spawn(function()
                    local best = bestOwnedTitle()
                    if best and best ~= getData("Title") then
                        pcall(function() EquipTitle:InvokeServer(best) end)
                    end
                end)
            end
        end
        task.wait(0.1)
    end
end)

-- Auto Equip Best Pet: re-equip the top pets by multiplier (handles newly hatched pets)
task.spawn(function()
    while ScreenGui.Parent do
        if State.AutoEquipPet then task.spawn(equipBestPets) end
        task.wait(3)
    end
end)

----------------------------------------------------------------------
-- RightShift = hide / show
----------------------------------------------------------------------
UIS.InputBegan:Connect(function(input, gpe)
    if gpe then return end
    if input.KeyCode == Enum.KeyCode.RightShift then
        Frame.Visible = not Frame.Visible
    end
end)

print("[AmmoAutoFarm] Loaded. RightShift toggles GUI. Best free Target: " .. BestBag())
