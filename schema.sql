-- vanta-garages owns player_vehicles: every character's vehicles. Created on start by vanta-core's
-- ExecuteSqlFile; an existing table (from an older qb install) is left alone here, and server/schema.lua then
-- adds any column or index it is missing.
--
-- state: 0 = out (on the map, or lost / at the depot when depotprice > 0), 1 = in a garage, 2 = seized by police
-- Read by: vanta-phone (Garage app), vanta-policejob (impound), vanta-mechanicjob (mods, status, mileage),
-- vanta-scrapyard and vanta-vehiclekeys (owned check), vanta-core (deleted with the character).

CREATE TABLE IF NOT EXISTS `player_vehicles` (
    `id` INT(11) NOT NULL AUTO_INCREMENT,
    `license` VARCHAR(50) DEFAULT NULL,
    `citizenid` VARCHAR(50) DEFAULT NULL,
    `vehicle` VARCHAR(50) DEFAULT NULL,        -- model name
    `hash` VARCHAR(50) DEFAULT NULL,
    `mods` LONGTEXT DEFAULT NULL,              -- vehicle properties (JSON)
    `plate` VARCHAR(50) NOT NULL,
    `fakeplate` VARCHAR(50) DEFAULT NULL,
    `garage` VARCHAR(50) DEFAULT NULL,
    `fuel` INT(11) DEFAULT 100,
    `engine` FLOAT DEFAULT 1000,
    `body` FLOAT DEFAULT 1000,
    `state` INT(11) DEFAULT 1,
    `depotprice` INT(11) NOT NULL DEFAULT 0,
    `drivingdistance` INT(50) DEFAULT NULL,
    `status` TEXT DEFAULT NULL,
    `balance` INT(11) NOT NULL DEFAULT 0,
    `paymentamount` INT(11) NOT NULL DEFAULT 0,
    `paymentsleft` INT(11) NOT NULL DEFAULT 0,
    `financetime` INT(11) NOT NULL DEFAULT 0,
    PRIMARY KEY (`id`),
    UNIQUE KEY `plate_unique` (`plate`),
    KEY `citizenid` (`citizenid`),
    KEY `license` (`license`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
