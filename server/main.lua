-- vanta-garages server. It owns player_vehicles and decides everything: which vehicles a player sees, whether
-- they may take one out (at the garage, owned or job/gang shared, parked, not already on the map), where it
-- spawns, what it costs at the depot, and what gets saved when it's parked (read from the vehicle itself).
-- Clients only ask, by garage name and plate.

Core = exports['vanta-core']:GetCoreObject()

local G = {}
Garages = G -- for the tests

local Out = {}        -- [plate] = { entity, netId }: the one live vehicle for each plate that's out
local Busy = {}       -- [plate] = true while it's being taken out or parked (blocks a second request mid-way)
local lastAction = {} -- [src] = ms, rate limit
local Houses = {}     -- [house name] = { garage = {...}, at = ms } cache of houselocations
G.Ready = false

local STATE_OUT, STATE_GARAGE, STATE_SEIZED = 0, 1, 2

local vehicleClasses = {
    compacts = 0, sedans = 1, suvs = 2, coupes = 3, muscle = 4, sportsclassics = 5, sports = 6, super = 7,
    motorcycles = 8, offroad = 9, industrial = 10, utility = 11, vans = 12, cycles = 13, boats = 14,
    helicopters = 15, planes = 16, service = 17, emergency = 18, military = 19, commercial = 20, trains = 21,
    openwheel = 22,
}

local function now() return GetGameTimer() end

local function notify(src, key, kind, subs)
    if not src or src <= 0 then return end
    Core.Functions.Notify(src, Lang:t(key, subs), kind or 'primary')
end

--- A plate as the garages compare it: trimmed, upper case, or nil when it isn't a sensible plate.
function G.Plate(plate)
    if type(plate) ~= 'string' then return nil end
    plate = plate:gsub('^%s+', ''):gsub('%s+$', ''):upper()
    if plate == '' or #plate > 12 then return nil end
    return plate
end

local function rate(src, ms)
    local t = now()
    if lastAction[src] and t - lastAction[src] < (ms or 750) then return false end
    lastAction[src] = t
    return true
end

local function dist(a, b)
    local dx, dy, dz = a.x - b.x, a.y - b.y, (a.z or 0) - (b.z or 0)
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local function playerCoords(src)
    local ped = GetPlayerPed(src)
    if not ped or ped == 0 then return nil, nil end
    return GetEntityCoords(ped), ped
end

local function getRow(plate)
    return MySQL.single.await('SELECT * FROM player_vehicles WHERE plate = ? LIMIT 1', { plate })
end

local function decode(text)
    if type(text) ~= 'string' or text == '' then return {} end
    local ok, value = pcall(json.decode, text)
    return ok and type(value) == 'table' and value or {}
end

-- ── Vehicles on the map ────────────────────────────────────────────────────

--- The live vehicle with this plate, if there is one. Checks the tracked entity first, then every vehicle on
--- the server (so vehicles other resources spawned, e.g. the police impound lot, count too).
function G.OnMap(plate)
    local o = Out[plate]
    if o and DoesEntityExist(o.entity) and G.Plate(GetVehicleNumberPlateText(o.entity)) == plate then return o.entity end
    Out[plate] = nil
    for _, veh in ipairs(GetAllVehicles()) do
        if G.Plate(GetVehicleNumberPlateText(veh)) == plate then
            Out[plate] = { entity = veh, netId = NetworkGetNetworkIdFromEntity(veh) }
            return veh
        end
    end
    return nil
end

--- Is this plate out: on the map, or being taken out / parked right now?
function G.IsOut(plate)
    plate = G.Plate(plate)
    if not plate then return false end
    return Busy[plate] == true or G.OnMap(plate) ~= nil
end

--- Remembers the live vehicle for a plate. Other resources that spawn an owned vehicle should call this.
function G.Track(plate, vehOrNet)
    plate = G.Plate(plate)
    if not plate or not vehOrNet then return false end
    local veh = vehOrNet
    if not (DoesEntityExist(veh) and GetEntityType(veh) == 2) then veh = NetworkGetEntityFromNetworkId(vehOrNet) end
    if not veh or veh == 0 or not DoesEntityExist(veh) or GetEntityType(veh) ~= 2 then return false end
    if G.Plate(GetVehicleNumberPlateText(veh)) ~= plate then return false end
    Out[plate] = { entity = veh, netId = NetworkGetNetworkIdFromEntity(veh) }
    MySQL.update('UPDATE player_vehicles SET state = ? WHERE plate = ? AND state = ?', { STATE_OUT, plate, STATE_GARAGE })
    return true
end

-- ── Garages and who may use them ───────────────────────────────────────────

local function houseResource()
    for _, res in ipairs(Config.HouseResources or {}) do
        if GetResourceState(res) == 'started' then return res end
    end
    return nil
end

--- A house garage, built on the server from houselocations (never from what a client says).
--- Nil when no housing resource is running.
function G.HouseGarage(name)
    if type(name) ~= 'string' or not houseResource() then return nil end
    local cached = Houses[name]
    if cached and now() - cached.at < 60000 then return cached.garage end
    local ok, row = pcall(MySQL.single.await, 'SELECT name, label, garage FROM houselocations WHERE name = ? LIMIT 1', { name })
    local garage = nil
    if ok and row and row.garage then
        local c = decode(row.garage)
        if tonumber(c.x) and tonumber(c.y) and tonumber(c.z) then
            local x, y, z, w = tonumber(c.x), tonumber(c.y), tonumber(c.z), tonumber(c.w or c.h) or 0.0
            garage = {
                label = row.label or name,
                houseName = name,
                type = 'house',
                takeVehicle = vector3(x, y, z),
                spawnPoint = { vector4(x, y, z, w) },
                category = Config.VehicleClass['all'],
            }
        end
    end
    Houses[name] = { garage = garage, at = now() }
    return garage
end

function G.Garage(name)
    if type(name) ~= 'string' then return nil end
    local garage = Config.Garages[name]
    if garage and garage.type ~= 'house' then return garage end
    return G.HouseGarage(name)
end

local function hasHouseKey(Player, houseName)
    local res = houseResource()
    if not res then return false end
    local ok, has = pcall(function()
        return exports[res]:hasKey(Player.PlayerData.license, Player.PlayerData.citizenid, houseName)
    end)
    return ok and has == true
end

--- May this player use this garage at all (job, gang, house key)?
function G.Member(Player, garage)
    local kind = garage.type
    if kind == 'job' then
        local job = Player.PlayerData.job or {}
        if not (job.name == garage.job or (garage.jobType and job.type == garage.jobType)) then return false end
        return not garage.requireDuty or job.onduty == true
    elseif kind == 'gang' then
        local gang = Player.PlayerData.gang or {}
        return gang.name ~= nil and gang.name == (garage.gang or garage.job)
    elseif kind == 'house' then
        return hasHouseKey(Player, garage.houseName)
    end
    return true -- public and depot
end

local function points(garage)
    local list = { garage.takeVehicle }
    if garage.putVehicle then list[#list + 1] = garage.putVehicle end
    for _, p in ipairs(garage.spawnPoint or {}) do list[#list + 1] = p end
    return list
end

--- Is the player standing at the garage?
function G.AtGarage(src, garage)
    local pos = playerCoords(src)
    return pos ~= nil and garage.takeVehicle ~= nil and dist(pos, garage.takeVehicle) <= Config.InteractDistance
end

--- Is this position in the garage's parking area (the garage point, put point or a spawn point)?
function G.InParkingArea(pos, garage)
    for _, p in ipairs(points(garage)) do
        if dist(pos, p) <= Config.ParkDistance then return true end
    end
    return false
end

--- Does the garage take this model's class (Config.ClassSystem)? The model comes from the database.
function G.ClassAllowed(garage, model)
    if not Config.ClassSystem or not garage.category then return true end
    local info = Core.Shared.Vehicles[model]
    local class = vehicleClasses[info and info.category or 'compacts']
    for _, c in ipairs(garage.category) do
        if c == class then return true end
    end
    return false
end

--- A vehicle that can be fetched from a depot: out but gone from the map, or seized (if allowed).
function G.InDepot(row)
    local state = tonumber(row.state)
    if state == STATE_OUT then
        local plate = G.Plate(row.plate)
        return plate ~= nil and G.OnMap(plate) == nil
    end
    if state == STATE_SEIZED then return Config.ReleaseSeized == true end
    return false
end

function G.DepotPrice(row)
    local price = math.floor(tonumber(row.depotprice) or 0)
    if price > 0 then return price end
    return math.max(0, math.floor(Config.DepotFee or 0))
end

--- Can this player see this vehicle in this garage?
function G.CanSee(Player, name, garage, row)
    local mine = row.citizenid == Player.PlayerData.citizenid
    if garage.type == 'depot' then return mine and G.ClassAllowed(garage, row.vehicle) and G.InDepot(row) end
    if not G.ClassAllowed(garage, row.vehicle) then return false end
    if garage.type == 'house' then return row.garage == name end
    if garage.type == 'job' or garage.type == 'gang' then
        return row.garage == name and (mine or Config.SharedJobGarages == true)
    end
    if not mine then return false end
    if Config.SharedGarages then return true end
    if row.garage == name then return true end
    -- no garage yet (just bought, or an old row): it shows up in the default garage
    return (row.garage == nil or row.garage == '') and name == Config.DefaultGarage
end

local function rowsFor(Player, name, garage)
    if garage.type == 'house' or (Config.SharedJobGarages and (garage.type == 'job' or garage.type == 'gang')) then
        return MySQL.query.await('SELECT * FROM player_vehicles WHERE garage = ?', { name }) or {}
    end
    return MySQL.query.await('SELECT * FROM player_vehicles WHERE citizenid = ?', { Player.PlayerData.citizenid }) or {}
end

local function stateName(row)
    local state = tonumber(row.state)
    if state == STATE_GARAGE then return 'garage' end
    if state == STATE_SEIZED then return 'seized' end
    if tonumber(row.depotprice) and tonumber(row.depotprice) > 0 then return 'depot' end
    return G.IsOut(row.plate) and 'out' or 'depot'
end

local function pct(value, default)
    return math.max(0, math.min(100, math.floor(((tonumber(value) or default) / 10) + 0.5)))
end

--- The garage's vehicles for this player, ready for the page.
function G.List(src, name)
    if not G.Ready then return nil, 'not_ready' end
    local Player = Core.Functions.GetPlayer(src)
    local garage = G.Garage(name)
    if not Player or not garage then return nil, 'no_access' end
    if not G.Member(Player, garage) then return nil, 'no_access' end
    if not G.AtGarage(src, garage) then return nil, 'too_far' end
    local list = {}
    for _, row in ipairs(rowsFor(Player, name, garage)) do
        local plate = G.Plate(row.plate)
        if plate and G.CanSee(Player, name, garage, row) then
            local info = Core.Shared.Vehicles[row.vehicle] or {}
            local state = stateName(row)
            local depot = garage.type == 'depot'
            list[#list + 1] = {
                plate = plate,
                model = row.vehicle,
                name = info.name or row.vehicle or '?',
                brand = info.brand or '',
                state = state,
                fuel = math.max(0, math.min(100, math.floor(tonumber(row.fuel) or 100))),
                engine = pct(row.engine, 1000),
                body = pct(row.body, 1000),
                distance = math.floor(tonumber(row.drivingdistance) or 0),
                price = depot and G.DepotPrice(row) or 0,
                canTake = depot or state == 'garage',
                mine = row.citizenid == Player.PlayerData.citizenid,
            }
        end
    end
    table.sort(list, function(a, b) return a.name < b.name end)
    return { name = name, label = garage.label, type = garage.type, vehicles = list }
end

--- The closest spawn point no vehicle is parked on.
function G.FreeSpot(garage)
    local vehicles = GetAllVehicles()
    for _, spot in ipairs(garage.spawnPoint or {}) do
        local free = true
        for _, veh in ipairs(vehicles) do
            if dist(GetEntityCoords(veh), spot) < Config.SpawnClearance then free = false break end
        end
        if free then return spot end
    end
    return nil
end

local function giveKeys(src, plate)
    for _, res in ipairs({ 'vanta-vehiclekeys', 'qb-vehiclekeys' }) do
        if GetResourceState(res) == 'started' then
            pcall(function() exports[res]:GiveKeys(src, plate) end)
            return
        end
    end
end

local function takeMoney(Player, price)
    if price <= 0 then return 'free' end
    if Player.Functions.RemoveMoney('cash', price, 'vanta-garages:depot') then return 'cash' end
    if Player.Functions.RemoveMoney('bank', price, 'vanta-garages:depot') then return 'bank' end
    return nil
end

-- ── Taking out ─────────────────────────────────────────────────────────────

local function takeOut(src, Player, name, garage, plate)
    local row = getRow(plate)
    if not row or not G.CanSee(Player, name, garage, row) then return nil, 'not_owned' end
    local depot = garage.type == 'depot'
    if depot then
        if not G.InDepot(row) then return nil, tonumber(row.state) == STATE_SEIZED and 'seized' or 'vehicle_out' end
    elseif tonumber(row.state) ~= STATE_GARAGE then
        return nil, tonumber(row.state) == STATE_SEIZED and 'seized' or 'not_in_garage'
    end
    -- one live vehicle per plate: never spawn a second copy
    if G.OnMap(plate) then return nil, 'vehicle_out' end
    local spot = G.FreeSpot(garage)
    if not spot then return nil, 'no_spot' end

    local price = depot and G.DepotPrice(row) or 0
    local paidWith = takeMoney(Player, price)
    if not paidWith then return nil, 'not_enough' end

    local model = row.vehicle or tonumber(row.hash)
    local veh = model and Core.Functions.SpawnVehicle(src, model, spot, Config.Warp)
    if not veh or veh == 0 or not DoesEntityExist(veh) then
        if paidWith == 'cash' or paidWith == 'bank' then Player.Functions.AddMoney(paidWith, price, 'vanta-garages:refund') end
        return nil, 'spawn_failed'
    end
    SetVehicleNumberPlateText(veh, plate)
    local netId = NetworkGetNetworkIdFromEntity(veh)
    Out[plate] = { entity = veh, netId = netId }
    MySQL.update.await('UPDATE player_vehicles SET state = ?, depotprice = 0 WHERE plate = ?', { STATE_OUT, plate })

    local fuel = math.max(0, math.min(100, tonumber(row.fuel) or 100))
    Entity(veh).state:set('fuel', fuel + 0.0, true)
    giveKeys(src, plate)

    -- Mods, fuel and damage have to be set by the client that owns the vehicle (like vanta-mechanicjob does)
    local props = decode(row.mods)
    props.plate = plate -- the plate always comes from the database row
    local owner = NetworkGetEntityOwner(veh)
    if not owner or owner <= 0 then owner = src end
    TriggerClientEvent('vanta-garages:client:Prepare', owner, netId, {
        props = props,
        fuel = fuel,
        engine = math.max(0, math.min(1000, tonumber(row.engine) or 1000)),
        body = math.max(0, math.min(1000, tonumber(row.body) or 1000)),
        damage = Config.VisuallyDamageCars == true,
    })
    if depot and price > 0 then notify(src, 'success.depot_paid', 'success', { price = price }) end
    return netId
end

--- Takes a vehicle out of a garage (or the depot) for a player. Returns the network id, or nil and why not.
function G.TakeOut(src, name, plate)
    if not G.Ready then return nil, 'not_ready' end
    if not rate(src) then return nil, 'slow_down' end
    local Player = Core.Functions.GetPlayer(src)
    local garage = G.Garage(name)
    if not Player or not garage then return nil, 'no_access' end
    if not G.Member(Player, garage) then return nil, 'no_access' end
    if not G.AtGarage(src, garage) then return nil, 'too_far' end
    plate = G.Plate(plate)
    if not plate then return nil, 'not_owned' end
    -- claimed before anything that waits (the database, the spawn), so two requests can't both get through
    if Busy[plate] then return nil, 'vehicle_out' end
    Busy[plate] = true
    local ok, netId, err = pcall(takeOut, src, Player, name, garage, plate)
    Busy[plate] = nil
    if not ok then
        print(('^1vanta-garages: taking out %s failed: %s^0'):format(plate, tostring(netId)))
        return nil, 'spawn_failed'
    end
    return netId, err
end

-- ── Parking ────────────────────────────────────────────────────────────────

-- The only vehicle properties taken from the client: the visible damage the server can't read. Paid mods
-- (engine, turbo, colours...) are never taken from a client; vanta-mechanicjob saves those itself.
local BOOL_TABLES = { doorStatus = true, windowStatus = true, tireBurstState = true, tireBurstCompletely = true }
local NUMBERS = { dirtLevel = { 0, 15 }, tankHealth = { -4000, 1000 } }

--- Keeps only the allowed damage fields, with sane values. Anything else the client sent is dropped.
function G.CleanProps(props)
    local clean = {}
    if type(props) ~= 'table' then return clean end
    for key, range in pairs(NUMBERS) do
        local v = tonumber(props[key])
        if v and v == v then clean[key] = math.max(range[1], math.min(range[2], v)) end
    end
    for key in pairs(BOOL_TABLES) do
        local t = props[key]
        if type(t) == 'table' then
            local out = {}
            for i = 0, 15 do
                local v = t[i]
                if v == nil then v = t[tostring(i)] end
                if type(v) == 'boolean' then out[tostring(i)] = v end
            end
            clean[key] = out
        end
    end
    return clean
end

local function modelMatches(veh, row)
    local model = GetEntityModel(veh)
    if row.vehicle and joaat(row.vehicle) == model then return true end
    local hash = tonumber(row.hash)
    return hash ~= nil and (hash == model or hash % 4294967296 == model % 4294967296)
end

local function canPark(garage, veh, ped)
    if GetPedInVehicleSeat(veh, -1) ~= ped then return nil, 'not_driver' end
    if not G.InParkingArea(GetEntityCoords(veh), garage) then return nil, 'too_far' end
    for seat = 0, 14 do
        if GetPedInVehicleSeat(veh, seat) ~= 0 then return nil, 'vehicle_occupied' end
    end
    -- the plate is read off the vehicle itself, never taken from the client
    local plate = G.Plate(GetVehicleNumberPlateText(veh))
    if not plate then return nil, 'not_owned' end
    return plate
end

local function park(Player, name, garage, veh, plate, props, clientFuel)
    local row = getRow(plate)
    if not row then return false, 'not_owned' end
    local mine = row.citizenid == Player.PlayerData.citizenid
    local shared = row.garage == name and (garage.type == 'house'
        or (Config.SharedJobGarages and (garage.type == 'job' or garage.type == 'gang')))
    if not mine and not shared then return false, 'not_owned' end
    -- a fake plate on another car: the model must be the one in the database...
    if not modelMatches(veh, row) then return false, 'not_owned' end
    -- ...it must be out (not parked, seized or waiting at the depot)...
    if tonumber(row.state) ~= STATE_OUT or (tonumber(row.depotprice) or 0) > 0 then return false, 'not_owned' end
    -- ...and if we know the real one, this must be it
    local live = G.OnMap(plate)
    if live and live ~= veh then return false, 'not_owned' end
    if not G.ClassAllowed(garage, row.vehicle) then return false, 'not_correct_type' end

    -- condition read on the server where natives allow it
    local engine = math.max(0, math.min(1000, math.floor(GetVehicleEngineHealth(veh) + 0.5)))
    local body = math.max(0, math.min(1000, math.floor(GetVehicleBodyHealth(veh) + 0.5)))
    local fuel = tonumber(Entity(veh).state.fuel) or tonumber(clientFuel) or tonumber(row.fuel) or 100
    if fuel ~= fuel then fuel = 100 end
    fuel = math.max(0, math.min(100, math.floor(fuel)))
    local mods = decode(row.mods)
    for k, v in pairs(G.CleanProps(props)) do mods[k] = v end
    mods.plate = plate
    mods.engineHealth, mods.bodyHealth = engine, body

    MySQL.update.await('UPDATE player_vehicles SET state = ?, garage = ?, fuel = ?, engine = ?, body = ?, mods = ?, depotprice = 0 WHERE plate = ?',
        { STATE_GARAGE, name, fuel, engine, body, json.encode(mods), plate })
    Out[plate] = nil
    return true
end

--- Parks the vehicle the player is driving. Returns true, or false and why not.
function G.Park(src, name, netId, props, clientFuel)
    if not G.Ready then return false, 'not_ready' end
    if not rate(src) then return false, 'slow_down' end
    local Player = Core.Functions.GetPlayer(src)
    local garage = G.Garage(name)
    if not Player or not garage then return false, 'no_access' end
    if garage.type == 'depot' then return false, 'depot_park' end
    if not G.Member(Player, garage) then return false, 'no_access' end
    local _, ped = playerCoords(src)
    local veh = NetworkGetEntityFromNetworkId(tonumber(netId) or -1)
    if not ped or not veh or veh == 0 or not DoesEntityExist(veh) or GetEntityType(veh) ~= 2 then return false, 'not_driver' end
    local plate, err = canPark(garage, veh, ped)
    if not plate then return false, err end
    if Busy[plate] then return false, 'vehicle_out' end
    Busy[plate] = true
    local ok, parked, why = pcall(park, Player, name, garage, veh, plate, props, clientFuel)
    if not ok or not parked then
        Busy[plate] = nil
        if not ok then print(('^1vanta-garages: parking %s failed: %s^0'):format(plate, tostring(parked))) end
        return false, ok and why or 'not_owned'
    end
    -- the player gets out, then the server removes the vehicle; the plate stays busy until it's gone
    TaskLeaveVehicle(ped, veh, 0)
    TriggerClientEvent('vanta-garages:client:Parked', src)
    SetTimeout(1500, function()
        if DoesEntityExist(veh) then DeleteEntity(veh) end
        Busy[plate] = nil
    end)
    return true
end

-- ── Locating a vehicle that's out ──────────────────────────────────────────

function G.Locate(src, plate)
    if not rate(src, 1000) then return false end
    local Player = Core.Functions.GetPlayer(src)
    plate = G.Plate(plate)
    if not Player or not plate then return false end
    local owned = MySQL.scalar.await('SELECT 1 FROM player_vehicles WHERE plate = ? AND citizenid = ?', { plate, Player.PlayerData.citizenid })
    local veh = owned and G.OnMap(plate)
    if not veh then
        notify(src, 'error.vehicle_not_tracked', 'error')
        return false
    end
    local c = GetEntityCoords(veh)
    TriggerClientEvent('vanta-garages:client:Waypoint', src, { x = c.x, y = c.y })
    notify(src, 'success.vehicle_tracked', 'success')
    return true
end

-- ── Start-up: schema, and vehicles that were left out ──────────────────────

--- Vehicles left out (state 0) that are no longer on the map go back to their garage (Config.AutoRespawn)
--- or to the depot. Ones still on the map (this resource restarted) are tracked instead, so they can't be
--- duplicated. A depot price the police set is kept.
function G.ResetLeftOut()
    local rows = MySQL.query.await('SELECT plate, depotprice FROM player_vehicles WHERE state = ?', { STATE_OUT }) or {}
    local changed = 0
    for _, row in ipairs(rows) do
        local plate = G.Plate(row.plate)
        if plate and not G.OnMap(plate) and (tonumber(row.depotprice) or 0) == 0 then
            if Config.AutoRespawn then
                MySQL.update.await('UPDATE player_vehicles SET state = ? WHERE plate = ? AND state = ? AND depotprice = 0', { STATE_GARAGE, row.plate, STATE_OUT })
            else
                MySQL.update.await('UPDATE player_vehicles SET depotprice = ? WHERE plate = ? AND state = ? AND depotprice = 0', { math.max(1, math.floor(Config.DepotFee or 0)), row.plate, STATE_OUT })
            end
            changed = changed + 1
        end
    end
    return changed
end

function G.Setup()
    local ok, err = exports['vanta-core']:ExecuteSqlFile(GetCurrentResourceName(), 'schema.sql')
    if not ok then
        print(('^1vanta-garages: database setup failed: %s^0'):format(tostring(err)))
        return false
    end
    for _, change in ipairs(Schema.Upgrade()) do
        print(('^3vanta-garages: player_vehicles: %s^0'):format(change))
    end
    G.ResetLeftOut()
    G.Ready = true
    return true
end

CreateThread(G.Setup)

AddEventHandler('playerDropped', function()
    lastAction[source] = nil
end)

-- ── Events and callbacks for the page ──────────────────────────────────────

Core.Functions.CreateCallback('vanta-garages:server:List', function(source, cb, name)
    local list, err = G.List(source, name)
    if not list and err then notify(source, 'error.' .. err, 'error') end
    cb(list)
end)

Core.Functions.CreateCallback('vanta-garages:server:TakeOut', function(source, cb, name, plate)
    local netId, err = G.TakeOut(source, name, plate)
    if not netId and err then notify(source, 'error.' .. err, 'error') end
    cb(netId)
end)

Core.Functions.CreateCallback('vanta-garages:server:Park', function(source, cb, name, netId, props, fuel)
    local ok, err = G.Park(source, name, netId, props, fuel)
    if ok then notify(source, 'success.vehicle_parked', 'success') elseif err then notify(source, 'error.' .. err, 'error') end
    cb(ok)
end)

RegisterNetEvent('vanta-garages:server:Locate', function(plate)
    G.Locate(source, plate)
end)

--- House garages the player holds keys to (only when a housing resource runs).
Core.Functions.CreateCallback('vanta-garages:server:HouseGarages', function(source, cb)
    local res = houseResource()
    local Player = Core.Functions.GetPlayer(source)
    if not res or not Player or not rate(source, 2000) then return cb({}) end
    local ok, rows = pcall(MySQL.query.await, 'SELECT name FROM houselocations WHERE garage IS NOT NULL')
    local list = {}
    for _, r in ipairs(ok and rows or {}) do
        local garage = G.HouseGarage(r.name)
        if garage and hasHouseKey(Player, r.name) then
            list[#list + 1] = { name = r.name, label = garage.label, takeVehicle = garage.takeVehicle }
        end
    end
    cb(list)
end)

-- ── qb-garages compatibility (same names, same checks) ─────────────────────

--- The garage the player is standing at that they may use (old callbacks don't say which one).
local function nearestGarage(src, kind)
    local pos = playerCoords(src)
    local Player = Core.Functions.GetPlayer(src)
    if not pos or not Player then return nil end
    local best, bestDist
    for name, garage in pairs(Config.Garages) do
        if garage.type ~= 'house' and (not kind or (kind == 'depot') == (garage.type == 'depot')) then
            local d = dist(pos, garage.takeVehicle)
            if d <= Config.InteractDistance and (not bestDist or d < bestDist) and G.Member(Player, garage) then
                best, bestDist = name, d
            end
        end
    end
    return best
end

Core.Functions.CreateCallback('qb-garages:server:GetGarageVehicles', function(source, cb, name)
    local list = G.List(source, name)
    cb(list and #list.vehicles > 0 and list.vehicles or nil)
end)

Core.Functions.CreateCallback('qb-garages:server:IsSpawnOk', function(_, cb, plate)
    cb(not G.IsOut(plate))
end)

Core.Functions.CreateCallback('qb-garages:server:spawnvehicle', function(source, cb, plate)
    local name = nearestGarage(source)
    local netId = name and G.TakeOut(source, name, plate)
    if not netId then return cb(nil, nil, nil) end
    cb(netId, {}, G.Plate(plate)) -- properties are applied by the vehicle's owner client already
end)

Core.Functions.CreateCallback('qb-garages:server:canDeposit', function(source, cb, plate, _, name)
    local ped = GetPlayerPed(source)
    local veh = ped and ped ~= 0 and GetVehiclePedIsIn(ped, false) or 0
    if veh == 0 or G.Plate(GetVehicleNumberPlateText(veh)) ~= G.Plate(plate) then return cb(false) end
    cb(G.Park(source, name, NetworkGetNetworkIdFromEntity(veh)) == true)
end)

RegisterNetEvent('qb-garages:server:PayDepotPrice', function(data)
    local src = source
    local name = nearestGarage(src, 'depot')
    if not name or type(data) ~= 'table' then return end
    local netId, err = G.TakeOut(src, name, data.plate)
    if not netId and err then notify(src, 'error.' .. err, 'error') end
end)

RegisterNetEvent('qb-garages:server:trackVehicle', function(plate)
    G.Locate(source, plate)
end)

-- Only ever adds tracking, for a vehicle the sender owns and is next to; it can't clear it (qb let any client
-- set a plate's vehicle to nil, which allowed a second copy to be spawned).
RegisterNetEvent('qb-garages:server:UpdateOutsideVehicle', function(plate, netId)
    local src = source
    local Player = Core.Functions.GetPlayer(src)
    plate = G.Plate(plate)
    local veh = netId and NetworkGetEntityFromNetworkId(tonumber(netId) or -1)
    if not Player or not plate or not veh or veh == 0 or not DoesEntityExist(veh) then return end
    local pos = playerCoords(src)
    if not pos or dist(pos, GetEntityCoords(veh)) > 20.0 then return end
    if MySQL.scalar.await('SELECT 1 FROM player_vehicles WHERE plate = ? AND citizenid = ?', { plate, Player.PlayerData.citizenid }) then
        G.Track(plate, veh)
    end
end)

-- These let clients write fuel, damage, state and the whole garage list in qb-garages. The server reads or
-- decides all of that itself now, so they are accepted and ignored.
for _, name in ipairs({ 'qb-garages:server:updateVehicleStats', 'qb-garages:server:updateVehicleState', 'qb-garages:server:syncGarage' }) do
    RegisterNetEvent(name, function() end)
end

-- qb-phone's garage list
Core.Functions.CreateCallback('qb-garages:server:GetPlayerVehicles', function(source, cb)
    local Player = Core.Functions.GetPlayer(source)
    if not Player then return cb(nil) end
    local rows = MySQL.query.await('SELECT * FROM player_vehicles WHERE citizenid = ?', { Player.PlayerData.citizenid }) or {}
    if #rows == 0 then return cb(nil) end
    local list = {}
    for _, v in ipairs(rows) do
        local info = Core.Shared.Vehicles[v.vehicle] or {}
        local garageLabel = Lang:t('error.no_garage')
        if v.garage then garageLabel = Config.Garages[v.garage] and Config.Garages[v.garage].label or Lang:t('info.house') end
        local state = stateName(v)
        local stateText = ({ garage = 'status.garaged', out = 'status.out', depot = 'status.depot', seized = 'status.impound' })[state]
        list[#list + 1] = {
            fullname = info.brand and (info.brand .. ' ' .. info.name) or info.name or 'Unknown Vehicle',
            brand = info.brand or '',
            model = info.name or '',
            plate = v.plate,
            garage = garageLabel,
            state = Lang:t(stateText),
            fuel = v.fuel,
            engine = v.engine,
            body = v.body,
        }
    end
    cb(list)
end)

-- qb-houses asked this for a house's garage; now only for a house the player has keys to.
Core.Functions.CreateCallback('qb-garages:server:getHouseGarage', function(source, cb, house)
    local Player = Core.Functions.GetPlayer(source)
    local garage = Player and G.HouseGarage(house)
    if not garage or not hasHouseKey(Player, house) then return cb(nil) end
    local t = garage.spawnPoint[1]
    cb({ label = garage.label, garage = json.encode({ x = t.x, y = t.y, z = t.z, w = t.w }) })
end)

-- ── Exports ────────────────────────────────────────────────────────────────

local function getAllGarages()
    local list = {}
    for name, v in pairs(Config.Garages) do
        list[#list + 1] = {
            name = name, label = v.label, type = v.type, takeVehicle = v.takeVehicle, putVehicle = v.putVehicle,
            spawnPoint = v.spawnPoint, showBlip = v.showBlip, blipName = v.blipName, blipNumber = v.blipNumber,
            blipColor = v.blipColor, vehicle = v.vehicle, job = v.job, jobType = v.jobType,
        }
    end
    return list
end

exports('getAllGarages', getAllGarages)
exports('GetGarages', getAllGarages)
exports('IsVehicleOut', G.IsOut)
exports('TrackVehicle', G.Track)
