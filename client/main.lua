-- vanta-garages client: blips, the garage areas ([E] prompts, or vanta-target on foot), the garage page, and
-- applying mods / fuel / damage to a vehicle the server just spawned. Every decision is the server's.

Core = exports['vanta-core']:GetCoreObject()
RegisterNetEvent('Vanta:Client:UpdateObject', function() Core = exports['vanta-core']:GetCoreObject() end)

local PlayerData = {}
local current = nil     -- { name, garage } the area the player is in
local openGarage = nil  -- name of the garage shown on the page
local houseGarages = {} -- [name] = garage, from the server (only with a housing resource)
local blips = {}

-- ── Helpers ────────────────────────────────────────────────────────────────

local function notify(key, kind) Core.Functions.Notify(Lang:t(key), kind or 'primary') end

local function member(garage)
    local job, gang = PlayerData.job or {}, PlayerData.gang or {}
    if garage.type == 'job' then return job.name == garage.job or (garage.jobType ~= nil and job.type == garage.jobType) end
    if garage.type == 'gang' then return gang.name == (garage.gang or garage.job) end
    return true
end

local function getGarage(name) return Config.Garages[name] or houseGarages[name] end

local function fuelOf(vehicle)
    if GetResourceState(Config.FuelResource) == 'started' then
        local ok, fuel = pcall(function() return exports[Config.FuelResource]:GetFuel(vehicle) end)
        if ok and tonumber(fuel) then return tonumber(fuel) end
    end
    return GetVehicleFuelLevel(vehicle)
end

local function setFuel(vehicle, amount)
    if GetResourceState(Config.FuelResource) == 'started' then
        pcall(function() exports[Config.FuelResource]:SetFuel(vehicle, amount + 0.0) end)
    end
    SetVehicleFuelLevel(vehicle, amount + 0.0)
end

local function control(vehicle)
    if NetworkHasControlOfEntity(vehicle) then return true end
    local timeout = GetGameTimer() + 1500
    NetworkRequestControlOfEntity(vehicle)
    while not NetworkHasControlOfEntity(vehicle) and GetGameTimer() < timeout do
        Wait(10)
        NetworkRequestControlOfEntity(vehicle)
    end
    return NetworkHasControlOfEntity(vehicle)
end

local function promptText(garage, inVehicle)
    if inVehicle then return Lang:t('info.park_e') end
    if garage.type == 'depot' then return Lang:t('info.depot_e') end
    if garage.type == 'house' then return Lang:t('info.house_garage') end
    if garage.vehicle == 'sea' then return Lang:t('info.sea_e') end
    if garage.vehicle == 'air' then return Lang:t('info.air_e') end
    if garage.vehicle == 'rig' then return Lang:t('info.rig_e') end
    return Lang:t('info.car_e')
end

-- ── The page ───────────────────────────────────────────────────────────────

local function openMenu(name)
    if openGarage then return end
    local list = Core.Functions.TriggerCallback('vanta-garages:server:List', name)
    if not list then return end
    if #list.vehicles == 0 then return notify('error.no_vehicles', 'error') end
    openGarage = name
    SetNuiFocus(true, true)
    SendNUIMessage({ action = 'open', data = list })
end

local function closeMenu()
    openGarage = nil
    SetNuiFocus(false, false)
    SendNUIMessage({ action = 'close' })
end

RegisterNUICallback('close', function(_, cb)
    closeMenu()
    cb({})
end)

RegisterNUICallback('takeOut', function(data, cb)
    local name = openGarage
    if not name or type(data) ~= 'table' then return cb({ ok = false }) end
    local netId = Core.Functions.TriggerCallback('vanta-garages:server:TakeOut', name, data.plate)
    if netId then closeMenu() end
    cb({ ok = netId ~= nil })
end)

RegisterNUICallback('locate', function(data, cb)
    if type(data) == 'table' then TriggerServerEvent('vanta-garages:server:Locate', data.plate) end
    cb({})
end)

RegisterNUICallback('vantaAccent', function(_, cb)
    cb({ accent = exports['vanta-core']:GetUIAccent() })
end)

-- ── Parking ────────────────────────────────────────────────────────────────

local function park(name)
    local ped = PlayerPedId()
    local vehicle = GetVehiclePedIsIn(ped, false)
    if vehicle == 0 then return end
    if GetPedInVehicleSeat(vehicle, -1) ~= ped then return notify('error.not_driver', 'error') end
    -- only the visible damage is sent; the server reads the rest from the vehicle and ignores anything else
    local props = Core.Functions.GetVehicleProperties(vehicle) or {}
    local damage = {
        doorStatus = props.doorStatus, windowStatus = props.windowStatus,
        tireBurstState = props.tireBurstState, tireBurstCompletely = props.tireBurstCompletely,
        dirtLevel = props.dirtLevel, tankHealth = props.tankHealth,
    }
    Core.Functions.TriggerCallback('vanta-garages:server:Park', name, VehToNet(vehicle), damage, fuelOf(vehicle))
end

RegisterNetEvent('vanta-garages:client:Parked', function()
    exports['vanta-core']:HideText()
end)

-- ── A vehicle the server spawned for us: mods, fuel, damage ────────────────

local function visualDamage(vehicle, props)
    for k, broken in pairs(props.doorStatus or {}) do
        if broken then SetVehicleDoorBroken(vehicle, tonumber(k), true) end
    end
    for k, burst in pairs(props.tireBurstState or {}) do
        if burst then SetVehicleTyreBurst(vehicle, tonumber(k), (props.tireBurstCompletely or {})[k] == true, 1000.0) end
    end
    for k, intact in pairs(props.windowStatus or {}) do
        if not intact then SmashVehicleWindow(vehicle, tonumber(k)) end
    end
end

RegisterNetEvent('vanta-garages:client:Prepare', function(netId, data)
    if type(data) ~= 'table' then return end
    local timeout = GetGameTimer() + 5000
    while not NetworkDoesEntityExistWithNetworkId(netId) do
        if GetGameTimer() > timeout then return end
        Wait(10)
    end
    local vehicle = NetToVeh(netId)
    if vehicle == 0 or not control(vehicle) then return end
    if type(data.props) == 'table' then Core.Functions.SetVehicleProperties(vehicle, data.props) end
    SetVehicleEngineHealth(vehicle, (tonumber(data.engine) or 1000) + 0.0)
    SetVehicleBodyHealth(vehicle, (tonumber(data.body) or 1000) + 0.0)
    setFuel(vehicle, tonumber(data.fuel) or 100)
    if data.damage and type(data.props) == 'table' then visualDamage(vehicle, data.props) end
    SetVehicleEngineOn(vehicle, true, true, false)
    notify('success.vehicle_out', 'success')
end)

RegisterNetEvent('vanta-garages:client:Waypoint', function(coords)
    if type(coords) == 'table' and tonumber(coords.x) and tonumber(coords.y) then SetNewWaypoint(coords.x + 0.0, coords.y + 0.0) end
end)

-- ── Areas, prompts and target points ───────────────────────────────────────

CreateThread(function()
    while true do
        local here = current
        if here and not openGarage then
            local ped = PlayerPedId()
            local vehicle = GetVehiclePedIsIn(ped, false)
            local driving = vehicle ~= 0 and GetPedInVehicleSeat(vehicle, -1) == ped
            local canOpen = vehicle == 0 and not Config.UseTarget
            if (driving and here.garage.type ~= 'depot') or canOpen then
                local text = promptText(here.garage, driving)
                if here.shown ~= text then
                    here.shown = text
                    exports['vanta-core']:DrawText(text, 'left')
                end
                if IsControlJustReleased(0, 38) then
                    if driving then park(here.name) else openMenu(here.name) end
                    Wait(500)
                end
            elseif here.shown then
                here.shown = nil
                exports['vanta-core']:HideText()
            end
            Wait(0)
        else
            Wait(250)
        end
    end
end)

local function addArea(name, garage)
    local c = garage.takeVehicle
    Zones.AddBox(c, 24.0, 24.0, { minZ = c.z - 4.0, maxZ = c.z + 6.0 }, function()
        if not getGarage(name) or not member(garage) then return end
        current = { name = name, garage = garage }
    end, function()
        if current and current.name == name then
            if current.shown then exports['vanta-core']:HideText() end
            current = nil
        end
    end)
    if Config.UseTarget then
        exports['vanta-target']:AddCircleZone('vanta_garage_' .. name, vector3(c.x, c.y, c.z), 2.0, { name = 'vanta_garage_' .. name, useZ = true }, {
            options = { {
                icon = 'fas fa-warehouse',
                label = garage.type == 'house' and Lang:t('info.house') or garage.label,
                action = function() CreateThread(function() openMenu(name) end) end,
                canInteract = function() return getGarage(name) ~= nil and member(garage) and GetVehiclePedIsIn(PlayerPedId(), false) == 0 end,
            } },
            distance = 2.5,
        })
    end
end

local function addBlip(garage)
    local c = garage.takeVehicle
    local blip = AddBlipForCoord(c.x, c.y, c.z)
    SetBlipSprite(blip, garage.blipNumber or 357)
    SetBlipDisplay(blip, 4)
    SetBlipScale(blip, 0.6)
    SetBlipAsShortRange(blip, true)
    SetBlipColour(blip, garage.blipColor or 3)
    BeginTextCommandSetBlipName('STRING')
    AddTextComponentSubstringPlayerName(garage.blipName or garage.label)
    EndTextCommandSetBlipName(blip)
    blips[#blips + 1] = blip
end

local function refreshBlips()
    for _, blip in ipairs(blips) do RemoveBlip(blip) end
    blips = {}
    for _, garage in pairs(Config.Garages) do
        -- job and gang garages only show to their members
        if garage.showBlip and garage.type ~= 'house' and member(garage) then addBlip(garage) end
    end
end

-- ── House garages (only with a housing resource) ───────────────────────────

local function houseResource()
    for _, res in ipairs(Config.HouseResources or {}) do
        if GetResourceState(res) == 'started' then return res end
    end
end

local function refreshHouses()
    if not houseResource() then return end -- no housing resource: house garages simply don't exist
    local list = Core.Functions.TriggerCallback('vanta-garages:server:HouseGarages') or {}
    local keep = {}
    for _, h in ipairs(list) do
        keep[h.name] = true
        if not houseGarages[h.name] and h.takeVehicle then
            local garage = { label = h.label, type = 'house', takeVehicle = vector3(h.takeVehicle.x, h.takeVehicle.y, h.takeVehicle.z) }
            houseGarages[h.name] = garage
            addArea(h.name, garage)
        end
    end
    -- lost the keys: the area stays registered but no longer opens (getGarage returns nil)
    for name in pairs(houseGarages) do
        if not keep[name] then houseGarages[name] = nil end
    end
end

-- qb-houses / vanta-multicharacter still send these; the server builds the garages itself, so they only
-- mean "check again". The data they carry is ignored.
RegisterNetEvent('qb-garages:client:houseGarageConfig', function() CreateThread(refreshHouses) end)
RegisterNetEvent('qb-garages:client:setHouseGarage', function() CreateThread(refreshHouses) end)
RegisterNetEvent('qb-garages:client:addHouseGarage', function() CreateThread(refreshHouses) end)

-- ── Start-up and player updates ────────────────────────────────────────────

local function setup()
    PlayerData = Core.Functions.GetPlayerData() or {}
    refreshBlips()
    refreshHouses()
end

RegisterNetEvent('Vanta:Client:OnPlayerLoaded', setup)
RegisterNetEvent('Vanta:Client:OnPlayerUnload', function() PlayerData = {} end)
RegisterNetEvent('Vanta:Client:OnJobUpdate', function(job) PlayerData.job = job refreshBlips() end)
RegisterNetEvent('Vanta:Client:OnGangUpdate', function(gang) PlayerData.gang = gang refreshBlips() end)

CreateThread(function()
    if Config.UseTarget then while GetResourceState('vanta-target') ~= 'started' do Wait(100) end end -- target points need it running
    for name, garage in pairs(Config.Garages) do
        if garage.type ~= 'house' then addArea(name, garage) end
    end
    if LocalPlayer.state.isLoggedIn then setup() end
end)

AddEventHandler('onResourceStop', function(res)
    if res ~= GetCurrentResourceName() then return end
    if openGarage then SetNuiFocus(false, false) end
    if current and current.shown then exports['vanta-core']:HideText() end
end)
