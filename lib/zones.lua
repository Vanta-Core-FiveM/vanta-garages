-- Box zones with enter/leave callbacks. Replaces the PolyZone dependency: the garages only need to know when
-- the player walks or drives into the area around each garage.

Zones = {}

local zones = {}
local running = false

--- Whether a point is inside a box (heading in degrees, as GTA uses; width on the box's X, length on Y).
function Zones.InBox(p, box)
    if box.minZ and p.z < box.minZ then return false end
    if box.maxZ and p.z > box.maxZ then return false end
    local dx, dy = p.x - box.center.x, p.y - box.center.y
    local h = math.rad(box.heading or 0.0)
    local c, s = math.cos(h), math.sin(h)
    local x, y = dx * c + dy * s, -dx * s + dy * c
    return math.abs(x) <= box.width / 2 and math.abs(y) <= box.length / 2
end

local function watch()
    if running then return end
    running = true
    CreateThread(function()
        while #zones > 0 do
            local p = GetEntityCoords(PlayerPedId())
            for i = 1, #zones do
                local zone = zones[i]
                local inside = Zones.InBox(p, zone)
                if inside ~= zone.inside then
                    zone.inside = inside
                    local fn = inside and zone.onEnter or zone.onLeave
                    if fn then fn(zone) end
                end
            end
            Wait(250)
        end
        running = false
    end)
end

--- Adds a box zone. `data` is kept on the zone for the callbacks.
--- @return table zone
function Zones.AddBox(center, length, width, options, onEnter, onLeave)
    options = options or {}
    local zone = {
        center = vector3(center.x, center.y, center.z),
        length = length,
        width = width,
        heading = options.heading or 0.0,
        minZ = options.minZ,
        maxZ = options.maxZ,
        data = options.data,
        inside = false,
        onEnter = onEnter,
        onLeave = onLeave,
    }
    zones[#zones + 1] = zone
    watch()
    return zone
end
