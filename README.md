# vanta-garages

Garages and depots for [Vanta Core](https://github.com/Vanta-Core-FiveM/vanta-core). Forked from qb-garages.

- **Owns `player_vehicles`:** creates the table on start (qb's standard columns, so qb databases and other
  resources keep working) and adds any column or index an older qb table is missing.
- **Public garages:** park the car you're driving (`[E]` in the parking area) and take it out again from the
  garage list, which shows each vehicle's name, plate, fuel, engine, body and where it is.
- **Job and gang garages:** only for that job (or job type, e.g. `leo`) or gang. With `Config.SharedJobGarages`,
  members share every vehicle parked there.
- **Depots:** vehicles that were lost (left out and gone from the map) or sent to the depot by the police come back
  for a fee, paid from cash, then the bank.
- **Restarts:** vehicles left out go back to their garage (`Config.AutoRespawn`) or to the depot. Vehicles still
  on the map stay out, and police depot fees are kept.
- **Locate:** mark a vehicle that's out on your map.
- **Blips** for every garage with `showBlip` (job and gang garages only for their members), vanta-target on foot or
  `[E]` prompts, and a Vanta UI page.

## Requirements

- [vanta-core](https://github.com/Vanta-Core-FiveM/vanta-core) and [oxmysql](https://github.com/overextended/oxmysql)
- [vanta-vehiclekeys](https://github.com/Vanta-Core-FiveM/vanta-vehiclekeys) (keys for vehicles taken out)
- Optional: [vanta-target](https://github.com/Vanta-Core-FiveM/vanta-target), a fuel resource with
  `GetFuel` / `SetFuel` exports (`Config.FuelResource`)

## Installation

Put this folder in your `resources` directory and add, after `vanta-core`:

```cfg
ensure vanta-garages
```

It also answers to the `qb-garages` name. The table is created on start, so there's no SQL to import.
Settings and garages are in `config.lua`.

### House garages

House garages need a housing resource with qb-houses's `hasKey(license, citizenid, house)` export and the
`houselocations` table (`Config.HouseResources`). There is no converted housing resource yet, so by default house
garages simply don't exist: the qb-houses events (`qb-garages:client:setHouseGarage`, `addHouseGarage`,
`houseGarageConfig`) are still accepted and do nothing. When a housing resource runs, the server builds each house
garage from `houselocations` and checks the key itself.

### For other resources

```lua
-- server
exports['vanta-garages']:IsVehicleOut(plate)          -- true if a vehicle with this plate is on the map
exports['vanta-garages']:TrackVehicle(plate, vehicle) -- after you spawn an owned vehicle (entity or net id)
exports['vanta-garages']:getAllGarages()              -- the garages (qb-garages name)
```

States in `player_vehicles.state`: `0` out (or at the depot when `depotprice > 0`, or lost when it's gone from the
map), `1` in a garage (`garage` says which), `2` seized by the police. A resource that spawns an owned vehicle
itself (a vehicle shop, the police impound lot) should set the state to `0` and call `TrackVehicle`; even without
that, the garages won't spawn a plate that's already on the map.

qb-garages's callbacks and events still work and go through the same checks: `GetGarageVehicles`, `IsSpawnOk`,
`spawnvehicle`, `canDeposit`, `PayDepotPrice`, `trackVehicle`, `UpdateOutsideVehicle` (can only add tracking),
`GetPlayerVehicles` (qb-phone) and `getHouseGarage`.

## Security

The server decides everything; a client only names a garage and a plate.

- **Taking out:** you must be at that garage, be allowed to use it (job, gang, house key), and own the vehicle (or
  share it through a job/gang garage). It must be parked (or at the depot) and not already on the map. The server
  picks a free spawn point from the config, spawns the vehicle, sets the plate from the database, gives keys and
  sends the saved mods to the client that owns the vehicle.
- **One vehicle per plate:** a plate being taken out or parked is locked until that's finished, and a plate that's
  on the map (tracked, or any vehicle on the server with that plate) is never spawned again.
- **Parking:** you must be driving the vehicle, in the garage's parking area, with nobody else in it. The plate is
  read off the vehicle, the model must match the database, the row must be "out", and if the real vehicle is known
  it must be this one. Engine and body health are read on the server, fuel from the vehicle's state bag where a
  fuel resource sets one. From the client only visible damage (doors, windows, tyres, dirt, tank) is taken, cleaned
  and size-limited; upgrades and colours are never taken from a client.
- **Depot:** only your own vehicles, only when they're not on the map, at the depot, for the price on the server.
  If the spawn fails the fee is refunded.
- Requests are rate limited.

### Changes from qb-garages

- **Spawning the same car twice:** the spawn callback didn't check the vehicle's state or whether it was already
  out, the "is it out" check was a separate callback the client could skip, and any client could clear a plate's
  tracked vehicle (`UpdateOutsideVehicle` with nil) or set any state (`updateVehicleState`). Restarting the
  resource also put every out vehicle back in the garage while it was still on the map.
- **Taking a car out anywhere:** the spawn callback used coordinates sent by the client, with no distance check
  to any garage.
- **Free depot:** depot vehicles could be taken out without paying (the client chose whether to call the pay event),
  and `PayDepotPrice` charged for any plate without checking it was yours.
- **Parking a car that isn't the one you drive:** `canDeposit` took the plate from the client, so a player could
  "park" their car from anywhere while it was still on the map (then take out a second copy), or park a cheap car
  wearing the plate of an expensive one.
- **Free repairs and fuel:** `updateVehicleStats` saved whatever fuel, engine and body the client sent, and
  `qb-mechanicjob:server:SaveVehicleProps` saved whatever properties (upgrades included) the client sent.
- **Rewriting the garages:** `syncGarage` replaced the server's whole garage list with one sent by any client.
- **Tracking anyone:** `trackVehicle` showed where any plate was, not just your own.
- **Job and gang garages** were only checked on the client.
- Restarts with `AutoRespawn` wiped depot fees the police had set; without it, the fee was a fixed 500.
- `player_vehicles` was a manual SQL import; now it's created and upgraded on start.
- Replaced: PolyZone (box zones in `lib/zones.lua`), the jQuery page and logo with the Vanta UI. No external scripts.
- Only the English locale is kept: the other locales' texts no longer matched the new messages.

## Testing

```sh
lua tools/test_server.lua
```

Runs the server code against fake natives and an in-memory `player_vehicles` (127 checks: the schema helper on
fresh, old and duplicate-plate tables; restarts; the duplicate-spawn exploit including two requests at once and
plates spawned by other resources; someone else's car; distance and spawn points; parking, cars you don't own and
spoofed plates; what's saved on parking; the depot and its payment and refund; job, gang and shared garages; the
class system; house garages without a housing resource; locating; the qb-garages compatibility names; exports;
rate limits; that the client files compile; every text key).

## Credits

Based on qb-garages by Kakarot and the QBCore Framework team; their history is kept in this repository's git log.

## License

GPL-3.0, like qb-garages (see LICENSE).
