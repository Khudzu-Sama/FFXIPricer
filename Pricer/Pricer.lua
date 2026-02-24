_addon.name     = 'Pricer'
_addon.author   = 'Khudzu'
_addon.version  = '1.0'
_addon.commands = {'pricer', 'pr'}

local res  = require('res')
local json = require('json')

-- HTTP via LuaSocket + LuaSSL (both ship with Windower)
local ltn12    = require('ltn12')
local http_lib = require('socket.http')
local https_ok, https_lib = pcall(require, 'ssl.https')

-- ============================================================
-- Configuration
-- ============================================================
local SERVER = 'Odin'

-- Items sold in stacks of 99; price is looked up per-stack.
-- Key   = item name as it appears in-game
-- Value = URL slug used on FFXIAH's stack page
local STACKED_ITEMS = {
    ['Heroism Crystal']   = 'heroism-crystal',
    ['Heroism Aggregate'] = 'heroism-aggregate',
}

-- Which bags to scan (0=Inventory, 5=Satchel, 6=Sack, 7=Case)
local BAGS = {0}

-- ============================================================
-- Chat helpers
-- ============================================================
-- Windower chat color codes (feel free to adjust)
local CLR = {
    info    = 207,   -- white/bright
    item    = 1,     -- default
    found   = 158,   -- green
    missing = 39,    -- orange
    total   = 160,   -- gold
    sep     = 8,     -- dark gray
}

local function chat(color, msg)
    windower.add_to_chat(color, '[Pricer] ' .. tostring(msg))
end

-- ============================================================
-- Utilities
-- ============================================================
local function url_encode(s)
    return (s:gsub('([^%w%-%.%_%~ ])', function(c)
        return ('%%%02X'):format(c:byte())
    end):gsub(' ', '+'))
end

local function commas(n)
    -- Format a number with thousands separators: 1234567 -> "1,234,567"
    return tostring(math.floor(n))
        :reverse()
        :gsub('(%d%d%d)', '%1,')
        :reverse()
        :gsub('^,', '')
end

-- ============================================================
-- Inventory reader
-- ============================================================
local function read_inventory()
    local items = {}

    for _, bag_id in ipairs(BAGS) do
        local bag = windower.ffxi.get_items(bag_id)
        for _, slot in ipairs(bag.items) do
            if slot.id ~= 0 then
                local r = res.items[slot.id]
                if r then
                    local name = r.en
                    items[name] = (items[name] or 0) + slot.count
                end
            end
        end
    end

    return items
end

-- ============================================================
-- HTTP
-- ============================================================
local USER_AGENT = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64)'

local function http_get(url)
    local body = {}
    -- Use ssl.https for https:// URLs if available, otherwise fall back
    local lib = (https_ok and url:sub(1, 5) == 'https') and https_lib or http_lib

    local ok, code = lib.request {
        url     = url,
        headers = { ['User-Agent'] = USER_AGENT },
        sink    = ltn12.sink.table(body),
    }

    if ok and code == 200 then
        return table.concat(body)
    end
    return nil
end

-- ============================================================
-- FFXIAH price lookup
-- ============================================================
local function extract_median(html, server)
    -- FFXIAH embeds price data as:  Item.server_medians = [...];
    -- %b[] matches balanced square brackets, handling any nested arrays
    local json_str = html:match('Item%.server_medians%s*=%s*(%b[])')
    if not json_str then return nil end

    local ok, data = pcall(json.decode, json_str)
    if not ok or type(data) ~= 'table' then return nil end

    for _, entry in ipairs(data) do
        if entry.server_name == server then
            return tonumber(entry.median)
        end
    end
    return nil
end

local function fetch_price(item_name)
    local url = 'https://www.ffxiah.com/search/item?q=' .. url_encode(item_name)
    local html = http_get(url)
    if not html then return nil end

    -- Stacked items need the stack-specific page (?stack=1)
    if STACKED_ITEMS[item_name] then
        local item_id = html:match('Item%.id%s*=%s*(%d+)')
        if item_id then
            local stack_url = ('https://www.ffxiah.com/item/%s/%s/?stack=1')
                :format(item_id, STACKED_ITEMS[item_name])
            coroutine.sleep(0.5)
            html = http_get(stack_url)
            if not html then return nil end
        end
    end

    return extract_median(html, SERVER)
end

-- ============================================================
-- Main routine (runs in a scheduled coroutine)
-- ============================================================
local function run()
    chat(CLR.info, 'Reading inventory...')
    local inventory = read_inventory()

    if not next(inventory) then
        chat(CLR.missing, 'Inventory appears empty. Are you logged in?')
        return
    end

    local results    = {}
    local grand_total = 0

    for name, count in pairs(inventory) do
        local lookup_count = count
        local skip = false

        if STACKED_ITEMS[name] then
            lookup_count = math.floor(count / 99)
            if lookup_count == 0 then
                skip = true  -- not even one full stack; nothing to value
            end
        end

        if not skip then
            chat(CLR.item, 'Fetching: ' .. name .. ' (x' .. lookup_count .. ')')

            local price = fetch_price(name)
            if price then
                local item_total = price * lookup_count
                grand_total = grand_total + item_total
                results[#results + 1] = {
                    name  = name,
                    count = lookup_count,
                    price = price,
                    total = item_total,
                }
                chat(CLR.found, '  -> ' .. commas(price) .. ' gil each')
            else
                results[#results + 1] = {
                    name  = name,
                    count = lookup_count,
                    price = nil,
                    total = 0,
                }
                chat(CLR.missing, '  -> price not found')
            end

            coroutine.sleep(0.5)  -- be polite to the server
        end
    end

    -- Sort by total value, highest first
    table.sort(results, function(a, b)
        return (a.total or 0) > (b.total or 0)
    end)

    -- Print summary table
    local SEP = string.rep('-', 68)
    local FMT = '%-26s %5s %14s %14s'

    windower.add_to_chat(CLR.sep,   SEP)
    windower.add_to_chat(CLR.info,  FMT:format('Item', 'Qty', 'Median', 'Total'))
    windower.add_to_chat(CLR.sep,   SEP)
    for _, r in ipairs(results) do
        local price_s = r.price and commas(r.price) or 'N/A'
        local total_s = r.price and commas(r.total) or 'N/A'
        windower.add_to_chat(CLR.item, FMT:format(r.name, r.count, price_s, total_s))
    end
    windower.add_to_chat(CLR.sep,   SEP)
    windower.add_to_chat(CLR.total, FMT:format('TOTAL', '', '', commas(grand_total)))
    windower.add_to_chat(CLR.sep,   SEP)
end

-- ============================================================
-- Events
-- ============================================================
windower.register_event('addon command', function(cmd)
    cmd = ((cmd or ''):lower():match('^%s*(.-)%s*$'))

    if cmd == '' or cmd == 'check' then
        coroutine.schedule(run, 0)

    elseif cmd == 'help' then
        chat(CLR.info, 'Commands:')
        windower.add_to_chat(CLR.item, '  //pricer         - value your inventory')
        windower.add_to_chat(CLR.item, '  //pricer check   - same as above')
        windower.add_to_chat(CLR.item, '  //pricer help    - show this help')

    else
        chat(CLR.missing, 'Unknown command "' .. cmd .. '". Try //pricer help')
    end
end)

windower.register_event('load', function()
    chat(CLR.info, 'v' .. _addon.version .. ' loaded. Type //pricer to value your inventory.')
end)
