-- player_vehicles setup. schema.sql creates the table on a fresh database. A database from an older qb
-- install may already have the table without some columns or indexes; Schema.Upgrade adds what's missing
-- without touching existing data. It asks information_schema rather than using ADD COLUMN IF NOT EXISTS, so it
-- works on MySQL as well as MariaDB.

Schema = {}

-- qb's standard columns, in order, with the definition to add each one with
Schema.Columns = {
    { 'license', 'VARCHAR(50) DEFAULT NULL' },
    { 'citizenid', 'VARCHAR(50) DEFAULT NULL' },
    { 'vehicle', 'VARCHAR(50) DEFAULT NULL' },
    { 'hash', 'VARCHAR(50) DEFAULT NULL' },
    { 'mods', 'LONGTEXT DEFAULT NULL' },
    { 'plate', "VARCHAR(50) NOT NULL DEFAULT ''" },
    { 'fakeplate', 'VARCHAR(50) DEFAULT NULL' },
    { 'garage', 'VARCHAR(50) DEFAULT NULL' },
    { 'fuel', 'INT(11) DEFAULT 100' },
    { 'engine', 'FLOAT DEFAULT 1000' },
    { 'body', 'FLOAT DEFAULT 1000' },
    { 'state', 'INT(11) DEFAULT 1' },
    { 'depotprice', 'INT(11) NOT NULL DEFAULT 0' },
    { 'drivingdistance', 'INT(50) DEFAULT NULL' },
    { 'status', 'TEXT DEFAULT NULL' },
    { 'balance', 'INT(11) NOT NULL DEFAULT 0' },
    { 'paymentamount', 'INT(11) NOT NULL DEFAULT 0' },
    { 'paymentsleft', 'INT(11) NOT NULL DEFAULT 0' },
    { 'financetime', 'INT(11) NOT NULL DEFAULT 0' },
}

local TABLE = 'player_vehicles'

--- The columns the table has now, as a set.
function Schema.ExistingColumns()
    local rows = MySQL.query.await([[SELECT COLUMN_NAME AS name FROM information_schema.COLUMNS
        WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = ?]], { TABLE }) or {}
    local set = {}
    for _, r in ipairs(rows) do set[(r.name or r.COLUMN_NAME):lower()] = true end
    return set
end

--- Indexes that start with a column: { [column] = { any = bool, unique = bool } }.
function Schema.ExistingIndexes()
    local rows = MySQL.query.await([[SELECT COLUMN_NAME AS col, NON_UNIQUE AS non_unique FROM information_schema.STATISTICS
        WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = ? AND SEQ_IN_INDEX = 1]], { TABLE }) or {}
    local set = {}
    for _, r in ipairs(rows) do
        local col = (r.col or ''):lower()
        set[col] = set[col] or { any = false, unique = false }
        set[col].any = true
        if tonumber(r.non_unique) == 0 then set[col].unique = true end
    end
    return set
end

--- Adds missing columns and indexes. Returns the list of changes made (for the log and the tests).
function Schema.Upgrade()
    local changes = {}
    local have = Schema.ExistingColumns()
    if not next(have) then return changes end -- no table (schema.sql failed): nothing to upgrade
    for _, col in ipairs(Schema.Columns) do
        if not have[col[1]] then
            -- names and definitions are fixed above, never from input
            MySQL.query.await(('ALTER TABLE `%s` ADD COLUMN `%s` %s'):format(TABLE, col[1], col[2]))
            changes[#changes + 1] = 'column ' .. col[1]
        end
    end

    local idx = Schema.ExistingIndexes()
    if not (idx.citizenid and idx.citizenid.any) then
        MySQL.query.await(('ALTER TABLE `%s` ADD INDEX `citizenid` (`citizenid`)'):format(TABLE))
        changes[#changes + 1] = 'index citizenid'
    end
    if not (idx.plate and idx.plate.unique) then
        -- One row per plate is what the garages rely on. Old databases can hold duplicates; then keep a plain
        -- index and say so, rather than fail or delete anyone's car.
        local dupes = tonumber(MySQL.scalar.await(('SELECT COUNT(*) FROM (SELECT plate FROM `%s` GROUP BY plate HAVING COUNT(*) > 1) d'):format(TABLE))) or 0
        if dupes == 0 then
            MySQL.query.await(('ALTER TABLE `%s` ADD UNIQUE INDEX `plate_unique` (`plate`)'):format(TABLE))
            changes[#changes + 1] = 'unique index plate'
        else
            if not (idx.plate and idx.plate.any) then
                MySQL.query.await(('ALTER TABLE `%s` ADD INDEX `plate` (`plate`)'):format(TABLE))
                changes[#changes + 1] = 'index plate'
            end
            changes[#changes + 1] = ('WARNING: %d plates are used by more than one vehicle; fix them, then restart to add the unique index'):format(dupes)
        end
    end
    return changes
end
