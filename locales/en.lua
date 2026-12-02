local Translations = {
    error = {
        no_vehicles = 'There are no vehicles here',
        not_owned = 'This vehicle can\'t be parked here',
        not_correct_type = 'You can\'t park this type of vehicle here',
        not_enough = 'Not enough money (cash or bank)',
        no_garage = 'None',
        vehicle_occupied = 'Everyone else has to get out first',
        vehicle_not_tracked = 'Could not find the vehicle',
        no_spot = 'All parking spots are taken, try again in a moment',
        no_access = 'You can\'t use this garage',
        too_far = 'You are too far from the garage',
        not_driver = 'You have to be in the driver\'s seat',
        vehicle_out = 'That vehicle is already out',
        not_in_garage = 'That vehicle isn\'t parked here',
        seized = 'That vehicle was seized by the police',
        spawn_failed = 'The vehicle could not be brought out',
        slow_down = 'Slow down',
        not_ready = 'The garage isn\'t ready yet',
        depot_park = 'You can\'t park at the depot',
    },
    success = {
        vehicle_parked = 'Vehicle parked',
        vehicle_out = 'Your vehicle is ready',
        vehicle_tracked = 'Vehicle marked on your map',
        depot_paid = 'Paid $%{price} at the depot',
    },
    status = {
        out = 'Out',
        garaged = 'Parked',
        depot = 'Depot',
        impound = 'Seized by police',
        house = 'House',
    },
    info = {
        car_e = '[E] Garage',
        sea_e = '[E] Boathouse',
        air_e = '[E] Hangar',
        rig_e = '[E] Rig lot',
        depot_e = '[E] Depot',
        house_garage = '[E] House garage',
        park_e = '[E] Park vehicle',
        open = 'Open garage',
        house = 'House garage',
    },
}

Lang = Lang or Locale:new({
    phrases = Translations,
    warnOnMissing = true
})
