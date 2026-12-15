-- ============================================================
-- mods.lua - unified Mods component (robot / drone / microcontroller)
--
-- Merges these three OpenComputers components into one:
--   * robot
--   * drone
--   * microcontroller
--
-- Design notes:
--   1. All three share one device state (position, facing, inventory, tools, tanks, light).
--   2. APIs with identical names and semantics share one implementation.
--   3. robot.move(direction) and drone.move(dx,dy,dz) coexist, overloaded by argument count.
--   4. Also exposes mods.robot / mods.drone / mods.mcu namespaces
--      plus robot_* / drone_* / mcu_* flat aliases matching the real component call style.
--   5. There is no real Minecraft world, so a built-in, script-editable
--      virtual world (mods.world) gives detect/swing/place/drop/suck and fluid
--      calls observable behaviour.
--
-- Pure Lua module with no dependency on oc-emulator.lua internals; testable standalone.
-- ============================================================

local mods = {}

-- Device state (populated in resetState below)
local state

local VERSION = "1.2.1"
mods.type = "mods"
mods.tier = 3
mods.version = VERSION

-- ============================================================
-- Helpers
-- ============================================================
-- Time source: plain VMs use os.clock; the emulator injects server wall-clock time for Mods devices
-- so idle drones still advance in real time.
local clock = function()
  return os.clock()
end

local function now()
  return clock()
end

function mods.setClock(fn)
  if type(fn) ~= "function" then return nil, "function expected" end
  clock = fn
  state.lastTick = clock()
  return true
end

local function deepCopy(v)
  if type(v) ~= "table" then return v end
  local t = {}
  for k, val in pairs(v) do t[k] = deepCopy(val) end
  return t
end

local function toInt(v)
  local n = tonumber(v)
  if not n then return nil end
  return math.floor(n)
end

local function toNumber(v)
  return tonumber(v)
end

-- OpenComputers / Minecraft side numbers
--   0 = bottom(down)  1 = top(up)  2 = back   3 = front   4 = right   5 = left
local SIDE_NAMES = { [0] = "bottom", [1] = "top", [2] = "back", [3] = "front", [4] = "right", [5] = "left" }
local SIDE_ALIASES = {
  bottom = 0, down = 0, negy = 0, ["-y"] = 0,
  top = 1, up = 1, posy = 1, ["+y"] = 1,
  back = 2, north = 2, negz = 2, ["-z"] = 2,
  front = 3, south = 3, posz = 3, forward = 3, ["+z"] = 3,
  right = 4, west = 4, negx = 4, ["-x"] = 4,
  left = 5, east = 5, posx = 5, ["+x"] = 5,
}

local function normalizeSide(side)
  if side == nil then return 3 end
  if type(side) == "string" then return SIDE_ALIASES[side:lower()] end
  local n = tonumber(side)
  if not n then return nil end
  n = math.floor(n)
  if n < 0 or n > 5 then return nil end
  return n
end

-- Facing: 1=south(+z, front) 2=west(-x, right) 3=north(-z, back) 4=east(+x, left)
local FACING = {
  [1] = { name = "south", dx = 0, dz = 1 },
  [2] = { name = "west", dx = -1, dz = 0 },
  [3] = { name = "north", dx = 0, dz = -1 },
  [4] = { name = "east", dx = 1, dz = 0 },
}

local function sideVector(side)
  side = normalizeSide(side)
  if not side then return nil end
  if side == 0 then return 0, -1, 0, SIDE_NAMES[0] end
  if side == 1 then return 0, 1, 0, SIDE_NAMES[1] end
  if side == 2 then
    local f = FACING[state.facing]
    return -f.dx, 0, -f.dz, SIDE_NAMES[2]
  end
  if side == 3 then
    local f = FACING[state.facing]
    return f.dx, 0, f.dz, SIDE_NAMES[3]
  end
  if side == 4 then
    local f = FACING[(state.facing % 4) + 1]
    return f.dx, 0, f.dz, SIDE_NAMES[4]
  end
  local f = FACING[((state.facing + 2) % 4) + 1]
  return f.dx, 0, f.dz, SIDE_NAMES[5]
end

-- ============================================================
-- Virtual world
-- ============================================================
local world = {
  blocks = {},    -- ["x,y,z"] = block
  items = {},     -- ["x,y,z"] = { {name,count,meta}, ... }
  entities = {},  -- ["x,y,z"] = entity name
  limit = 256,
}

local LIQUIDS = {
  water = true, lava = true, milk = true, oil = true, fuel = true,
  coolant = true, steam = true, ["hot_water"] = true, ["liquid_oxygen"] = true,
}

local REPLACEABLE = {
  air = true, tallgrass = true, ["tall_grass"] = true,
  snow = true, ["snow_layer"] = true, fire = true,
  deadbush = true, ["dead_bush"] = true, vine = true,
}

local function posKey(x, y, z)
  return tostring(x) .. "," .. tostring(y) .. "," .. tostring(z)
end

local function inBounds(x, y, z)
  local l = world.limit
  return x >= -l and x <= l and y >= -l and y <= l and z >= -l and z <= l
end

local function classifyBlock(b)
  if not b then return "air", false end
  if b.liquid then return "liquid", false end
  if b.replaceable then return "replaceable", false end
  if b.solid == false then return "passable", false end
  return "solid", true
end

local function makeBlock(name, meta, opts)
  opts = opts or {}
  local solid
  local replaceable
  if opts.solid ~= nil then solid = opts.solid else solid = not REPLACEABLE[name] end
  if opts.replaceable ~= nil then replaceable = opts.replaceable else replaceable = REPLACEABLE[name] == true end
  local b = {
    name = name,
    meta = toInt(meta) or 0,
    solid = solid,
    replaceable = replaceable,
  }
  if opts.liquid or LIQUIDS[name] then
    b.liquid = true
    b.solid = false
    b.fluid = opts.fluid or name
    b.capacity = tonumber(opts.capacity) or 1000
    b.amount = tonumber(opts.amount) or 1000
    if b.amount > b.capacity then b.amount = b.capacity end
  end
  if opts.inventory then b.inventory = opts.inventory end
  if opts.drop then b.drop = opts.drop end
  return b
end

-- ============================================================
-- Device state
-- ============================================================
local function resetState()
  state = {
    name = "Mods",
    deviceType = "robot",
    running = true,
    lastError = nil,
    sidesOpen = { [0] = true, [1] = true, [2] = true, [3] = true, [4] = true, [5] = true },

    pos = { x = 0, y = 0, z = 0 },
    target = { x = 0, y = 0, z = 0 },
    vel = { x = 0, y = 0, z = 0 },
    facing = 1,
    maxVelocity = 8,
    acceleration = 4,
    lastTick = now(),

    status = "",
    light = 0x00FF00,

    inventorySize = 16,
    inv = {},
    selected = 1,

    tool = nil,
    offhand = nil,
    profile = nil,
    tanks = {},
    selectedTank = 1,

    energy = 100,
    maxEnergy = 100,

    -- OpenComputers robots may only hover `flightHeight` blocks above a solid surface
    flightHeight = 8,
    -- Navigation upgrade range (blocks from the map origin)
    navigationRange = 1000,
    -- Motion sensor threshold (blocks per second)
    motionSensitivity = 30,

    -- Whether double-clicking the device panel in the control panel goes fullscreen
    doubleClickFullscreen = true,
  }
end

resetState()

local function ensureRunning()
  if not state.running then
    return nil, "microcontroller is stopped"
  end
  return true
end

-- ============================================================
-- Inventory
-- ============================================================
local function stackMax(name)
  if type(name) ~= "string" then return 64 end
  local n = name:lower()
  if n:find("pickaxe") or n:find("shovel") or n:find("sword") or n:find("hoe")
    or n:find("wrench") or n:find("helmet") or n:find("chestplate")
    or n:find("leggings") or n:find("boots") or n:find("_axe") then
    return 1
  end
  if n:find("bucket") then return 16 end
  return 64
end

local function invGet(slot)
  slot = toInt(slot) or state.selected
  if slot < 1 or slot > state.inventorySize then return nil end
  return state.inv[slot]
end

local function invAdd(name, count, meta, preferSlot)
  count = math.floor(tonumber(count) or 0)
  if count <= 0 then return 0 end
  meta = toInt(meta) or 0
  local max = stackMax(name)
  local added = 0

  local order = {}
  if preferSlot and state.inv[preferSlot] then order[#order + 1] = preferSlot end
  for i = 1, state.inventorySize do
    if i ~= preferSlot then order[#order + 1] = i end
  end

  -- Top up existing stacks first
  for _, i in ipairs(order) do
    local st = state.inv[i]
    if st and st.name == name and (st.meta or 0) == meta and st.count < max then
      local put = math.min(max - st.count, count - added)
      st.count = st.count + put
      added = added + put
      if added >= count then return added end
    end
  end

  -- Then use empty slots
  for _, i in ipairs(order) do
    if not state.inv[i] then
      local put = math.min(max, count - added)
      state.inv[i] = { name = name, count = put, meta = meta }
      added = added + put
      if added >= count then return added end
    end
  end

  return added
end

local function invRemove(slot, count)
  local st = state.inv[slot]
  if not st then return 0 end
  count = count and math.floor(tonumber(count) or 0) or st.count
  if count <= 0 then return 0 end
  if count > st.count then count = st.count end
  st.count = st.count - count
  if st.count <= 0 then state.inv[slot] = nil end
  return count
end

local function chestAdd(chest, name, count, meta)
  if not chest then return 0 end
  local max = stackMax(name)
  local added = 0
  local slots = chest.slots
  for i = 1, chest.size do
    local st = slots[i]
    if st and st.name == name and (st.meta or 0) == (meta or 0) and st.count < max then
      local put = math.min(max - st.count, count - added)
      st.count = st.count + put
      added = added + put
      if added >= count then return added end
    end
  end
  for i = 1, chest.size do
    if not slots[i] then
      local put = math.min(max, count - added)
      slots[i] = { name = name, count = put, meta = meta or 0 }
      added = added + put
      if added >= count then return added end
    end
  end
  return added
end

local function chestTake(chest, count)
  if not chest then return 0 end
  local taken = 0
  for i = 1, chest.size do
    if taken >= count then break end
    local st = chest.slots[i]
    if st then
      local n = math.min(st.count, count - taken)
      st.count = st.count - n
      taken = taken + n
      if st.count <= 0 then chest.slots[i] = nil end
    end
  end
  return taken
end

-- ============================================================
-- Drone motion
-- ============================================================
local function distanceToTarget()
  local dx = state.target.x - state.pos.x
  local dy = state.target.y - state.pos.y
  local dz = state.target.z - state.pos.z
  return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local function updateDrone(dt)
  if dt <= 0 then return end
  local dx = state.target.x - state.pos.x
  local dy = state.target.y - state.pos.y
  local dz = state.target.z - state.pos.z
  local dist = math.sqrt(dx * dx + dy * dy + dz * dz)
  if dist < 1e-6 then
    state.vel.x, state.vel.y, state.vel.z = 0, 0, 0
    return
  end

  local ux, uy, uz = dx / dist, dy / dist, dz / dist
  local vx, vy, vz = state.vel.x, state.vel.y, state.vel.z
  local speed = math.sqrt(vx * vx + vy * vy + vz * vz)
  speed = math.min(state.maxVelocity, speed + state.acceleration * dt)
  local step = speed * dt

  if step >= dist then
    state.pos.x, state.pos.y, state.pos.z = state.target.x, state.target.y, state.target.z
    state.vel.x, state.vel.y, state.vel.z = 0, 0, 0
  else
    state.pos.x = state.pos.x + ux * step
    state.pos.y = state.pos.y + uy * step
    state.pos.z = state.pos.z + uz * step
    state.vel.x, state.vel.y, state.vel.z = ux * speed, uy * speed, uz * speed
  end
end

local function tick()
  local t = now()
  local dt = t - state.lastTick
  if dt < 0 then dt = 0 end
  if dt > 5 then dt = 5 end
  state.lastTick = t
  if dt > 0 then updateDrone(dt) end
end

-- ============================================================
-- Shared robot / drone actions
-- ============================================================
local function solidAt(x, y, z)
  local b = world.blocks[posKey(x, y, z)]
  if not b then return false end
  local _, blocking = classifyBlock(b)
  return blocking
end

-- Highest solid block at or below y; the emulated world has an implicit floor at y = -1
local function supportBelow(x, y, z)
  for yy = y - 1, -1, -1 do
    if solidAt(x, yy, z) then return yy end
  end
  return -1
end

-- A robot may move when it stands on something, is at ground level, or can climb
-- along an adjacent solid face (OpenComputers flight rules, simplified).
local function hasSupport(x, y, z)
  if y <= 0 then return true end
  if solidAt(x, y - 1, z) then return true end
  for s = 0, 5 do
    local dx, dy, dz = sideVector(s)
    if dx and solidAt(x + dx, y + dy, z + dz) then return true end
  end
  return false
end

local function robotMove(side)
  local dx, dy, dz = sideVector(side)
  if not dx then return nil, "invalid side" end
  local tx, ty, tz = math.floor(state.pos.x + dx), math.floor(state.pos.y + dy), math.floor(state.pos.z + dz)
  if not inBounds(tx, ty, tz) then return nil, "out of world bounds" end

  local k = posKey(tx, ty, tz)
  if world.entities[k] then return nil, "impossible move: entity in the way" end
  local b = world.blocks[k]
  local kind, blocking = classifyBlock(b)
  if blocking then
    return nil, "impossible move: blocked by " .. tostring(b and b.name or kind)
  end

  if state.flightHeight and state.flightHeight > 0 and not hasSupport(tx, ty, tz) then
    if ty - supportBelow(tx, ty, tz) > state.flightHeight then
      return nil, "impossible move: too high"
    end
  end

  state.pos.x, state.pos.y, state.pos.z = tx, ty, tz
  state.target.x, state.target.y, state.target.z = tx, ty, tz
  state.vel.x, state.vel.y, state.vel.z = 0, 0, 0
  return true
end

local function droneMove(dx, dy, dz)
  dx, dy, dz = toNumber(dx), toNumber(dy), toNumber(dz)
  if not dx or not dy or not dz then
    return nil, "move expects (direction) or (dx, dy, dz)"
  end
  local tx = state.target.x + dx
  local ty = state.target.y + dy
  local tz = state.target.z + dz
  if not inBounds(math.floor(tx), math.floor(ty), math.floor(tz)) then
    return nil, "out of world bounds"
  end
  state.target.x, state.target.y, state.target.z = tx, ty, tz
  return true
end

local function targetBlock(side)
  local dx, dy, dz = sideVector(side)
  if not dx then return nil end
  local tx = math.floor(state.pos.x + dx)
  local ty = math.floor(state.pos.y + dy)
  local tz = math.floor(state.pos.z + dz)
  return tx, ty, tz, world.blocks[posKey(tx, ty, tz)]
end

local function damageTool()
  local t = state.tool
  if not t or not t.maxDurability then return end
  t.durability = (t.durability or t.maxDurability) - 1
  if t.durability <= 0 then state.tool = nil end
end

-- ============================================================
-- Basic state API
-- ============================================================
function mods.getVersion()
  return VERSION
end

function mods.getType()
  return "mods"
end

function mods.getDeviceType()
  return state.deviceType
end

function mods.setDeviceType(value)
  if value ~= "robot" and value ~= "drone" and value ~= "microcontroller" and value ~= "reactor" then
    return nil, "device type must be robot, drone, microcontroller or reactor"
  end
  state.deviceType = value
  return state.deviceType
end

function mods.name()
  return state.name
end

function mods.setName(value)
  if type(value) ~= "string" or value == "" then return nil, "name expected" end
  state.name = value
  return state.name
end

function mods.getPosition()
  tick()
  return state.pos.x, state.pos.y, state.pos.z
end

function mods.setPosition(x, y, z)
  x, y, z = toNumber(x), toNumber(y), toNumber(z)
  if not x or not y or not z then return nil, "x, y, z expected" end
  if not inBounds(math.floor(x), math.floor(y), math.floor(z)) then return nil, "out of world bounds" end
  state.pos.x, state.pos.y, state.pos.z = x, y, z
  state.target.x, state.target.y, state.target.z = x, y, z
  state.vel.x, state.vel.y, state.vel.z = 0, 0, 0
  return true
end

function mods.getFacing()
  tick()
  return state.facing, FACING[state.facing].name
end

function mods.getStatusText()
  return state.status
end

function mods.setStatusText(value)
  state.status = tostring(value or "")
  return state.status
end

function mods.getLightColor()
  return state.light
end

function mods.setLightColor(value)
  local v = toInt(value)
  if not v then return nil, "number expected" end
  state.light = v % 0x1000000
  return state.light
end

function mods.getEnergy()
  return state.energy, state.maxEnergy
end

function mods.getMaxEnergy()
  return state.maxEnergy
end

function mods.setEnergy(value)
  local v = toNumber(value)
  if not v then return nil, "number expected" end
  if v < 0 then v = 0 end
  if v > state.maxEnergy then v = state.maxEnergy end
  state.energy = v
  return state.energy
end

function mods.getOffset()
  tick()
  return distanceToTarget()
end

function mods.getVelocity()
  tick()
  local vx, vy, vz = state.vel.x, state.vel.y, state.vel.z
  return math.sqrt(vx * vx + vy * vy + vz * vz)
end

function mods.getMaxVelocity()
  return state.maxVelocity
end

function mods.setMaxVelocity(value)
  local v = toNumber(value)
  if not v or v <= 0 then return nil, "positive number expected" end
  state.maxVelocity = v
  return state.maxVelocity
end

function mods.getAcceleration()
  return state.acceleration
end

function mods.setAcceleration(value)
  local v = toNumber(value)
  if not v or v <= 0 then return nil, "positive number expected" end
  state.acceleration = v
  return state.acceleration
end

-- ============================================================
-- Microcontroller
-- ============================================================
function mods.start()
  if state.running then return false end
  state.running = true
  state.lastError = nil
  return true
end

function mods.stop()
  if not state.running then return false end
  state.running = false
  return true
end

function mods.isRunning()
  return state.running == true
end

function mods.setSideOpen(side, open)
  local s = normalizeSide(side)
  if not s then return nil, "invalid side" end
  state.sidesOpen[s] = open and true or false
  return true
end

function mods.isSideOpen(side)
  local s = normalizeSide(side)
  if not s then return nil, "invalid side" end
  return state.sidesOpen[s] == true
end

function mods.lastError()
  return state.lastError
end

function mods.reportError(message)
  state.lastError = message ~= nil and tostring(message) or nil
  return state.lastError
end

-- ============================================================
-- Movement / turning
-- ============================================================
function mods.move(a, b, c)
  tick()
  local ok, err = ensureRunning()
  if not ok then return nil, err end

  -- Drone form: move(dx, dy, dz)
  if b ~= nil or c ~= nil then
    return droneMove(a, b, c)
  end

  -- Robot form: move(direction)
  local side = normalizeSide(a)
  if side == nil then return nil, "move expects (direction) or (dx, dy, dz)" end
  return robotMove(side)
end

function mods.turn(clockwise)
  tick()
  local ok, err = ensureRunning()
  if not ok then return nil, err end
  if clockwise == nil then clockwise = true end
  if clockwise then
    state.facing = (state.facing % 4) + 1
  else
    state.facing = ((state.facing + 2) % 4) + 1
  end
  return true
end

function mods.getFlightHeight()
  return state.flightHeight
end

-- 0 disables the hover limit (useful for free-flight test worlds)
function mods.setFlightHeight(value)
  local n = toInt(value)
  if not n or n < 0 then return nil, "non-negative integer expected" end
  state.flightHeight = n
  return n
end

-- ============================================================
-- Tools
-- ============================================================
-- The control panel stores main/offhand tools by id; this table lists their default durability
local TOOL_DURABILITY = {
  diamond_pickaxe = 1561,
  diamond_axe = 1561,
  diamond_shovel = 1561,
  diamond_sword = 1561,
  diamond_hoe = 1561,
  wrench = 250,
  shears = 238,
  flint_and_steel = 64,
}

-- Build equipment data from a tool id; an empty id means empty-handed
local function toolFromId(id)
  if type(id) ~= "string" or id == "" then return nil end
  local maxDur = TOOL_DURABILITY[id]
  return { name = id, durability = maxDur, maxDurability = maxDur }
end

function mods.equip(name, maxDurability)
  if name == nil then
    state.tool = nil
    return true
  end
  if type(name) ~= "string" or name == "" then return nil, "tool name expected" end
  local maxDur = toNumber(maxDurability)
  if maxDur ~= nil and maxDur <= 0 then return nil, "max durability must be > 0" end
  state.tool = {
    name = name,
    durability = maxDur,
    maxDurability = maxDur,
  }
  return true
end

function mods.unequip()
  state.tool = nil
  return true
end

function mods.getEquipped()
  if not state.tool then return nil end
  return state.tool.name, state.tool.durability, state.tool.maxDurability
end

function mods.durability()
  local t = state.tool
  if not t then return nil, "no tool equipped" end
  if not t.maxDurability or t.maxDurability <= 0 then return nil, "tool cannot be damaged" end
  return t.durability / t.maxDurability, t.durability, t.maxDurability
end

-- ---------- Offhand ----------
function mods.equipOffhand(name, maxDurability)
  if name == nil then
    state.offhand = nil
    return true
  end
  if type(name) ~= "string" or name == "" then return nil, "tool name expected" end
  local maxDur = toNumber(maxDurability)
  if maxDur ~= nil and maxDur <= 0 then return nil, "max durability must be > 0" end
  state.offhand = {
    name = name,
    durability = maxDur,
    maxDurability = maxDur,
  }
  return true
end

function mods.unequipOffhand()
  state.offhand = nil
  return true
end

function mods.getOffhand()
  if not state.offhand then return nil end
  return state.offhand.name, state.offhand.durability, state.offhand.maxDurability
end

-- ============================================================
-- Device profile
-- ============================================================
-- Written by the control panel to hardware.robot / hardware.drone in config.json,
-- applied to the component state at startup (missing fields keep their value).
function mods.setProfile(profile)
  if type(profile) ~= "table" then return nil, "table expected" end

  if profile.inventorySize ~= nil then
    local n = toInt(profile.inventorySize)
    if n and n > 0 then state.inventorySize = n end
  end

  if profile.maxVelocity ~= nil then
    local v = toNumber(profile.maxVelocity)
    if v and v > 0 then state.maxVelocity = v end
  end

  if profile.acceleration ~= nil then
    local v = toNumber(profile.acceleration)
    if v and v > 0 then state.acceleration = v end
  end

  if profile.tankCount ~= nil then
    local n = toInt(profile.tankCount)
    if n and n >= 0 then
      while #state.tanks > n do table.remove(state.tanks) end
      while #state.tanks < n do
        state.tanks[#state.tanks + 1] = { fluid = nil, amount = 0, capacity = 16000 }
      end
    end
  end

  if profile.toolMain ~= nil then
    state.tool = toolFromId(profile.toolMain)
  end

  if profile.toolOff ~= nil then
    state.offhand = toolFromId(profile.toolOff)
  end

  state.profile = deepCopy(profile)
  return true
end

function mods.getProfile()
  if not state.profile then return nil end
  return deepCopy(state.profile)
end

-- ============================================================
-- UI behaviour
-- ============================================================
-- Whether double-clicking the device panel goes fullscreen.
-- When disabled, double-click is free for programs and never toggles fullscreen.
function mods.setDoubleClickFullscreen(enabled)
  state.doubleClickFullscreen = enabled ~= false
  return state.doubleClickFullscreen
end

function mods.getDoubleClickFullscreen()
  return state.doubleClickFullscreen == true
end

-- ============================================================
-- Inventory API
-- ============================================================
function mods.inventorySize()
  return state.inventorySize
end

function mods.select(slot)
  if slot == nil then return state.selected end
  local s = toInt(slot)
  if not s then return nil, "number expected" end
  if s < 1 or s > state.inventorySize then return nil, "invalid slot" end
  state.selected = s
  return s
end

function mods.count(slot)
  local st = invGet(slot)
  return st and st.count or 0
end

function mods.space(slot)
  local s = toInt(slot) or state.selected
  if s < 1 or s > state.inventorySize then return nil, "invalid slot" end
  local st = state.inv[s]
  if not st then return 64 end
  return math.max(0, stackMax(st.name) - st.count)
end

function mods.compareTo(otherSlot, checkNBT)
  local a = invGet()
  local b = state.inv[toInt(otherSlot) or -1]
  if not a or not b then return false end
  return a.name == b.name and (a.meta or 0) == (b.meta or 0)
end

function mods.transferTo(toSlot, amount)
  local slot = toInt(toSlot)
  if not slot or slot < 1 or slot > state.inventorySize then return false, "invalid slot" end
  if slot == state.selected then return true end

  local from = state.inv[state.selected]
  if not from then return false end

  local to = state.inv[slot]
  local n = toInt(amount) or from.count
  if n <= 0 then return false end

  if not to then
    local moved = math.min(n, from.count)
    state.inv[slot] = { name = from.name, count = moved, meta = from.meta or 0 }
    from.count = from.count - moved
    if from.count <= 0 then state.inv[state.selected] = nil end
    return true
  end

  if to.name == from.name and (to.meta or 0) == (from.meta or 0) then
    local room = stackMax(to.name) - to.count
    local moved = math.min(n, room, from.count)
    if moved <= 0 then return false end
    to.count = to.count + moved
    from.count = from.count - moved
    if from.count <= 0 then state.inv[state.selected] = nil end
    return true
  end

  -- Target slot holds other items: swap only when moving the whole stack
  if n >= from.count then
    state.inv[slot] = from
    state.inv[state.selected] = to
    return true
  end

  return false
end

function mods.getInventory(side)
  local s = normalizeSide(side)
  local out = {}

  local function add(slot, st)
    if not st then return end
    out[#out + 1] = {
      slot = slot,
      name = st.name,
      count = st.count,
      maxCount = stackMax(st.name),
      meta = st.meta or 0,
    }
  end

  -- No side: internal main inventory (used by the control panel)
  if side == nil then
    for i = 1, state.inventorySize do add(i, state.inv[i]) end
    return out
  end
  if not s then return out end

  -- External view: slots 1-4 are the tool belt, 5+ the main inventory.
  -- Left shares nothing, right shares the tool belt only.
  if s == 5 then return out end
  add(1, state.tool)
  add(2, state.offhand)
  if s == 4 then return out end
  for i = 1, state.inventorySize do add(4 + i, state.inv[i]) end
  return out
end

function mods.give(name, count, meta)
  if type(name) ~= "string" or name == "" then return nil, "item name expected" end
  local n = toInt(count) or 1
  if n <= 0 then return 0 end
  return invAdd(name, n, toInt(meta) or 0)
end

function mods.take(name, count)
  if type(name) ~= "string" or name == "" then return nil, "item name expected" end
  local wanted = toInt(count) or 1
  if wanted <= 0 then return 0 end
  local removed = 0
  for i = 1, state.inventorySize do
    if removed >= wanted then break end
    local st = state.inv[i]
    if st and st.name == name then
      local n = math.min(st.count, wanted - removed)
      st.count = st.count - n
      removed = removed + n
      if st.count <= 0 then state.inv[i] = nil end
    end
  end
  return removed
end

function mods.clearInventory()
  state.inv = {}
  state.selected = 1
  return true
end

function mods.inventoryText()
  local lines = {}
  for i = 1, state.inventorySize do
    local st = state.inv[i]
    if st then
      lines[#lines + 1] = string.format("%2d: %s x%d", i, st.name, st.count)
    end
  end
  if #lines == 0 then return "empty" end
  return table.concat(lines, "\n")
end

-- ============================================================
-- Crafting
-- ============================================================
local recipes = {}

local function addRecipe(name, result, count, ingredients)
  if type(name) ~= "string" or name == "" or type(result) ~= "string" or result == "" then
    return nil, "name and result expected"
  end
  if type(ingredients) ~= "table" or #ingredients == 0 then
    return nil, "ingredients expected"
  end
  local ing = {}
  for _, it in ipairs(ingredients) do
    if type(it) ~= "table" then return nil, "ingredient table expected" end
    local iname = it[1] or it.name
    local icount = toInt(it[2] or it.count) or 1
    if type(iname) ~= "string" or iname == "" or icount <= 0 then
      return nil, "bad ingredient"
    end
    ing[#ing + 1] = { name = iname, count = icount }
  end
  local n = toInt(count) or 1
  if n <= 0 then return nil, "count must be > 0" end
  for i, r in ipairs(recipes) do
    if r.name:lower() == name:lower() then
      recipes[i] = { name = name, result = result, count = n, ingredients = ing }
      return true
    end
  end
  recipes[#recipes + 1] = { name = name, result = result, count = n, ingredients = ing }
  return true
end

local function matchIngredient(spec, item)
  if spec == item then return true end
  if spec == "#log" then return item == "log" or item:match("_log$") ~= nil end
  if spec == "#planks" then return item == "planks" or item:match("_planks$") ~= nil end
  if spec == "#stone" then return item == "stone" or item == "cobblestone" end
  if spec == "#wool" then return item:match("_wool$") ~= nil end
  return false
end

local function findRecipe(name)
  if type(name) ~= "string" then return nil end
  local needle = name:lower()
  for _, r in ipairs(recipes) do
    if r.name:lower() == needle then return r end
  end
  for _, r in ipairs(recipes) do
    if r.result:lower() == needle then return r end
  end
end

local function recipeLine(r)
  local parts = {}
  for _, ing in ipairs(r.ingredients) do
    parts[#parts + 1] = ing.name .. " x" .. ing.count
  end
  return r.name .. ": " .. table.concat(parts, " + ") .. " -> " .. r.result .. " x" .. r.count
end

local function craftRecipe(name, times)
  times = toInt(times) or 1
  if times <= 0 then return nil, "count must be > 0" end
  local r = findRecipe(name)
  if not r then return nil, "unknown recipe: " .. tostring(name) end
  local snapshot = deepCopy(state.inv)
  local function consume(spec, need)
    for i = 1, state.inventorySize do
      if need <= 0 then break end
      local st = state.inv[i]
      if st and matchIngredient(spec.name, st.name) then
        local take = math.min(st.count, need)
        st.count = st.count - take
        need = need - take
        if st.count <= 0 then state.inv[i] = nil end
      end
    end
    return need
  end
  for _ = 1, times do
    for _, ing in ipairs(r.ingredients) do
      local left = consume(ing, ing.count)
      if left > 0 then
        state.inv = snapshot
        return nil, "missing ingredient: " .. ing.name .. " (" .. left .. " short)"
      end
    end
  end
  local total = r.count * times
  local added = invAdd(r.result, total, 0)
  if added < total then
    state.inv = snapshot
    return nil, "inventory full"
  end
  return true, r.result, added
end

addRecipe("planks", "planks", 4, { { "#log", 1 } })
addRecipe("stick", "stick", 4, { { "#planks", 2 } })
addRecipe("crafting_table", "crafting_table", 1, { { "#planks", 4 } })
addRecipe("chest", "chest", 1, { { "#planks", 8 } })
addRecipe("furnace", "furnace", 1, { { "#stone", 8 } })
addRecipe("torch", "torch", 4, { { "coal", 1 }, { "stick", 1 } })
addRecipe("stone_pickaxe", "stone_pickaxe", 1, { { "#stone", 3 }, { "stick", 2 } })
addRecipe("stone_axe", "stone_axe", 1, { { "#stone", 3 }, { "stick", 2 } })
addRecipe("stone_shovel", "stone_shovel", 1, { { "#stone", 1 }, { "stick", 2 } })
addRecipe("stone_sword", "stone_sword", 1, { { "#stone", 2 }, { "stick", 1 } })
addRecipe("iron_pickaxe", "iron_pickaxe", 1, { { "iron_ingot", 3 }, { "stick", 2 } })
addRecipe("diamond_pickaxe", "diamond_pickaxe", 1, { { "diamond", 3 }, { "stick", 2 } })

function mods.craft(name, count)
  return craftRecipe(name, count)
end

function mods.recipes()
  return deepCopy(recipes)
end

function mods.recipeText()
  local lines = {}
  for _, r in ipairs(recipes) do lines[#lines + 1] = recipeLine(r) end
  return table.concat(lines, "\n")
end

mods.crafting = {
  add = function(name, ingredients, result, count)
    return addRecipe(name, result, count, ingredients)
  end,
  craft = mods.craft,
  list = mods.recipes,
  text = mods.recipeText,
  line = recipeLine,
}

-- ============================================================
-- Tank API
-- ============================================================
local function tankGet(tank)
  local t = toInt(tank) or state.selectedTank
  if t < 1 or t > #state.tanks then return nil end
  return state.tanks[t], t
end

function mods.addTank(capacity)
  local cap = toNumber(capacity) or 16000
  if cap <= 0 then return nil, "capacity must be > 0" end
  state.tanks[#state.tanks + 1] = { fluid = nil, amount = 0, capacity = cap }
  return #state.tanks
end

function mods.tankCount()
  return #state.tanks
end

function mods.selectTank(tank)
  if tank == nil then return state.selectedTank end
  local t = toInt(tank)
  if not t or t < 1 or t > #state.tanks then return nil, "invalid tank" end
  state.selectedTank = t
  return t
end

function mods.tankLevel(tank)
  local tk = tankGet(tank)
  if not tk then return nil, "no tank" end
  return tk.amount
end

function mods.tankSpace(tank)
  local tk = tankGet(tank)
  if not tk then return nil, "no tank" end
  return tk.capacity - tk.amount
end

function mods.tankCapacity(tank)
  local tk = tankGet(tank)
  if not tk then return nil, "no tank" end
  return tk.capacity
end

function mods.getTank(tank)
  local tk = tankGet(tank)
  if not tk then return nil end
  return tk.fluid, tk.amount, tk.capacity
end

function mods.setTank(tank, fluid, amount)
  local tk = tankGet(tank)
  if not tk then return nil, "no tank" end
  tk.fluid = fluid
  tk.amount = math.max(0, math.min(tk.capacity, toNumber(amount) or 0))
  if tk.amount == 0 then tk.fluid = nil end
  return true
end

function mods.compareFluidTo(tank)
  local a = tankGet()
  local b = tankGet(tank)
  if not a or not b then return false end
  return a.amount > 0 and b.amount > 0 and a.fluid == b.fluid
end

function mods.transferFluidTo(tank, count)
  local from = tankGet()
  local to = tankGet(tank)
  if not from or not to then return nil, "no tank" end
  if from == to then return true end
  if from.amount <= 0 or not from.fluid then return false, 0 end
  if to.amount > 0 and to.fluid ~= from.fluid then return false, 0 end
  if to.amount >= to.capacity then return false, 0 end

  local n = toInt(count) or 1000
  if n <= 0 then return false, 0 end
  local moved = math.min(n, from.amount, to.capacity - to.amount)
  if moved <= 0 then return false, 0 end

  to.fluid = from.fluid
  to.amount = to.amount + moved
  from.amount = from.amount - moved
  if from.amount <= 0 then from.fluid = nil end
  return true, moved
end

-- ============================================================
-- World interaction
-- ============================================================
function mods.detect(side)
  tick()
  local s = normalizeSide(side)
  if not s then return nil, "invalid side" end
  local tx, ty, tz, b = targetBlock(s)
  if world.entities[posKey(tx, ty, tz)] then return true, "entity" end
  local kind, blocking = classifyBlock(b)
  -- OpenComputers drones report passable blocks as blocking too
  if state.deviceType == "drone" then
    return b ~= nil, kind
  end
  return blocking, kind
end

function mods.compare(side, fuzzy)
  tick()
  local s = normalizeSide(side)
  if not s then return nil, "invalid side" end
  local _, _, _, b = targetBlock(s)
  local st = state.inv[state.selected]
  if not b or not st then return false end
  if b.name ~= st.name then return false end
  if fuzzy then return true end
  return (b.meta or 0) == (st.meta or 0)
end

-- Approximate block hardness (used by swing and the geolyzer upgrade)
local BLOCK_HARDNESS = {
  bedrock = -1, obsidian = 50, stone = 1.5, cobblestone = 2, dirt = 0.5,
  grass = 0.6, sand = 0.5, gravel = 0.6, clay = 0.6, snow = 0.2,
  wood = 2, log = 2, planks = 2, leaves = 0.2, glass = 0.3,
  coal_ore = 3, iron_ore = 3, gold_ore = 3, diamond_ore = 3, redstone_ore = 3,
  lapis_ore = 3, emerald_ore = 3, chest = 2.5, sign = 1,
}

-- Harvest tool required by common blocks; bare hands stay allowed for compatibility
local BLOCK_TOOL = {
  stone = "pickaxe", cobblestone = "pickaxe", obsidian = "pickaxe",
  coal_ore = "pickaxe", iron_ore = "pickaxe", gold_ore = "pickaxe",
  diamond_ore = "pickaxe", redstone_ore = "pickaxe", lapis_ore = "pickaxe",
  emerald_ore = "pickaxe",
  wood = "axe", log = "axe", planks = "axe",
  dirt = "shovel", grass = "shovel", sand = "shovel", gravel = "shovel", clay = "shovel",
}

function mods.swing(side, face, sneaky)
  tick()
  local ok, err = ensureRunning()
  if not ok then return nil, err end
  if type(side) == "boolean" then sneaky, side = side, nil end
  local s = normalizeSide(side)
  if not s then return nil, "invalid side" end

  local tx, ty, tz, b = targetBlock(s)
  if not b then return false, "air" end
  if b.liquid then return false, "liquid" end
  local name = tostring(b.name or ""):lower()
  if BLOCK_HARDNESS[name] == -1 then return false, "unbreakable block" end
  local need = BLOCK_TOOL[name]
  if need and state.tool then
    local tool = tostring(state.tool.name or ""):lower()
    if not tool:find(need, 1, true) then return false, "tool cannot harvest block" end
  end

  world.blocks[posKey(tx, ty, tz)] = nil
  local dropName = b.drop or b.name
  local added = invAdd(dropName, 1, b.meta or 0)
  if added == 0 then
    local k = posKey(math.floor(state.pos.x), math.floor(state.pos.y), math.floor(state.pos.z))
    local list = world.items[k]
    if not list then list = {}; world.items[k] = list end
    list[#list + 1] = { name = dropName, count = 1, meta = b.meta or 0 }
  end
  damageTool()
  return true, "block_activated"
end

function mods.use(side, face, sneaky, duration)
  tick()
  local ok, err = ensureRunning()
  if not ok then return nil, err end
  if type(side) == "boolean" then sneaky, side = side, nil end
  local s = normalizeSide(side)
  if not s then return nil, "invalid side" end

  local tx, ty, tz, b = targetBlock(s)
  if world.entities[posKey(tx, ty, tz)] then return true, "entity" end
  if b then return true, "block_activated" end
  return false, "air"
end

function mods.place(side, face, sneaky)
  tick()
  local ok, err = ensureRunning()
  if not ok then return nil, err end
  if type(side) == "boolean" then sneaky, side = side, nil end
  local s = normalizeSide(side)
  if not s then return nil, "invalid side" end

  local st = state.inv[state.selected]
  if not st then return false, "no item selected" end

  local tx, ty, tz, b = targetBlock(s)
  if world.entities[posKey(tx, ty, tz)] then return false, "entity in the way" end
  if b and not b.replaceable then return false, "blocked by " .. tostring(b.name) end

  world.blocks[posKey(tx, ty, tz)] = makeBlock(st.name, st.meta)
  st.count = st.count - 1
  if st.count <= 0 then state.inv[state.selected] = nil end
  return true
end

function mods.placeInInventory(side, sneaky)
  tick()
  local ok, err = ensureRunning()
  if not ok then return nil, err end
  local s = normalizeSide(side)
  if not s then return nil, "invalid side" end

  local st = state.inv[state.selected]
  if not st then return false, "no item selected" end
  local _, _, _, b = targetBlock(s)
  if not b or not b.inventory then return false, "no inventory" end

  local moved = chestAdd(b.inventory, st.name, st.count, st.meta)
  if moved <= 0 then return false, "inventory full" end
  invRemove(state.selected, moved)
  return true
end

function mods.drop(side, count)
  tick()
  local ok, err = ensureRunning()
  if not ok then return nil, err end

  -- Also accept drop(count): a single numeric argument above the side range is a count
  if count == nil and type(side) == "number" and side > 5 then
    count, side = side, nil
  end
  local s = normalizeSide(side)
  if not s then return nil, "invalid side" end

  local st = state.inv[state.selected]
  if not st then return false, "no item selected" end
  local n = toInt(count) or st.count
  if n <= 0 then return false, "nothing to drop" end
  if n > st.count then n = st.count end

  local tx, ty, tz, b = targetBlock(s)
  local moved = 0
  if b and b.inventory then
    moved = chestAdd(b.inventory, st.name, n, st.meta)
  else
    local k = posKey(tx, ty, tz)
    local list = world.items[k]
    if not list then list = {}; world.items[k] = list end
    list[#list + 1] = { name = st.name, count = n, meta = st.meta or 0 }
    moved = n
  end

  if moved <= 0 then return false, "inventory full" end
  invRemove(state.selected, moved)
  return true
end

function mods.suck(side, count)
  tick()
  local ok, err = ensureRunning()
  if not ok then return nil, err end

  if count == nil and type(side) == "number" and side > 5 then
    count, side = side, nil
  end
  local s = normalizeSide(side)
  if not s then return nil, "invalid side" end

  local wanted = toInt(count) or 64
  if wanted <= 0 then return false end

  local tx, ty, tz, b = targetBlock(s)
  local sucked = 0

  if b and b.inventory then
    while sucked < wanted do
      local moved = 0
      for i = 1, b.inventory.size do
        local st = b.inventory.slots[i]
        if st then
          local n = math.min(st.count, wanted - sucked)
          local added = invAdd(st.name, n, st.meta, state.selected)
          if added > 0 then
            st.count = st.count - added
            if st.count <= 0 then b.inventory.slots[i] = nil end
            sucked = sucked + added
            moved = moved + added
          end
        end
        if sucked >= wanted then break end
      end
      if moved == 0 then break end
    end
  else
    local k = posKey(tx, ty, tz)
    local list = world.items[k]
    if list then
      local remain = {}
      for _, item in ipairs(list) do
        if sucked < wanted then
          local n = math.min(item.count, wanted - sucked)
          local added = invAdd(item.name, n, item.meta, state.selected)
          item.count = item.count - added
          sucked = sucked + added
        end
        if item.count > 0 then remain[#remain + 1] = item end
      end
      if #remain > 0 then world.items[k] = remain else world.items[k] = nil end
    end
  end

  if sucked <= 0 then return false end
  return sucked
end

function mods.compareFluid(side, tank)
  tick()
  local s = normalizeSide(side)
  if not s then return nil, "invalid side" end
  local tk = tankGet(tank)
  if not tk then return false end
  local _, _, _, b = targetBlock(s)
  if not b or not b.liquid or b.amount <= 0 then return false end
  return tk.amount > 0 and tk.fluid == b.fluid
end

function mods.drain(side, amount)
  tick()
  local ok, err = ensureRunning()
  if not ok then return nil, err end
  local s = normalizeSide(side)
  if not s then return nil, "invalid side" end
  local tk = tankGet()
  if not tk then return nil, "no tank" end

  local tx, ty, tz, b = targetBlock(s)
  if not b or not b.liquid or b.amount <= 0 then return false, 0 end
  if tk.amount > 0 and tk.fluid ~= b.fluid then return false, 0 end
  local space = tk.capacity - tk.amount
  if space <= 0 then return false, 0 end

  local n = toInt(amount) or 1000
  if n <= 0 then return false, 0 end
  local moved = math.min(n, b.amount, space)
  if moved <= 0 then return false, 0 end

  tk.fluid = b.fluid
  tk.amount = tk.amount + moved
  b.amount = b.amount - moved
  if b.amount <= 0 then world.blocks[posKey(tx, ty, tz)] = nil end
  return true, moved
end

function mods.fill(side, amount)
  tick()
  local ok, err = ensureRunning()
  if not ok then return nil, err end
  local s = normalizeSide(side)
  if not s then return nil, "invalid side" end
  local tk = tankGet()
  if not tk then return nil, "no tank" end
  if tk.amount <= 0 or not tk.fluid then return nil, "no fluid" end

  local n = toInt(amount) or 1000
  if n <= 0 then return false, 0 end

  local tx, ty, tz, b = targetBlock(s)
  if b and not b.liquid and not b.replaceable then return false, 0 end
  if b and b.liquid and b.fluid ~= tk.fluid then return false, 0 end

  local capacity = b and b.capacity or 1000
  local have = b and b.amount or 0
  local moved = math.min(n, tk.amount, capacity - have)
  if moved <= 0 then return false, 0 end

  if not b then
    b = makeBlock(tk.fluid, 0, { amount = moved, capacity = capacity })
  else
    b.amount = have + moved
  end
  world.blocks[posKey(tx, ty, tz)] = b

  tk.amount = tk.amount - moved
  if tk.amount <= 0 then
    tk.amount = 0
    tk.fluid = nil
  end
  return true, moved
end

-- ============================================================
-- State snapshot
-- ============================================================
function mods.getState()
  tick()
  return {
    name = state.name,
    type = "mods",
    deviceType = state.deviceType,
    version = VERSION,
    running = state.running,
    lastError = state.lastError,
    position = { x = state.pos.x, y = state.pos.y, z = state.pos.z },
    target = { x = state.target.x, y = state.target.y, z = state.target.z },
    velocity = { x = state.vel.x, y = state.vel.y, z = state.vel.z },
    facing = state.facing,
    facingName = FACING[state.facing].name,
    status = state.status,
    light = state.light,
    inventorySize = state.inventorySize,
    selected = state.selected,
    inventory = mods.getInventory(),
    tool = state.tool and deepCopy(state.tool) or nil,
    offhand = state.offhand and deepCopy(state.offhand) or nil,
    profile = state.profile and deepCopy(state.profile) or nil,
    tanks = deepCopy(state.tanks),
    selectedTank = state.selectedTank,
    energy = state.energy,
    maxEnergy = state.maxEnergy,
    flightHeight = state.flightHeight,
    upgrades = mods.getUpgrades(),
    doubleClickFullscreen = state.doubleClickFullscreen == true,
  }
end

function mods.getInfo()
  local info = mods.getState()
  info.sidesOpen = deepCopy(state.sidesOpen)
  info.world = mods.world.stats()
  return info
end

function mods.reset(keepWorld)
  -- Re-apply the control-panel profile after resetting state
  local profile = state.profile
  resetState()
  if profile then mods.setProfile(profile) end
  state.lastTick = now()
  if not keepWorld then
    world.blocks = {}
    world.items = {}
    world.entities = {}
  end
  return true
end

-- ============================================================
-- Virtual world API
-- ============================================================
mods.world = {}

function mods.world.setLimit(value)
  local n = toInt(value)
  if not n or n < 1 then return nil, "positive integer expected" end
  if n > 4096 then n = 4096 end
  world.limit = n
  return world.limit
end

function mods.world.getLimit()
  return world.limit
end

function mods.world.setBlock(x, y, z, name, meta)
  x, y, z = toInt(x), toInt(y), toInt(z)
  if not x or not y or not z then return nil, "x, y, z expected" end
  if not inBounds(x, y, z) then return nil, "out of world bounds" end
  if name == nil or name == "" or name == "air" then
    world.blocks[posKey(x, y, z)] = nil
    return true
  end
  world.blocks[posKey(x, y, z)] = makeBlock(tostring(name), meta)
  return true
end

function mods.world.getBlock(x, y, z)
  x, y, z = toInt(x), toInt(y), toInt(z)
  if not x or not y or not z then return nil, "x, y, z expected" end
  local b = world.blocks[posKey(x, y, z)]
  if not b then return nil end
  return b.name, b.meta or 0
end

function mods.world.removeBlock(x, y, z)
  x, y, z = toInt(x), toInt(y), toInt(z)
  if not x or not y or not z then return nil, "x, y, z expected" end
  world.blocks[posKey(x, y, z)] = nil
  return true
end

-- Waypoints are world blocks named "waypoint" plus an optional label;
-- navigation.findWaypoints() reports them with relative offsets.
function mods.world.addWaypoint(x, y, z, label)
  local ok, err = mods.world.setBlock(x, y, z, "waypoint")
  if not ok then return nil, err end
  local b = world.blocks[posKey(toInt(x), toInt(y), toInt(z))]
  if b then
    if type(label) == "string" and label ~= "" then
      b.label = label:sub(1, 32)
    else
      b.label = "waypoint"
    end
  end
  return true
end

function mods.world.removeWaypoint(x, y, z)
  return mods.world.removeBlock(x, y, z)
end

function mods.world.setFluid(x, y, z, fluid, amount, capacity)
  x, y, z = toInt(x), toInt(y), toInt(z)
  if not x or not y or not z then return nil, "x, y, z expected" end
  if type(fluid) ~= "string" or fluid == "" then return nil, "fluid name expected" end
  if not inBounds(x, y, z) then return nil, "out of world bounds" end
  local b = makeBlock(fluid, 0, { amount = amount, capacity = capacity })
  world.blocks[posKey(x, y, z)] = b
  return true
end

function mods.world.getFluid(x, y, z)
  x, y, z = toInt(x), toInt(y), toInt(z)
  if not x or not y or not z then return nil, "x, y, z expected" end
  local b = world.blocks[posKey(x, y, z)]
  if not b or not b.liquid then return nil end
  return b.fluid, b.amount, b.capacity
end

function mods.world.setChest(x, y, z, size)
  x, y, z = toInt(x), toInt(y), toInt(z)
  if not x or not y or not z then return nil, "x, y, z expected" end
  local n = toInt(size) or 27
  if n < 1 then n = 1 end
  if n > 256 then n = 256 end
  world.blocks[posKey(x, y, z)] = makeBlock("chest", 0, {
    inventory = { size = n, slots = {} },
  })
  return true
end

function mods.world.getChest(x, y, z)
  x, y, z = toInt(x), toInt(y), toInt(z)
  if not x or not y or not z then return nil, "x, y, z expected" end
  local b = world.blocks[posKey(x, y, z)]
  if not b or not b.inventory then return nil end
  local out = {}
  for i = 1, b.inventory.size do
    local st = b.inventory.slots[i]
    if st then
      out[#out + 1] = {
        slot = i,
        name = st.name,
        count = st.count,
        meta = st.meta or 0,
        maxCount = stackMax(st.name),
      }
    end
  end
  return out
end

function mods.world.addItem(x, y, z, name, count, meta)
  x, y, z = toInt(x), toInt(y), toInt(z)
  if not x or not y or not z then return nil, "x, y, z expected" end
  if type(name) ~= "string" or name == "" then return nil, "item name expected" end
  local n = toInt(count) or 1
  if n <= 0 then return false end
  local k = posKey(x, y, z)
  local list = world.items[k]
  if not list then list = {}; world.items[k] = list end
  list[#list + 1] = { name = name, count = n, meta = toInt(meta) or 0 }
  return true
end

function mods.world.getItems(x, y, z)
  x, y, z = toInt(x), toInt(y), toInt(z)
  if not x or not y or not z then return nil, "x, y, z expected" end
  return deepCopy(world.items[posKey(x, y, z)] or {})
end

function mods.world.clearItems(x, y, z)
  x, y, z = toInt(x), toInt(y), toInt(z)
  if not x or not y or not z then return nil, "x, y, z expected" end
  world.items[posKey(x, y, z)] = nil
  return true
end

function mods.world.addEntity(x, y, z, name)
  x, y, z = toInt(x), toInt(y), toInt(z)
  if not x or not y or not z then return nil, "x, y, z expected" end
  if type(name) ~= "string" or name == "" then name = "entity" end
  world.entities[posKey(x, y, z)] = name
  return true
end

function mods.world.removeEntity(x, y, z)
  x, y, z = toInt(x), toInt(y), toInt(z)
  if not x or not y or not z then return nil, "x, y, z expected" end
  world.entities[posKey(x, y, z)] = nil
  return true
end

function mods.world.getEntities()
  return deepCopy(world.entities)
end

function mods.world.clear()
  world.blocks = {}
  world.items = {}
  world.entities = {}
  return true
end

function mods.world.stats()
  local blocks, items, entities = 0, 0, 0
  for _ in pairs(world.blocks) do blocks = blocks + 1 end
  for _ in pairs(world.items) do items = items + 1 end
  for _ in pairs(world.entities) do entities = entities + 1 end
  return { blocks = blocks, itemStacks = items, entities = entities, limit = world.limit }
end

function mods.world.dump()
  local blocks = {}
  for k, b in pairs(world.blocks) do
    local x, y, z = k:match("^(-?%d+),(-?%d+),(-?%d+)$")
    if x then
      blocks[#blocks + 1] = {
        x = tonumber(x), y = tonumber(y), z = tonumber(z),
        name = b.name, meta = b.meta or 0,
        liquid = b.liquid or false,
        fluid = b.fluid,
        amount = b.amount,
        capacity = b.capacity,
      }
    end
  end
  return {
    blocks = blocks,
    items = deepCopy(world.items),
    entities = deepCopy(world.entities),
    limit = world.limit,
  }
end

-- Create a sign block readable/writable through the sign upgrade
function mods.world.setSign(x, y, z, text)
  x, y, z = toInt(x), toInt(y), toInt(z)
  if not x or not y or not z then return nil, "x, y, z expected" end
  if not inBounds(x, y, z) then return nil, "out of world bounds" end
  local b = makeBlock("sign", 0)
  b.solid = false  -- signs are passable, like in OpenComputers
  b.signText = tostring(text or "")
  world.blocks[posKey(x, y, z)] = b
  return true
end

-- Top-level shortcuts (same as mods.world)
function mods.setBlock(x, y, z, name, meta)
  return mods.world.setBlock(x, y, z, name, meta)
end

function mods.getBlock(x, y, z)
  return mods.world.getBlock(x, y, z)
end

function mods.removeBlock(x, y, z)
  return mods.world.removeBlock(x, y, z)
end

function mods.addWaypoint(x, y, z, label)
  return mods.world.addWaypoint(x, y, z, label)
end

function mods.removeWaypoint(x, y, z)
  return mods.world.removeWaypoint(x, y, z)
end

function mods.clearWorld()
  return mods.world.clear()
end

-- ============================================================
-- Hardware upgrade components
-- inventory_controller / tank_controller / navigation / geolyzer /
-- sign / world_sensor / motion_sensor
-- ============================================================
local UPGRADE_NAMES = {
  "inventory_controller", "tank_controller", "navigation",
  "geolyzer", "sign", "world_sensor", "motion_sensor",
}

function mods.getUpgrades()
  local out = {}
  for i = 1, #UPGRADE_NAMES do out[i] = UPGRADE_NAMES[i] end
  return out
end

local function stackInfo(st)
  if not st then return nil end
  return {
    name = st.name,
    label = st.name,
    size = st.count,
    maxSize = stackMax(st.name),
    damage = toInt(st.meta) or 0,
    maxDamage = 0,
    hasTag = false,
  }
end

-- OpenComputers exposes the robot inventory as four tool belt slots followed by
-- the main inventory. The right side shares the tool belt only, the left side
-- shares nothing. Slots 1-4 are the tool belt, 5+ is the main inventory.
local function externalSlots(side)
  local s = normalizeSide(side)
  if not s then return nil end
  if s == 5 then return {} end
  local out = { [1] = state.tool, [2] = state.offhand }
  if s == 4 then return out end
  for i = 1, state.inventorySize do
    if state.inv[i] then out[4 + i] = state.inv[i] end
  end
  return out
end

local function externalStack(side, slot)
  local slots = externalSlots(side)
  if not slots then return nil end
  return slots[toInt(slot) or -1]
end

local function chestAt(side)
  local s = normalizeSide(side)
  if not s then return nil end
  if s == 2 or s == 4 or s == 5 then return nil end
  local _, _, _, b = targetBlock(s)
  if not b or not b.inventory then return nil end
  return b.inventory
end

local function liquidAt(side)
  local s = normalizeSide(side)
  if not s then return nil end
  local _, _, _, b = targetBlock(s)
  if not b or not b.liquid then return nil end
  return b
end

local function toolFromItem(st)
  if not st then return nil end
  local maxDur = TOOL_DURABILITY[st.name]
  return { name = st.name, count = st.count, durability = maxDur, maxDurability = maxDur }
end

local function toolItem(t)
  if not t then return nil end
  return { name = t.name, count = t.count or 1, meta = 0 }
end

-- In-memory database used by inventory_controller.store* and geolyzer.store
local databases = {}
local function databaseStore(address, slot, info)
  if type(address) ~= "string" or address == "" then return false end
  local db = databases[address]
  if not db then db = {}; databases[address] = db end
  db[toInt(slot) or -1] = deepCopy(info)
  return true
end

local function databaseGet(address, slot)
  local db = databases[address]
  if not db then return nil end
  return db[toInt(slot) or -1]
end

-- ---------- inventory_controller ----------
mods.inventory_controller = {}
local ic = mods.inventory_controller

function ic.getInventorySize(side)
  local s = normalizeSide(side)
  if not s then return nil, "invalid side" end
  if s == 2 then return 4 + state.inventorySize end
  if s == 4 then return 4 end
  if s == 5 then return 0 end
  local inv = chestAt(s)
  if not inv then return nil, "no inventory" end
  return inv.size
end

function ic.getStackInSlot(side, slot)
  local s = normalizeSide(side)
  if not s then return nil, "invalid side" end
  if s == 2 then
    local st = externalStack(s, slot)
    return st and stackInfo(st) or nil
  end
  local inv = chestAt(s)
  if not inv then return nil, "no inventory" end
  local st = inv.slots[toInt(slot) or -1]
  return st and stackInfo(st) or nil
end

function ic.getStackInInternalSlot(slot)
  local st = invGet(slot)
  return st and stackInfo(st) or nil
end

function ic.dropIntoSlot(side, slot, count)
  local s = normalizeSide(side)
  if not s then return nil, "invalid side" end
  if s == 2 or s == 4 or s == 5 then return false, "cannot access own inventory" end
  local inv = chestAt(s)
  if not inv then return false, "no inventory" end
  local from = state.inv[state.selected]
  if not from then return false, "no item selected" end
  local target = toInt(slot)
  if not target or target < 1 or target > inv.size then return false, "invalid slot" end
  local st = inv.slots[target]
  local n = math.min(toInt(count) or from.count, from.count)
  if st then
    if st.name ~= from.name or (st.meta or 0) ~= (from.meta or 0) then return false, "slot occupied" end
    n = math.min(n, stackMax(st.name) - st.count)
  end
  if n <= 0 then return false, "no space" end
  if st then
    st.count = st.count + n
  else
    inv.slots[target] = { name = from.name, count = n, meta = from.meta or 0 }
  end
  invRemove(state.selected, n)
  return true
end

function ic.suckFromSlot(side, slot, count)
  local s = normalizeSide(side)
  if not s then return nil, "invalid side" end
  if s == 2 or s == 4 or s == 5 then return false, "cannot access own inventory" end
  local inv = chestAt(s)
  if not inv then return false, "no inventory" end
  local target = toInt(slot)
  if not target or target < 1 or target > inv.size then return false, "invalid slot" end
  local st = inv.slots[target]
  if not st then return false, "empty slot" end
  local added = invAdd(st.name, math.min(toInt(count) or st.count, st.count), st.meta, state.selected)
  if added <= 0 then return false, "inventory full" end
  st.count = st.count - added
  if st.count <= 0 then inv.slots[target] = nil end
  return true
end

-- Swap the selected inventory slot with the tool slot (OpenComputers tool belt)
function ic.equip()
  local st = state.inv[state.selected]
  if not st and not state.tool then return false end
  local old = state.tool
  if st then
    state.tool = toolFromItem(st)
    state.inv[state.selected] = toolItem(old)
  else
    state.inv[state.selected] = toolItem(old)
    state.tool = nil
  end
  return true
end

function ic.unequip()
  if not state.tool then return false end
  if invAdd(state.tool.name, state.tool.count or 1, 0) <= 0 then return false, "inventory full" end
  state.tool = nil
  return true
end

function ic.store(side, slot, dbAddress, dbSlot)
  local info = ic.getStackInSlot(side, slot)
  if not info then return false end
  return databaseStore(dbAddress, dbSlot, info)
end

function ic.storeInternal(slot, dbAddress, dbSlot)
  local info = ic.getStackInInternalSlot(slot)
  if not info then return false end
  return databaseStore(dbAddress, dbSlot, info)
end

function ic.compareToDatabase(slot, dbAddress, dbSlot)
  local info = ic.getStackInInternalSlot(slot)
  local ref = databaseGet(dbAddress, dbSlot)
  if not info or not ref then return false end
  return info.name == ref.name and info.damage == ref.damage
end

function ic.compareStacks(side, slotA, slotB)
  local a = ic.getStackInSlot(side, slotA)
  local b = ic.getStackInSlot(side, slotB)
  if not a or not b then return false end
  return a.name == b.name and a.damage == b.damage
end

function ic.getSlotMaxStackSize(side, slot)
  local info = ic.getStackInSlot(side, slot)
  return info and info.maxSize or 0
end

function ic.getSlotStackSize(side, slot)
  local info = ic.getStackInSlot(side, slot)
  return info and info.size or 0
end

function ic.getInventoryName(side)
  local s = normalizeSide(side)
  if not s then return nil, "invalid side" end
  if s == 2 then return state.name end
  local inv = chestAt(s)
  if not inv then return nil, "no inventory" end
  return "inventory"
end

function ic.getComparatorInput(side)
  local s = normalizeSide(side)
  if not s then return nil, "invalid side" end
  local used, total = 0, 0
  if s == 2 then
    total = state.inventorySize
    for i = 1, total do if state.inv[i] then used = used + 1 end end
  else
    local inv = chestAt(s)
    if not inv then return nil, "no inventory" end
    total = inv.size
    for i = 1, total do if inv.slots[i] then used = used + 1 end end
  end
  if total <= 0 then return 0 end
  return math.floor(used / total * 15)
end

-- ---------- tank_controller ----------
mods.tank_controller = {}
local tc = mods.tank_controller

local function tankAt(side)
  local s = normalizeSide(side)
  if not s then return nil end
  if s == 2 then return state.tanks[state.selectedTank] end
  return liquidAt(s)
end

function tc.getTankCapacity(side)
  local t = tankAt(side)
  if not t then return nil, "no tank" end
  return t.capacity
end

function tc.getTankLevel(side)
  local t = tankAt(side)
  if not t then return nil, "no tank" end
  return t.amount
end

function tc.getFluidInTank(side)
  local t = tankAt(side)
  if not t or not t.fluid or t.amount <= 0 then return nil end
  return { name = t.fluid, label = t.fluid, amount = t.amount }
end

function tc.getFluidInInternalTank(slot)
  local st = invGet(slot)
  if not st or not st.fluid then return nil end
  return { name = st.fluid, label = st.fluid, amount = st.fluidAmount or st.amount or 0 }
end

function tc.getTankCapacityInSlot(slot)
  local st = invGet(slot)
  if not st then return 0 end
  return tonumber(st.tankCapacity or st.capacity) or 0
end

function tc.getTankLevelInSlot(slot)
  local st = invGet(slot)
  if not st then return 0 end
  return tonumber(st.fluidAmount or st.amount) or 0
end

function tc.getFluidInTankInSlot(slot)
  return tc.getFluidInInternalTank(slot)
end

-- Move fluid from a tank item in the selected slot into the selected tank
function tc.drain(amount)
  local tank = state.tanks[state.selectedTank]
  local st = state.inv[state.selected]
  if not tank or not st then return false end
  local fluid = st.fluid
  local have = tonumber(st.fluidAmount or st.amount) or 0
  if not fluid or have <= 0 then return false end
  if tank.amount > 0 and tank.fluid ~= fluid then return false end
  local n = math.min(toInt(amount) or 1000, have, tank.capacity - tank.amount)
  if n <= 0 then return false end
  tank.fluid = fluid
  tank.amount = tank.amount + n
  local left = have - n
  st.fluidAmount, st.amount = left, left
  if left <= 0 then st.fluid = nil end
  return true
end

-- Move fluid from the selected tank into a tank item in the selected slot
function tc.fill(amount)
  local tank = state.tanks[state.selectedTank]
  local st = state.inv[state.selected]
  if not tank or not st then return false end
  if tank.amount <= 0 or not tank.fluid then return false end
  local cap = tonumber(st.tankCapacity or st.capacity) or 0
  local have = tonumber(st.fluidAmount or st.amount) or 0
  if st.fluid and st.fluid ~= tank.fluid then return false end
  if cap <= 0 then return false end
  local n = math.min(toInt(amount) or 1000, tank.amount, cap - have)
  if n <= 0 then return false end
  st.fluid = tank.fluid
  st.fluidAmount, st.amount = have + n, have + n
  tank.amount = tank.amount - n
  if tank.amount <= 0 then
    tank.amount = 0
    tank.fluid = nil
  end
  return true
end

-- ---------- navigation ----------
mods.navigation = {}
local nav = mods.navigation
-- Absolute side of each facing: 1=south(3) 2=west(4) 3=north(2) 4=east(5)
local FACING_SIDE = { [1] = 3, [2] = 4, [3] = 2, [4] = 5 }

function nav.getPosition()
  tick()
  local x = math.floor(state.pos.x)
  local y = math.floor(state.pos.y)
  local z = math.floor(state.pos.z)
  if math.abs(x) > state.navigationRange or math.abs(z) > state.navigationRange then
    return nil, "out of range"
  end
  return x, y, z
end

function nav.getFacing()
  tick()
  return FACING_SIDE[state.facing]
end

function nav.getRange()
  return state.navigationRange
end

function nav.findWaypoints(range)
  local r = math.abs(toInt(range) or 16)
  local out = {}
  for k, b in pairs(world.blocks) do
    if b.name == "waypoint" then
      local sx, sy, sz = k:match("^(-?%d+),(-?%d+),(-?%d+)$")
      if sx then
        local dx = tonumber(sx) - math.floor(state.pos.x)
        local dy = tonumber(sy) - math.floor(state.pos.y)
        local dz = tonumber(sz) - math.floor(state.pos.z)
        if math.abs(dx) <= r and math.abs(dy) <= r and math.abs(dz) <= r then
          out[#out + 1] = {
            position = { dx, dy, dz },
            redstone = tonumber(b.redstone) or 0,
            label = b.label or "",
          }
        end
      end
    end
  end
  return out
end

-- ---------- geolyzer ----------
mods.geolyzer = {}
local geo = mods.geolyzer

local function hardnessOfBlock(b)
  if not b then return 0 end
  if b.liquid or b.replaceable then return 0 end
  local h = BLOCK_HARDNESS[tostring(b.name or ""):lower()]
  if h == nil then return 1 end
  if h < 0 then return 64 end
  return h
end

function geo.scan(x, z, y, w, d, h, options)
  -- The options table may be passed in place of the optional size arguments
  if type(y) == "table" then options, y, w, d, h = y, nil, nil, nil, nil end
  if type(w) == "table" then options, w, d, h = w, nil, nil, nil end
  if type(d) == "table" then options, d, h = d, nil, nil end
  x = toInt(x) or 0
  z = toInt(z) or 0
  y = toInt(y) or 0
  w = math.max(1, toInt(w) or 1)
  d = math.max(1, toInt(d) or 1)
  h = math.max(1, toInt(h) or 1)
  local ox = math.floor(state.pos.x) + x
  local oy = math.floor(state.pos.y) + y
  local oz = math.floor(state.pos.z) + z
  local out = {}
  local i = 0
  for yy = 0, h - 1 do
    for zz = 0, d - 1 do
      for xx = 0, w - 1 do
        i = i + 1
        if i <= 64 then
          out[i] = hardnessOfBlock(world.blocks[posKey(ox + xx, oy + yy, oz + zz)])
        end
      end
    end
  end
  for j = 1, 64 do
    if out[j] == nil then out[j] = 0 end
  end
  return out
end

function geo.analyze(side)
  local s = normalizeSide(side)
  if not s then return nil, "invalid side" end
  local _, _, _, b = targetBlock(s)
  if not b then return nil, "air" end
  return {
    name = b.name,
    metadata = b.meta or 0,
    hardness = hardnessOfBlock(b),
    liquid = b.liquid or false,
  }
end

function geo.store(side, dbAddress, dbSlot)
  local info = geo.analyze(side)
  if not info then return false end
  return databaseStore(dbAddress, dbSlot, info)
end

function geo.detect(side)
  return mods.detect(side)
end

function geo.canSeeSky()
  local x = math.floor(state.pos.x)
  local y = math.floor(state.pos.y)
  local z = math.floor(state.pos.z)
  for yy = y + 1, world.limit do
    local b = world.blocks[posKey(x, yy, z)]
    if b and not b.liquid and not b.replaceable then
      local name = tostring(b.name):lower()
      if name ~= "glass" and name ~= "air" then return false end
    end
  end
  return true
end

function geo.isSunVisible()
  if not geo.canSeeSky() then return false end
  local hour = math.floor((os.time() % 86400) / 3600)
  return hour >= 6 and hour < 18
end

-- ---------- sign ----------
mods.sign = {}

function mods.sign.getValue()
  local _, _, _, b = targetBlock(3)
  if not b or b.signText == nil then return nil, "no sign" end
  return b.signText
end

function mods.sign.setValue(value)
  local _, _, _, b = targetBlock(3)
  if not b or b.signText == nil then return nil, "no sign" end
  local text = tostring(value or "")
  if #text > 256 then text = text:sub(1, 256) end
  b.signText = text
  return text
end

-- ---------- world_sensor ----------
mods.world_sensor = {}

function mods.world_sensor.isGasPresent(gas)
  local name = tostring(gas or ""):lower()
  return name == "oxygen" or name == "air"
end

function mods.world_sensor.getGravity()
  return 9.8
end

function mods.world_sensor.hasBreathableAtmosphere()
  return true
end

function mods.world_sensor.getWindLevel()
  return 0
end

-- ---------- motion_sensor ----------
mods.motion_sensor = {}

function mods.motion_sensor.getSensitivity()
  return state.motionSensitivity
end

function mods.motion_sensor.setSensitivity(value)
  local old = state.motionSensitivity
  local n = toNumber(value)
  if not n or n <= 0 then return old end
  state.motionSensitivity = n
  return old
end

-- ============================================================
-- Namespaces matching the real component call style
-- ============================================================
mods.robot = setmetatable({}, { __index = mods })
mods.drone = setmetatable({}, { __index = mods })
mods.microcontroller = setmetatable({}, { __index = mods })
mods.mcu = mods.microcontroller

-- ---- Robot high-level API (require("robot") style) ----
function mods.robot.forward() return mods.move(3) end
function mods.robot.back() return mods.move(2) end
function mods.robot.up() return mods.move(1) end
function mods.robot.down() return mods.move(0) end
function mods.robot.turnLeft() return mods.turn(false) end
function mods.robot.turnRight() return mods.turn(true) end

function mods.robot.detect() return mods.detect(3) end
function mods.robot.detectUp() return mods.detect(1) end
function mods.robot.detectDown() return mods.detect(0) end

function mods.robot.compare(fuzzy) return mods.compare(3, fuzzy) end
function mods.robot.compareUp(fuzzy) return mods.compare(1, fuzzy) end
function mods.robot.compareDown(fuzzy) return mods.compare(0, fuzzy) end

function mods.robot.drop(count) return mods.drop(3, count) end
function mods.robot.dropUp(count) return mods.drop(1, count) end
function mods.robot.dropDown(count) return mods.drop(0, count) end

function mods.robot.suck(count) return mods.suck(3, count) end
function mods.robot.suckUp(count) return mods.suck(1, count) end
function mods.robot.suckDown(count) return mods.suck(0, count) end

function mods.robot.place(side, sneaky)
  if type(side) == "boolean" then sneaky, side = side, nil end
  return mods.place(3, side, sneaky)
end
function mods.robot.placeUp(side, sneaky)
  if type(side) == "boolean" then sneaky, side = side, nil end
  return mods.place(1, side, sneaky)
end
function mods.robot.placeDown(side, sneaky)
  if type(side) == "boolean" then sneaky, side = side, nil end
  return mods.place(0, side, sneaky)
end

function mods.robot.swing(side, sneaky)
  if type(side) == "boolean" then sneaky, side = side, nil end
  return mods.swing(3, side, sneaky)
end
function mods.robot.swingUp(side, sneaky)
  if type(side) == "boolean" then sneaky, side = side, nil end
  return mods.swing(1, side, sneaky)
end
function mods.robot.swingDown(side, sneaky)
  if type(side) == "boolean" then sneaky, side = side, nil end
  return mods.swing(0, side, sneaky)
end

function mods.robot.use(side, sneaky, duration)
  if type(side) == "boolean" then duration, sneaky, side = sneaky, side, nil end
  return mods.use(3, side, sneaky, duration)
end
function mods.robot.useUp(side, sneaky, duration)
  if type(side) == "boolean" then duration, sneaky, side = sneaky, side, nil end
  return mods.use(1, side, sneaky, duration)
end
function mods.robot.useDown(side, sneaky, duration)
  if type(side) == "boolean" then duration, sneaky, side = sneaky, side, nil end
  return mods.use(0, side, sneaky, duration)
end

-- ---- Drone ----
function mods.drone.move(dx, dy, dz) return mods.move(dx, dy, dz) end

-- ---- Microcontroller ----
function mods.microcontroller.start() return mods.start() end
function mods.microcontroller.stop() return mods.stop() end
function mods.microcontroller.isRunning() return mods.isRunning() end
function mods.microcontroller.setSideOpen(side, open) return mods.setSideOpen(side, open) end
function mods.microcontroller.isSideOpen(side) return mods.isSideOpen(side) end
function mods.microcontroller.lastError() return mods.lastError() end
function mods.microcontroller.reportError(message) return mods.reportError(message) end

-- ============================================================
-- Flat aliases: robot_* / drone_* / mcu_* / microcontroller_*
-- ============================================================
local ROBOT_FLAT = {
  "durability", "move", "turn", "name", "swing", "use", "place", "placeInInventory",
  "getLightColor", "setLightColor", "inventorySize", "select", "count", "space",
  "compareTo", "transferTo", "tankCount", "selectTank", "tankLevel", "tankSpace",
  "compareFluidTo", "transferFluidTo", "detect", "compareFluid", "drain", "fill",
  "compare", "drop", "suck", "equip", "unequip", "getEquipped",
  "equipOffhand", "unequipOffhand", "getOffhand", "getPosition",
  "setPosition", "getFacing", "getInventory", "give", "take", "clearInventory",
  "craft", "recipes", "recipeText", "inventoryText",
}

local ROBOT_HIGH = {
  "forward", "back", "up", "down", "turnLeft", "turnRight",
  "detectUp", "detectDown", "compareUp", "compareDown",
  "dropUp", "dropDown", "suckUp", "suckDown",
  "placeUp", "placeDown", "swingUp", "swingDown", "useUp", "useDown",
}

local DRONE_FLAT = {
  "getStatusText", "setStatusText", "move", "getOffset", "getVelocity",
  "getMaxVelocity", "setMaxVelocity", "getAcceleration", "setAcceleration", "name", "swing",
  "use", "place", "placeInInventory", "getLightColor", "setLightColor",
  "inventorySize", "select", "count", "space", "compareTo", "transferTo",
  "tankCount", "selectTank", "tankLevel", "tankSpace", "compareFluidTo",
  "transferFluidTo", "detect", "compareFluid", "drain", "fill", "compare",
  "drop", "suck", "getPosition", "getInventory",
}

local MCU_FLAT = {
  "start", "stop", "isRunning", "setSideOpen", "isSideOpen", "lastError", "reportError",
}

for _, name in ipairs(ROBOT_FLAT) do
  if mods[name] then mods["robot_" .. name] = mods[name] end
end
for _, name in ipairs(ROBOT_HIGH) do
  if mods.robot[name] then mods["robot_" .. name] = mods.robot[name] end
end
for _, name in ipairs(DRONE_FLAT) do
  if mods[name] then mods["drone_" .. name] = mods[name] end
end
mods.drone_move = mods.drone.move
for _, name in ipairs(MCU_FLAT) do
  if mods[name] then
    mods["mcu_" .. name] = mods[name]
    mods["microcontroller_" .. name] = mods[name]
  end
end

-- Flat aliases for high-level robot methods (mods.forward etc.)
for _, name in ipairs(ROBOT_HIGH) do
  if mods.robot[name] then mods[name] = mods.robot[name] end
end

-- ============================================================
-- Component proxies: the exact original OpenComputers component APIs.
-- Registered individually by oc-emulator.lua for Mods devices, so programs
-- written for component.robot / component.drone / ... run unchanged.
-- ============================================================
local ROBOT_COMPONENT_METHODS = {
  "durability", "move", "turn", "name", "swing", "use", "place", "placeInInventory",
  "getLightColor", "setLightColor", "inventorySize", "select", "count", "space",
  "compareTo", "transferTo", "tankCount", "selectTank", "tankLevel", "tankSpace",
  "compareFluidTo", "transferFluidTo", "detect", "compareFluid", "drain", "fill",
  "compare", "drop", "suck",
}

local DRONE_COMPONENT_METHODS = {
  "getStatusText", "setStatusText", "move", "getOffset", "getVelocity",
  "getMaxVelocity", "getAcceleration", "setAcceleration", "name", "swing", "use",
  "place", "placeInInventory", "getLightColor", "setLightColor", "inventorySize", "select", "count",
  "space", "compareTo", "transferTo", "tankCount", "selectTank", "tankLevel",
  "tankSpace", "compareFluidTo", "transferFluidTo", "detect", "compareFluid",
  "drain", "fill", "compare", "drop", "suck",
}

local MCU_COMPONENT_METHODS = {
  "setSideOpen", "start", "isRunning", "isSideOpen", "lastError", "stop",
}

local function componentFrom(names)
  local c = {}
  for _, n in ipairs(names) do
    if mods[n] then c[n] = mods[n] end
  end
  return c
end

mods.componentProxies = {
  robot = componentFrom(ROBOT_COMPONENT_METHODS),
  drone = componentFrom(DRONE_COMPONENT_METHODS),
  microcontroller = componentFrom(MCU_COMPONENT_METHODS),
  inventory_controller = mods.inventory_controller,
  tank_controller = mods.tank_controller,
  navigation = mods.navigation,
  geolyzer = mods.geolyzer,
  sign = mods.sign,
  world_sensor = mods.world_sensor,
  motion_sensor = mods.motion_sensor,
}

-- Component types a Mods device exposes to its guest, in addition to "mods"
function mods.listComponents()
  local out = { "mods" }
  if state.deviceType == "robot" or state.deviceType == "drone" or state.deviceType == "microcontroller" then
    out[#out + 1] = state.deviceType
  end
  for _, name in ipairs(UPGRADE_NAMES) do out[#out + 1] = name end
  return out
end

-- ============================================================
-- Original OC API -> Mods mapping table
-- ============================================================
local API_ROWS = {}

local function addRows(kind, rows, targetPrefix, flatPrefix, notes)
  for _, row in ipairs(rows) do
    API_ROWS[#API_ROWS + 1] = {
      kind = kind,
      source = row[1],
      sourceName = row[1]:gsub("%b()", ""),
      signature = row[2] or "",
      target = targetPrefix .. "." .. row[1]:gsub("%b()", ""):gsub("^[%w_]+%.", ""),
      flat = flatPrefix and (flatPrefix .. row[1]:gsub("%b()", ""):gsub("^[%w_]+%.", "")) or nil,
      note = row[3] or notes or "",
    }
  end
end

-- Robot component (component robot)
addRows("robot", {
  { "robot.durability()", "", "返回工具耐久度比例、剩余耐久、最大耐久；无工具时返回 nil 与原因。" },
  { "robot.move(direction)", "direction:number", "按 side 编号移动；0=下 1=上 2=后 3=前 4=右 5=左。与无人机 move 通过参数个数重载共存。" },
  { "robot.turn(clockwise)", "clockwise:boolean", "true 顺时针、false 逆时针转向。" },
  { "robot.name()", "", "返回设备名称（可通过 setName 修改）。" },
  { "robot.swing(side[,face[,sneaky]])", "side:number", "左键挖掘/攻击指定方向；成功返回 true 与结果描述。" },
  { "robot.use(side[,face[,sneaky[,duration]]])", "side:number", "右键使用物品；成功返回 true 与结果描述。" },
  { "robot.place(side[,face[,sneaky]])", "side:number", "把选中格物品放到指定方向。" },
  { "robot.placeInInventory(side[,sneaky])", "side:number", "把选中格物品放入相邻容器。" },
  { "robot.getLightColor()", "", "读取灯光颜色（0xRRGGBB）。" },
  { "robot.setLightColor(value)", "value:number", "设置灯光颜色（0xRRGGBB）。" },
  { "robot.inventorySize()", "", "内部物品栏格数。" },
  { "robot.select([slot])", "slot:number", "读取或切换当前选中格。" },
  { "robot.count([slot])", "slot:number", "指定格（默认选中格）的物品数量。" },
  { "robot.space([slot])", "slot:number", "指定格剩余空间。" },
  { "robot.compareTo(otherSlot[,checkNBT])", "otherSlot:number", "比较选中格与目标格的物品。" },
  { "robot.transferTo(toSlot[,amount])", "toSlot:number", "把选中格物品转移到目标格。" },
  { "robot.tankCount()", "", "储罐数量。" },
  { "robot.selectTank([tank])", "tank:number", "读取或切换当前储罐。" },
  { "robot.tankLevel([tank])", "tank:number", "储罐液位。" },
  { "robot.tankSpace([tank])", "tank:number", "储罐剩余容量。" },
  { "robot.compareFluidTo(tank)", "tank:number", "比较选中储罐与指定储罐的液体。" },
  { "robot.transferFluidTo(tank[,count])", "tank:number", "把选中储罐液体转移到指定储罐。" },
  { "robot.detect(side)", "side:number", "检测相邻方块/实体，返回是否阻挡与类型（air/solid/liquid/replaceable/passable/entity）。" },
  { "robot.compareFluid(side[,tank])", "side:number", "比较相邻液体与选中储罐。" },
  { "robot.drain(side[,amount])", "side:number", "从相邻方块/储罐抽取液体到选中储罐。" },
  { "robot.fill(side[,amount])", "side:number", "把选中储罐液体注入相邻方块/储罐。" },
  { "robot.compare(side[,fuzzy])", "side:number", "比较相邻方块与选中物品。" },
  { "robot.drop(side[,count])", "side:number", "把选中格物品丢到指定方向或容器；默认方向为前。" },
  { "robot.suck(side[,count])", "side:number", "从指定方向吸取掉落物或容器物品。" },
}, "mods", "mods.robot_", nil)

-- Drone component (component drone)
addRows("drone", {
  { "drone.getStatusText()", "", "读取无人机状态文本。" },
  { "drone.setStatusText(value)", "value:string", "设置无人机状态文本。" },
  { "drone.move(dx,dy,dz)", "dx,dy,dz:number", "设置无人机目标偏移；三个数字参数触发无人机形态。" },
  { "drone.getOffset()", "", "当前位置到目标位置的距离。" },
  { "drone.getVelocity()", "", "当前速度（格/秒）。" },
  { "drone.getMaxVelocity()", "", "最大速度。" },
  { "drone.setMaxVelocity(value)", "value:number", "设置最大速度并返回新值。" },
  { "drone.getAcceleration()", "", "当前加速度。" },
  { "drone.setAcceleration(value)", "value:number", "设置加速度并返回新值。" },
  { "drone.name()", "", "返回设备名称。" },
  { "drone.swing(side[,face[,sneaky]])", "side:number", "与机器人 swing 共用实现。" },
  { "drone.use(side[,face[,sneaky[,duration]]])", "side:number", "与机器人 use 共用实现。" },
  { "drone.place(side[,face[,sneaky]])", "side:number", "与机器人 place 共用实现。" },
  { "drone.placeInInventory(side[,sneaky])", "side:number", "与机器人 placeInInventory 共用实现。" },
  { "drone.getLightColor()", "", "与机器人 getLightColor 共用实现。" },
  { "drone.setLightColor(value)", "value:number", "与机器人 setLightColor 共用实现。" },
  { "drone.inventorySize()", "", "与机器人 inventorySize 共用实现。" },
  { "drone.select([slot])", "slot:number", "与机器人 select 共用实现。" },
  { "drone.count([slot])", "slot:number", "与机器人 count 共用实现。" },
  { "drone.space([slot])", "slot:number", "与机器人 space 共用实现。" },
  { "drone.compareTo(otherSlot[,checkNBT])", "otherSlot:number", "与机器人 compareTo 共用实现。" },
  { "drone.transferTo(toSlot[,amount])", "toSlot:number", "与机器人 transferTo 共用实现。" },
  { "drone.tankCount()", "", "与机器人 tankCount 共用实现。" },
  { "drone.selectTank([tank])", "tank:number", "与机器人 selectTank 共用实现。" },
  { "drone.tankLevel([tank])", "tank:number", "与机器人 tankLevel 共用实现。" },
  { "drone.tankSpace([tank])", "tank:number", "与机器人 tankSpace 共用实现。" },
  { "drone.compareFluidTo(tank)", "tank:number", "与机器人 compareFluidTo 共用实现。" },
  { "drone.transferFluidTo(tank[,count])", "tank:number", "与机器人 transferFluidTo 共用实现。" },
  { "drone.detect(side)", "side:number", "与机器人 detect 共用实现。" },
  { "drone.compareFluid(side[,tank])", "side:number", "与机器人 compareFluid 共用实现。" },
  { "drone.drain(side[,amount])", "side:number", "与机器人 drain 共用实现。" },
  { "drone.fill(side[,amount])", "side:number", "与机器人 fill 共用实现。" },
  { "drone.compare(side[,fuzzy])", "side:number", "与机器人 compare 共用实现。" },
  { "drone.drop(side[,count])", "side:number", "与机器人 drop 共用实现。" },
  { "drone.suck(side[,count])", "side:number", "与机器人 suck 共用实现。" },
}, "mods", "mods.drone_", nil)

-- Microcontroller component (component microcontroller)
addRows("microcontroller", {
  { "microcontroller.setSideOpen(side,open)", "side:number, open:boolean", "设置指定方向是否开放（状态记录）。" },
  { "microcontroller.start()", "", "启动设备；状态改变时返回 true。" },
  { "microcontroller.isRunning()", "", "设备是否处于运行状态。" },
  { "microcontroller.isSideOpen(side)", "side:number", "查询指定方向是否开放。" },
  { "microcontroller.lastError()", "", "最近一次上报的错误（可由 reportError 写入，VM 崩溃时自动记录）。" },
  { "microcontroller.stop()", "", "停止设备；停止后动作类 API 返回 microcontroller is stopped。" },
}, "mods", "mods.mcu_", nil)

-- Robot high-level API (OpenOS require("robot") style)
addRows("robot_api", {
  { "robot.forward()", "", "向前移动一格。" },
  { "robot.back()", "", "向后移动一格。" },
  { "robot.up()", "", "向上移动一格。" },
  { "robot.down()", "", "向下移动一格。" },
  { "robot.turnLeft()", "", "左转 90 度。" },
  { "robot.turnRight()", "", "右转 90 度。" },
  { "robot.detect()", "", "检测正前方。" },
  { "robot.detectUp()", "", "检测正上方。" },
  { "robot.detectDown()", "", "检测正下方。" },
  { "robot.compare()", "", "比较正前方方块与选中物品。" },
  { "robot.compareUp()", "", "比较正上方方块与选中物品。" },
  { "robot.compareDown()", "", "比较正下方方块与选中物品。" },
  { "robot.drop([count])", "count:number", "把选中格物品丢到正前方。" },
  { "robot.dropUp([count])", "count:number", "丢到正上方。" },
  { "robot.dropDown([count])", "count:number", "丢到正下方。" },
  { "robot.suck([count])", "count:number", "从正前方吸取物品。" },
  { "robot.suckUp([count])", "count:number", "从正上方吸取物品。" },
  { "robot.suckDown([count])", "count:number", "从正下方吸取物品。" },
  { "robot.place([side[,sneaky]])", "side:number", "把选中物品放到正前方；side 是放置面。" },
  { "robot.placeUp([side[,sneaky]])", "side:number", "放到正上方。" },
  { "robot.placeDown([side[,sneaky]])", "side:number", "放到正下方。" },
  { "robot.swing([side[,sneaky]])", "side:number", "挖掘正前方；side 是作用面。" },
  { "robot.swingUp([side[,sneaky]])", "side:number", "挖掘正上方。" },
  { "robot.swingDown([side[,sneaky]])", "side:number", "挖掘正下方。" },
  { "robot.use([side[,sneaky]])", "side:number", "使用正前方；side 是作用面。" },
  { "robot.useUp([side[,sneaky]])", "side:number", "使用正上方。" },
  { "robot.useDown([side[,sneaky]])", "side:number", "使用正下方。" },
  { "robot.equip(name[,maxDurability])", "name:string", "装备工具（扩展）。" },
  { "robot.unequip()", "", "卸下工具（扩展）。" },
  { "robot.equipOffhand(name[,maxDurability])", "name:string", "装备副手工具（扩展）。" },
  { "robot.unequipOffhand()", "", "卸下副手工具（扩展）。" },
  { "robot.getOffhand()", "", "返回副手工具名称与耐久（扩展）。" },
}, "mods.robot", "mods.", nil)

-- Extension API (not in the original; provided by Mods)
local EXTENSION_ROWS = {
  { "mods.getVersion()", "", "组件版本号。" },
  { "mods.getType()", "", "组件类型，固定返回 mods。" },
  { "mods.getDeviceType()", "", "返回设备类型：robot / drone / microcontroller / reactor。" },
  { "mods.setDeviceType(type)", "", "设置设备类型。" },
  { "mods.setClock(fn)", "", "替换时间源（Mods 设备由模拟器注入服务端墙钟）。" },
  { "mods.getPosition()", "", "返回当前坐标 x,y,z。" },
  { "mods.setPosition(x,y,z)", "", "直接设置坐标（调试/初始化用）。" },
  { "mods.getFacing()", "", "返回朝向编号与名称。" },
  { "mods.give(name[,count[,meta]])", "", "向物品栏放入物品。" },
  { "mods.take(name[,count])", "", "从物品栏取出物品，返回实际取出数量。" },
  { "mods.clearInventory()", "", "清空物品栏。" },
  { "mods.getInventory([side])", "", "返回物品栏内容快照。" },
  { "mods.inventoryText()", "", "返回物品栏的文本列表。" },
  { "mods.craft(name[,count])", "", "按配方合成物品（从机器人物品栏扣除材料）。" },
  { "mods.recipes()", "", "返回全部配方表。" },
  { "mods.recipeText()", "", "返回全部配方的可读文本。" },
  { "mods.crafting.add(name,ingredients,result[,count])", "", "注册/覆盖自定义配方；ingredients 为 { {名称,数量}, ... }，支持 #log/#planks/#stone/#wool。" },
  { "mods.crafting.list()", "", "列出全部配方。" },
  { "mods.crafting.text()", "", "配方文本列表。" },
  { "mods.crafting.craft(name[,count])", "", "按配方合成物品。" },
  { "mods.equip(name[,maxDurability])", "", "装备工具。" },
  { "mods.unequip()", "", "卸下工具。" },
  { "mods.getEquipped()", "", "返回已装备工具名称与耐久。" },
  { "mods.equipOffhand(name[,maxDurability])", "", "装备副手工具。" },
  { "mods.unequipOffhand()", "", "卸下副手工具。" },
  { "mods.getOffhand()", "", "返回副手工具名称与耐久。" },
  { "mods.getProfile()", "", "返回控制面板配置的设备专属参数。" },
  { "mods.setProfile(profile)", "", "套用设备专属参数（主手/副手工具、物品栏格数、储罐数量、速度等）。" },
  { "mods.setDoubleClickFullscreen(enabled)", "", "设置双击控制面板中的设备面板是否进入全屏（默认开启）。" },
  { "mods.getDoubleClickFullscreen()", "", "返回是否允许双击进入全屏。" },
  { "mods.addTank([capacity])", "", "安装一个储罐。" },
  { "mods.getTank([tank])", "", "返回储罐液体、液位、容量。" },
  { "mods.setTank([tank],fluid,amount)", "", "直接设置储罐内容。" },
  { "mods.tankCapacity([tank])", "", "储罐容量。" },
  { "mods.getState()", "", "返回设备完整状态快照。" },
  { "mods.getInfo()", "", "返回设备状态 + 方向开放 + 世界统计。" },
  { "mods.reset([keepWorld])", "", "重置设备状态（可选保留世界）。" },
  { "mods.reportError(message)", "", "写入 lastError（单片机风格）。" },
  { "mods.getEnergy()", "", "返回能量与最大能量（扩展状态）。" },
  { "mods.setEnergy(value)", "", "设置能量（扩展状态）。" },
  { "mods.world.setLimit(n)", "", "设置世界坐标边界（默认 256）。" },
  { "mods.world.setBlock(x,y,z,name[,meta])", "", "放置/移除方块。" },
  { "mods.world.getBlock(x,y,z)", "", "读取方块名称与 meta。" },
  { "mods.world.removeBlock(x,y,z)", "", "移除方块。" },
  { "mods.world.addWaypoint(x,y,z[,label])", "", "放置带标签的路径点方块，navigation.findWaypoints 可读取。" },
  { "mods.world.removeWaypoint(x,y,z)", "", "移除路径点方块。" },
  { "mods.world.setFluid(x,y,z,fluid[,amount[,capacity]])", "", "放置液体方块。" },
  { "mods.world.getFluid(x,y,z)", "", "读取液体名称、数量、容量。" },
  { "mods.world.setChest(x,y,z[,size])", "", "在指定位置创建容器。" },
  { "mods.world.getChest(x,y,z)", "", "读取容器内容。" },
  { "mods.world.addItem(x,y,z,name[,count[,meta]])", "", "在指定位置生成掉落物。" },
  { "mods.world.getItems(x,y,z)", "", "读取指定位置掉落物。" },
  { "mods.world.addEntity(x,y,z[,name])", "", "在指定位置放置实体标记。" },
  { "mods.world.removeEntity(x,y,z)", "", "移除实体标记。" },
  { "mods.world.clear()", "", "清空世界。" },
  { "mods.world.stats()", "", "返回世界统计信息。" },
  { "mods.world.dump()", "", "导出世界内容。" },
  { "mods.setBlock(...)", "", "mods.world.setBlock 的快捷方式。" },
  { "mods.getBlock(...)", "", "mods.world.getBlock 的快捷方式。" },
  { "mods.removeBlock(...)", "", "mods.world.removeBlock 的快捷方式。" },
  { "mods.addWaypoint(...)", "", "mods.world.addWaypoint 的快捷方式。" },
  { "mods.removeWaypoint(...)", "", "mods.world.removeWaypoint 的快捷方式。" },
  { "mods.clearWorld()", "", "mods.world.clear 的快捷方式。" },
  { "mods.getStatusText()", "", "读取状态文本。" },
  { "mods.setStatusText(value)", "", "设置状态文本。" },
  { "mods.getLightColor()", "", "读取灯光颜色。" },
  { "mods.setLightColor(value)", "", "设置灯光颜色。" },
  { "mods.getOffset()", "", "无人机到目标位置的距离。" },
  { "mods.getVelocity()", "", "无人机速度。" },
  { "mods.setMaxVelocity(value)", "", "设置无人机最大速度。" },
  { "mods.setAcceleration(value)", "", "设置无人机加速度。" },
  { "mods.forward()/back()/up()/down()", "", "机器人高层移动快捷方式。" },
  { "mods.turnLeft()/turnRight()", "", "机器人高层转向快捷方式。" },
  { "mods.detectUp()/detectDown()", "", "机器人高层检测快捷方式。" },
  { "mods.compareUp()/compareDown()", "", "机器人高层比较快捷方式。" },
  { "mods.dropUp()/dropDown()/suckUp()/suckDown()", "", "机器人高层丢弃/吸取快捷方式。" },
  { "mods.placeUp()/placeDown()/swingUp()/swingDown()/useUp()/useDown()", "", "机器人高层放置/挖掘/使用快捷方式。" },
  { "mods.apiMap([kind])", "", "返回 OC 原版 API 到 Mods 的映射表；kind 可为 robot/drone/microcontroller/robot_api。" },
  { "mods.map(name)", "", "按 OC 原版名称查询映射目标，例如 mods.map(\"robot.move\")。" },
  { "mods.help([kind])", "", "返回可直接 print 的中文映射帮助。" },
  { "mods.listAPIs()", "", "列出全部可调用 API 名称。" },
}

for _, row in ipairs(EXTENSION_ROWS) do
  API_ROWS[#API_ROWS + 1] = {
    kind = "extension",
    source = row[1],
    sourceName = row[1],
    signature = "",
    target = row[1],
    flat = nil,
    note = row[2],
  }
end

-- Upgrade component APIs (original component names are registered by oc-emulator.lua)
local UPGRADE_ROWS = {
  { "inventory_controller.getInventorySize(side)", "mods.inventory_controller.getInventorySize(side)" },
  { "inventory_controller.getStackInSlot(side,slot)", "mods.inventory_controller.getStackInSlot(side,slot)" },
  { "inventory_controller.getStackInInternalSlot(slot)", "mods.inventory_controller.getStackInInternalSlot(slot)" },
  { "inventory_controller.dropIntoSlot(side,slot[,count])", "mods.inventory_controller.dropIntoSlot(side,slot[,count])" },
  { "inventory_controller.suckFromSlot(side,slot[,count])", "mods.inventory_controller.suckFromSlot(side,slot[,count])" },
  { "inventory_controller.equip()", "mods.inventory_controller.equip()" },
  { "inventory_controller.unequip()", "mods.inventory_controller.unequip()" },
  { "inventory_controller.store(side,slot,dbAddress,dbSlot)", "mods.inventory_controller.store(side,slot,dbAddress,dbSlot)" },
  { "inventory_controller.storeInternal(slot,dbAddress,dbSlot)", "mods.inventory_controller.storeInternal(slot,dbAddress,dbSlot)" },
  { "inventory_controller.compareToDatabase(slot,dbAddress,dbSlot)", "mods.inventory_controller.compareToDatabase(slot,dbAddress,dbSlot)" },
  { "inventory_controller.compareStacks(side,slotA,slotB)", "mods.inventory_controller.compareStacks(side,slotA,slotB)" },
  { "inventory_controller.getSlotMaxStackSize(side,slot)", "mods.inventory_controller.getSlotMaxStackSize(side,slot)" },
  { "inventory_controller.getSlotStackSize(side,slot)", "mods.inventory_controller.getSlotStackSize(side,slot)" },
  { "inventory_controller.getInventoryName(side)", "mods.inventory_controller.getInventoryName(side)" },
  { "inventory_controller.getComparatorInput(side)", "mods.inventory_controller.getComparatorInput(side)" },
  { "tank_controller.getTankCapacity(side)", "mods.tank_controller.getTankCapacity(side)" },
  { "tank_controller.getTankLevel(side)", "mods.tank_controller.getTankLevel(side)" },
  { "tank_controller.getFluidInTank(side)", "mods.tank_controller.getFluidInTank(side)" },
  { "tank_controller.getFluidInInternalTank(slot)", "mods.tank_controller.getFluidInInternalTank(slot)" },
  { "tank_controller.getTankCapacityInSlot(slot)", "mods.tank_controller.getTankCapacityInSlot(slot)" },
  { "tank_controller.getTankLevelInSlot(slot)", "mods.tank_controller.getTankLevelInSlot(slot)" },
  { "tank_controller.getFluidInTankInSlot(slot)", "mods.tank_controller.getFluidInTankInSlot(slot)" },
  { "tank_controller.drain([amount])", "mods.tank_controller.drain([amount])" },
  { "tank_controller.fill([amount])", "mods.tank_controller.fill([amount])" },
  { "navigation.getPosition()", "mods.navigation.getPosition()" },
  { "navigation.getFacing()", "mods.navigation.getFacing()" },
  { "navigation.getRange()", "mods.navigation.getRange()" },
  { "navigation.findWaypoints(range)", "mods.navigation.findWaypoints(range)" },
  { "geolyzer.scan(x,z[,y,w,d,h][,options])", "mods.geolyzer.scan(x,z[,y,w,d,h][,options])" },
  { "geolyzer.analyze(side[,options])", "mods.geolyzer.analyze(side[,options])" },
  { "geolyzer.store(side,dbAddress,dbSlot)", "mods.geolyzer.store(side,dbAddress,dbSlot)" },
  { "geolyzer.detect(side)", "mods.geolyzer.detect(side)" },
  { "geolyzer.canSeeSky()", "mods.geolyzer.canSeeSky()" },
  { "geolyzer.isSunVisible()", "mods.geolyzer.isSunVisible()" },
  { "sign.getValue()", "mods.sign.getValue()" },
  { "sign.setValue(value)", "mods.sign.setValue(value)" },
  { "world_sensor.isGasPresent(gas)", "mods.world_sensor.isGasPresent(gas)" },
  { "world_sensor.getGravity()", "mods.world_sensor.getGravity()" },
  { "world_sensor.hasBreathableAtmosphere()", "mods.world_sensor.hasBreathableAtmosphere()" },
  { "world_sensor.getWindLevel()", "mods.world_sensor.getWindLevel()" },
  { "motion_sensor.getSensitivity()", "mods.motion_sensor.getSensitivity()" },
  { "motion_sensor.setSensitivity(value)", "mods.motion_sensor.setSensitivity(value)" },
}

for _, row in ipairs(UPGRADE_ROWS) do
  API_ROWS[#API_ROWS + 1] = {
    kind = "upgrade",
    source = row[1],
    sourceName = row[1],
    signature = "",
    target = row[2],
    flat = nil,
    note = "Mods 设备启动时注册为独立组件",
  }
end

local function rowFilter(kind)
  if kind == nil then return API_ROWS end
  kind = tostring(kind):lower()
  local out = {}
  for _, row in ipairs(API_ROWS) do
    if row.kind == kind then out[#out + 1] = row end
  end
  return out
end

function mods.apiMap(kind)
  return deepCopy(rowFilter(kind))
end

function mods.map(name)
  if type(name) ~= "string" then return nil end
  local needle = name:lower():gsub("%s+", ""):gsub(":", ".")
  for _, row in ipairs(API_ROWS) do
    local source = row.source:lower():gsub("%s+", ""):gsub(":", ".")
    local short = row.sourceName:lower():gsub("%s+", ""):gsub(":", ".")
    if source == needle or short == needle then
      return row.target, row
    end
  end
  return nil
end

function mods.help(kind)
  local rows = rowFilter(kind)
  local lines = {
    "Mods v" .. VERSION .. " - Robot / Drone / Microcontroller 统一组件",
    "用法: local mods = require(\"mods\")    -- 也可以直接用 component.mods",
    "提示: mods.robot / mods.drone / mods.mcu 是命名空间, robot_* / drone_* / mcu_* 是扁平别名。",
    "原版兼容: Mods 设备同时注册 component.robot / component.drone / component.microcontroller、",
    "          升级组件 (inventory_controller 等), 并提供 require(\"robot\")。",
    "",
  }
  local current = nil
  local groupTitles = {
    robot = "机器人组件 (component robot)",
    drone = "无人机组件 (component drone)",
    microcontroller = "单片机组件 (component microcontroller)",
    robot_api = "机器人高层 API (require(\"robot\") 风格)",
    upgrade = "升级组件 (component.inventory_controller 等)",
    extension = "Mods 扩展 API",
  }
  for _, row in ipairs(rows) do
    if row.kind ~= current then
      current = row.kind
      lines[#lines + 1] = "== " .. (groupTitles[current] or current) .. " =="
    end
    local src = row.source
    if row.signature ~= "" then src = src .. "  [" .. row.signature .. "]" end
    lines[#lines + 1] = "  " .. src
    lines[#lines + 1] = "    -> " .. row.target .. (row.flat and ("   (别名 " .. row.flat .. ")") or "")
    if row.note ~= "" then lines[#lines + 1] = "    说明: " .. row.note end
  end
  return table.concat(lines, "\n")
end

function mods.listAPIs()
  local names = {}
  for k, v in pairs(mods) do
    if type(v) == "function" and k:sub(1, 1) ~= "_" then names[#names + 1] = "mods." .. k end
  end
  for _, ns in ipairs({
    "robot", "drone", "mcu", "microcontroller", "world",
    "inventory_controller", "tank_controller", "navigation", "geolyzer",
    "sign", "world_sensor", "motion_sensor", "crafting",
  }) do
    local t = mods[ns]
    if type(t) == "table" then
      for k, v in pairs(t) do
        if type(v) == "function" and tostring(k):sub(1, 1) ~= "_" then
          names[#names + 1] = "mods." .. ns .. "." .. tostring(k)
        end
      end
    end
  end
  table.sort(names)
  return names
end

return mods
