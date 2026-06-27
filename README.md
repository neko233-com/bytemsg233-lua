# bytemsg233-lib-lua

Lua runtime for `bytemsg233` generated code.

This repository provides encode/decode helpers, table pool, and constant-based enum utilities for generated Lua tables. Suitable for game scripting, embedded Lua, and LuaJIT.

## Features

- Table pool with `acquire()` / `release()` for zero-GC hot paths
- Constants / tables for enum values
- Varint, zigzag, string, bytes, list, map, nested message support
- Single-threaded by design: no coroutines, no debug hooks, no hidden state
- Compatible with Lua 5.1+ / LuaJIT
- Zero external dependencies — pure Lua

## Install

Copy-based install from the main repository:

```bash
bytemsg233 install-lib lua --to ./scripts/bytemsg233
```

Or add as a git submodule:

```bash
git submodule add https://github.com/neko233-com/bytemsg233-lib-lua.git scripts/bytemsg233
```

## Quick Start

```lua
local bytemsg233 = require("bytemsg233")

-- Enum constants
local HeroState = { Idle = 0, Moving = 1, Dead = 2 }
local HeroStateNames = { [0] = "Idle", [1] = "Moving", [2] = "Dead" }

-- Pool
local HeroPool = bytemsg233.pool(function()
    return { id = 0, name = "", state = HeroState.Idle, tags = {} }
end)

local function hero_reset(hero)
    hero.id = 0
    hero.name = ""
    hero.state = HeroState.Idle
    hero.tags = {}
end

-- Encode
local writer = bytemsg233.writer()
writer:writeUintField(1, hero.id)
writer:stringField(2, hero.name)
writer:writeEnumField(3, hero.state)
writer:writeListField(4, hero.tags, function(w, v) w:writeString(v) end)
local bytes = writer:finish()

-- Decode
local hero = HeroPool:acquire()
local reader = bytemsg233.reader(bytes)
while not reader:eof() do
    local tag, wireType = reader:readFieldHeader()
    if tag == 1 then
        hero.id = reader:readVarintUint32()
    elseif tag == 2 then
        hero.name = reader:readString()
    elseif tag == 3 then
        hero.state = reader:readVarintInt32()
    elseif tag == 4 then
        hero.tags = reader:readList(function(r) return r:readString() end)
    else
        reader:skipField(wireType)
    end
end
```

## API

- `bytemsg233.writer()`: create a writer for field headers, scalars, strings, bytes, lists, maps, nested messages
- `bytemsg233.reader(data)`: create a reader for field headers, scalar reading, field skipping
- `bytemsg233.pool(factory)`: table pool with `acquire()` / `release()` for generated tables
- Generated constants for field tags and enum values

## Development

```bash
lua test.lua
```
