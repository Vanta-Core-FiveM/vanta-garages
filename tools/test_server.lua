-- Tests for vanta-garages's server, run with stock Lua 5.4 against fake natives, a fake Vanta Core and a
-- small in-memory player_vehicles table.
-- Usage (from the repo root): lua tools/test_server.lua
local failures, passes = 0, 0
local realPrint = print
local function check(name, cond, detail)
    if cond then passes = passes + 1 else
        failures = failures + 1
        realPrint('FAIL ' .. name .. (detail ~= nil and (': ' .. tostring(detail)) or ''))
    end
end
local printed = {}
print = function(s) printed[#printed + 1] = tostring(s) end

local function loadFile(path, keepBackticks)
    local f = assert(io.open(path, 'rb'))
    local src = f:read('a')
    -- CfxLua `model` hashes become joaat() calls; files with SQL keep their `quoted` names (no hashes there)
    if not keepBackticks then src = src:gsub('`([^`\n]*)`', "joaat('%1')") end
    src = src:gsub('([%w_%.%[%]\'"]+)%s*([%+%-%*/])=%s*', '%1 = %1 %2 ')
    f:close()
    assert(load(src, '@' .. path, 't', _G))()
end

-- ── natives ──
local V = {}
V.__sub = function(a, b) return setmetatable({ x = a.x - b.x, y = a.y - b.y, z = a.z - b.z }, V) end
V.__len = function(v) return math.sqrt(v.x * v.x + v.y * v.y + v.z * v.z) end
function vector3(x, y, z) return setmetatable({ x = x, y = y, z = z }, V) end
function vector4(x, y, z, w) return setmetatable({ x = x, y = y, z = z, w = w }, V) end
function joaat(s) local h = 0 for i = 1, #s do h = (h * 31 + s:lower():byte(i)) % 4294967296 end return h end
local now = 0
function GetGameTimer() return now end
function CreateThread(fn) fn() end
function SetTimeout(_, fn) fn() end
function Wait() end
function GetConvar(_, d) return d end
function GetCurrentResourceName() return 'vanta-garages' end
local started = { ['vanta-vehiclekeys'] = true }
function GetResourceState(name) return started[name] and 'started' or 'missing' end

local ents, nextEnt = {}, 100
function NetworkGetEntityFromNetworkId(net) return ents[net] and net or 0 end
function NetworkGetNetworkIdFromEntity(e) return e end
function NetworkGetEntityOwner(e) return ents[e] and ents[e].owner or 0 end
function DoesEntityExist(e) return ents[e] ~= nil end
function GetEntityType(e) return ents[e] and ents[e].type or 0 end
function GetEntityCoords(e) return ents[e].coords end
function GetEntityModel(e) return ents[e].model end
function GetVehicleNumberPlateText(e) return ents[e].plate end
function SetVehicleNumberPlateText(e, p) ents[e].plate = p end
function GetPedInVehicleSeat(e, seat) return ents[e].seats[seat] or 0 end
function GetVehiclePedIsIn(ped) for id, e in pairs(ents) do if e.type == 2 then for _, p in pairs(e.seats) do if p == ped then return id end end end end return 0 end
function GetVehicleEngineHealth(e) return ents[e].engine or 1000.0 end
function GetVehicleBodyHealth(e) return ents[e].body or 1000.0 end
function DeleteEntity(e) ents[e] = nil end
local left = {}
function TaskLeaveVehicle(ped, veh) left[#left + 1] = { ped, veh } end
function GetAllVehicles() local l = {} for id, e in pairs(ents) do if e.type == 2 then l[#l + 1] = id end end table.sort(l) return l end
local states = {}
function Entity(e)
    states[e] = states[e] or {}
    local s = states[e]
    return { state = setmetatable({ set = function(_, k, v) s[k] = v end }, { __index = s }) }
end
local online = {}
function GetPlayerPed(id) id = tonumber(id) return online[id] and (1000 + id) or 0 end

local sent = {}
function TriggerClientEvent(name, target, ...) sent[#sent + 1] = { name = name, target = target, args = { ... } } end
function TriggerEvent() end
local net, handlers = {}, {}
function RegisterNetEvent(name, fn) net[name] = fn end
function AddEventHandler(name, fn) handlers[name] = fn end

-- json: the server only round-trips tables, so the fake keeps them by reference (deep-copied)
local function copy(t) if type(t) ~= 'table' then return t end local c = {} for k, v in pairs(t) do c[k] = copy(v) end return c end
local stored, nextJson = {}, 0
json = {
    encode = function(t) nextJson = nextJson + 1 local key = '#json' .. nextJson stored[key] = copy(t) return key end,
    decode = function(s) if not stored[s] then error('bad json') end return copy(stored[s]) end,
}

-- ── fake player_vehicles ──
local rows = {}
local tableColumns, tableIndexes, alters = {}, {}, {}
local function setFullSchema()
    tableColumns = {}
    for _, c in ipairs({ 'id', 'license', 'citizenid', 'vehicle', 'hash', 'mods', 'plate', 'fakeplate', 'garage', 'fuel', 'engine', 'body', 'state',
        'depotprice', 'drivingdistance', 'status', 'balance', 'paymentamount', 'paymentsleft', 'financetime' }) do tableColumns[c] = true end
    tableIndexes = { { col = 'plate', non_unique = 0 }, { col = 'citizenid', non_unique = 1 }, { col = 'id', non_unique = 0 } }
end
setFullSchema()

local function addRow(r)
    r.state = r.state or 1
    r.depotprice = r.depotprice or 0
    r.fuel, r.engine, r.body = r.fuel or 100, r.engine or 1000, r.body or 1000
    r.mods = r.mods or json.encode({ modEngine = 3, color1 = 12 })
    rows[#rows + 1] = r
    return r
end
local function rowOf(plate) for _, r in ipairs(rows) do if r.plate == plate then return r end end end

local function conds(where, params, pi)
    local list = {}
    for part in (where .. ' AND '):gmatch('(.-) AND ') do
        local col, val = part:match('^%s*([%w_]+)%s*=%s*(.-)%s*$')
        if val == '?' then list[#list + 1] = { col, params[pi] } pi = pi + 1
        else list[#list + 1] = { col, tonumber(val) } end
    end
    return function(r)
        for _, c in ipairs(list) do
            local v = r[c[1]]
            if type(c[2]) == 'number' then v = tonumber(v) end
            if v ~= c[2] then return false end
        end
        return true
    end
end

local function select(sql, params)
    local where = sql:match('WHERE (.-)%s*LIMIT') or sql:match('WHERE (.-)%s*$')
    local match = conds(where, params or {}, 1)
    local out = {}
    for _, r in ipairs(rows) do if match(r) then out[#out + 1] = copy(r) end end
    return out
end

local function update(sql, params)
    local set, where = sql:match('SET (.-) WHERE (.*)$')
    local assigns, pi = {}, 1
    for part in (set .. ','):gmatch('(.-),') do
        local col, val = part:match('^%s*([%w_]+)%s*=%s*(.-)%s*$')
        if val == '?' then assigns[#assigns + 1] = { col, params[pi] } pi = pi + 1
        else assigns[#assigns + 1] = { col, tonumber(val) } end
    end
    local match = conds(where, params, pi)
    local n = 0
    for _, r in ipairs(rows) do
        if match(r) then n = n + 1 for _, a in ipairs(assigns) do r[a[1]] = a[2] end end
    end
    return n
end

local function query(sql, params)
    sql = sql:gsub('%s+', ' ')
    if sql:find('information_schema.COLUMNS', 1, true) then
        local l = {} for c in pairs(tableColumns) do l[#l + 1] = { name = c } end return l
    elseif sql:find('information_schema.STATISTICS', 1, true) then
        return copy(tableIndexes)
    elseif sql:find('^ALTER TABLE') then
        alters[#alters + 1] = sql
        local col = sql:match('ADD COLUMN `([%w_]+)`')
        if col then tableColumns[col] = true end
        local icol = sql:match('INDEX `[%w_]+` %(`([%w_]+)`%)')
        if icol then tableIndexes[#tableIndexes + 1] = { col = icol, non_unique = sql:find('UNIQUE') and 0 or 1 } end
        return { affectedRows = 0 }
    elseif sql:find('^SELECT') and sql:find('FROM player_vehicles') then
        return select(sql, params)
    elseif sql:find('^UPDATE player_vehicles') then
        return update(sql, params)
    end
    error('unexpected query: ' .. sql)
end

local dupes = 0
MySQL = {
    query = { await = query },
    single = { await = function(sql, p) return query(sql, p)[1] end },
    scalar = { await = function(sql, p)
        if sql:find('HAVING') then return dupes end
        local r = query(sql, p)[1]
        return r and 1 or nil
    end },
    update = setmetatable({ await = function(sql, p) return query(sql, p) end }, { __call = function(_, sql, p) return query(sql, p) end }),
}

-- ── fake core ──
local players, callbacks, notes, keysGiven, spawned = {}, {}, {}, {}, {}
local spawnHook, spawnFails = nil, false
local Core = {
    Functions = {}, Commands = {},
    Shared = { Vehicles = {
        sultan = { name = 'Sultan', brand = 'Karin', category = 'sports' },
        panto = { name = 'Panto', brand = 'Benefactor', category = 'compacts' },
        buzzard = { name = 'Buzzard', brand = 'Nagasaki', category = 'helicopters' },
        police = { name = 'Police Cruiser', brand = 'Vapid', category = 'emergency' },
    } },
}
function Core.Functions.GetPlayer(id) return players[id] end
function Core.Functions.Notify(id, text, kind) notes[#notes + 1] = { id = id, text = text, kind = kind } end
function Core.Functions.CreateCallback(name, fn) callbacks[name] = fn end
function Core.Functions.SpawnVehicle(src, model, coords, warp)
    if spawnHook then local h = spawnHook spawnHook = nil h() end
    if spawnFails then return 0 end
    nextEnt = nextEnt + 1
    ents[nextEnt] = { type = 2, plate = 'TEMP' .. nextEnt, coords = coords, model = joaat(model), seats = {}, owner = src }
    if warp then ents[nextEnt].seats[-1] = GetPlayerPed(src) end
    spawned[#spawned + 1] = nextEnt
    return nextEnt
end
local sqlFileRun = false
exports = setmetatable({}, {
    __call = function(_, name, fn) _G['export_' .. name] = fn end,
    __index = function(_, name)
        if name == 'vanta-core' then return { GetCoreObject = function() return Core end, ExecuteSqlFile = function(_, res, file) sqlFileRun = res == 'vanta-garages' and file == 'schema.sql' return true end } end
        if name == 'vanta-vehiclekeys' then return { GiveKeys = function(_, src, plate) keysGiven[#keysGiven + 1] = { src, plate } return true end } end
    end,
})

local function join(id, pos, job, gang, cash, bank)
    online[id] = true
    local p = { PlayerData = { citizenid = 'C' .. id, license = 'license:' .. id, job = job or { name = 'unemployed', type = 'none', onduty = false },
        gang = gang or { name = 'none' }, money = { cash = cash or 0, bank = bank or 0 } }, Functions = {} }
    function p.Functions.RemoveMoney(kind, amount)
        if p.PlayerData.money[kind] < amount then return false end
        p.PlayerData.money[kind] = p.PlayerData.money[kind] - amount
        return true
    end
    function p.Functions.AddMoney(kind, amount) p.PlayerData.money[kind] = p.PlayerData.money[kind] + amount return true end
    players[id] = p
    ents[1000 + id] = { type = 1, coords = pos }
    return p
end
local function moveTo(id, pos) ents[1000 + id].coords = pos end
local function car(plate, pos, model, driver)
    nextEnt = nextEnt + 1
    ents[nextEnt] = { type = 2, plate = plate, coords = pos, model = joaat(model or 'sultan'), seats = {}, owner = 1 }
    if driver then ents[nextEnt].seats[-1] = 1000 + driver end
    return nextEnt
end
-- vehicles that came out drive off their spawn points, so a test fails for its own reason and not "no spot"
local parkedAway = 0
local function clearSpots()
    for _, e in pairs(ents) do
        if e.type == 2 then
            for _, g in pairs(Config.Garages) do
                for _, s in ipairs(g.spawnPoint or {}) do
                    if math.abs(e.coords.x - s.x) < 5 and math.abs(e.coords.y - s.y) < 5 then
                        parkedAway = parkedAway + 1
                        e.coords = vector3(-3000 - parkedAway * 10, 0, 0)
                    end
                end
            end
        end
    end
end

local function cb(name, src, ...)
    now = now + 1000 -- past the rate limit
    local r = table.pack(nil)
    callbacks[name](src, function(...) r = table.pack(...) end, ...)
    return table.unpack(r, 1, r.n)
end
local function from(src, name, ...) now = now + 1000 _G.source = src net[name](...) _G.source = nil end
local function lastNote(id) for i = #notes, 1, -1 do if notes[i].id == id then return notes[i].text end end end
local function lastSent(name) for i = #sent, 1, -1 do if sent[i].name == name then return sent[i] end end end
local function liveWithPlate(plate) local n = 0 for _, e in pairs(ents) do if e.type == 2 and e.plate == plate then n = n + 1 end end return n end

-- ── load ──
loadFile('../vanta-core/shared/locale.lua')
loadFile('locales/en.lua')
loadFile('config.lua')
Config.AutoRespawn = true

-- rows from before a restart: one left out and lost, one still on the map, one the police sent to the depot
addRow({ citizenid = 'C1', vehicle = 'sultan', plate = 'LOST1', state = 0, garage = 'motelgarage' })
addRow({ citizenid = 'C1', vehicle = 'panto', plate = 'ONMAP1', state = 0, garage = 'motelgarage' })
addRow({ citizenid = 'C1', vehicle = 'sultan', plate = 'POLICE1', state = 0, depotprice = 750, garage = 'motelgarage' })
local onMapCar = car('ONMAP1', vector3(500, 500, 0), 'panto')

loadFile('server/schema.lua', true)
loadFile('server/main.lua', true)
local G = Garages

-- ── schema ──
check('schema.sql runs through vanta-core on start', sqlFileRun)
check('a complete table needs no changes', #alters == 0)
check('the garages are ready after setup', G.Ready)
tableColumns.status, tableColumns.drivingdistance, tableColumns.financetime = nil, nil, nil
tableIndexes = { { col = 'plate', non_unique = 1 }, { col = 'id', non_unique = 0 } }
local changes = Schema.Upgrade()
check('missing columns are added to an old qb table', tableColumns.status and tableColumns.drivingdistance and tableColumns.financetime, table.concat(changes, ', '))
check('a missing citizenid index is added', (function() for _, a in ipairs(alters) do if a:find('ADD INDEX `citizenid`') then return true end end end)())
check('the plate index becomes unique', (function() for _, a in ipairs(alters) do if a:find('ADD UNIQUE INDEX `plate_unique`') then return true end end end)())
check('every added column comes from the fixed list', (function() for _, a in ipairs(alters) do if a:find('ADD COLUMN') and not a:find('ADD COLUMN `[%w_]+` [A-Z]') then return false end end return true end)())
alters = {}
check('running it again changes nothing', #Schema.Upgrade() == 0 and #alters == 0)
tableIndexes = { { col = 'plate', non_unique = 1 }, { col = 'citizenid', non_unique = 1 } }
dupes = 3
changes = Schema.Upgrade()
check('duplicate plates: no unique index, a warning instead (no data touched)', #alters == 0 and changes[1] and changes[1]:find('WARNING'))
dupes = 0
local savedCols = tableColumns
tableColumns = {}
check('no table at all: nothing is attempted', #Schema.Upgrade() == 0)
tableColumns = savedCols
setFullSchema()

-- ── restart ──
check('a vehicle left out and gone goes back to its garage (AutoRespawn)', rowOf('LOST1').state == 1)
check('one still on the map stays out (a resource restart can\'t duplicate it)', rowOf('ONMAP1').state == 0 and G.IsOut('ONMAP1'))
check('a police depot price is kept (qb wiped it on restart)', rowOf('POLICE1').state == 0 and rowOf('POLICE1').depotprice == 750)
Config.AutoRespawn = false
addRow({ citizenid = 'C1', vehicle = 'sultan', plate = 'LOST2', state = 0, garage = 'motelgarage' })
G.ResetLeftOut()
check('with AutoRespawn off, lost vehicles go to the depot for Config.DepotFee', rowOf('LOST2').state == 0 and rowOf('LOST2').depotprice == Config.DepotFee)
Config.AutoRespawn = true

-- ── players and garages ──
local motel = Config.Garages.motelgarage
local motelPos = motel.takeVehicle
local A = join(1, motelPos, nil, nil, 100, 0)
join(2, vector3(motelPos.x + 1, motelPos.y, motelPos.z), nil, { name = 'ballas' })
join(3, Config.Garages.police.takeVehicle, { name = 'police', type = 'leo', onduty = true })
join(4, Config.Garages.police.takeVehicle)

addRow({ citizenid = 'C1', vehicle = 'sultan', plate = 'MINE1', garage = 'motelgarage', fuel = 63, engine = 870, body = 640 })
addRow({ citizenid = 'C2', vehicle = 'sultan', plate = 'THEIRS1', garage = 'motelgarage' })
addRow({ citizenid = 'C1', vehicle = 'panto', plate = 'ELSEWHERE', garage = 'casinogarage' })

-- listing
local list = cb('vanta-garages:server:List', 1, 'motelgarage')
local plates = {}
for _, v in ipairs(list and list.vehicles or {}) do plates[v.plate] = v end
check('the list has your vehicles parked here', plates.MINE1 and plates.MINE1.canTake and plates.MINE1.name == 'Sultan')
check('with fuel, engine and body as percentages', plates.MINE1 and plates.MINE1.fuel == 63 and plates.MINE1.engine == 87 and plates.MINE1.body == 64)
check('not other players\' vehicles', not plates.THEIRS1)
check('nor ones parked in another garage', not plates.ELSEWHERE)
moveTo(1, vector3(0, 0, 0))
check('listing from across the map is refused', cb('vanta-garages:server:List', 1, 'motelgarage') == nil and lastNote(1) == Lang:t('error.too_far'))
moveTo(1, motelPos)

-- ── taking out ──
local netId = cb('vanta-garages:server:TakeOut', 1, 'motelgarage', 'mine1')
check('taking out your own parked vehicle', netId and ents[netId] and ents[netId].plate == 'MINE1')
check('it spawns at a spawn point from the config', netId and ents[netId].coords == motel.spawnPoint[1])
check('the state becomes out', rowOf('MINE1').state == 0)
check('keys come from the server', keysGiven[#keysGiven] and keysGiven[#keysGiven][1] == 1 and keysGiven[#keysGiven][2] == 'MINE1')
local prep = lastSent('vanta-garages:client:Prepare')
check('the saved mods go to the vehicle\'s owner client, with the database plate', prep and prep.target == 1 and prep.args[2].props.modEngine == 3 and prep.args[2].props.plate == 'MINE1')
check('with the saved fuel, engine and body', prep and prep.args[2].fuel == 63 and prep.args[2].engine == 870 and prep.args[2].body == 640)
check('the fuel is also on the vehicle\'s state bag', states[netId] and states[netId].fuel == 63)
check('it is tracked', G.IsOut('MINE1') and _G.export_IsVehicleOut('MINE1'))

-- ── the duplicate exploit ──
clearSpots()
local before = #spawned
check('the same vehicle can\'t be taken out twice', cb('vanta-garages:server:TakeOut', 1, 'motelgarage', 'MINE1') == nil and #spawned == before)
from(1, 'qb-garages:server:updateVehicleState', 1, 'MINE1')
check('the old client event can\'t set it back to parked', rowOf('MINE1').state == 0)
rowOf('MINE1').state = 1 -- even if the row says parked (another resource, an admin edit)...
check('...a plate with a live vehicle is never spawned again', cb('vanta-garages:server:TakeOut', 1, 'motelgarage', 'MINE1') == nil and liveWithPlate('MINE1') == 1)
from(1, 'qb-garages:server:UpdateOutsideVehicle', 'MINE1', nil)
check('the old tracking event can\'t clear the tracked vehicle', G.IsOut('MINE1'))
rowOf('MINE1').state = 0
-- two requests at once: the second arrives while the first is still spawning
addRow({ citizenid = 'C1', vehicle = 'sultan', plate = 'RACE1', garage = 'motelgarage' })
local inner
spawnHook = function() now = now + 1000 inner = table.pack(G.TakeOut(1, 'motelgarage', 'RACE1')) end
Config.Garages.motelgarage.spawnPoint[2] = vector4(motelPos.x + 20, motelPos.y, motelPos.z, 0.0)
now = now + 1000
local first = G.TakeOut(1, 'motelgarage', 'RACE1')
check('a second request during the spawn is refused', first ~= nil and inner[1] == nil and inner[2] == 'vehicle_out')
check('only one vehicle exists for the plate', liveWithPlate('RACE1') == 1)
clearSpots()
-- a vehicle another resource spawned (e.g. the police impound lot) also counts
addRow({ citizenid = 'C1', vehicle = 'sultan', plate = 'LOTCAR', garage = 'motelgarage' })
car('LOTCAR', vector3(-500, 0, 0))
check('a plate already on the map (spawned elsewhere) can\'t be taken out', cb('vanta-garages:server:TakeOut', 1, 'motelgarage', 'LOTCAR') == nil and liveWithPlate('LOTCAR') == 1)

-- ── someone else's car ──
clearSpots()
before = #spawned
check('you can\'t take out someone else\'s car', cb('vanta-garages:server:TakeOut', 2, 'motelgarage', 'MINE1') == nil and cb('vanta-garages:server:TakeOut', 2, 'motelgarage', 'ELSEWHERE') == nil)
local nid = cb('qb-garages:server:spawnvehicle', 2, 'ELSEWHERE', nil, vector4(0, 0, 0, 0))
check('nor through the old qb callback (which spawned any plate at coords the client chose)', nid == nil and #spawned == before)

-- ── distance ──
clearSpots()
moveTo(1, vector3(0, 0, 0))
addRow({ citizenid = 'C1', vehicle = 'sultan', plate = 'FAR1', garage = 'motelgarage' })
check('taking out from far away is refused', cb('vanta-garages:server:TakeOut', 1, 'motelgarage', 'FAR1') == nil and rowOf('FAR1').state == 1)
moveTo(1, motelPos)
-- every spawn point taken: the server won't spawn on top of another vehicle
local blockers = {}
for i, s in ipairs(motel.spawnPoint) do blockers[i] = car('BLOCK' .. i, vector3(s.x + 1, s.y, s.z)) end
check('no free spawn point, no vehicle', cb('vanta-garages:server:TakeOut', 1, 'motelgarage', 'FAR1') == nil and lastNote(1) == Lang:t('error.no_spot') and rowOf('FAR1').state == 1)
for _, b in ipairs(blockers) do ents[b] = nil end
local farCar = cb('vanta-garages:server:TakeOut', 1, 'motelgarage', 'FAR1')
check('with a free spot it comes out (distance was the only problem)', farCar ~= nil)
if farCar then ents[farCar].seats[-1] = nil end

-- ── parking ──
local veh = netId
ents[veh].seats[-1] = 1001
ents[veh].coords = vector3(motelPos.x + 5, motelPos.y, motelPos.z)
ents[veh].engine, ents[veh].body = 512.4, 333.0
Entity(veh).state:set('fuel', 41.7)
local ok = cb('vanta-garages:server:Park', 1, 'motelgarage', veh,
    { modEngine = 4, modTurbo = true, color1 = 150, plate = 'OTHER', doorStatus = { [0] = true, [1] = false }, dirtLevel = 99, windowStatus = { [2] = false } }, 100)
local r = rowOf('MINE1')
check('parking your own vehicle', ok == true and r.state == 1 and r.garage == 'motelgarage')
check('engine and body are read on the server, not sent by the client', r.engine == 512 and r.body == 333)
check('fuel comes from the vehicle\'s state bag over what the client says', r.fuel == 41)
local mods = json.decode(r.mods)
check('client-sent upgrades and colours are ignored', mods.modEngine == 3 and mods.modTurbo == nil and mods.color1 == 12)
check('client-sent damage is kept, cleaned', mods.doorStatus and mods.doorStatus['0'] == true and mods.dirtLevel == 15 and mods.windowStatus['2'] == false)
check('the plate in the mods stays the real one', mods.plate == 'MINE1')
check('the server removes the vehicle', not ents[veh] and not G.IsOut('MINE1'))
check('and asks the driver to get out first', #left > 0)
check('it can be taken out again', cb('vanta-garages:server:TakeOut', 1, 'motelgarage', 'MINE1') ~= nil)
veh = nil
for id, e in pairs(ents) do if e.type == 2 and e.plate == 'MINE1' then veh = id end end
ents[veh].coords = vector3(motelPos.x + 3, motelPos.y, motelPos.z)
ents[veh].seats[-1] = 1001

-- passengers
ents[veh].seats[0] = 1002
check('everyone else has to get out first', cb('vanta-garages:server:Park', 1, 'motelgarage', veh) == false and ents[veh])
ents[veh].seats[0] = nil

-- not the driver / far away
ents[veh].seats[-1] = 1002
check('only the driver can park', cb('vanta-garages:server:Park', 1, 'motelgarage', veh) == false and ents[veh])
ents[veh].seats[-1] = 1001
ents[veh].coords = vector3(motelPos.x + 200, motelPos.y, motelPos.z)
ents[1001].coords = ents[veh].coords
check('parking far from the garage is refused', cb('vanta-garages:server:Park', 1, 'motelgarage', veh) == false and rowOf('MINE1').state == 0)
ents[veh].coords = vector3(motelPos.x + 3, motelPos.y, motelPos.z)
moveTo(1, motelPos)

-- ── storing a car you don't own ──
ents[veh].seats[-1] = 1002
check('someone else can\'t park your car', cb('vanta-garages:server:Park', 2, 'motelgarage', veh) == false and rowOf('MINE1').state == 0 and ents[veh])
check('nor through the old qb callback', cb('qb-garages:server:canDeposit', 2, 'MINE1', 'public', 'motelgarage', 1) == false and rowOf('MINE1').state == 0)
local npc = car('NPC123', vector3(motelPos.x + 4, motelPos.y, motelPos.z), 'sultan', 2)
check('nor park a car nobody owns', cb('vanta-garages:server:Park', 2, 'motelgarage', npc) == false and ents[npc])
ents[veh].seats[-1] = 1001

-- ── spoofed plates ──
-- a different model wearing your plate (the real one is out but gone, e.g. blown up and cleaned up)
local real = ents[veh]
ents[veh] = nil
local fake = car('MINE1', vector3(motelPos.x + 6, motelPos.y, motelPos.z), 'buzzard', 1)
check('a different model with your plate can\'t be parked', cb('vanta-garages:server:Park', 1, 'motelgarage', fake) == false and rowOf('MINE1').state == 0)
ents[veh] = real
ents[veh].seats[-1] = nil
Garages.Track('MINE1', veh)
-- the same model, but the tracked real vehicle still exists
ents[fake].model = joaat('sultan')
check('a copy of your car with your plate can\'t be parked while the real one exists', cb('vanta-garages:server:Park', 1, 'motelgarage', fake) == false and rowOf('MINE1').state == 0)
ents[fake] = nil
-- your plate on a car while yours is parked
addRow({ citizenid = 'C1', vehicle = 'sultan', plate = 'PARKED1', garage = 'motelgarage' })
local clone = car('PARKED1', vector3(motelPos.x + 6, motelPos.y, motelPos.z), 'sultan', 1)
check('a vehicle with the plate of a car that\'s already parked can\'t be parked', cb('vanta-garages:server:Park', 1, 'motelgarage', clone) == false and rowOf('PARKED1').state == 1)
ents[clone] = nil
-- the old callback: the client names a plate that isn't the car you're in
ents[veh].seats[-1] = 1001
check('the old callback\'s plate must be the car you drive', cb('qb-garages:server:canDeposit', 1, 'THEIRS1', 'public', 'motelgarage', 1) == false and rowOf('THEIRS1').state == 1)
check('the plate parked is the one on the vehicle you drive', cb('qb-garages:server:canDeposit', 1, 'MINE1', 'public', 'motelgarage', 1) == true and rowOf('MINE1').state == 1)

-- ── depot ──
local depot = Config.Garages.depotLot
moveTo(1, depot.takeVehicle)
A.PlayerData.money = { cash = 100, bank = 0 }
list = cb('vanta-garages:server:List', 1, 'depotLot')
plates = {}
for _, v in ipairs(list and list.vehicles or {}) do plates[v.plate] = v end
check('the depot lists a lost vehicle with Config.DepotFee', plates.LOST2 and plates.LOST2.price == Config.DepotFee)
check('and one the police sent there with their price', plates.POLICE1 and plates.POLICE1.price == 750)
check('not one that\'s still on the map', not plates.ONMAP1 and not plates.RACE1)
before = #spawned
check('without the money, nothing comes out', cb('vanta-garages:server:TakeOut', 1, 'depotLot', 'POLICE1') == nil and #spawned == before and lastNote(1) == Lang:t('error.not_enough'))
A.PlayerData.money = { cash = 100, bank = 1000 }
check('the depot price is paid from the bank when cash is short', cb('vanta-garages:server:TakeOut', 1, 'depotLot', 'POLICE1') ~= nil and A.PlayerData.money.bank == 250 and A.PlayerData.money.cash == 100)
check('then it is out and the price is cleared', rowOf('POLICE1').state == 0 and rowOf('POLICE1').depotprice == 0)
check('and it can\'t be paid out a second time', cb('vanta-garages:server:TakeOut', 1, 'depotLot', 'POLICE1') == nil)
for id, e in pairs(ents) do if e.plate == 'POLICE1' then e.coords = vector3(0, 0, 0) end end -- driven off the spawn point
A.PlayerData.money = { cash = 600, bank = 0 }
check('cash is used first', cb('vanta-garages:server:TakeOut', 1, 'depotLot', 'LOST2') ~= nil and A.PlayerData.money.cash == 100)
check('a vehicle still on the map can\'t be fetched from the depot', cb('vanta-garages:server:TakeOut', 1, 'depotLot', 'ONMAP1') == nil)
addRow({ citizenid = 'C1', vehicle = 'sultan', plate = 'SEIZED1', state = 2, garage = 'motelgarage' })
A.PlayerData.money = { cash = 5000, bank = 0 }
check('a seized vehicle stays with the police', cb('vanta-garages:server:TakeOut', 1, 'depotLot', 'SEIZED1') == nil and rowOf('SEIZED1').state == 2)
addRow({ citizenid = 'C1', vehicle = 'sultan', plate = 'LOST3', state = 0, depotprice = 300, garage = 'motelgarage' })
clearSpots()
spawnFails = true
check('if the spawn fails the fee is refunded', cb('vanta-garages:server:TakeOut', 1, 'depotLot', 'LOST3') == nil and A.PlayerData.money.cash == 5000 and rowOf('LOST3').state == 0)
spawnFails = false
addRow({ citizenid = 'C2', vehicle = 'sultan', plate = 'OTHERLOST', state = 0, depotprice = 100, garage = 'motelgarage' })
check('you can\'t pay out someone else\'s car', cb('vanta-garages:server:TakeOut', 1, 'depotLot', 'OTHERLOST') == nil and A.PlayerData.money.cash == 5000)
from(1, 'qb-garages:server:PayDepotPrice', { plate = 'OTHERLOST' })
check('nor through the old qb event', rowOf('OTHERLOST').state == 0 and A.PlayerData.money.cash == 5000)
moveTo(1, vector3(0, 0, 0))
check('the depot checks distance too', cb('vanta-garages:server:TakeOut', 1, 'depotLot', 'LOST3') == nil and A.PlayerData.money.cash == 5000)
moveTo(1, depot.takeVehicle)
check('vehicles can\'t be parked at the depot', cb('vanta-garages:server:Park', 1, 'depotLot', veh) == false)

-- ── job and gang garages ──
local pd = Config.Garages.police
addRow({ citizenid = 'C3', vehicle = 'police', plate = 'COP1', garage = 'police' })
addRow({ citizenid = 'C4', vehicle = 'sultan', plate = 'CIV1', garage = 'police' })
check('a civilian can\'t use the police garage', cb('vanta-garages:server:List', 4, 'police') == nil and cb('vanta-garages:server:TakeOut', 4, 'police', 'CIV1') == nil)
list = cb('vanta-garages:server:List', 3, 'police')
check('an officer can (job checked on the server)', list and #list.vehicles == 1 and list.vehicles[1].plate == 'COP1')
local cop = cb('vanta-garages:server:TakeOut', 3, 'police', 'COP1')
check('and takes out their car there', cop ~= nil)
ents[cop].coords = vector3(pd.takeVehicle.x + 2, pd.takeVehicle.y, pd.takeVehicle.z)
players[3].PlayerData.job = { name = 'unemployed', type = 'none' }
check('after leaving the job they can\'t park there', cb('vanta-garages:server:Park', 3, 'police', cop) == false and rowOf('COP1').state == 0)
players[3].PlayerData.job = { name = 'police', type = 'leo', onduty = true }
check('back in the job, they can', cb('vanta-garages:server:Park', 3, 'police', cop) == true and rowOf('COP1').state == 1)
-- shared job garages: other members' vehicles parked there
join(5, pd.takeVehicle, { name = 'police', type = 'leo', onduty = true })
check('without shared job garages, others\' cars stay private', cb('vanta-garages:server:TakeOut', 5, 'police', 'COP1') == nil)
Config.SharedJobGarages = true
list = cb('vanta-garages:server:List', 5, 'police')
check('with them, members see the cars parked there', list and #list.vehicles == 2)
local shared = cb('vanta-garages:server:TakeOut', 5, 'police', 'COP1')
check('and can take them out', shared ~= nil)
ents[shared].coords = vector3(pd.takeVehicle.x + 2, pd.takeVehicle.y, pd.takeVehicle.z)
check('and park them back', cb('vanta-garages:server:Park', 5, 'police', shared) == true and rowOf('COP1').state == 1)
check('but non-members still can\'t', cb('vanta-garages:server:TakeOut', 4, 'police', 'COP1') == nil)
Config.SharedJobGarages = false
local ballas = Config.Garages.ballas
moveTo(2, ballas.takeVehicle)
moveTo(1, ballas.takeVehicle)
addRow({ citizenid = 'C2', vehicle = 'sultan', plate = 'GANG2', garage = 'ballas' })
addRow({ citizenid = 'C1', vehicle = 'sultan', plate = 'GANG1', garage = 'ballas' })
check('a gang member uses their gang\'s garage', cb('vanta-garages:server:TakeOut', 2, 'ballas', 'GANG2') ~= nil)
check('others can\'t, even for their own car parked there', cb('vanta-garages:server:TakeOut', 1, 'ballas', 'GANG1') == nil)

-- ── class system ──
Config.ClassSystem = true
moveTo(1, motelPos)
addRow({ citizenid = 'C1', vehicle = 'buzzard', plate = 'HELI1', garage = 'motelgarage' })
check('with the class system, a car garage won\'t give out a helicopter', cb('vanta-garages:server:TakeOut', 1, 'motelgarage', 'HELI1') == nil)
Config.ClassSystem = false

-- ── house garages without a housing resource ──
check('without a housing resource there are no house garages', G.Garage('somehouse') == nil and cb('vanta-garages:server:TakeOut', 1, 'somehouse', 'MINE1') == nil)
local houses = cb('vanta-garages:server:HouseGarages', 1)
check('and the house list is empty', type(houses) == 'table' and #houses == 0)
check('the old house event no longer rewrites the garage list', (function() from(1, 'qb-garages:server:syncGarage', {}) return Config.Garages.motelgarage ~= nil end)())

-- ── locating ──
sent = {}
from(1, 'vanta-garages:server:Locate', 'ONMAP1')
check('you can locate your own vehicle that\'s out', lastSent('vanta-garages:client:Waypoint') and lastSent('vanta-garages:client:Waypoint').args[1].x == 500)
sent = {}
from(2, 'vanta-garages:server:Locate', 'ONMAP1')
from(2, 'qb-garages:server:trackVehicle', 'ONMAP1')
check('but not someone else\'s (qb tracked any plate)', lastSent('vanta-garages:client:Waypoint') == nil)

-- ── props and exports ──
local clean = G.CleanProps({ modEngine = 4, plate = 'X', tankHealth = 5000, doorStatus = { [0] = true, [99] = true, [1] = 'yes' }, tireBurstState = 'nope' })
check('CleanProps keeps only damage fields, clamped', clean.modEngine == nil and clean.plate == nil and clean.tankHealth == 1000 and clean.doorStatus['0'] == true and clean.doorStatus['99'] == nil and clean.doorStatus['1'] == nil and clean.tireBurstState == nil)
check('G.Plate trims and rejects junk', G.Plate('  ab 12  ') == 'AB 12' and G.Plate(12) == nil and G.Plate('') == nil and G.Plate(string.rep('A', 40)) == nil)
local lone = car('TRACKME', vector3(9, 9, 9))
addRow({ citizenid = 'C1', vehicle = 'sultan', plate = 'TRACKME', garage = 'motelgarage' })
check('TrackVehicle export', _G.export_TrackVehicle('TRACKME', lone) == true and G.IsOut('TRACKME') and rowOf('TRACKME').state == 0)
check('TrackVehicle refuses a vehicle with a different plate', _G.export_TrackVehicle('OTHER', lone) == false)
check('qb-garages exports', type(_G.export_getAllGarages()) == 'table' and #_G.export_getAllGarages() > 10)
local phone = cb('qb-garages:server:GetPlayerVehicles', 1)
check('qb-phone\'s vehicle list only has your vehicles', phone and #phone > 3 and (function() for _, v in ipairs(phone) do if v.plate == 'THEIRS1' then return false end end return true end)())

-- ── rate limit ──
now = now + 1000
G.TakeOut(1, 'motelgarage', 'NONE')
local _, err = G.TakeOut(1, 'motelgarage', 'NONE')
check('requests are rate limited', err == 'slow_down')

-- ── client files load (syntax) ──
for _, file in ipairs({ 'client/main.lua', 'lib/zones.lua', 'fxmanifest.lua' }) do
    local f = assert(io.open(file, 'rb'))
    local src = f:read('a')
    f:close()
    local fn, err = load(src, '@' .. file)
    check(file .. ' compiles', fn ~= nil, err)
end

-- ── every text key exists ──
for _, file in ipairs({ 'server/main.lua', 'client/main.lua' }) do
    local f = assert(io.open(file, 'rb'))
    local src = f:read('a')
    f:close()
    for key in src:gmatch("Lang:t%('([%w_%.]+)'") do
        if key:sub(-1) ~= '.' then check('English has ' .. key, Lang:t(key) ~= key) end
    end
end
for _, key in ipairs({ 'not_ready', 'slow_down', 'no_access', 'too_far', 'not_owned', 'vehicle_out', 'not_in_garage', 'seized', 'no_spot',
    'not_enough', 'spawn_failed', 'not_driver', 'vehicle_occupied', 'not_correct_type', 'depot_park' }) do
    check('English has error.' .. key, Lang:t('error.' .. key) ~= 'error.' .. key)
end

realPrint(('%d passed, %d failed'):format(passes, failures))
os.exit(failures == 0 and 0 or 1)
