fx_version 'cerulean'
game 'gta5'
lua54 'yes'
name 'vanta-garages'
author 'Vanta Core (based on qb-garages by Kakarot)'
description 'Garages and depots for Vanta Core: owns player_vehicles; parking, taking out and depot fees, all decided by the server'
version '2.0.0'
repository 'https://github.com/Vanta-Core-FiveM/vanta-garages'

-- Resources that use qb-garages's exports and events keep working.
provide 'qb-garages'

shared_scripts {
    '@vanta-core/shared/locale.lua',
    'locales/en.lua',
    'config.lua',
}

client_scripts {
    'lib/zones.lua',
    'client/main.lua',
}

server_scripts {
    '@oxmysql/lib/MySQL.lua',
    'server/schema.lua',
    'server/main.lua',
}

ui_page 'html/index.html'

files {
    'html/index.html',
    'html/vanta.css',
    'html/garage.css',
    'html/app.js',
}

dependencies {
    'vanta-core',
    'oxmysql',
}
