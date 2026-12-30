-- mt.* prelude: pure-Lua helper library shared verbatim by the host plugin
-- (embedded at build time) and the VSCode simulator extension (copied at build
-- time). Because two runtimes load this same file, it must stay pure Lua 5.4:
-- no I/O or host dependencies. Most helpers are pure functions, and documented
-- mt.layout helpers mutate their target objects. Host-side responsibilities (print wiring, randomseed
-- reset, sandboxing) live outside this file, and helpers the host implements in
-- C++ live in prelude_drawing_path.lua, which only the simulator loads.
--
-- Maintainability rules for this file:
--   * Every public function carries LuaLS (---@) type annotations.
--   * No metaprogramming: every public key (for example mt.ease.out_quad) is
--     assigned explicitly on its own greppable line.
--   * Naming and single-exit style follow the C++ rules in AGENTS.md.

---@class MtEase
mt = mt or {}
mt.layout = {}
mt.path = {}
mt.timeline = {}
mt.text = {}
mt.target = {}

---Character index kind for target and order entries.
mt.CHAR = 0x0000
---Global part index kind for target and order entries.
mt.PART = 0x10000
---Exclusion modifier for target entries. Rejected by mt.order_text.
mt.NOT = 0x20000

-- mt.svg_path / mt.drawing_path / MtDrawingPath are NOT defined here: the host plugin implements
-- them in C++ (installPathScriptFunctions in src/scripting/ScriptPathBindings.cc),
-- which builds a real path instead of accumulating SVG path data. The simulator,
-- which has no native path type, loads the pure-Lua stand-in from prelude_drawing_path.lua
-- as a chunk of its own right after this one. Keep the two implementations
-- observably identical; change one and you must change the other. The basic shape
-- paths (mt.rect_path, path:add_rect and the like) are written once, below, over
-- the path primitives.

---------------------------------------------------------------------------
-- Range / interpolation utilities
---------------------------------------------------------------------------

---Clamp value into [low, high].
---@param value number
---@param low number
---@param high number
---@return number
function mt.clamp(value, low, high)
    local result = value
    if value < low then
        result = low
    elseif value > high then
        result = high
    end
    return result
end

---Clamp value into [0, 1].
---@param value number
---@return number
function mt.saturate(value)
    return mt.clamp(value, 0.0, 1.0)
end

---Linear interpolation from `from` to `to` by `t` (not clamped).
---@param from number
---@param to number
---@param t number
---@return number
function mt.lerp(from, to, t)
    return from + (to - from) * t
end

---Return the interpolation factor of `value` between `from` and `to`.
---@param from number
---@param to number
---@param value number
---@return number
function mt.inverse_lerp(from, to, value)
    local result = 0.0
    if from ~= to then
        result = (value - from) / (to - from)
    end
    return result
end

---Map value from [inLow, inHigh] to [outLow, outHigh].
---@param value number
---@param inLow number
---@param inHigh number
---@param outLow number
---@param outHigh number
---@param clamped boolean|nil clamp the normalized position into [0, 1]
---@return number
function mt.remap(value, inLow, inHigh, outLow, outHigh, clamped)
    local t = (value - inLow) / (inHigh - inLow)
    if clamped then
        t = mt.clamp(t, 0.0, 1.0)
    end
    return outLow + (outHigh - outLow) * t
end

---Wrap value into the half-open range between two boundaries.
---@param value number
---@param boundaryA number
---@param boundaryB number
---@return number
function mt.wrap(value, boundaryA, boundaryB)
    local lowerBoundary = math.min(boundaryA, boundaryB)
    local upperBoundary = math.max(boundaryA, boundaryB)
    local result = lowerBoundary
    local range = upperBoundary - lowerBoundary
    if range > 0.0 then
        result = lowerBoundary + (value - lowerBoundary) % range
    end
    return result
end

---Interpolate degrees along the shortest angular path.
---@param from number
---@param to number
---@param t number
---@return number
function mt.lerp_angle(from, to, t)
    local delta = (to - from + 180.0) % 360.0 - 180.0
    return from + delta * t
end

---Map a one-based index evenly across [0, 1].
---@param index number
---@param count number
---@return number
function mt.distribute(index, count)
    local result = 0.0
    if count > 1.0 then
        result = mt.saturate((index - 1.0) / (count - 1.0))
    end
    return result
end

local kOrderIndexMask = 0xffff
local kOrderKindMask = mt.PART | mt.NOT
local kOrderKnownMask = kOrderIndexMask | kOrderKindMask
local kMaximumOrderIndex = 1024
local kMinimumCompressedOrderRunLength = 3

---@param entry unknown
---@param entryPosition integer
---@return string prefix
---@return integer index
local function decodeOrderEntry(entry, entryPosition)
    if type(entry) ~= "number" or math.tointeger(entry) == nil then
        error("mt.order_text: entry " .. entryPosition .. " must be an integer", 3)
    end
    local integerEntry = math.tointeger(entry)
    if integerEntry < 1 then
        error("mt.order_text: entry " .. entryPosition ..
            " index must be an integer between 1 and 1024", 3)
    end
    if integerEntry & ~kOrderKnownMask ~= 0 then
        error("mt.order_text: entry " .. entryPosition .. " has an unknown kind flag", 3)
    end
    if integerEntry & mt.NOT ~= 0 then
        error("mt.order_text: entry " .. entryPosition ..
            " cannot use mt.NOT; manual order has no exclusion", 3)
    end

    local index = integerEntry & kOrderIndexMask
    if index < 1 or index > kMaximumOrderIndex then
        error("mt.order_text: entry " .. entryPosition ..
            " index must be an integer between 1 and 1024", 3)
    end
    local prefix = "c"
    if integerEntry & mt.PART ~= 0 then
        prefix = "p"
    end
    return prefix, index
end

---@param tokens string[]
---@param prefix string
---@param firstIndex integer
---@param lastIndex integer
---@param runLength integer
local function appendOrderRun(tokens, prefix, firstIndex, lastIndex, runLength)
    if runLength >= kMinimumCompressedOrderRunLength then
        tokens[#tokens + 1] = prefix .. firstIndex .. "-" .. lastIndex
    else
        for index = firstIndex, lastIndex do
            tokens[#tokens + 1] = prefix .. index
        end
    end
end

---Build a validated Manual Order string from encoded character or part indices.
---@param entries integer[] character indices, or mt.PART | index for global parts
---@return string
function mt.order_text(entries)
    if type(entries) ~= "table" then
        error("mt.order_text: entries must be an array", 2)
    end

    local tokens = {}
    local entryPosition = 1
    while entryPosition <= #entries do
        local prefix, firstIndex = decodeOrderEntry(entries[entryPosition], entryPosition)
        local lastIndex = firstIndex
        local runLength = 1
        local nextPosition = entryPosition + 1
        local runContinues = true
        while nextPosition <= #entries and runContinues do
            local nextPrefix, nextIndex = decodeOrderEntry(entries[nextPosition], nextPosition)
            if nextPrefix == prefix and nextIndex == lastIndex + 1 then
                lastIndex = nextIndex
                runLength = runLength + 1
                nextPosition = nextPosition + 1
            else
                runContinues = false
            end
        end
        appendOrderRun(tokens, prefix, firstIndex, lastIndex, runLength)
        entryPosition = entryPosition + runLength
    end
    return table.concat(tokens, " ")
end

---Smooth 0 -> 1 transition (Hermite) as value crosses [edge0, edge1].
---@param edge0 number
---@param edge1 number
---@param value number
---@return number
function mt.smoothstep(edge0, edge1, value)
    local t = mt.clamp((value - edge0) / (edge1 - edge0), 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)
end

---Smooth bell-shaped influence weight: 1 at the centre, easing toward 0 with
---distance. Unlike smoothstep it never reaches a hard cutoff, which is what
---makes travelling highlights and wave crests read as continuous.
---@param distance number distance from the centre of the effect
---@param radius number distance at which the weight has decayed to about 0.37
---@return number weight in the range 0 to 1
function mt.falloff(distance, radius)
    local result = 0.0
    if radius ~= 0.0 then
        local normalized = distance / radius
        result = math.exp(-(normalized * normalized))
    end
    return result
end

---Converts a polar direction into a screen-oriented offset pair (Y grows
---downward), so the vertical component must be negated before it is added to
---offset_y.
---@param angleDegrees number direction in degrees, 0 = right, positive clockwise
---@param radius number distance along that direction
---@return number offsetX
---@return number offsetY
---@deprecated Use mt.polar_offset_2d, which returns Y-up canvas offsets.
function mt.polar_offset(angleDegrees, radius)
    local radians = angleDegrees * (math.pi / 180.0)
    return math.cos(radians) * radius, math.sin(radians) * radius
end

---Converts a polar direction into a Y-up canvas offset pair, so scatter,
---gather, and orbit motions can be written without spelling out cos/sin.
---The angle follows the screen convention used everywhere else in the API
---(0 = right, positive clockwise, 90 = down), while the returned vector is in
---Y-up canvas coordinates and can be added straight to offset_x / offset_y.
---@param angleDegrees number direction in degrees, 0 = right, positive clockwise
---@param radius number distance along that direction
---@return number offsetX
---@return number offsetY
function mt.polar_offset_2d(angleDegrees, radius)
    local radians = angleDegrees * (math.pi / 180.0)
    return math.cos(radians) * radius, -math.sin(radians) * radius
end

---Returns a clockwise angle in degrees from a Y-up vector with equally scaled axes.
---For canvas width/height normalized deltas, pass the canvas aspect ratio.
---@param dx number horizontal displacement, positive right
---@param dy number vertical displacement, positive up
---@param aspectRatio? number optional X scale, default 1
---@return number rotation degrees in [-180, 180]; zero vector returns 0
function mt.direction_to_rotation_2d(dx, dy, aspectRatio)
    local rotation = 0.0
    if dx ~= 0.0 or dy ~= 0.0 then
        rotation = -math.deg(math.atan(dy, dx * (aspectRatio or 1.0)))
    end
    return rotation
end

---Periodic ramp 0 -> 1 repeating every `period` seconds.
---@param t number
---@param period number
---@return number
function mt.cycle(t, period)
    return (t % period) / period
end

---Bounce 0 -> 1 -> 0 over one `period`.
---@param t number
---@param period number
---@return number
function mt.pingpong(t, period)
    local phase = (t % period) / period * 2.0
    local result = phase
    if phase > 1.0 then
        result = 2.0 - phase
    end
    return result
end

---Local time normalization for per-index staggered animation: index i
---(1-based) starts `delay * (i - 1)` seconds late and runs for `duration`
---seconds. Returns progress in [0, 1].
---@param time number
---@param index integer
---@param delay number
---@param duration number
---@return number
function mt.stagger(time, index, delay, duration)
    return mt.clamp((time - delay * (index - 1)) / duration, 0.0, 1.0)
end

---Applies a normalized start-time spread to an existing progress value.
---`position` selects the start within the leading `span` of the shared
---window, while every position still reaches 1 when `progress` reaches 1.
---@param progress number
---@param position number
---@param span number
---@return number
function mt.stagger_progress(progress, position, span)
    if type(progress) ~= "number"
        or progress ~= progress
        or progress == math.huge
        or progress == -math.huge then
        error("mt.stagger_progress: progress must be a finite number", 2)
    end
    if type(position) ~= "number"
        or position ~= position
        or position == math.huge
        or position == -math.huge then
        error("mt.stagger_progress: position must be a finite number", 2)
    end
    if type(span) ~= "number"
        or span ~= span
        or span == math.huge
        or span == -math.huge
        or span < 0.0
        or span >= 1.0 then
        error("mt.stagger_progress: span must be a finite number in [0, 1)", 2)
    end

    local normalizedPosition = mt.saturate(position)
    return mt.saturate((progress - normalizedPosition * span) / (1.0 - span))
end

---@class MtKeyframe
---@field t number keyframe time; keys must be listed in ascending t order
---@field v number|MtColor keyframe value (numbers and RGBA color tables can not be mixed in one list)
---@field ease string|fun(t: number): number|nil easing for the segment that ENDS at this key: an mt.ease name (for example "out_bounce") or a progress function; linear when omitted

---Closed-form piecewise keyframe interpolation: returns the value of the key
---track at `time`. Before the first key the first value is returned, after the
---last key the last value; between two keys the segment progress is shaped by
---the destination key's `ease` and interpolated (mt.color.lerp for color
---tables, mt.lerp for numbers).
---@param keys MtKeyframe[]
---@param time number
---@return number|MtColor
function mt.keyframes(keys, time)
    local keyCount = #keys
    if keyCount == 0 then
        error("mt.keyframes: keys must contain at least one keyframe", 2)
    end
    local result
    if time <= keys[1].t then
        result = keys[1].v
    elseif time >= keys[keyCount].t then
        result = keys[keyCount].v
    else
        for index = 2, keyCount do
            local nextKey = keys[index]
            if time <= nextKey.t then
                local previousKey = keys[index - 1]
                local span = nextKey.t - previousKey.t
                local progress = 0.0
                if span > 0.0 then
                    progress = (time - previousKey.t) / span
                end
                local easing = nextKey.ease
                if type(easing) == "string" then
                    local easingFunction = easing ~= "cubic_bezier" and mt.ease[easing] or nil
                    if easingFunction == nil then
                        error("mt.keyframes: unknown easing '" .. easing .. "'", 2)
                    end
                    progress = easingFunction(progress)
                elseif type(easing) == "function" then
                    progress = easing(progress)
                end
                if type(previousKey.v) == "table" then
                    result = mt.color.lerp(previousKey.v, nextKey.v, progress)
                else
                    result = mt.lerp(previousKey.v, nextKey.v, progress)
                end
                break
            end
        end
    end
    return result
end

---------------------------------------------------------------------------
-- Stateless hash random
---------------------------------------------------------------------------

-- 32-bit avalanche mix (lowbias32 by Chris Wellons).
---@param value integer
---@return integer
local function mixInteger32(value)
    local mixed = value & 0xffffffff
    mixed = (mixed ~ (mixed >> 16)) * 0x7feb352d & 0xffffffff
    mixed = (mixed ~ (mixed >> 15)) * 0x846ca68b & 0xffffffff
    mixed = mixed ~ (mixed >> 16)
    return mixed
end

local kGoldenRatio32 = 0x9e3779b9
local kFnvOffsetBasis32 = 0x811c9dc5
local kFnvPrime32 = 0x01000193

---Hash a string's UTF-8 bytes into a well-distributed 32-bit salt.
---@param value string
---@return integer
local function hashString32(value)
    local hash = kFnvOffsetBasis32
    for byteIndex = 1, #value do
        hash = ((hash ~ string.byte(value, byteIndex)) * kFnvPrime32) & 0xffffffff
    end
    return mixInteger32(hash)
end

---Order-independent random in [0, 1): the value depends only on
---(seed, index, channel), never on call order. Use this instead of math.random when a
---per-character / per-part stable random is needed: math.random depends on
---call order, which breaks determinism across render orders.
---@param seed integer
---@param index integer
---@param channel string|nil independent named random channel
---@return number
function mt.random(seed, index, channel)
    if channel ~= nil and type(channel) ~= "string" then
        error("mt.random: channel must be a string", 2)
    end

    local seedInteger = math.tointeger(seed) or 0
    local indexInteger = math.tointeger(index) or 0
    local mixedInput = mixInteger32(seedInteger) ~
        (indexInteger * kGoldenRatio32 & 0xffffffff)
    if channel ~= nil then
        mixedInput = mixedInput ~ hashString32(channel)
    end
    local mixed = mixInteger32(mixedInput)
    return mixed / 4294967296.0
end

---Order-independent random in [low, high).
---@param seed integer
---@param index integer
---@param low number
---@param high number
---@param channel string|nil independent named random channel
---@return number
function mt.random_range(seed, index, low, high, channel)
    return mt.lerp(low, high, mt.random(seed, index, channel))
end

local function isFiniteNumber(value)
    return type(value) == "number" and value == value and
        value ~= math.huge and value ~= -math.huge
end

---Assign an evenly spaced value in [low, high) through a deterministic permutation.
---@param seed integer
---@param index integer one-based position in the assignment
---@param count integer number of assigned values
---@param low number inclusive lower bound
---@param high number exclusive upper bound
---@param channel string|nil independent named random channel
---@return number
function mt.distributed_random(seed, index, count, low, high, channel)
    if type(seed) ~= "number" or math.tointeger(seed) == nil then
        error("mt.distributed_random: seed must be an integer", 2)
    end
    if type(count) ~= "number" or math.tointeger(count) == nil or count < 1 then
        error("mt.distributed_random: count must be an integer greater than or equal to 1", 2)
    end
    local countInteger = math.tointeger(count)
    if type(index) ~= "number" or math.tointeger(index) == nil or
        index < 1 or index > countInteger then
        error("mt.distributed_random: index must be an integer between 1 and count", 2)
    end
    if not isFiniteNumber(low) or not isFiniteNumber(high) or low >= high then
        error("mt.distributed_random: low and high must be finite numbers with low < high", 2)
    end
    if channel ~= nil and type(channel) ~= "string" then
        error("mt.distributed_random: channel must be a string", 2)
    end

    local shuffledPosition = math.tointeger(index)
    for upperPosition = countInteger, 2, -1 do
        local swapPosition = math.floor(
            mt.random(seed, upperPosition, channel) * upperPosition) + 1
        if shuffledPosition == upperPosition then
            shuffledPosition = swapPosition
        elseif shuffledPosition == swapPosition then
            shuffledPosition = upperPosition
        end
    end

    local commonOffset = mt.random(seed, countInteger + 1, channel)
    local normalized = (shuffledPosition - 1 + commonOffset) / countInteger
    return low * (1.0 - normalized) + high * normalized
end

---@param value number
---@return number
local function noiseInterpolation(value)
    return value * value * (3.0 - 2.0 * value)
end

---@param lattice integer
---@param seed integer|nil
---@return number
local function latticeNoise(lattice, seed)
    return mt.random(seed or 0, lattice) * 2.0 - 1.0
end

---Deterministic smooth one-dimensional value noise in [-1, 1].
---@param x number
---@param seed integer|nil
---@return number
function mt.noise1(x, seed)
    local lattice = math.floor(x)
    local fraction = noiseInterpolation(x - lattice)
    return mt.lerp(latticeNoise(lattice, seed), latticeNoise(lattice + 1, seed), fraction)
end

---Deterministic smooth two-dimensional value noise in [-1, 1].
---@param x number
---@param y number
---@param seed integer|nil
---@return number
function mt.noise2(x, y, seed)
    local latticeX = math.floor(x)
    local latticeY = math.floor(y)
    local fractionX = noiseInterpolation(x - latticeX)
    local fractionY = noiseInterpolation(y - latticeY)
    local function sample(offsetX, offsetY)
        local latticeIndex = ((latticeX + offsetX) * 73856093) ~ ((latticeY + offsetY) * 19349663)
        return latticeNoise(latticeIndex, seed)
    end
    local low = mt.lerp(sample(0, 0), sample(1, 0), fractionX)
    local high = mt.lerp(sample(0, 1), sample(1, 1), fractionX)
    return mt.lerp(low, high, fractionY)
end

---------------------------------------------------------------------------
-- Target selection
---------------------------------------------------------------------------

local kTargetIndexLimit = 2147483647

---Parses one endpoint ("c3", "p2", "5") of a target token.
---@param endpoint string
---@param bareIsCharacter boolean
---@return integer|nil userIndex nil when the endpoint is invalid
---@return boolean isCharacter
---@return boolean hadPrefix
local function parseTargetEndpoint(endpoint, bareIsCharacter)
    local prefix = string.lower(string.sub(endpoint, 1, 1))
    local hadPrefix = prefix == "c" or prefix == "p"
    local digits = hadPrefix and string.sub(endpoint, 2) or endpoint
    local userIndex = nil
    if string.match(digits, "^%d+$") ~= nil then
        local value = tonumber(digits)
        if value > 0 and value <= kTargetIndexLimit then
            userIndex = math.tointeger(value)
        end
    end
    local isCharacter = bareIsCharacter
    if hadPrefix then
        isCharacter = prefix == "c"
    end
    return userIndex, isCharacter, hadPrefix
end

---Adds the parts of one user index to the include or exclude set.
---@param ctx table
---@param target table set of global part numbers to add to
---@param isCharacter boolean
---@param userIndex integer
local function addTargetIndex(ctx, target, isCharacter, userIndex)
    if isCharacter then
        local character = ctx.chars[userIndex]
        if userIndex <= ctx.char_count and character ~= nil then
            for offset = 0, character.part_count - 1 do
                target[character.part_start + offset] = true
            end
        end
    elseif userIndex <= ctx.part_count then
        target[userIndex] = true
    end
end

---Applies one whitespace/comma separated token of a selection string.
---@param ctx table
---@param token string
---@param bareIsCharacter boolean
---@param included table
---@param excluded table
local function applyTargetToken(ctx, token, bareIsCharacter, included, excluded)
    local exclude = string.sub(token, 1, 1) == "!"
    local body = exclude and string.sub(token, 2) or token
    local target = exclude and excluded or included
    local dashPosition = string.find(body, "-", 1, true)
    if dashPosition ~= nil then
        local startIndex, startIsCharacter, startHadPrefix =
            parseTargetEndpoint(string.sub(body, 1, dashPosition - 1), bareIsCharacter)
        local endIndex, endIsCharacter, endHadPrefix =
            parseTargetEndpoint(string.sub(body, dashPosition + 1), bareIsCharacter)
        if startIndex ~= nil and endIndex ~= nil then
            if not startHadPrefix and endHadPrefix then
                startIsCharacter = endIsCharacter
            elseif startHadPrefix and not endHadPrefix then
                endIsCharacter = startIsCharacter
            end
            if startIsCharacter == endIsCharacter then
                if startIndex > endIndex then
                    startIndex, endIndex = endIndex, startIndex
                end
                local limit = startIsCharacter and ctx.char_count or ctx.part_count
                for userIndex = startIndex, math.min(endIndex, limit) do
                    addTargetIndex(ctx, target, startIsCharacter, userIndex)
                end
            end
        end
    else
        local userIndex, isCharacter = parseTargetEndpoint(body, bareIsCharacter)
        if userIndex ~= nil then
            addTargetIndex(ctx, target, isCharacter, userIndex)
        end
    end
end

---Resolves a selection string to the set of global part numbers it selects.
---@param ctx table
---@param specification string
---@param options MtTargetOptions|nil
---@param bareIsCharacter boolean
---@param functionName string
---@return table selectedParts set keyed by global part number
local function resolveTargetParts(ctx, specification, options, bareIsCharacter, functionName)
    assert(ctx and ctx.chars and ctx.char_count and ctx.part_count,
        functionName .. " requires an OnLayout or OnPath context")
    assert(type(specification) == "string", functionName .. " specification must be a string")
    assert(options == nil or type(options) == "table", functionName .. " options must be a table")
    local empty = options and options.empty or "none"
    assert(empty == "none" or empty == "all",
        functionName .. " options.empty must be 'none' or 'all'")

    local included = {}
    local excluded = {}
    for token in string.gmatch(specification, "[^,%s]+") do
        applyTargetToken(ctx, token, bareIsCharacter, included, excluded)
    end

    local selected = {}
    if next(included) == nil and empty == "all" then
        for partNumber = 1, ctx.part_count do
            included[partNumber] = true
        end
    end
    for partNumber in pairs(included) do
        if not excluded[partNumber] then
            selected[partNumber] = true
        end
    end
    return selected
end

---Options for mt.target.chars and mt.target.parts.
---@class (exact) MtTargetOptions
---@field empty "none"|"all"|nil what a specification that selects nothing resolves to: "none" (default) or "all"

---Resolves a character/part specification string to ascending character numbers. A bare number is a character.
---A character is listed when at least one of its parts is selected.
---@param ctx table
---@param specification string
---@param options MtTargetOptions|nil
---@return integer[] characters
function mt.target.chars(ctx, specification, options)
    local selected = resolveTargetParts(ctx, specification, options, true, "mt.target.chars")
    local characters = {}
    for characterNumber = 1, ctx.char_count do
        local character = ctx.chars[characterNumber]
        local hasSelectedPart = false
        for offset = 0, character.part_count - 1 do
            if selected[character.part_start + offset] then
                hasSelectedPart = true
            end
        end
        if hasSelectedPart then
            characters[#characters + 1] = characterNumber
        end
    end
    return characters
end

---Resolves a character/part specification string to ascending global part numbers. A bare number is a part.
---@param ctx table
---@param specification string
---@param options MtTargetOptions|nil
---@return integer[] parts
function mt.target.parts(ctx, specification, options)
    local selected = resolveTargetParts(ctx, specification, options, false, "mt.target.parts")
    local parts = {}
    for partNumber = 1, ctx.part_count do
        if selected[partNumber] then
            parts[#parts + 1] = partNumber
        end
    end
    return parts
end

---------------------------------------------------------------------------
-- Inheritance resolvers
---------------------------------------------------------------------------

---Options shared by the resolve functions.
---@class (exact) MtResolveOptions
---@field level "global"|"character"|"part"|nil last tier applied: "global" is the frame's value, "character" adds the character's override, "part" adds the part's. Defaults to the target's own tier.

local kResolveLevels = { "global", "character", "part" }

---Collects the tiers a target inherits through, from ctx.global down to the requested level.
---@param ctx table
---@param target table
---@param options MtResolveOptions|nil
---@param functionName string
---@return table[] holders ctx.global, then the owning character and the part as far as the level reaches
local function resolveHolders(ctx, target, options, functionName)
    assert(ctx and ctx.global and ctx.chars and ctx.parts,
        functionName .. " requires an OnLayout or OnPath context")
    assert(type(target) == "table" and type(target.index) == "number",
        functionName .. " target must be a character or part from ctx")
    assert(options == nil or type(options) == "table",
        functionName .. " options must be a table")

    local character = ctx.chars[target.index]
    local part = nil
    if character ~= target then
        part = ctx.parts[target.index]
        assert(part == target,
            functionName .. " target must be a character or part from ctx")
        character = ctx.chars[part.character_index]
    end
    assert(character ~= nil,
        functionName .. " target must have an owning character in ctx")

    local targetLevel = part ~= nil and 3 or 2
    local level = targetLevel
    local requested = options and options.level
    if requested ~= nil then
        level = nil
        for levelIndex, name in ipairs(kResolveLevels) do
            if name == requested then
                level = levelIndex
            end
        end
        assert(level ~= nil,
            functionName .. " options.level must be 'global', 'character' or 'part'")
        assert(level <= targetLevel,
            functionName .. " options.level must not be below the target's own tier")
    end

    local holders = { ctx.global, character, part }
    for index = #holders, level + 1, -1 do
        holders[index] = nil
    end
    return holders
end

---Picks the group a style takes from: the last tier in the chain whose use flag is set, else ctx.global.
---@param holders table[]
---@param groupName string
---@return table
local function resolveGroup(holders, groupName)
    local source = holders[1][groupName]
    for index = 2, #holders do
        if holders[index][groupName].use then
            source = holders[index][groupName]
        end
    end
    return source
end

local function copyColor(color)
    return { r = color.r, g = color.g, b = color.b, a = color.a }
end

---------------------------------------------------------------------------
-- Color utilities
---------------------------------------------------------------------------

---@class MtColorUtilities
mt.color = {}

---Resolve the fill of a character or part. With no options this is the final fill the target is
---drawn with; options.level stops the inheritance at an earlier tier. For a character, descendant
---part overrides are not included.
---@param ctx table OnLayout or OnPath context
---@param target table character or part from ctx
---@param options MtResolveOptions|nil
---@return MtColor color resolved solid color or gradient start color
---@return string mode 'solid'|'gradient'|'transparent'
---@return number opacity resolved object opacity in [0, 1]
function mt.color.resolve_fill(ctx, target, options)
    local holders = resolveHolders(ctx, target, options, "resolve_fill")
    local source = resolveGroup(holders, "fill")
    local color = source.color

    local mode = "solid"
    if source == ctx.global.fill then
        if ctx.global.fill.transparent then
            mode = "transparent"
        elseif ctx.global.gradient.color_space ~= "none" then
            mode = "gradient"
            local stops = ctx.global.gradient.stops
            if stops ~= nil and stops[1] ~= nil then
                color = stops[1].v
            end
        end
    end

    local opacity = 1.0
    for _, holder in ipairs(holders) do
        opacity = opacity * holder.opacity
    end

    return copyColor(color), mode, mt.saturate(opacity)
end

---Interpolate two RGBA color tables.
---@param from MtColor
---@param to MtColor
---@param t number
---@return MtColor
function mt.color.lerp(from, to, t)
    return {
        r = mt.lerp(from.r, to.r, t),
        g = mt.lerp(from.g, to.g, t),
        b = mt.lerp(from.b, to.b, t),
        a = mt.lerp(from.a, to.a, t),
    }
end

---Create an RGBA color from normalized HSV components.
---@param hue number
---@param saturation number
---@param value number
---@param alpha number|nil
---@return MtColor
function mt.color.from_hsv(hue, saturation, value, alpha)
    local wrappedHue = mt.wrap(hue, 0.0, 1.0) * 6.0
    local chroma = value * saturation
    local intermediate = chroma * (1.0 - math.abs(wrappedHue % 2.0 - 1.0))
    local red = 0.0
    local green = 0.0
    local blue = 0.0
    if wrappedHue < 1.0 then
        red, green = chroma, intermediate
    elseif wrappedHue < 2.0 then
        red, green = intermediate, chroma
    elseif wrappedHue < 3.0 then
        green, blue = chroma, intermediate
    elseif wrappedHue < 4.0 then
        green, blue = intermediate, chroma
    elseif wrappedHue < 5.0 then
        red, blue = intermediate, chroma
    else
        red, blue = chroma, intermediate
    end
    local match = value - chroma
    return { r = red + match, g = green + match, b = blue + match, a = alpha or 1.0 }
end

---Copy a color while replacing its alpha channel.
---@param color MtColor
---@param alpha number
---@return MtColor
function mt.color.with_alpha(color, alpha)
    return { r = color.r, g = color.g, b = color.b, a = alpha }
end

local achromaticEpsilon = 1.0e-7

local function cubeRoot(value)
    if value < 0.0 then
        return -((-value) ^ (1.0 / 3.0))
    end
    return value ^ (1.0 / 3.0)
end

local function srgbTransfer(value)
    if value > 0.0031308 then
        return 1.055 * (value ^ (1.0 / 2.4)) - 0.055
    end
    return 12.92 * value
end

local function srgbTransferInverse(value)
    if value > 0.04045 then
        return ((value + 0.055) / 1.055) ^ 2.4
    end
    return value / 12.92
end

local function linearSrgbToOklab(red, green, blue)
    local l = 0.4122214708 * red + 0.5363325363 * green + 0.0514459929 * blue
    local m = 0.2119034982 * red + 0.6806995451 * green + 0.1073969566 * blue
    local s = 0.0883024619 * red + 0.2817188376 * green + 0.6299787005 * blue
    local lRoot = cubeRoot(l)
    local mRoot = cubeRoot(m)
    local sRoot = cubeRoot(s)
    return {
        lightness = 0.2104542553 * lRoot + 0.7936177850 * mRoot - 0.0040720468 * sRoot,
        a = 1.9779984951 * lRoot - 2.4285922050 * mRoot + 0.4505937099 * sRoot,
        b = 0.0259040371 * lRoot + 0.7827717662 * mRoot - 0.8086757660 * sRoot,
    }
end

local function oklabToLinearSrgb(lightness, aAxis, bAxis)
    local lRoot = lightness + 0.3963377774 * aAxis + 0.2158037573 * bAxis
    local mRoot = lightness - 0.1055613458 * aAxis - 0.0638541728 * bAxis
    local sRoot = lightness - 0.0894841775 * aAxis - 1.2914855480 * bAxis
    local l = lRoot * lRoot * lRoot
    local m = mRoot * mRoot * mRoot
    local s = sRoot * sRoot * sRoot
    return {
        r = 4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
        g = -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
        b = -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s,
    }
end

local function oklabToColor(lightness, aAxis, bAxis, alpha)
    local linear = oklabToLinearSrgb(lightness, aAxis, bAxis)
    return {
        r = mt.saturate(srgbTransfer(linear.r)),
        g = mt.saturate(srgbTransfer(linear.g)),
        b = mt.saturate(srgbTransfer(linear.b)),
        a = alpha == nil and 1.0 or alpha,
    }
end

local function computeMaxSaturation(aAxis, bAxis)
    local coefficient0, coefficient1, coefficient2, coefficient3, coefficient4
    local weightL, weightM, weightS
    if -1.88170328 * aAxis - 0.80936493 * bAxis > 1.0 then
        coefficient0, coefficient1, coefficient2 = 1.19086277, 1.76576728, 0.59662641
        coefficient3, coefficient4 = 0.75515197, 0.56771245
        weightL, weightM, weightS = 4.0767416621, -3.3077115913, 0.2309699292
    elseif 1.81444104 * aAxis - 1.19445276 * bAxis > 1.0 then
        coefficient0, coefficient1, coefficient2 = 0.73956515, -0.45954404, 0.08285427
        coefficient3, coefficient4 = 0.12541070, 0.14503204
        weightL, weightM, weightS = -1.2684380046, 2.6097574011, -0.3413193965
    else
        coefficient0, coefficient1, coefficient2 = 1.35733652, -0.00915799, -1.15130210
        coefficient3, coefficient4 = -0.50559606, 0.00692167
        weightL, weightM, weightS = -0.0041960863, -0.7034186147, 1.7076147010
    end

    local saturation = coefficient0 + coefficient1 * aAxis + coefficient2 * bAxis +
        coefficient3 * aAxis * aAxis + coefficient4 * aAxis * bAxis
    local factorL = 0.3963377774 * aAxis + 0.2158037573 * bAxis
    local factorM = -0.1055613458 * aAxis - 0.0638541728 * bAxis
    local factorS = -0.0894841775 * aAxis - 1.2914855480 * bAxis
    local lRoot = 1.0 + saturation * factorL
    local mRoot = 1.0 + saturation * factorM
    local sRoot = 1.0 + saturation * factorS
    local l = lRoot * lRoot * lRoot
    local m = mRoot * mRoot * mRoot
    local s = sRoot * sRoot * sRoot
    local lFirst = 3.0 * factorL * lRoot * lRoot
    local mFirst = 3.0 * factorM * mRoot * mRoot
    local sFirst = 3.0 * factorS * sRoot * sRoot
    local lSecond = 6.0 * factorL * factorL * lRoot
    local mSecond = 6.0 * factorM * factorM * mRoot
    local sSecond = 6.0 * factorS * factorS * sRoot
    local value = weightL * l + weightM * m + weightS * s
    local first = weightL * lFirst + weightM * mFirst + weightS * sFirst
    local second = weightL * lSecond + weightM * mSecond + weightS * sSecond
    return saturation - value * first / (first * first - 0.5 * value * second)
end

local function findCusp(aAxis, bAxis)
    local saturation = computeMaxSaturation(aAxis, bAxis)
    local rgb = oklabToLinearSrgb(1.0, saturation * aAxis, saturation * bAxis)
    local lightness = cubeRoot(1.0 / math.max(rgb.r, rgb.g, rgb.b))
    return { lightness = lightness, chroma = lightness * saturation }
end

local function findGamutIntersection(aAxis, bAxis, lightness1, chroma1, lightness0, cusp)
    local intersection
    if (lightness1 - lightness0) * cusp.chroma - (cusp.lightness - lightness0) * chroma1 <= 0.0 then
        intersection = cusp.chroma * lightness0 /
            (chroma1 * cusp.lightness + cusp.chroma * (lightness0 - lightness1))
    else
        intersection = cusp.chroma * (lightness0 - 1.0) /
            (chroma1 * (cusp.lightness - 1.0) + cusp.chroma * (lightness0 - lightness1))
        local deltaLightness = lightness1 - lightness0
        local deltaChroma = chroma1
        local factorL = 0.3963377774 * aAxis + 0.2158037573 * bAxis
        local factorM = -0.1055613458 * aAxis - 0.0638541728 * bAxis
        local factorS = -0.0894841775 * aAxis - 1.2914855480 * bAxis
        local lDelta = deltaLightness + deltaChroma * factorL
        local mDelta = deltaLightness + deltaChroma * factorM
        local sDelta = deltaLightness + deltaChroma * factorS
        local lightness = lightness0 * (1.0 - intersection) + intersection * lightness1
        local chroma = intersection * chroma1
        local lRoot = lightness + chroma * factorL
        local mRoot = lightness + chroma * factorM
        local sRoot = lightness + chroma * factorS
        local l = lRoot * lRoot * lRoot
        local m = mRoot * mRoot * mRoot
        local s = sRoot * sRoot * sRoot
        local lFirst = 3.0 * lDelta * lRoot * lRoot
        local mFirst = 3.0 * mDelta * mRoot * mRoot
        local sFirst = 3.0 * sDelta * sRoot * sRoot
        local lSecond = 6.0 * lDelta * lDelta * lRoot
        local mSecond = 6.0 * mDelta * mDelta * mRoot
        local sSecond = 6.0 * sDelta * sDelta * sRoot

        local function channelCorrection(value, first, second)
            local ratio = first / (first * first - 0.5 * value * second)
            if ratio < 0.0 then
                return math.huge
            end
            return -value * ratio
        end

        local red = 4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s - 1.0
        local redFirst = 4.0767416621 * lFirst - 3.3077115913 * mFirst + 0.2309699292 * sFirst
        local redSecond = 4.0767416621 * lSecond - 3.3077115913 * mSecond + 0.2309699292 * sSecond
        local green = -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s - 1.0
        local greenFirst = -1.2684380046 * lFirst + 2.6097574011 * mFirst - 0.3413193965 * sFirst
        local greenSecond = -1.2684380046 * lSecond + 2.6097574011 * mSecond - 0.3413193965 * sSecond
        local blue = -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s - 1.0
        local blueFirst = -0.0041960863 * lFirst - 0.7034186147 * mFirst + 1.7076147010 * sFirst
        local blueSecond = -0.0041960863 * lSecond - 0.7034186147 * mSecond + 1.7076147010 * sSecond
        intersection = intersection + math.min(
            channelCorrection(red, redFirst, redSecond),
            channelCorrection(green, greenFirst, greenSecond),
            channelCorrection(blue, blueFirst, blueSecond))
    end
    return intersection
end

local function toe(value)
    local coefficient1 = 0.206
    local coefficient2 = 0.03
    local coefficient3 = (1.0 + coefficient1) / (1.0 + coefficient2)
    local term = coefficient3 * value - coefficient1
    return 0.5 * (term + math.sqrt(term * term + 4.0 * coefficient2 * coefficient3 * value))
end

local function toeInverse(value)
    local coefficient1 = 0.206
    local coefficient2 = 0.03
    local coefficient3 = (1.0 + coefficient1) / (1.0 + coefficient2)
    return (value * value + coefficient1 * value) / (coefficient3 * (value + coefficient2))
end

local function getStMid(aAxis, bAxis)
    local saturation = 0.11516993 + 1.0 / (7.44778970 + 4.15901240 * bAxis +
        aAxis * (-2.19557347 + 1.75198401 * bAxis +
        aAxis * (-2.13704948 - 10.02301043 * bAxis +
        aAxis * (-4.24894561 + 5.38770819 * bAxis + 4.69891013 * aAxis))))
    local triangular = 0.11239642 + 1.0 / (1.61320320 - 0.68124379 * bAxis +
        aAxis * (0.40370612 + 0.90148123 * bAxis +
        aAxis * (-0.27087943 + 0.61223990 * bAxis +
        aAxis * (0.00299215 - 0.45399568 * bAxis - 0.14661872 * aAxis))))
    return saturation, triangular
end

local function getCs(lightness, aAxis, bAxis)
    local cusp = findCusp(aAxis, bAxis)
    local maximumChroma = findGamutIntersection(aAxis, bAxis, lightness, 1.0, lightness, cusp)
    local maximumSaturation = cusp.chroma / cusp.lightness
    local maximumTriangular = cusp.chroma / (1.0 - cusp.lightness)
    local scale = maximumChroma /
        math.min(lightness * maximumSaturation, (1.0 - lightness) * maximumTriangular)
    local midSaturation, midTriangular = getStMid(aAxis, bAxis)
    local chromaA = lightness * midSaturation
    local chromaB = (1.0 - lightness) * midTriangular
    local midChroma = 0.9 * scale *
        math.sqrt(math.sqrt(1.0 / (1.0 / chromaA ^ 4.0 + 1.0 / chromaB ^ 4.0)))
    chromaA = lightness * 0.4
    chromaB = (1.0 - lightness) * 0.8
    local zeroChroma = math.sqrt(1.0 / (1.0 / (chromaA * chromaA) + 1.0 / (chromaB * chromaB)))
    return zeroChroma, midChroma, maximumChroma
end

local function neutralSrgb(perceptualLightness)
    local linear = oklabToLinearSrgb(toeInverse(perceptualLightness), 0.0, 0.0)
    return srgbTransfer(linear.r), srgbTransfer(linear.g), srgbTransfer(linear.b)
end

local function okhslToSrgb(hue, saturation, lightness)
    if lightness <= 0.0 then
        return 0.0, 0.0, 0.0
    elseif lightness >= 1.0 then
        return 1.0, 1.0, 1.0
    elseif saturation <= achromaticEpsilon then
        return neutralSrgb(lightness)
    end
    local angle = 2.0 * math.pi * hue
    local aAxis = math.cos(angle)
    local bAxis = math.sin(angle)
    local oklabLightness = toeInverse(lightness)
    local zeroChroma, midChroma, maximumChroma = getCs(oklabLightness, aAxis, bAxis)
    local midpoint = 0.8
    local chroma
    if saturation < midpoint then
        local interpolation = saturation / midpoint
        local coefficient1 = midpoint * zeroChroma
        local coefficient2 = 1.0 - coefficient1 / midChroma
        chroma = interpolation * coefficient1 / (1.0 - coefficient2 * interpolation)
    else
        local interpolation = (saturation - midpoint) / (1.0 - midpoint)
        local coefficient0 = midChroma
        local coefficient1 = (1.0 - midpoint) * midChroma * midChroma /
            (midpoint * midpoint * zeroChroma)
        local coefficient2 = 1.0 - coefficient1 / (maximumChroma - midChroma)
        chroma = coefficient0 + interpolation * coefficient1 / (1.0 - coefficient2 * interpolation)
    end
    local linear = oklabToLinearSrgb(oklabLightness, chroma * aAxis, chroma * bAxis)
    return srgbTransfer(linear.r), srgbTransfer(linear.g), srgbTransfer(linear.b)
end

local function srgbToOkhsl(red, green, blue)
    local lab = linearSrgbToOklab(
        srgbTransferInverse(red), srgbTransferInverse(green), srgbTransferInverse(blue))
    local chroma = math.sqrt(lab.a * lab.a + lab.b * lab.b)
    if chroma <= achromaticEpsilon then
        return 0.0, 0.0, toe(lab.lightness)
    end
    local aAxis = lab.a / chroma
    local bAxis = lab.b / chroma
    local hue = mt.wrap(0.5 + 0.5 * math.atan(-lab.b, -lab.a) / math.pi, 0.0, 1.0)
    local zeroChroma, midChroma, maximumChroma = getCs(lab.lightness, aAxis, bAxis)
    local midpoint = 0.8
    local saturation
    if chroma < midChroma then
        local coefficient1 = midpoint * zeroChroma
        local coefficient2 = 1.0 - coefficient1 / midChroma
        saturation = midpoint * chroma / (coefficient1 + coefficient2 * chroma)
    else
        local coefficient0 = midChroma
        local coefficient1 = (1.0 - midpoint) * midChroma * midChroma /
            (midpoint * midpoint * zeroChroma)
        local coefficient2 = 1.0 - coefficient1 / (maximumChroma - midChroma)
        local interpolation = (chroma - coefficient0) /
            (coefficient1 + coefficient2 * (chroma - coefficient0))
        saturation = midpoint + (1.0 - midpoint) * interpolation
    end
    return hue, saturation, toe(lab.lightness)
end

local function okhsvToSrgb(hue, saturation, value)
    if value <= 0.0 then
        return 0.0, 0.0, 0.0
    elseif saturation <= achromaticEpsilon then
        return neutralSrgb(value)
    end
    local angle = 2.0 * math.pi * hue
    local aAxis = math.cos(angle)
    local bAxis = math.sin(angle)
    local cusp = findCusp(aAxis, bAxis)
    local maximumSaturation = cusp.chroma / cusp.lightness
    local maximumTriangular = cusp.chroma / (1.0 - cusp.lightness)
    local saturationZero = 0.5
    local scaleFactor = 1.0 - saturationZero / maximumSaturation
    local denominator = saturationZero + maximumTriangular - maximumTriangular * scaleFactor * saturation
    local valueLightness = 1.0 - saturation * saturationZero / denominator
    local valueChroma = saturation * maximumTriangular * saturationZero / denominator
    local lightness = value * valueLightness
    local chroma = value * valueChroma
    local correctedValueLightness = toeInverse(valueLightness)
    local correctedValueChroma = valueChroma * correctedValueLightness / valueLightness
    local correctedLightness = toeInverse(lightness)
    chroma = chroma * correctedLightness / lightness
    lightness = correctedLightness
    local scaleRgb = oklabToLinearSrgb(
        correctedValueLightness, aAxis * correctedValueChroma, bAxis * correctedValueChroma)
    local lightnessScale = cubeRoot(1.0 / math.max(scaleRgb.r, scaleRgb.g, scaleRgb.b, 0.0))
    lightness = lightness * lightnessScale
    chroma = chroma * lightnessScale
    local linear = oklabToLinearSrgb(lightness, chroma * aAxis, chroma * bAxis)
    return srgbTransfer(linear.r), srgbTransfer(linear.g), srgbTransfer(linear.b)
end

local function srgbToOkhsv(red, green, blue)
    local lab = linearSrgbToOklab(
        srgbTransferInverse(red), srgbTransferInverse(green), srgbTransferInverse(blue))
    local chroma = math.sqrt(lab.a * lab.a + lab.b * lab.b)
    if chroma <= achromaticEpsilon then
        return 0.0, 0.0, toe(lab.lightness)
    end
    local aAxis = lab.a / chroma
    local bAxis = lab.b / chroma
    local hue = mt.wrap(0.5 + 0.5 * math.atan(-lab.b, -lab.a) / math.pi, 0.0, 1.0)
    local cusp = findCusp(aAxis, bAxis)
    local maximumSaturation = cusp.chroma / cusp.lightness
    local maximumTriangular = cusp.chroma / (1.0 - cusp.lightness)
    local saturationZero = 0.5
    local scaleFactor = 1.0 - saturationZero / maximumSaturation
    local interpolation = maximumTriangular / (chroma + lab.lightness * maximumTriangular)
    local valueLightness = interpolation * lab.lightness
    local valueChroma = interpolation * chroma
    local correctedValueLightness = toeInverse(valueLightness)
    local correctedValueChroma = valueChroma * correctedValueLightness / valueLightness
    local scaleRgb = oklabToLinearSrgb(
        correctedValueLightness, aAxis * correctedValueChroma, bAxis * correctedValueChroma)
    local lightnessScale = cubeRoot(1.0 / math.max(scaleRgb.r, scaleRgb.g, scaleRgb.b, 0.0))
    local lightness = toe(lab.lightness / lightnessScale)
    local adjustedChroma = chroma / lightnessScale
    adjustedChroma = adjustedChroma * lightness / (lab.lightness / lightnessScale)
    local value = lightness / valueLightness
    local saturation = (saturationZero + maximumTriangular) * valueChroma /
        (maximumTriangular * saturationZero + maximumTriangular * scaleFactor * valueChroma)
    return hue, saturation, value
end

local function interpolateHue(fromHue, toHue, t, hueMethod)
    local difference = toHue - fromHue
    if hueMethod == "long" then
        if difference > 0.0 and difference < 0.5 then
            difference = difference - 1.0
        elseif difference > -0.5 and difference <= 0.0 then
            difference = difference + 1.0
        end
    elseif difference > 0.5 then
        difference = difference - 1.0
    elseif difference < -0.5 then
        difference = difference + 1.0
    end
    return mt.wrap(fromHue + difference * t, 0.0, 1.0)
end

local function interpolationHues(fromHue, fromChroma, toHue, toChroma)
    if fromChroma <= achromaticEpsilon then
        if toChroma <= achromaticEpsilon then
            return 0.0, 0.0
        end
        return toHue, toHue
    elseif toChroma <= achromaticEpsilon then
        return fromHue, fromHue
    end
    return fromHue, toHue
end

---Create an RGBA color from OKLab components.
---@param lightness number
---@param aAxis number
---@param bAxis number
---@param alpha number|nil
---@return MtColor
function mt.color.from_oklab(lightness, aAxis, bAxis, alpha)
    return oklabToColor(lightness, aAxis, bAxis, alpha)
end

---Convert an RGBA color to OKLab components.
---@param color table
---@return table
function mt.color.to_oklab(color)
    local lab = linearSrgbToOklab(
        srgbTransferInverse(color.r), srgbTransferInverse(color.g), srgbTransferInverse(color.b))
    lab.alpha = color.a == nil and 1.0 or color.a
    return lab
end

---Create an RGBA color from OKLCH components.
---@param lightness number
---@param chroma number
---@param hue number
---@param alpha number|nil
---@return MtColor
function mt.color.from_oklch(lightness, chroma, hue, alpha)
    local angle = mt.wrap(hue, 0.0, 1.0) * 2.0 * math.pi
    return mt.color.from_oklab(lightness, chroma * math.cos(angle), chroma * math.sin(angle), alpha)
end

---Convert an RGBA color to OKLCH components.
---@param color table
---@return table
function mt.color.to_oklch(color)
    local lab = mt.color.to_oklab(color)
    local chroma = math.sqrt(lab.a * lab.a + lab.b * lab.b)
    local hue = 0.0
    if chroma > achromaticEpsilon then
        hue = mt.wrap(math.atan(lab.b, lab.a) / (2.0 * math.pi), 0.0, 1.0)
    end
    return { lightness = lab.lightness, chroma = chroma, hue = hue, alpha = lab.alpha }
end

---Create an RGBA color from OKHSV components.
---@param hue number
---@param saturation number
---@param value number
---@param alpha number|nil
---@return MtColor
function mt.color.from_okhsv(hue, saturation, value, alpha)
    local red, green, blue = okhsvToSrgb(
        mt.wrap(hue, 0.0, 1.0), mt.saturate(saturation), mt.saturate(value))
    return {
        r = mt.saturate(red),
        g = mt.saturate(green),
        b = mt.saturate(blue),
        a = alpha == nil and 1.0 or alpha,
    }
end

---Convert an RGBA color to OKHSV components.
---@param color table
---@return table
function mt.color.to_okhsv(color)
    local hue, saturation, value = srgbToOkhsv(color.r, color.g, color.b)
    return {
        hue = hue,
        saturation = saturation,
        value = value,
        alpha = color.a == nil and 1.0 or color.a,
    }
end

---Create an RGBA color from OKHSL components.
---@param hue number
---@param saturation number
---@param lightness number
---@param alpha number|nil
---@return MtColor
function mt.color.from_okhsl(hue, saturation, lightness, alpha)
    local red, green, blue = okhslToSrgb(
        mt.wrap(hue, 0.0, 1.0), mt.saturate(saturation), mt.saturate(lightness))
    return {
        r = mt.saturate(red),
        g = mt.saturate(green),
        b = mt.saturate(blue),
        a = alpha == nil and 1.0 or alpha,
    }
end

---Convert an RGBA color to OKHSL components.
---@param color table
---@return table
function mt.color.to_okhsl(color)
    local hue, saturation, lightness = srgbToOkhsl(color.r, color.g, color.b)
    return {
        hue = hue,
        saturation = saturation,
        lightness = lightness,
        alpha = color.a == nil and 1.0 or color.a,
    }
end

---Interpolate colors in OKLab space.
---@param from MtColor
---@param to MtColor
---@param t number
---@return MtColor
function mt.color.lerp_oklab(from, to, t)
    local fromLab = mt.color.to_oklab(from)
    local toLab = mt.color.to_oklab(to)
    return mt.color.from_oklab(
        mt.lerp(fromLab.lightness, toLab.lightness, t),
        mt.lerp(fromLab.a, toLab.a, t),
        mt.lerp(fromLab.b, toLab.b, t),
        mt.lerp(fromLab.alpha, toLab.alpha, t))
end

---Interpolate colors in OKLCH space along the short or long hue path.
---@param from MtColor
---@param to MtColor
---@param t number
---@param hueMethod "short"|"long"|nil
---@return MtColor
function mt.color.lerp_oklch(from, to, t, hueMethod)
    if hueMethod ~= nil and hueMethod ~= "short" and hueMethod ~= "long" then
        error('mt.color.lerp_oklch: hueMethod must be "short" or "long"')
    end
    local fromLch = mt.color.to_oklch(from)
    local toLch = mt.color.to_oklch(to)
    local fromHue, toHue = interpolationHues(fromLch.hue, fromLch.chroma, toLch.hue, toLch.chroma)
    return mt.color.from_oklch(
        mt.lerp(fromLch.lightness, toLch.lightness, t),
        mt.lerp(fromLch.chroma, toLch.chroma, t),
        interpolateHue(fromHue, toHue, t, hueMethod),
        mt.lerp(fromLch.alpha, toLch.alpha, t))
end

---Interpolate colors in OKHSV space along the shortest hue path.
---@param from MtColor
---@param to MtColor
---@param t number
---@return MtColor
function mt.color.lerp_okhsv(from, to, t)
    local fromHsv = mt.color.to_okhsv(from)
    local toHsv = mt.color.to_okhsv(to)
    local fromHue, toHue = interpolationHues(fromHsv.hue, fromHsv.saturation, toHsv.hue, toHsv.saturation)
    return mt.color.from_okhsv(
        interpolateHue(fromHue, toHue, t),
        mt.lerp(fromHsv.saturation, toHsv.saturation, t),
        mt.lerp(fromHsv.value, toHsv.value, t),
        mt.lerp(fromHsv.alpha, toHsv.alpha, t))
end

---Interpolate colors in OKHSL space along the shortest hue path.
---@param from MtColor
---@param to MtColor
---@param t number
---@return MtColor
function mt.color.lerp_okhsl(from, to, t)
    local fromHsl = mt.color.to_okhsl(from)
    local toHsl = mt.color.to_okhsl(to)
    local fromHue, toHue = interpolationHues(fromHsl.hue, fromHsl.saturation, toHsl.hue, toHsl.saturation)
    return mt.color.from_okhsl(
        interpolateHue(fromHue, toHue, t),
        mt.lerp(fromHsl.saturation, toHsl.saturation, t),
        mt.lerp(fromHsl.lightness, toHsl.lightness, t),
        mt.lerp(fromHsl.alpha, toHsl.alpha, t))
end

---------------------------------------------------------------------------
-- Shadow utilities
---------------------------------------------------------------------------

---@class MtShadowUtilities
mt.shadow = {}

---@class MtResolvedShadow
---@field color MtColor
---@field blur_x number blur sigma in em
---@field blur_y number blur sigma in em
---@field glow number glow strength; no effect while the shadow is not blurred

---Resolve the shadow of a character or part. shadow.use switches the color, the blur and the glow together,
---so to override one of them, read the tier above with options.level, set shadow.use and write the other
---values back.
---@param ctx table OnLayout or OnPath context
---@param target table character or part from ctx
---@param options MtResolveOptions|nil
---@return MtResolvedShadow
function mt.shadow.resolve(ctx, target, options)
    local source = resolveGroup(resolveHolders(ctx, target, options, "mt.shadow.resolve"), "shadow")
    return {
        color = copyColor(source.color),
        blur_x = source.blur_x,
        blur_y = source.blur_y,
        glow = source.glow,
    }
end

---@class MtBlurUtilities
mt.blur = {}

---@class MtResolvedBlur
---@field amount_x number blur sigma in em
---@field amount_y number blur sigma in em
---@field glow number glow strength; no effect while the text is not blurred
---@field keep_sharp boolean draw the text sharp over its blurred glow; no effect while the text is not blurred

---Resolve the blur of the text itself for a character or part.
---@param ctx table OnLayout or OnPath context
---@param target table character or part from ctx
---@param options MtResolveOptions|nil
---@return MtResolvedBlur
function mt.blur.resolve(ctx, target, options)
    local source = resolveGroup(resolveHolders(ctx, target, options, "mt.blur.resolve"), "blur")
    return { amount_x = source.amount_x, amount_y = source.amount_y, glow = source.glow, keep_sharp = source.keep_sharp }
end

---@class MtStrokeUtilities
mt.stroke = {}

---@class MtResolvedStroke
---@field width number
---@field gap number
---@field color MtColor
---@field outer_width number
---@field outer_color MtColor

---Resolve the stroke of a character or part. order, join and miter_limit exist only on ctx.global.stroke.
---@param ctx table OnLayout or OnPath context
---@param target table character or part from ctx
---@param options MtResolveOptions|nil
---@return MtResolvedStroke
function mt.stroke.resolve(ctx, target, options)
    local source = resolveGroup(resolveHolders(ctx, target, options, "mt.stroke.resolve"), "stroke")
    return {
        width = source.width,
        gap = source.gap,
        color = copyColor(source.color),
        outer_width = source.outer_width,
        outer_color = copyColor(source.outer_color),
    }
end

---@class MtTextureUtilities
mt.texture = {}

---@class MtResolvedTexture
---@field type string
---@field p1 number
---@field p2 number
---@field p3 number
---@field p4 number
---@field p5 number
---@field color MtColor

---Resolve the texture of a character or part.
---@param ctx table OnLayout or OnPath context
---@param target table character or part from ctx
---@param options MtResolveOptions|nil
---@return MtResolvedTexture
function mt.texture.resolve(ctx, target, options)
    local source = resolveGroup(resolveHolders(ctx, target, options, "mt.texture.resolve"), "texture")
    return {
        type = source.type,
        p1 = source.p1,
        p2 = source.p2,
        p3 = source.p3,
        p4 = source.p4,
        p5 = source.p5,
        color = copyColor(source.color),
    }
end

---------------------------------------------------------------------------
-- Closed-form physics-like helpers
---------------------------------------------------------------------------

---Damped oscillation settling from 1 toward 0, evaluated in closed form
---(no frame-to-frame simulation, so the result is identical for any frame
---evaluation order). The cosine term can drive the result negative while
---overshooting; that is intentional for residual displacement (offset /
---rotation). Do not treat the return value as clamped 0-1 progress.
---@param t number seconds since the motion started
---@param frequency number oscillations per second
---@param damping number exponential decay rate
---@return number
function mt.spring(t, frequency, damping)
    local result = 1.0
    if t > 0.0 then
        result = math.exp(-damping * t) * math.cos(2.0 * math.pi * frequency * t)
    end
    return result
end

---Sine wave shorthand: sin(2*pi*frequency*t + phase).
---@param t number
---@param frequency number
---@param phase number|nil defaults to 0
---@return number
function mt.wave(t, frequency, phase)
    return math.sin(2.0 * math.pi * frequency * t + (phase or 0.0))
end

---Square wave shorthand (returns -1.0 or 1.0).
---@param t number
---@param frequency number
---@param phase number|nil defaults to 0
---@return number
function mt.wave_square(t, frequency, phase)
    local val = mt.wave(t, frequency, phase)
    local result = 1.0
    if val < 0.0 then
        result = -1.0
    end
    return result
end

---Triangle wave shorthand (returns values in [-1.0, 1.0] linearly ramping).
---@param t number
---@param frequency number
---@param phase number|nil defaults to 0
---@return number
function mt.wave_triangle(t, frequency, phase)
    local phaseValue = phase or 0.0
    local normalizedTime = (t * frequency + phaseValue / (2.0 * math.pi)) % 1.0
    local result = 0.0
    if normalizedTime < 0.25 then
        result = normalizedTime * 4.0
    elseif normalizedTime < 0.75 then
        result = 2.0 - normalizedTime * 4.0
    else
        result = normalizedTime * 4.0 - 4.0
    end
    return result
end

---Sawtooth wave shorthand (returns values in [-1.0, 1.0) ramping up).
---@param t number
---@param frequency number
---@param phase number|nil defaults to 0
---@return number
function mt.wave_sawtooth(t, frequency, phase)
    local phaseValue = phase or 0.0
    local normalizedTime = (t * frequency + phaseValue / (2.0 * math.pi)) % 1.0
    return normalizedTime * 2.0 - 1.0
end

-- Shuffled rank lookups, memoised per (seed, count).
--
-- Drawing an independent random per index leaves clusters and gaps: with n
-- independent samples the spacing is exponential, so several items end up
-- nearly simultaneous while whole stretches stay empty. A permutation keeps
-- every rank exactly one apart, which is what a randomised order is expected
-- to look like. stagger_pattern is called once per index, so the permutation
-- is cached to keep the whole sweep linear.
local shuffledRankCache = {}
local shuffledRankCacheEntries = 0
local kShuffledRankCacheLimit = 64

---Deterministic permutation of 1..count, stable for a given (seed, count).
---@param seed integer
---@param count integer
---@return integer[]
local function shuffledRanks(seed, count)
    local cacheKey = seed .. ":" .. count
    local ranks = shuffledRankCache[cacheKey]
    if ranks == nil then
        ranks = {}
        for ordinal = 1, count do
            ranks[ordinal] = ordinal
        end
        -- Fisher-Yates driven by the stateless hash random, so the result
        -- depends only on the seed and never on call order.
        for ordinal = count, 2, -1 do
            local pick = math.floor(mt.random(seed, ordinal) * ordinal) + 1
            if pick > ordinal then
                pick = ordinal
            end
            ranks[ordinal], ranks[pick] = ranks[pick], ranks[ordinal]
        end
        if shuffledRankCacheEntries >= kShuffledRankCacheLimit then
            shuffledRankCache = {}
            shuffledRankCacheEntries = 0
        end
        shuffledRankCache[cacheKey] = ranks
        shuffledRankCacheEntries = shuffledRankCacheEntries + 1
    end
    return ranks
end

---Per-index staggered progress with configurable directional patterns.
---'random' assigns a shuffled rank, so the delays stay evenly spaced instead
---of clustering the way independent per-index randoms do.
---@param time number
---@param index integer
---@param count integer
---@param pattern "asc"|"desc"|"center"|"random"|"right_to_left" ascending, descending ("right_to_left" too), center-out or shuffled
---@param delay number
---@param duration number
---@param seed integer|nil used only for 'random' pattern
---@return number
function mt.stagger_pattern(time, index, count, pattern, delay, duration, seed)
    local effectiveIndex = index
    if pattern == "desc" or pattern == "right_to_left" then
        effectiveIndex = count - index + 1
    elseif pattern == "center" then
        local center = (count + 1) / 2.0
        effectiveIndex = math.abs(index - center) + 1
    elseif pattern == "random" then
        local randSeed = seed or 42
        if index >= 1 and index <= count then
            effectiveIndex = shuffledRanks(randSeed, count)[index]
        end
    end
    return mt.clamp((time - delay * (effectiveIndex - 1)) / duration, 0.0, 1.0)
end

---Deterministic wiggle animation helper using value noise.
---@param time number
---@param frequency number
---@param amplitude number
---@param octaves integer|nil defaults to 1
---@param seed integer|nil defaults to 0
---@return number
function mt.wiggle(time, frequency, amplitude, octaves, seed)
    local octaveCount = octaves or 1
    local seedValue = seed or 0
    local value = 0.0
    local currentFrequency = frequency
    local currentAmplitude = amplitude
    for i = 0, octaveCount - 1 do
        value = value + mt.noise1(time * currentFrequency, seedValue + i * 1000) * currentAmplitude
        currentFrequency = currentFrequency * 2.0
        currentAmplitude = currentAmplitude * 0.5
    end
    return value
end

-- Duration of one ballistic segment: the time for a point
-- starting `drop` units away from boundary, moving towards boundary with `velocity`,
-- to reach the boundary under acceleration `accel` (positive magnitude).
local function bounceSegmentDuration(drop, accel, velocity)
    local discriminant = velocity * velocity + 2.0 * accel * drop
    return (velocity + math.sqrt(math.max(discriminant, 0.0))) / accel
end

-- Maximum number of bounce segments bounce1D walks through before
-- treating the motion as settled.
local kMaxBounceIterations = 64
local kMinBounceVelocity = 1e-6

-- Default travel distance, in normalized canvas units, used by the convenience
-- bounce APIs when start_mode is "relative" and no explicit distance is given.
local kDefaultBounceTravelDistance = 0.3

-- Drag rates at or below this are treated as vacuum. The drag displacement term
-- divides two nearly equal quantities by the rate, which loses every significant
-- digit as the rate approaches zero.
local kMinimumDragRate = 1e-4

-- Floor for the compressed axis of an impact, so an extreme squash still leaves a
-- visible sliver instead of collapsing to zero height.
local kMinimumImpactStretch = 0.05

-- Below this the impulse envelope's peak is too small to normalize against, so the
-- reciprocal is skipped rather than amplified into a huge scale factor.
local kMinimumImpulseEnvelope = 1e-5

--- Internal 1D ballistic bounce calculator with integrated Squash & Stretch.
local function bounce1D(t, boundaryPos, startPos, acceleration, restitution, startVelocity, squashStrength, stretchStrength, flexibility, damping, isXAxis)
    local dir = (startPos >= boundaryPos) and 1.0 or -1.0
    local absAccel = math.abs(acceleration)
    local d0 = math.abs(startPos - boundaryPos)
    local v0 = -dir * startVelocity

    local segmentStartTime = 0.0
    local segmentStartDist = d0
    local segmentVelocity = v0
    local lastImpactTime = nil
    local lastImpactVelocity = 0.0
    local impactCount = 0
    local settled = false

    local segmentDuration = bounceSegmentDuration(segmentStartDist, absAccel, segmentVelocity)

    local iterations = 0
    while t > segmentStartTime + segmentDuration and iterations < kMaxBounceIterations do
        iterations = iterations + 1
        local impactVel = segmentVelocity - absAccel * segmentDuration
        segmentStartTime = segmentStartTime + segmentDuration
        lastImpactTime = segmentStartTime
        lastImpactVelocity = math.abs(impactVel)
        impactCount = impactCount + 1
        segmentStartDist = 0.0
        segmentVelocity = math.abs(impactVel) * restitution
        if segmentVelocity < kMinBounceVelocity then
            settled = true
            break
        end
        segmentDuration = bounceSegmentDuration(segmentStartDist, absAccel, segmentVelocity)
    end

    if iterations >= kMaxBounceIterations then
        settled = true
    end

    local pos = boundaryPos
    local currentVelocity = 0.0
    local nextImpactTime = nil

    if not settled then
        local segmentElapsed = t - segmentStartTime
        local distFromWall = segmentStartDist + segmentVelocity * segmentElapsed - 0.5 * absAccel * segmentElapsed * segmentElapsed
        pos = boundaryPos + dir * math.max(distFromWall, 0.0)
        local velInDistSpace = segmentVelocity - absAccel * segmentElapsed
        currentVelocity = dir * velInDistSpace
        nextImpactTime = segmentStartTime + segmentDuration
    end

    -- Calculate Squash and Stretch
    local deltaPrimaryScale = 0.0
    if stretchStrength > 0.0 and not settled then
        deltaPrimaryScale = deltaPrimaryScale + stretchStrength * math.abs(currentVelocity)
    end

    if not settled and lastImpactTime ~= nil and t >= lastImpactTime and squashStrength > 0.0 then
        local dt = t - lastImpactTime
        local peakTime = math.atan(flexibility, damping) / flexibility
        local peakEnv = math.sin(flexibility * peakTime) * math.exp(-damping * peakTime)
        local normScale = (peakEnv > 1e-5) and (1.0 / peakEnv) or 1.0
        local impulse = -squashStrength * lastImpactVelocity * normScale * math.sin(flexibility * dt) * math.exp(-damping * dt)
        deltaPrimaryScale = deltaPrimaryScale + impulse
    end

    local primaryStretch = math.max(1.0 + deltaPrimaryScale, 0.05)
    local secondaryStretch = 1.0 / primaryStretch

    local stretchX, stretchY, offsetRatio
    if isXAxis then
        stretchX = primaryStretch
        stretchY = secondaryStretch
        offsetRatio = dir * 0.5 * (stretchX - 1.0)
    else
        stretchX = secondaryStretch
        stretchY = primaryStretch
        offsetRatio = 0.5 * (stretchY - 1.0)
    end

    return pos, stretchX, stretchY, offsetRatio, currentVelocity, lastImpactTime, nextImpactTime, impactCount, settled
end

---@class (exact) MtBounceYOptions
---@field t number|nil
---@field ground_y number|nil
---@field start_y number|nil
---@field gravity number|nil
---@field restitution number|nil
---@field start_velocity number|nil
---@field squash number|nil
---@field squash_strength number|nil same as squash
---@field stretch number|nil
---@field stretch_strength number|nil same as stretch
---@field flexibility number|nil
---@field damping number|nil

---Closed-form ballistic bounce against a ground plane with integrated,
---continuous Squash & Stretch and ground pinning offset calculation.
---Supports both table configuration and positional arguments.
---@param paramsOrT MtBounceYOptions|number configuration table or time t
---@param groundY number|nil ground Y Canvas coordinate
---@param startY number|nil start Y Canvas coordinate
---@param gravity number|nil downward gravity magnitude
---@param restitution number|nil restitution coefficient in [0, 1)
---@param startVelocity number|nil initial upward velocity
---@param squashStrength number|nil impact squash strength coefficient
---@param stretchStrength number|nil in-air velocity stretch coefficient
---@param flexibility number|nil recovery oscillation frequency (rad/s)
---@param damping number|nil recovery damping rate
---@return table|number result object (if table input) or y (if positional input)
function mt.bounce_y(paramsOrT, groundY, startY, gravity, restitution, startVelocity, squashStrength, stretchStrength, flexibility, damping)
    local t, gY, sY, g, rest, v0
    local sqStr, stStr, flex, damp

    if type(paramsOrT) == "table" then
        t = paramsOrT.t or 0.0
        gY = paramsOrT.ground_y or 0.0
        sY = paramsOrT.start_y or 0.0
        g = paramsOrT.gravity or 9.81
        rest = paramsOrT.restitution or 0.5
        v0 = paramsOrT.start_velocity or 0.0
        sqStr = paramsOrT.squash or paramsOrT.squash_strength or 0.15
        stStr = paramsOrT.stretch or paramsOrT.stretch_strength or 0.02
        flex = paramsOrT.flexibility or 16.0
        damp = paramsOrT.damping or 7.0
    else
        t = paramsOrT or 0.0
        gY = groundY or 0.0
        sY = startY or 0.0
        g = gravity or 9.81
        rest = restitution or 0.5
        v0 = startVelocity or 0.0
        sqStr = squashStrength or 0.15
        stStr = stretchStrength or 0.02
        flex = flexibility or 16.0
        damp = damping or 7.0
    end

    local y, stretchX, stretchY, offsetYRatio, currentVelocity, lastImpactTime, nextImpactTime, impactCount, settled =
        bounce1D(t, gY, sY, g, rest, v0, sqStr, stStr, flex, damp, false)

    local result = {
        pos = y,
        y = y,
        velocity = currentVelocity,
        stretch_x = stretchX,
        stretch_y = stretchY,
        offset_y = offsetYRatio,
        last_impact_time = lastImpactTime,
        next_impact_time = nextImpactTime,
        impact_count = impactCount,
        settled = settled,
        [1] = y,
        [2] = stretchX,
        [3] = stretchY,
        [4] = offsetYRatio,
        [5] = currentVelocity,
    }

    if type(paramsOrT) == "table" then
        return result
    else
        return y, stretchX, stretchY, offsetYRatio, currentVelocity, lastImpactTime, nextImpactTime, impactCount
    end
end

---@class (exact) MtBounceXOptions
---@field t number|nil
---@field wall_x number|nil
---@field ground_x number|nil same as wall_x
---@field start_x number|nil
---@field acceleration number|nil
---@field accel_x number|nil same as acceleration
---@field gravity number|nil same as acceleration
---@field restitution number|nil
---@field start_velocity number|nil
---@field squash number|nil
---@field squash_strength number|nil same as squash
---@field stretch number|nil
---@field stretch_strength number|nil same as stretch
---@field flexibility number|nil
---@field damping number|nil

---Closed-form ballistic bounce against a vertical wall plane with integrated,
---continuous Squash & Stretch and wall pinning offset calculation.
---Supports both table configuration and positional arguments.
---@param paramsOrT MtBounceXOptions|number configuration table or time t
---@param wallX number|nil wall X Canvas coordinate
---@param startX number|nil start X Canvas coordinate
---@param acceleration number|nil acceleration magnitude towards wall
---@param restitution number|nil restitution coefficient in [0, 1)
---@param startVelocity number|nil initial X velocity
---@param squashStrength number|nil impact squash strength coefficient
---@param stretchStrength number|nil in-air velocity stretch coefficient
---@param flexibility number|nil recovery oscillation frequency (rad/s)
---@param damping number|nil recovery damping rate
---@return table|number result object (if table input) or x (if positional input)
function mt.bounce_x(paramsOrT, wallX, startX, acceleration, restitution, startVelocity, squashStrength, stretchStrength, flexibility, damping)
    local t, wX, sX, accel, rest, v0
    local sqStr, stStr, flex, damp

    if type(paramsOrT) == "table" then
        t = paramsOrT.t or 0.0
        wX = paramsOrT.wall_x or paramsOrT.ground_x or 0.0
        sX = paramsOrT.start_x or 0.0
        accel = paramsOrT.acceleration or paramsOrT.accel_x or paramsOrT.gravity or 9.81
        rest = paramsOrT.restitution or 0.5
        v0 = paramsOrT.start_velocity or 0.0
        sqStr = paramsOrT.squash or paramsOrT.squash_strength or 0.15
        stStr = paramsOrT.stretch or paramsOrT.stretch_strength or 0.02
        flex = paramsOrT.flexibility or 16.0
        damp = paramsOrT.damping or 7.0
    else
        t = paramsOrT or 0.0
        wX = wallX or 0.0
        sX = startX or 0.0
        accel = acceleration or 9.81
        rest = restitution or 0.5
        v0 = startVelocity or 0.0
        sqStr = squashStrength or 0.15
        stStr = stretchStrength or 0.02
        flex = flexibility or 16.0
        damp = damping or 7.0
    end

    local x, stretchX, stretchY, offsetXRatio, currentVelocity, lastImpactTime, nextImpactTime, impactCount, settled =
        bounce1D(t, wX, sX, accel, rest, v0, sqStr, stStr, flex, damp, true)

    local result = {
        pos = x,
        x = x,
        velocity = currentVelocity,
        stretch_x = stretchX,
        stretch_y = stretchY,
        offset_x = offsetXRatio,
        last_impact_time = lastImpactTime,
        next_impact_time = nextImpactTime,
        impact_count = impactCount,
        settled = settled,
        [1] = x,
        [2] = stretchX,
        [3] = stretchY,
        [4] = offsetXRatio,
        [5] = currentVelocity,
    }

    if type(paramsOrT) == "table" then
        return result
    else
        return x, stretchX, stretchY, offsetXRatio, currentVelocity, lastImpactTime, nextImpactTime, impactCount
    end
end

---@class (exact) MtImpactSquashOptions
---@field t number|nil
---@field impact_time number|nil
---@field squash number|nil
---@field stiffness number|nil
---@field damping number|nil

---Closed-form squash-and-stretch impulse for a collision event, for impacts the
---script times itself (hitting another character, striking something other than
---the ground). mt.bounce_* already applies this internally.
---Uses a smooth impulse response `sin(omega * dt) * exp(-gamma * dt)`, scaled so
---that `squash` is the peak compression: 0.2 compresses to 80% at its deepest.
---@param params MtImpactSquashOptions
---@return number stretchX
---@return number stretchY
---@return number offsetCorrection ratio of bounds height to keep the item planted
function mt.impact_squash(params)
    assert(type(params) == "table", "impact_squash requires a configuration table")
    local currentTime = params.t or 0.0
    local impactTime = params.impact_time or 0.0
    -- Named to match the squash parameter of mt.bounce_*, and carrying the same
    -- meaning: the peak compression ratio. Impact speed is deliberately not an
    -- input; scale squash yourself to react to speed, so that the compression
    -- stays bounded instead of saturating against the floor below.
    local squashStrength = params.squash or 0.15
    local stiffness = params.stiffness or 25.0
    local damping = params.damping or 12.0

    local elapsed = currentTime - impactTime
    local stretchX = 1.0
    local stretchY = 1.0

    if elapsed >= 0.0 and squashStrength > 0.0 then
        local peakTime = math.atan(stiffness, damping) / stiffness
        local peakEnvelope = math.sin(stiffness * peakTime) * math.exp(-damping * peakTime)
        local normalizeScale = (peakEnvelope > kMinimumImpulseEnvelope) and (1.0 / peakEnvelope) or 1.0
        local impulse = -squashStrength * normalizeScale * math.sin(stiffness * elapsed)
            * math.exp(-damping * elapsed)
        stretchY = math.max(1.0 + impulse, kMinimumImpactStretch)
        stretchX = 1.0 / stretchY
    end

    local offsetCorrection = 0.5 * (stretchY - 1.0)
    return stretchX, stretchY, offsetCorrection
end

---@class (exact) MtProjectileOptions
---@field t number|nil
---@field speed number|nil
---@field angle number|nil
---@field gravity number|nil
---@field spin number|nil
---@field drag number|nil
---@field start_x number|nil
---@field start_y number|nil

---Closed-form 2D ballistic flight: a launch velocity plus constant gravity,
---with no ground plane. This is the "thrown outward" companion to bounce_y /
---bounce_x, for debris, scatter, and toss motions that never land.
---Supports both a configuration table and positional arguments.
---@param paramsOrT MtProjectileOptions|number configuration table or elapsed time t
---Results are in Y-up canvas coordinates, ready for offset_x / offset_y, while
---the launch angle follows the screen convention used everywhere else in the
---API (0 = right, positive clockwise, so -90 launches upward).
---@param speed number|nil launch speed in canvas units per second
---@param angleDegrees number|nil launch direction, 0 = right, positive clockwise
---@param gravity number|nil downward acceleration in canvas units per second squared
---@param spin number|nil angular velocity in degrees per second
---@param drag number|nil exponential velocity decay rate (0 = vacuum)
---@return table|number result object (if table input) or x (if positional input)
function mt.projectile_2d(paramsOrT, speed, angleDegrees, gravity, spin, drag)
    local t, launchSpeed, launchAngle, gravityValue, spinRate, dragRate
    local originX, originY

    if type(paramsOrT) == "table" then
        t = paramsOrT.t or 0.0
        launchSpeed = paramsOrT.speed or 0.0
        launchAngle = paramsOrT.angle or 0.0
        gravityValue = paramsOrT.gravity or 4.0
        spinRate = paramsOrT.spin or 0.0
        dragRate = paramsOrT.drag or 0.0
        originX = paramsOrT.start_x or 0.0
        originY = paramsOrT.start_y or 0.0
    else
        t = paramsOrT or 0.0
        launchSpeed = speed or 0.0
        launchAngle = angleDegrees or 0.0
        gravityValue = gravity or 4.0
        spinRate = spin or 0.0
        dragRate = drag or 0.0
        originX = 0.0
        originY = 0.0
    end

    local elapsed = math.max(t, 0.0)
    -- The launch angle reads the same as every other angle in the API (screen
    -- orientation, clockwise), while polar_offset_2d hands back a Y-up velocity
    -- so gravity can simply subtract from Y.
    local velocityX, velocityY = mt.polar_offset_2d(launchAngle, launchSpeed)

    -- Without drag this is the plain ballistic solution. With drag the velocity
    -- decays exponentially, so displacement uses its integral (1 - e^-kt) / k.
    local travelX, travelY
    local currentVelocityX, currentVelocityY
    if dragRate > kMinimumDragRate then
        local decay = math.exp(-dragRate * elapsed)
        local integral = (1.0 - decay) / dragRate
        travelX = velocityX * integral
        -- Gravity keeps accelerating while drag resists it, so the vertical term
        -- combines the decaying launch impulse with the drag-limited fall.
        travelY = velocityY * integral - gravityValue * (elapsed - integral) / dragRate
        currentVelocityX = velocityX * decay
        currentVelocityY = velocityY * decay - gravityValue * integral
    else
        -- Below the cutoff, (elapsed - integral) / dragRate loses all precision to
        -- cancellation, so fall back to the drag-free solution it converges to.
        travelX = velocityX * elapsed
        travelY = velocityY * elapsed - 0.5 * gravityValue * elapsed * elapsed
        currentVelocityX = velocityX
        currentVelocityY = velocityY - gravityValue * elapsed
    end

    local x = originX + travelX
    local y = originY + travelY
    local rotation = spinRate * elapsed

    if type(paramsOrT) == "table" then
        return {
            x = x,
            y = y,
            rotation = rotation,
            velocity_x = currentVelocityX,
            velocity_y = currentVelocityY,
            [1] = x,
            [2] = y,
            [3] = rotation,
            [4] = currentVelocityX,
            [5] = currentVelocityY,
        }
    end
    return x, y, rotation, currentVelocityX, currentVelocityY
end

---Closed-form exponential deceleration: something launched at `speed` that
---coasts to a stop under friction. Unlike an easing curve this is driven by
---physical quantities, so the launch speed and the drag rate stay independent.
---@param t number elapsed time in seconds
---@param speed number initial speed in canvas units per second
---@param friction number decay rate; larger stops sooner
---@return number distance travelled so far
---@return number currentSpeed remaining speed at t
function mt.friction_decay(t, speed, friction)
    local elapsed = math.max(t, 0.0)
    local decayRate = friction or 0.0
    local distance
    local currentSpeed
    if decayRate > kMinimumDragRate then
        local decay = math.exp(-decayRate * elapsed)
        -- Total coast distance is speed / friction; the term below approaches it.
        distance = speed * (1.0 - decay) / decayRate
        currentSpeed = speed * decay
    else
        distance = speed * elapsed
        currentSpeed = speed
    end
    return distance, currentSpeed
end

---------------------------------------------------------------------------
-- Layout and text processing helpers
---------------------------------------------------------------------------

local function layoutMatrixMultiply(left, right)
    return {
        a = left.a * right.a + left.c * right.b,
        b = left.b * right.a + left.d * right.b,
        c = left.a * right.c + left.c * right.d,
        d = left.b * right.c + left.d * right.d,
        tx = left.a * right.tx + left.c * right.ty + left.tx,
        ty = left.b * right.tx + left.d * right.ty + left.ty,
    }
end

local function layoutTranslation(x, y)
    return { a = 1.0, b = 0.0, c = 0.0, d = 1.0, tx = x, ty = y }
end

local function layoutRotation(degrees)
    local radians = degrees * (math.pi / 180.0)
    local cosine = math.cos(radians)
    local sine = math.sin(radians)
    return { a = cosine, b = sine, c = -sine, d = cosine, tx = 0.0, ty = 0.0 }
end

---The matrix that moves by (moveX, moveY), then turns by degrees and scales by (scaleX, scaleY) about a pivot measured
---from where the move leads. It equals the move, the move to the pivot, the rotation, the scale and the move back from
---the pivot multiplied one by one, without building a table for each of them.
---@param moveX number
---@param moveY number
---@param pivotX number
---@param pivotY number
---@param degrees number
---@param scaleX number
---@param scaleY number
---@return table matrix
local function layoutPivotedMatrix(moveX, moveY, pivotX, pivotY, degrees, scaleX, scaleY)
    local radians = degrees * (math.pi / 180.0)
    local cosine = math.cos(radians)
    local sine = math.sin(radians)
    local a = cosine * scaleX
    local b = sine * scaleX
    local c = -sine * scaleY
    local d = cosine * scaleY
    return {
        a = a,
        b = b,
        c = c,
        d = d,
        tx = a * -pivotX + c * -pivotY + (pivotX + moveX),
        ty = b * -pivotX + d * -pivotY + (pivotY + moveY),
    }
end

local function layoutMapPoint(matrix, x, y)
    return matrix.a * x + matrix.c * y + matrix.tx,
        matrix.b * x + matrix.d * y + matrix.ty
end

local function layoutMapVector(matrix, x, y)
    return matrix.a * x + matrix.c * y,
        matrix.b * x + matrix.d * y
end

-- A parent whose scale times stretch is 0 or tiny on an axis maps what hangs from it onto a line or a point, and
-- inverting it would fail or send an offset toward infinity. Once the smallest singular value of such a map is below
-- kCollapseSingularValue, the helpers take the damped least squares solution (M^T M + mu I)^-1 M^T r with
-- mu = kCollapseDamping instead of M^-1 r: it reaches the nearest point the map can reach, stays finite, and changes
-- smoothly as a stretch passes through 0 from one sign to the other. Above the threshold the inverse is exact; at the
-- threshold the two differ by mu / sigma^2 = 1e-6 of the distance (2e-3 px over 2000 px).
local kCollapseDamping = 0.000000000001
local kCollapseSingularValue = 0.001
local kCollapseSingularSquare = kCollapseSingularValue * kCollapseSingularValue
local kCollapseSingularFourth = kCollapseSingularSquare * kCollapseSingularSquare

---Whether a 2D map is collapsed: the smallest singular value of its linear part is below t = kCollapseSingularValue.
---Both squared singular values s^2 are at least t^2 exactly when the roots s^2 - t^2 of the characteristic polynomial of
---M^T M - t^2 I are, which by Descartes' rule of signs is when their sum |M|^2 - 2 t^2 is positive and their product
---det^2 - |M|^2 t^2 + t^4 is not negative. The test needs no square root, so placing an item stays within the
---instructions it had before collapsed maps were solved.
---@param determinant number determinant of the linear part
---@param squares number sum of the squares of the linear part's entries
---@return boolean
local function layoutIsCollapsed(determinant, squares)
    return not (squares > 2.0 * kCollapseSingularSquare
        and determinant * determinant - squares * kCollapseSingularSquare + kCollapseSingularFourth >= 0.0)
end

---The damped least squares solution v of M v = (x, y) for the linear part M of a 2D map:
---(det adj(M) + mu M^T) (x, y) / (det^2 + mu |M|^2 + mu^2), which is (M^T M + mu I)^-1 M^T (x, y) written with the
---determinant taken from M itself, so a map collapsed to nothing gives 0 rather than a cancellation.
---@return number, number
local function layoutDampedMapVector(matrix, x, y)
    local a, b, c, d = matrix.a, matrix.b, matrix.c, matrix.d
    local determinant = a * d - b * c
    local squares = a * a + b * b + c * c + d * d
    local denominator = determinant * determinant + kCollapseDamping * squares + kCollapseDamping * kCollapseDamping
    return (determinant * (d * x - c * y) + kCollapseDamping * (a * x + b * y)) / denominator,
        (determinant * (-b * x + a * y) + kCollapseDamping * (c * x + d * y)) / denominator
end

---The vector the linear part of a 2D map takes to (x, y); for a collapsed map, the damped least squares solution.
---@return number, number
local function layoutSolveVector(matrix, x, y)
    local a, b, c, d = matrix.a, matrix.b, matrix.c, matrix.d
    local determinant = a * d - b * c
    local solvedX, solvedY
    if layoutIsCollapsed(determinant, a * a + b * b + c * c + d * d) then
        solvedX, solvedY = layoutDampedMapVector(matrix, x, y)
    else
        solvedX, solvedY = (d * x - c * y) / determinant, (-b * x + a * y) / determinant
    end
    return solvedX, solvedY
end

---The point a 2D map takes to (x, y). For a collapsed map, the damped least squares solution measured from a known
---point (nearX, nearY), usually where the element itself is: the answer for that point's own image is that point.
---@return number, number
local function layoutSolvePointNear(matrix, x, y, nearX, nearY)
    local a, b, c, d = matrix.a, matrix.b, matrix.c, matrix.d
    local determinant = a * d - b * c
    local solvedX, solvedY
    if layoutIsCollapsed(determinant, a * a + b * b + c * c + d * d) then
        local mappedX, mappedY = layoutMapPoint(matrix, nearX, nearY)
        local moveX, moveY = layoutDampedMapVector(matrix, x - mappedX, y - mappedY)
        solvedX, solvedY = nearX + moveX, nearY + moveY
    else
        local fromX, fromY = x - matrix.tx, y - matrix.ty
        solvedX, solvedY = (d * fromX - c * fromY) / determinant, (-b * fromX + a * fromY) / determinant
    end
    return solvedX, solvedY
end

---value / divisor for one axis of a scale: exact while |divisor| is at least kCollapseSingularValue, damped below it,
---so a scale of 0 gives 0 and one passing through 0 gives a value that passes through 0 with it.
---@param value number
---@param divisor number
---@return number
local function layoutDampedQuotient(value, divisor)
    local quotient
    if math.abs(divisor) >= kCollapseSingularValue then
        quotient = value / divisor
    else
        quotient = value * divisor / (divisor * divisor + kCollapseDamping)
    end
    return quotient
end

local function layoutNormalizedPoint(ctx, x, y)
    local canvas = ctx.canvas
    return (x - 0.5) * canvas.width,
        -(y - 0.5) * canvas.height
end

local function layoutGlobalMatrix(ctx)
    local global = ctx.global
    local canvas = ctx.canvas
    local canvasWidth = canvas.width
    local canvasHeight = canvas.height
    local scale = global.scale
    return layoutPivotedMatrix(
        global.position_x * canvasWidth, (1.0 - global.position_y) * canvasHeight,
        (global.pivot_x - 0.5) * canvasWidth, -(global.pivot_y - 0.5) * canvasHeight,
        global.rotation, scale * global.stretch_x, scale * global.stretch_y)
end

---A shape is an element of ctx.shapes: it has no geometry and the Global does not reach it.
local function layoutIsShape(ctx, item)
    return type(item) == "table" and ctx.shapes ~= nil and type(item.index) == "number"
        and ctx.shapes[item.index] == item
end

---The Global at rest, which is the one a shape sits under: only the move to the canvas center remains.
local function layoutRestingGlobalMatrix(ctx)
    return layoutTranslation(0.5 * ctx.canvas.width, 0.5 * ctx.canvas.height)
end

---The character's own 2D transform about the given point, in the pixel space around the canvas center.
local function layoutCharacterMatrixAbout(ctx, character, centerX, centerY)
    local canvas = ctx.canvas
    local canvasWidth = canvas.width
    local canvasHeight = canvas.height
    local scale = character.scale
    return layoutPivotedMatrix(
        (character.offset_x - 0.5) * canvasWidth, -(character.offset_y - 0.5) * canvasHeight,
        centerX + (character.pivot_x - 0.5) * canvasWidth, centerY + -(character.pivot_y - 0.5) * canvasHeight,
        character.rotation, scale * character.stretch_x, scale * character.stretch_y)
end

local function layoutCharacterMatrix(ctx, character)
    local geometry = character.geometry
    local centerX, centerY =
        layoutNormalizedPoint(ctx, geometry.bounds_center_x, geometry.bounds_center_y)
    return layoutCharacterMatrixAbout(ctx, character, centerX, centerY)
end

---A character or part's natural ink box in the pixel space its own matrix maps from: a part's box around the part's
---natural center (layoutPartMatrixUnder), a character's box where it lies on the canvas at rest (layoutCharacterMatrix).
---@param ctx table
---@param item table character or part
---@return number centerX
---@return number centerY
---@return number width
---@return number height
local function layoutItemNaturalBox(ctx, item)
    local canvas = ctx.canvas
    local geometry = item.geometry
    local centerX, centerY
    if item.character_index ~= nil then
        centerX = (geometry.bounds_center_x - geometry.canvas_center_x) * canvas.width
        centerY = -(geometry.bounds_center_y - geometry.canvas_center_y) * canvas.height
    else
        centerX, centerY = layoutNormalizedPoint(ctx, geometry.bounds_center_x, geometry.bounds_center_y)
    end
    return centerX, centerY, geometry.bounds_width * canvas.width, geometry.bounds_height * canvas.height
end

local layoutShapeMatrix

---The matrix a shape's own transform is applied under: its parent's matrix, or the Global at rest.
local function layoutShapeParentMatrix(ctx, shape)
    local parent = shape.parent
    if parent ~= nil and parent > 0 then
        return layoutShapeMatrix(ctx, ctx.shapes[parent])
    end
    return layoutRestingGlobalMatrix(ctx)
end

---A shape turns and scales about its position, so its natural center is the origin.
local function layoutShapeMatrixUnder(ctx, shape, parentMatrix)
    return layoutMatrixMultiply(parentMatrix, layoutCharacterMatrixAbout(ctx, shape, 0.0, 0.0))
end

layoutShapeMatrix = function(ctx, shape)
    return layoutShapeMatrixUnder(ctx, shape, layoutShapeParentMatrix(ctx, shape))
end

local function layoutPartMatrix(ctx, part)
    local canvas = ctx.canvas
    local canvasWidth = canvas.width
    local canvasHeight = canvas.height
    local scale = part.scale
    return layoutPivotedMatrix(
        (part.offset_x - 0.5) * canvasWidth, -(part.offset_y - 0.5) * canvasHeight,
        (part.pivot_x - 0.5) * canvasWidth, -(part.pivot_y - 0.5) * canvasHeight,
        part.rotation, scale * part.stretch_x, scale * part.stretch_y)
end

local function layoutFullCharacterMatrix(ctx, character)
    return layoutMatrixMultiply(layoutGlobalMatrix(ctx), layoutCharacterMatrix(ctx, character))
end

---A part turns and scales about its natural center, under the full matrix of the character it belongs to.
local function layoutPartMatrixUnder(ctx, part, characterMatrix)
    local geometry = part.geometry
    local naturalX, naturalY = layoutNormalizedPoint(ctx, geometry.canvas_center_x, geometry.canvas_center_y)
    local matrix = layoutMatrixMultiply(characterMatrix, layoutTranslation(naturalX, naturalY))
    return layoutMatrixMultiply(matrix, layoutPartMatrix(ctx, part))
end

local function layoutPartOwner(ctx, part)
    local character = ctx.chars[part.character_index]
    assert(character ~= nil, "part.character_index does not identify an active character")
    return character
end

local function layoutFullPartMatrix(ctx, part)
    return layoutPartMatrixUnder(ctx, part, layoutFullCharacterMatrix(ctx, layoutPartOwner(ctx, part)))
end

---A character or part's own 2D matrix in the space its parent maps from, and the point of its own space that it is
---placed by: a part's natural center (its own origin), a character's natural ink-bounds center.
---@return table matrix
---@return number pointX
---@return number pointY
local function layoutOwnMatrixOf(ctx, item)
    local matrix, pointX, pointY
    if item.character_index ~= nil then
        matrix = layoutPartMatrixUnder(ctx, item, layoutTranslation(0.0, 0.0))
        pointX, pointY = 0.0, 0.0
    else
        matrix = layoutCharacterMatrix(ctx, item)
        pointX, pointY = layoutNormalizedPoint(ctx, item.geometry.bounds_center_x, item.geometry.bounds_center_y)
    end
    return matrix, pointX, pointY
end

---------------------------------------------------------------------------
-- Filtered iteration over shaped characters and parts
---------------------------------------------------------------------------

---Collects the indices that pass the option filters, in host order.
---@param ctx table
---@param options table already defaulted by eachIterator
---@param isPart boolean
---@return integer[]
local function eachCollectIndices(ctx, options, isPart)
    local container = isPart and ctx.parts or ctx.chars
    local containerCount = isPart and ctx.part_count or ctx.char_count
    local firstIndex = math.max(math.floor(options.from or 1), 1)
    local lastIndex = math.min(math.floor(options.to or containerCount), containerCount)
    local lineFilter = options.line
    local firstCharFilter = options.from_char
    local lastCharFilter = options.to_char

    local selected = {}
    for index = firstIndex, lastIndex do
        local item = container[index]
        local accepted = true
        if lineFilter ~= nil and item.line_index ~= lineFilter then
            accepted = false
        end
        if accepted and isPart and (firstCharFilter ~= nil or lastCharFilter ~= nil) then
            local characterIndex = item.character_index
            if firstCharFilter ~= nil and characterIndex < firstCharFilter then
                accepted = false
            elseif lastCharFilter ~= nil and characterIndex > lastCharFilter then
                accepted = false
            end
        end
        if accepted then
            selected[#selected + 1] = index
        end
    end
    return selected
end

---Builds the rank lookup used to map an ordinal onto a progress value.
---Only the 'random' pattern needs a materialised table; the closed-form
---patterns are resolved per element by eachProgressAt.
---@param pattern string
---@param count integer
---@param seed integer|nil
---@return integer[]|nil
local function eachRandomRanks(pattern, count, seed)
    local ranks = nil
    if pattern == "random" then
        ranks = shuffledRanks(seed or 0, count)
    end
    return ranks
end

---Normalised position of one ordinal under the requested order pattern.
---@param pattern string
---@param ordinal integer
---@param count integer
---@param ranks number[]|nil non-nil whenever pattern is 'random'
---@return number
local function eachProgressAt(pattern, ordinal, count, ranks)
    local result = 0.0
    if pattern == "desc" then
        result = mt.distribute(count - ordinal + 1, count)
    elseif pattern == "center" then
        -- Distance from the midpoint, normalised so the outermost element
        -- always reaches 1.0 for both odd and even counts.
        local center = (count + 1) / 2.0
        local maximumDistance = center - 1.0
        if maximumDistance > 0.0 then
            result = mt.saturate(math.abs(ordinal - center) / maximumDistance)
        end
    elseif pattern == "random" and ranks ~= nil then
        result = mt.distribute(ranks[ordinal], count)
    else
        result = mt.distribute(ordinal, count)
    end
    return result
end

---@class MtEachInfo
---@field progress number normalised position in [0, 1] following the order pattern
---@field n integer one-based counter within the filtered set
---@field count integer number of elements in the filtered set (at least 1)
---@field first boolean true on the first iteration
---@field last boolean true on the last iteration
---@field char table|nil each_part only: the character owning this part
---@field char_index integer|nil each_part only: index of the owning character
---@field index_in_char integer|nil each_part only: position within the owning character

---Shared iterator factory behind mt.each_char and mt.each_part.
---@param ctx table
---@param options table|nil
---@param isPart boolean
---@return function
local function eachIterator(ctx, options, isPart)
    local resolvedOptions = options or {}
    local container = isPart and ctx.parts or ctx.chars
    local selected = eachCollectIndices(ctx, resolvedOptions, isPart)
    local selectedCount = #selected
    local pattern = resolvedOptions.order or "asc"
    local ranks = eachRandomRanks(pattern, selectedCount, resolvedOptions.seed)

    -- One info table is reused across the whole loop: callers that need to
    -- keep values beyond the current iteration must copy them out. It is only
    -- ever handed out alongside an element, so count is always at least 1 by
    -- the time a caller can read it.
    local info = {
        progress = 0.0,
        n = 0,
        count = selectedCount,
        first = false,
        last = false,
    }

    local ordinal = 0
    return function()
        ordinal = ordinal + 1
        local index = selected[ordinal]
        local resultIndex = nil
        local resultItem = nil
        local resultInfo = nil
        if index ~= nil then
            local item = container[index]
            info.progress = eachProgressAt(pattern, ordinal, selectedCount, ranks)
            info.n = ordinal
            info.first = ordinal == 1
            info.last = ordinal == selectedCount
            if isPart then
                local characterIndex = item.character_index
                info.char_index = characterIndex
                info.char = ctx.chars[characterIndex]
                info.index_in_char = item.index_in_character
            end
            resultIndex = index
            resultItem = item
            resultInfo = info
        end
        return resultIndex, resultItem, resultInfo
    end
end

---@class (exact) MtEachCharOptions
---@field from number|nil first character index to visit, floored (default 1)
---@field to number|nil last character index to visit, floored (default ctx.char_count)
---@field line number|nil restrict to characters on this line_index
---@field order "asc"|"desc"|"center"|"random"|nil drives info.progress; "asc" when omitted
---@field seed integer|nil seed for the 'random' order pattern

---Iterates shaped characters, yielding the host index, the character and a
---reusable info table. The index always addresses ctx.chars, so filtered
---loops stay compatible with the mt.layout helpers.
---@param ctx table OnLayout context
---@param options MtEachCharOptions|nil
---@return function iterator yielding index, character, MtEachInfo
function mt.each_char(ctx, options)
    assert(ctx and ctx.chars and type(ctx.char_count) == "number",
        "each_char requires an OnLayout context")
    return eachIterator(ctx, options, false)
end

---@class (exact) MtEachPartOptions
---@field from number|nil first part index to visit, floored (default 1)
---@field to number|nil last part index to visit, floored (default ctx.part_count)
---@field from_char number|nil skip parts whose owning character index is below this
---@field to_char number|nil skip parts whose owning character index is above this
---@field line number|nil restrict to parts on this line_index
---@field order "asc"|"desc"|"center"|"random"|nil drives info.progress; "asc" when omitted
---@field seed integer|nil seed for the 'random' order pattern

---Iterates shaped parts, yielding the host index, the part and a reusable
---info table that also resolves the owning character. Progress runs across
---the whole filtered set: it does not restart on character boundaries.
---@param ctx table OnLayout context
---@param options MtEachPartOptions|nil
---@return function iterator yielding index, part, MtEachInfo
function mt.each_part(ctx, options)
    assert(ctx and ctx.parts and type(ctx.part_count) == "number",
        "each_part requires an OnLayout context")
    return eachIterator(ctx, options, true)
end

---@class MtLayoutLineGroup
---@field line_index integer shaped line index
---@field item_count integer number of characters in this line or vertical column
---@field items table[] characters in reading order within this line or vertical column

---Groups shaped characters by line_index while preserving the host reading order.
---In vertical writing, each returned line represents one column.
---@param ctx table OnLayout context
---@return MtLayoutLineGroup[]
function mt.layout.group_by_line(ctx)
    assert(ctx and ctx.chars and type(ctx.char_count) == "number",
        "group_by_line requires an OnLayout context")

    local groups = {}
    local groupsByLineIndex = {}
    for characterIndex = 1, ctx.char_count do
        local character = ctx.chars[characterIndex]
        local lineIndex = character.line_index
        assert(type(lineIndex) == "number", "group_by_line requires character line_index values")

        local group = groupsByLineIndex[lineIndex]
        if group == nil then
            group = {
                line_index = lineIndex,
                item_count = 0,
                items = {},
            }
            groups[#groups + 1] = group
            groupsByLineIndex[lineIndex] = group
        end

        group.items[#group.items + 1] = character
        group.item_count = #group.items
    end
    return groups
end

---@param geometry table
---@param baseCenterX number
---@param baseCenterY number
---@param anchor string
---@param character boolean
---@return number, number
local function layoutResolvePivotAnchor2D(geometry, baseCenterX, baseCenterY, anchor, character)
    local targetX = geometry.bounds_center_x
    local targetY = geometry.bounds_center_y
    local halfWidth = geometry.bounds_width * 0.5
    local halfHeight = geometry.bounds_height * 0.5

    if anchor == "top" then
        targetY = targetY + halfHeight
    elseif anchor == "bottom" then
        targetY = targetY - halfHeight
    elseif anchor == "left" then
        targetX = targetX - halfWidth
    elseif anchor == "right" then
        targetX = targetX + halfWidth
    elseif anchor == "top_left" then
        targetX = targetX - halfWidth
        targetY = targetY + halfHeight
    elseif anchor == "top_right" then
        targetX = targetX + halfWidth
        targetY = targetY + halfHeight
    elseif anchor == "bottom_left" then
        targetX = targetX - halfWidth
        targetY = targetY - halfHeight
    elseif anchor == "bottom_right" then
        targetX = targetX + halfWidth
        targetY = targetY - halfHeight
    elseif anchor == "baseline_left" and character then
        targetX = targetX - halfWidth
        targetY = geometry.canvas_origin_y
    elseif anchor == "baseline" and character then
        targetY = geometry.canvas_origin_y
    elseif anchor == "baseline_right" and character then
        targetX = targetX + halfWidth
        targetY = geometry.canvas_origin_y
    elseif anchor == "typesetting_origin" and character then
        targetX = geometry.canvas_origin_x
        targetY = geometry.canvas_origin_y
    elseif anchor == "vertical_start" and character then
        targetX = geometry.vertical_origin_x
        targetY = geometry.vertical_origin_y
    elseif anchor == "vertical_center" and character then
        targetX = geometry.vertical_origin_x
        targetY = geometry.vertical_origin_y + geometry.advance_y * 0.5
    elseif anchor == "vertical_end" and character then
        targetX = geometry.vertical_origin_x
        targetY = geometry.vertical_origin_y + geometry.advance_y
    elseif anchor ~= "center" then
        if anchor == "baseline_left"
            or anchor == "baseline"
            or anchor == "baseline_right"
            or anchor == "typesetting_origin"
            or anchor == "vertical_start"
            or anchor == "vertical_center"
            or anchor == "vertical_end" then
            error("pivot_at_2d: anchor '" .. anchor .. "' is only available for characters", 3)
        else
            error("pivot_at_2d: unknown anchor '" .. tostring(anchor) .. "'", 3)
        end
    end

    return 0.5 + targetX - baseCenterX, 0.5 + targetY - baseCenterY
end

---Sets a semantic 2D pivot on a character or part and compensates its offset
---so the current pre-3D pose does not move.
---@param ctx table OnLayout context
---@param item table character or part
---@param anchor "center"|"top"|"bottom"|"left"|"right"|"top_left"|"top_right"|"bottom_left"|"bottom_right"|"baseline_left"|"baseline"|"baseline_right"|"typesetting_origin"|"vertical_start"|"vertical_center"|"vertical_end" a bounds anchor, or (characters only) a baseline or writing-origin anchor
function mt.layout.pivot_at_2d(ctx, item, anchor)
    assert(ctx and ctx.canvas and ctx.chars, "pivot_at_2d requires an OnLayout context")
    assert(type(item) == "table" and item.geometry, "pivot_at_2d requires a character or part")
    assert(type(anchor) == "string", "pivot_at_2d anchor must be a string")
    assert(ctx.canvas.width > 0.0 and ctx.canvas.height > 0.0,
        "pivot_at_2d requires positive canvas dimensions")

    local isPart = item.character_index ~= nil
    local isCharacter = not isPart and item.part_start ~= nil
    assert(isCharacter or isPart, "pivot_at_2d requires a character or part")

    local baseCenterX = item.geometry.bounds_center_x
    local baseCenterY = item.geometry.bounds_center_y
    local matrixBefore
    if isPart then
        baseCenterX = item.geometry.canvas_center_x
        baseCenterY = item.geometry.canvas_center_y
        matrixBefore = layoutPartMatrix(ctx, item)
    else
        matrixBefore = layoutCharacterMatrix(ctx, item)
    end

    item.pivot_x, item.pivot_y =
        layoutResolvePivotAnchor2D(item.geometry, baseCenterX, baseCenterY, anchor, isCharacter)

    local matrixAfter
    if isPart then
        matrixAfter = layoutPartMatrix(ctx, item)
    else
        matrixAfter = layoutCharacterMatrix(ctx, item)
    end

    item.offset_x = item.offset_x + (matrixBefore.tx - matrixAfter.tx) / ctx.canvas.width
    item.offset_y = item.offset_y - (matrixBefore.ty - matrixAfter.ty) / ctx.canvas.height
end

local function layoutCharacterOrigin(character, writingMode)
    local geometry = character.geometry
    local x, y
    if writingMode == "vertical" then
        x = geometry.vertical_origin_x
        y = geometry.vertical_origin_y
    else
        x = geometry.canvas_origin_x
        y = geometry.canvas_origin_y
    end
    return x, y
end

---The character's own 2D transform with the magnitudes of its scale and stretch. A negative scale or stretch mirrors the
---character about its pivot without moving where it sits, so the places the reflow puts characters are found from this
---unmirrored transform.
local function layoutCharacterMatrixUnsigned(ctx, character)
    local geometry = character.geometry
    local canvas = ctx.canvas
    local centerX, centerY = layoutNormalizedPoint(ctx, geometry.bounds_center_x, geometry.bounds_center_y)
    local scale = character.scale
    return layoutPivotedMatrix(
        (character.offset_x - 0.5) * canvas.width, -(character.offset_y - 0.5) * canvas.height,
        centerX + (character.pivot_x - 0.5) * canvas.width, centerY + -(character.pivot_y - 0.5) * canvas.height,
        character.rotation, math.abs(scale * character.stretch_x), math.abs(scale * character.stretch_y))
end

local function layoutSetReflowPoint(ctx, character, naturalX, naturalY, targetX, targetY)
    local pointX, pointY = layoutNormalizedPoint(ctx, naturalX, naturalY)
    local targetPixelX, targetPixelY = layoutNormalizedPoint(ctx, targetX, targetY)
    local currentX, currentY = layoutMapPoint(layoutCharacterMatrixUnsigned(ctx, character), pointX, pointY)
    character.offset_x = character.offset_x + (targetPixelX - currentX) / ctx.canvas.width
    character.offset_y = character.offset_y - (targetPixelY - currentY) / ctx.canvas.height
end

local function layoutReflowRange(ctx, firstIndex, lastIndex, anchorIndex, gap, writingMode, selected)
    local anchor = ctx.chars[anchorIndex]
    local anchorOriginX, anchorOriginY = layoutCharacterOrigin(anchor, writingMode)
    local anchorPointX, anchorPointY = layoutNormalizedPoint(ctx, anchorOriginX, anchorOriginY)
    local anchorPenPixelX, anchorPenPixelY =
        layoutMapPoint(layoutCharacterMatrixUnsigned(ctx, anchor), anchorPointX, anchorPointY)
    local anchorPenX = 0.5 + anchorPenPixelX / ctx.canvas.width
    local anchorPenY = 0.5 - anchorPenPixelY / ctx.canvas.height

    local penX = anchorPenX
    local penY = anchorPenY
    for index = anchorIndex + 1, lastIndex do
        local previous = ctx.chars[index - 1]
        local current = ctx.chars[index]
        local previousOriginX, previousOriginY = layoutCharacterOrigin(previous, writingMode)
        local currentOriginX, currentOriginY = layoutCharacterOrigin(current, writingMode)
        if writingMode == "vertical" then
            local naturalStep = currentOriginY - previousOriginY
            local shapedSpacing = naturalStep - previous.geometry.advance_y
            penY = penY
                + math.abs(previous.scale * previous.stretch_y) * previous.geometry.advance_y
                + shapedSpacing - gap
        else
            local naturalStep = currentOriginX - previousOriginX
            local shapedSpacing = naturalStep - previous.geometry.advance_x
            penX = penX
                + math.abs(previous.scale * previous.stretch_x) * previous.geometry.advance_x
                + shapedSpacing + gap
        end
        if selected == nil or selected[index] then
            layoutSetReflowPoint(ctx, current, currentOriginX, currentOriginY, penX, penY)
        end
    end

    penX = anchorPenX
    penY = anchorPenY
    for index = anchorIndex - 1, firstIndex, -1 do
        local current = ctx.chars[index]
        local nextCharacter = ctx.chars[index + 1]
        local currentOriginX, currentOriginY = layoutCharacterOrigin(current, writingMode)
        local nextOriginX, nextOriginY = layoutCharacterOrigin(nextCharacter, writingMode)
        if writingMode == "vertical" then
            local naturalStep = nextOriginY - currentOriginY
            local shapedSpacing = naturalStep - current.geometry.advance_y
            penY = penY
                - math.abs(current.scale * current.stretch_y) * current.geometry.advance_y
                - shapedSpacing + gap
        else
            local naturalStep = nextOriginX - currentOriginX
            local shapedSpacing = naturalStep - current.geometry.advance_x
            penX = penX
                - math.abs(current.scale * current.stretch_x) * current.geometry.advance_x
                - shapedSpacing - gap
        end
        if selected == nil or selected[index] then
            layoutSetReflowPoint(ctx, current, currentOriginX, currentOriginY, penX, penY)
        end
    end
end

---@class (exact) MtReflowOptions
---@field targets integer[]|nil strictly increasing character indices in one shaped line
---@field anchor integer|nil character index that stays in place
---@field mode "horizontal"|"vertical"|nil the writing mode; the text's own when omitted

---Reflows characters from exact shaped horizontal/vertical origins.
---Targets must be strictly increasing and contained in one shaped line.
---Non-target characters between targets contribute their scaled advances but
---are not moved.
---@param ctx table
---@param gap number|nil additional canvas-width/height-normalized advance gap
---@param config MtReflowOptions|nil
---@deprecated Use mt.layout.flow_scaled.
function mt.layout.reflow(ctx, gap, config)
    assert(ctx and ctx.chars and ctx.char_count, "reflow requires an OnLayout context")
    if ctx.char_count <= 0 then
        return
    end

    local currentConfig = config or {}
    local writingMode = currentConfig.mode or (ctx.global.vertical and "vertical" or "horizontal")
    assert(writingMode == "horizontal" or writingMode == "vertical",
        "reflow config.mode must be 'horizontal' or 'vertical'")
    local extraGap = gap or 0.0
    local targets = currentConfig.targets

    if targets and #targets > 0 then
        local firstIndex = targets[1]
        local lastIndex = targets[#targets]
        assert(firstIndex >= 1 and lastIndex <= ctx.char_count, "reflow target index is out of range")
        local lineIndex = ctx.chars[firstIndex].line_index
        local selected = {}
        local previousTargetIndex = 0
        for _, targetIndex in ipairs(targets) do
            assert(targetIndex >= 1 and targetIndex <= ctx.char_count,
                "reflow target index is out of range")
            assert(targetIndex > previousTargetIndex,
                "reflow targets must be strictly increasing without duplicates")
            assert(ctx.chars[targetIndex].line_index == lineIndex,
                "reflow targets must belong to one shaped line")
            selected[targetIndex] = true
            previousTargetIndex = targetIndex
        end
        local anchorIndex = currentConfig.anchor or firstIndex
        assert(selected[anchorIndex], "reflow anchor must be one of targets")
        layoutReflowRange(ctx, firstIndex, lastIndex, anchorIndex, extraGap, writingMode, selected)
    else
        if currentConfig.anchor ~= nil then
            assert(currentConfig.anchor >= 1 and currentConfig.anchor <= ctx.char_count,
                "reflow anchor index is out of range")
        end
        local firstIndex = 1
        while firstIndex <= ctx.char_count do
            local lineIndex = ctx.chars[firstIndex].line_index
            local lastIndex = firstIndex
            while lastIndex < ctx.char_count
                and ctx.chars[lastIndex + 1].line_index == lineIndex do
                lastIndex = lastIndex + 1
            end
            local anchorIndex = firstIndex
            if currentConfig.anchor ~= nil
                and currentConfig.anchor >= firstIndex
                and currentConfig.anchor <= lastIndex then
                anchorIndex = currentConfig.anchor
            end
            layoutReflowRange(ctx, firstIndex, lastIndex, anchorIndex, extraGap, writingMode, nil)
            firstIndex = lastIndex + 1
        end
    end
end

---The anchor a line of flow_scaled takes when the script names none: the end the host aligned the line to.
---@param ctx table OnLayout context
---@param vertical boolean
---@return string anchor "start", "center" or "end"
local function flowScaledDefaultAnchor(ctx, vertical)
    local result = "start"
    if vertical then
        local alignment = ctx.global.v_align
        if alignment == "center" or alignment == "baseline" then
            result = "center"
        elseif alignment == "bottom" then
            result = "end"
        end
    else
        local alignment = ctx.global.h_align
        if alignment == "center" then
            result = "center"
        elseif alignment == "right" then
            result = "end"
        end
    end
    return result
end

local flowScaledTurn

---The values flow_scaled reads from one character, in normalized canvas coordinates with Y up. The flow axis is the
---one the line advances along (X across, Y down a column), the cross axis the other one. The pivot is where the
---character's scale, rotation and mirroring are centered. `size` is the signed length the character takes along the
---flow, and `natural` where the start of that length sits while the call adds nothing to the offset.
local function flowScaledMeasure(ctx, character, vertical, rotationMode)
    local geometry = character.geometry
    local scale = character.scale
    local pivotX = geometry.bounds_center_x + (character.pivot_x - 0.5)
    local pivotY = geometry.bounds_center_y + (character.pivot_y - 0.5)
    local scaleX = math.abs(scale * character.stretch_x)
    local scaleY = math.abs(scale * character.stretch_y)
    local result
    if vertical then
        result = {
            origin = geometry.vertical_origin_y, advance = geometry.advance_y, pivot = pivotY, scale = scaleY,
            crossOrigin = geometry.vertical_origin_x, crossPivot = pivotX, crossScale = scaleX,
        }
    else
        result = {
            origin = geometry.canvas_origin_x, advance = geometry.advance_x, pivot = pivotX, scale = scaleX,
            crossOrigin = geometry.canvas_origin_y, crossPivot = pivotY, crossScale = scaleY,
        }
    end
    -- The unrotated, unmirrored character takes its scaled advance, its origin at the start.
    result.size = result.scale * result.advance
    result.natural = result.pivot + result.scale * (result.origin - result.pivot)

    -- A character with an outline, turned: its bounding box turned about the pivot without mirroring, the space before
    -- and after it in its advance scaled but not turned. A blank has no outline, and takes its scaled advance.
    if rotationMode ~= "ignore" and character.part_count ~= 0 then
        local width = ctx.canvas.width
        local height = ctx.canvas.height
        local turnXX, turnXY, turnYX, turnYY = flowScaledTurn(ctx, character, rotationMode)
        -- Pixels with Y down, as the host composes a character.
        local mapXX, mapXY = turnXX * scaleX, turnXY * scaleY
        local mapYX, mapYY = turnYX * scaleX, turnYY * scaleY
        local fromPivotX = (geometry.bounds_center_x - pivotX) * width
        local fromPivotY = -(geometry.bounds_center_y - pivotY) * height
        local halfWidth = geometry.bounds_width * width * 0.5
        local halfHeight = geometry.bounds_height * height * 0.5
        local boxStart, boxLength, before, after
        if vertical then
            local turnedCenter = pivotY - (mapYX * fromPivotX + mapYY * fromPivotY) / height
            local halfLength = (math.abs(mapYX) * halfWidth + math.abs(mapYY) * halfHeight) / height
            boxStart = turnedCenter + halfLength
            boxLength = 2.0 * halfLength
            before = geometry.vertical_origin_y - (geometry.bounds_center_y + geometry.bounds_height * 0.5)
            after = (geometry.bounds_center_y - geometry.bounds_height * 0.5)
                - (geometry.vertical_origin_y + geometry.advance_y)
            result.size = -math.max(0.0, boxLength + scaleY * (before + after))
            result.natural = boxStart + scaleY * before
        else
            local turnedCenter = pivotX + (mapXX * fromPivotX + mapXY * fromPivotY) / width
            local halfLength = (math.abs(mapXX) * halfWidth + math.abs(mapXY) * halfHeight) / width
            boxStart = turnedCenter - halfLength
            boxLength = 2.0 * halfLength
            before = (geometry.bounds_center_x - geometry.bounds_width * 0.5) - geometry.canvas_origin_x
            after = (geometry.canvas_origin_x + geometry.advance_x)
                - (geometry.bounds_center_x + geometry.bounds_width * 0.5)
            result.size = math.max(0.0, boxLength + scaleX * (before + after))
            result.natural = boxStart - scaleX * before
        end
    end
    return result
end

---Moves the targets of one line, the characters firstIndex to lastIndex, by what their scales changed.
local function flowScaledLine(ctx, firstIndex, lastIndex, selected, anchor, line)
    local vertical = line.vertical
    local measures = {}
    for index = firstIndex, lastIndex do
        measures[index] = flowScaledMeasure(ctx, ctx.chars[index], vertical, line.rotationMode)
    end

    -- Slot starts relative to the first one: each character takes its size, and the spacing the host shaped between
    -- it and the next one (kerning, tracking, margins) stays as it is.
    local slots = { [firstIndex] = 0.0 }
    for index = firstIndex, lastIndex - 1 do
        local current = measures[index]
        local shapedSpacing = measures[index + 1].origin - current.origin - current.advance
        slots[index + 1] = slots[index] + current.size + shapedSpacing + line.flowGap
    end
    local last = measures[lastIndex]
    local naturalStart = measures[firstIndex].origin
    local naturalEnd = last.origin + last.advance
    local scaledEnd = slots[lastIndex] + last.size

    local shift = naturalStart
    if type(anchor) == "number" then
        shift = measures[anchor].natural - slots[anchor]
    elseif anchor == "end" then
        shift = naturalEnd - scaledEnd
    elseif anchor == "center" then
        shift = (naturalStart + naturalEnd - scaledEnd) * 0.5
    end

    for index = firstIndex, lastIndex do
        if selected[index] then
            local measure = measures[index]
            local character = ctx.chars[index]
            local flowMove = shift + slots[index] - measure.natural
            local crossMove = 0.0
            if line.keepsBaseline then
                crossMove = (1.0 - measure.crossScale) * (measure.crossOrigin - measure.crossPivot)
            end
            if vertical then
                character.offset_x = character.offset_x + crossMove
                character.offset_y = character.offset_y + flowMove
            else
                character.offset_x = character.offset_x + flowMove
                character.offset_y = character.offset_y + crossMove
            end
        end
    end
end

---@class (exact) MtFlowScaledOptions
---@field targets number[]|nil
---@field anchor "start"|"center"|"end"|integer|nil
---@field gap number|nil
---@field baseline boolean|nil
---@field rotation "ignore"|"2d"|"3d"|nil

---Moves characters by what their scales changed, so the line flows as if each character were set at its scaled size.
---Adds the move to `offset_x` and `offset_y`: offsets written before the call, and the Inspector's, are kept.
---Each character advances by its advance times |scale * stretch| plus the spacing the host shaped after it; a scaled
---character keeps its baseline (column axis in vertical text) unless `baseline` is false. Rotation and mirroring
---(a negative scale or stretch) happen about the pivot and move nothing, unless `rotation` is "2d" (the rotation) or
---"3d" (also the yaw and pitch the text is drawn with): then a character with an outline takes the length of its
---turned bounding box along the line plus the space before and after its box in its advance, scaled. Lines are handled
---one by one. Two calls on the same character add the move twice.
---@param ctx table OnLayout context
---@param options MtFlowScaledOptions|nil `{ targets = integer[], anchor = "start"|"center"|"end"|integer, gap = number, baseline = boolean, rotation = "ignore"|"2d"|"3d" }`
function mt.layout.flow_scaled(ctx, options)
    if type(ctx) ~= "table" or type(ctx.chars) ~= "table" or type(ctx.char_count) ~= "number"
        or type(ctx.canvas) ~= "table" or type(ctx.global) ~= "table" then
        error("mt.layout.flow_scaled requires an OnLayout context", 2)
    end
    if options ~= nil and type(options) ~= "table" then
        error("mt.layout.flow_scaled options must be a table", 2)
    end
    local currentOptions = options or {}
    local characterCount = ctx.char_count

    local selected = {}
    local targets = currentOptions.targets
    if targets == nil then
        for index = 1, characterCount do
            selected[index] = true
        end
    elseif type(targets) ~= "table" then
        error("mt.layout.flow_scaled options.targets must be a list of character indices", 2)
    else
        for position, index in ipairs(targets) do
            if type(index) ~= "number" or index ~= math.floor(index) or index < 1 or index > characterCount then
                error("mt.layout.flow_scaled options.targets[" .. position .. "] must be a character index from 1 to "
                    .. characterCount .. ", got " .. tostring(index), 2)
            end
            selected[math.tointeger(index)] = true
        end
    end

    local anchor = currentOptions.anchor
    if type(anchor) == "number" then
        if anchor ~= math.floor(anchor) or not selected[math.tointeger(anchor) or 0] then
            error("mt.layout.flow_scaled options.anchor must be the index of a target, got " .. tostring(anchor), 2)
        end
        anchor = math.tointeger(anchor)
    elseif anchor ~= nil and anchor ~= "start" and anchor ~= "center" and anchor ~= "end" then
        error("mt.layout.flow_scaled options.anchor must be \"start\", \"center\", \"end\" or the index of a target, got "
            .. tostring(anchor), 2)
    end

    local gap = currentOptions.gap
    if gap == nil then
        gap = 0.0
    end
    if type(gap) ~= "number" or gap ~= gap or gap == math.huge or gap == -math.huge then
        error("mt.layout.flow_scaled options.gap must be a finite number, got " .. tostring(gap), 2)
    end

    local keepsBaseline = currentOptions.baseline
    if keepsBaseline == nil then
        keepsBaseline = true
    elseif type(keepsBaseline) ~= "boolean" then
        error("mt.layout.flow_scaled options.baseline must be a boolean, got " .. tostring(keepsBaseline), 2)
    end

    local rotationMode = currentOptions.rotation
    if rotationMode == nil then
        rotationMode = "ignore"
    end
    if rotationMode ~= "ignore" and rotationMode ~= "2d" and rotationMode ~= "3d" then
        error("mt.layout.flow_scaled options.rotation must be \"ignore\", \"2d\" or \"3d\", got "
            .. tostring(rotationMode), 2)
    end

    local vertical = ctx.global.vertical == true
    -- The gap is in em; an em is a length of canvas height, and the flow runs down Y in vertical text.
    local flowGap = gap * ctx.font.em_size * ctx.canvas.height / ctx.canvas.width
    if vertical then
        flowGap = -gap * ctx.font.em_size
    end
    local defaultAnchor = flowScaledDefaultAnchor(ctx, vertical)
    local line = { vertical = vertical, flowGap = flowGap, keepsBaseline = keepsBaseline, rotationMode = rotationMode }

    local lineStart = 1
    while lineStart <= characterCount do
        local lineIndex = ctx.chars[lineStart].line_index
        local lineEnd = lineStart
        while lineEnd < characterCount and ctx.chars[lineEnd + 1].line_index == lineIndex do
            lineEnd = lineEnd + 1
        end
        local firstTarget, lastTarget = nil, nil
        for index = lineStart, lineEnd do
            if selected[index] then
                firstTarget = firstTarget or index
                lastTarget = index
            end
        end
        if firstTarget ~= nil then
            local lineAnchor = defaultAnchor
            if type(anchor) == "string" then
                lineAnchor = anchor
            elseif type(anchor) == "number" and anchor >= lineStart and anchor <= lineEnd then
                lineAnchor = anchor
            end
            flowScaledLine(ctx, firstTarget, lastTarget, selected, lineAnchor, line)
        end
        lineStart = lineEnd + 1
    end
end

---Calculates the exact current pre-3D canvas position (canvasX, canvasY)
---of a character or part anchor. All global/character/part 2D offset, pivot,
---rotation, scale, and stretch transforms are included.
---The position is in normalized Y-up canvas coordinates (0.0 to 1.0).
---@param ctx table
---@param item table character or part
---@return number canvasX
---@return number canvasY
function mt.layout.get_canvas_position_2d(ctx, item)
    assert(ctx and ctx.canvas and ctx.global, "get_canvas_position_2d requires an OnLayout context")
    local isShape = layoutIsShape(ctx, item)
    assert(isShape or (item and item.geometry), "get_canvas_position_2d requires a character, part or shape")
    local currentPixelX, currentPixelY

    if isShape then
        currentPixelX, currentPixelY = layoutMapPoint(layoutShapeMatrix(ctx, item), 0.0, 0.0)
    elseif item.character_index ~= nil then
        currentPixelX, currentPixelY = layoutMapPoint(layoutFullPartMatrix(ctx, item), 0.0, 0.0)
    else
        local naturalX, naturalY =
            layoutNormalizedPoint(ctx, item.geometry.bounds_center_x, item.geometry.bounds_center_y)
        currentPixelX, currentPixelY =
            layoutMapPoint(layoutFullCharacterMatrix(ctx, item), naturalX, naturalY)
    end

    local canvasX = currentPixelX / ctx.canvas.width
    local canvasY = 1.0 - (currentPixelY / ctx.canvas.height)
    return canvasX, canvasY
end

---Distance from a canvas point to the centre of a radial effect, corrected for
---the canvas aspect ratio so that a fixed distance describes a circle rather
---than an ellipse on a non-square canvas. Skipping that correction is the usual
---cause of ripples and shockwaves looking stretched on wide comps.
---@param ctx table
---@param canvasX number
---@param canvasY number
---@param centerX number|nil centre X, defaults to the canvas centre (0.5)
---@param centerY number|nil centre Y, defaults to the canvas centre (0.5)
---@return number distance in aspect-corrected canvas units
function mt.layout.radial_distance(ctx, canvasX, canvasY, centerX, centerY)
    assert(ctx and ctx.canvas, "radial_distance requires a context with canvas metrics")
    local originX = centerX or 0.5
    local originY = centerY or 0.5
    local deltaX = (canvasX - originX) * ctx.canvas.aspect_ratio
    local deltaY = canvasY - originY
    return math.sqrt(deltaX * deltaX + deltaY * deltaY)
end

---Calculates the offset_x and offset_y that place a character, part or shape anchor
---at a pre-3D canvas position (canvasX, canvasY). The position is reached exactly
---while every axis of the parent hierarchy scales by 1/1000 or more. A parent
---collapsed below that (scale times stretch 0 or tiny on an axis) can reach only
---a line or a point: the anchor then goes to the reachable point nearest the
---target, and the offset stays finite and changes smoothly as the stretch passes
---through 0. Does not mutate item properties.
---@param ctx table
---@param item table character or part
---@param canvasX number
---@param canvasY number
---@return number calcOffsetX
---@return number calcOffsetY
function mt.layout.canvas_to_offset_2d(ctx, item, canvasX, canvasY)
    assert(ctx and ctx.canvas and ctx.global, "canvas_to_offset_2d requires an OnLayout context")
    local isShape = layoutIsShape(ctx, item)
    assert(isShape or (item and item.geometry), "canvas_to_offset_2d requires a character, part or shape")
    local canvasWidth = ctx.canvas.width
    local canvasHeight = ctx.canvas.height
    local targetPixelX = canvasX * canvasWidth
    local targetPixelY = (1.0 - canvasY) * canvasHeight
    local currentPixelX, currentPixelY
    local parentMatrix

    if isShape then
        parentMatrix = layoutShapeParentMatrix(ctx, item)
        currentPixelX, currentPixelY = layoutMapPoint(layoutShapeMatrixUnder(ctx, item, parentMatrix), 0.0, 0.0)
    elseif item.character_index ~= nil then
        parentMatrix = layoutFullCharacterMatrix(ctx, layoutPartOwner(ctx, item))
        currentPixelX, currentPixelY = layoutMapPoint(layoutPartMatrixUnder(ctx, item, parentMatrix), 0.0, 0.0)
    else
        local geometry = item.geometry
        local naturalX, naturalY = layoutNormalizedPoint(ctx, geometry.bounds_center_x, geometry.bounds_center_y)
        parentMatrix = layoutGlobalMatrix(ctx)
        currentPixelX, currentPixelY = layoutMapPoint(
            layoutMatrixMultiply(parentMatrix, layoutCharacterMatrix(ctx, item)), naturalX, naturalY)
    end

    local correctionX, correctionY = layoutSolveVector(
        parentMatrix, targetPixelX - currentPixelX, targetPixelY - currentPixelY)
    local calcOffsetX = item.offset_x + correctionX / canvasWidth
    local calcOffsetY = item.offset_y - correctionY / canvasHeight
    return calcOffsetX, calcOffsetY
end

---Places a character, part or shape anchor at a pre-3D canvas position, as
---mt.layout.canvas_to_offset_2d finds it: exactly, or at the nearest reachable
---point below a collapsed parent. All global/character/part 2D offset, pivot,
---rotation, scale, and stretch transforms are included. The anchor is the
---character natural ink-bounds center or the part's local natural center.
---@param ctx table
---@param item table
---@param canvasX number
---@param canvasY number
---@return number offsetX
---@return number offsetY
function mt.layout.place_2d(ctx, item, canvasX, canvasY)
    local offsetX, offsetY = mt.layout.canvas_to_offset_2d(ctx, item, canvasX, canvasY)
    item.offset_x = offsetX
    item.offset_y = offsetY
    return offsetX, offsetY
end

---@class (exact) MtMatchPoseOptions
---@field position boolean|nil copy the position (default true)
---@field position_delta_x number|nil
---@field position_delta_y number|nil
---@field rotation boolean|nil copy the rotation (default true)
---@field rotation_offset number|nil
---@field size "none"|"copy"|"match_bounds"|nil how the size follows the source; "copy" when omitted
---@field size_scale_x number|nil
---@field size_scale_y number|nil
---@field depth boolean|nil copy the depth (default true)
---@field z_offset number|nil
---@field yaw_offset number|nil
---@field pitch_offset number|nil
---@field opacity boolean|nil copy the opacity (default false)
---@field opacity_scale number|nil

---Copies the current pose of one character or part to another compatible item.
---Position deltas are measured in untransformed ems and follow the source-local
---rotation, scale, stretch, and parent hierarchy. The position is found in the
---space of the parent both items share, so it follows any parent, one collapsed
---to nothing or mirrored included.
---@param ctx table OnLayout context
---@param destination table character or part to modify
---@param source table character or part to read
---@param options MtMatchPoseOptions|nil
function mt.layout.match_pose(ctx, destination, source, options)
    assert(ctx and ctx.canvas and ctx.font and ctx.global and ctx.chars and ctx.parts,
        "match_pose requires an OnLayout context")
    assert(type(ctx.font.em_size) == "number" and ctx.font.em_size > 0.0,
        "match_pose requires a positive ctx.font.em_size")
    assert(type(destination) == "table" and destination.geometry,
        "match_pose destination must be a character or part")
    assert(type(source) == "table" and source.geometry,
        "match_pose source must be a character or part")
    assert(destination ~= source, "match_pose destination and source must be different items")

    local destinationIsPart = destination.character_index ~= nil
    local sourceIsPart = source.character_index ~= nil
    local destinationIsCharacter = not destinationIsPart and destination.part_start ~= nil
    local sourceIsCharacter = not sourceIsPart and source.part_start ~= nil
    assert(destinationIsPart or destinationIsCharacter,
        "match_pose destination must be a character or part")
    assert(sourceIsPart or sourceIsCharacter, "match_pose source must be a character or part")
    assert(destinationIsPart == sourceIsPart,
        "match_pose destination and source must have the same item type")
    if destinationIsPart then
        assert(destination.character_index == source.character_index,
            "match_pose parts must belong to the same character")
    end

    local currentOptions = options or {}
    assert(type(currentOptions) == "table", "match_pose options must be a table or nil")
    local allowedOptions = {
        position = true,
        position_delta_x = true,
        position_delta_y = true,
        rotation = true,
        rotation_offset = true,
        size = true,
        size_scale_x = true,
        size_scale_y = true,
        depth = true,
        z_offset = true,
        yaw_offset = true,
        pitch_offset = true,
        opacity = true,
        opacity_scale = true,
    }
    for optionName in pairs(currentOptions) do
        assert(allowedOptions[optionName], "match_pose unknown option '" .. tostring(optionName) .. "'")
    end

    local function finiteOption(optionName, defaultValue)
        local value = currentOptions[optionName]
        if value == nil then
            value = defaultValue
        end
        assert(type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge,
            "match_pose " .. optionName .. " must be a finite number")
        return value
    end

    local function booleanOption(optionName, defaultValue)
        local value = currentOptions[optionName]
        if value == nil then
            value = defaultValue
        end
        assert(type(value) == "boolean", "match_pose " .. optionName .. " must be a boolean")
        return value
    end

    local copyPosition = booleanOption("position", true)
    local positionDeltaX = finiteOption("position_delta_x", 0.0)
    local positionDeltaY = finiteOption("position_delta_y", 0.0)
    local copyRotation = booleanOption("rotation", true)
    local rotationOffset = finiteOption("rotation_offset", 0.0)
    local sizeMode = currentOptions.size or "copy"
    assert(sizeMode == "none" or sizeMode == "copy" or sizeMode == "match_bounds",
        "match_pose size must be 'none', 'copy', or 'match_bounds'")
    -- Zero and negative scales pass on to the stretch, which takes them: zero collapses the axis and
    -- a negative value mirrors it. Nothing below divides by the destination stretch.
    local sizeScaleX = finiteOption("size_scale_x", 1.0)
    local sizeScaleY = finiteOption("size_scale_y", 1.0)
    local copyDepth = booleanOption("depth", true)
    local zOffset = finiteOption("z_offset", 0.0)
    local yawOffset = finiteOption("yaw_offset", 0.0)
    local pitchOffset = finiteOption("pitch_offset", 0.0)
    local copyOpacity = booleanOption("opacity", false)
    -- An overshooting easing carries the scale below zero on its way to zero. Hold it to zero
    -- before it meets the source opacity, which a script may have written negative.
    local opacityScale = math.max(0.0, finiteOption("opacity_scale", 1.0))

    if sizeMode == "copy" then
        destination.scale = source.scale
        destination.stretch_x = source.stretch_x * sizeScaleX
        destination.stretch_y = source.stretch_y * sizeScaleY
    elseif sizeMode == "match_bounds" then
        local kBoundsEpsilon = 0.000000000001
        local sourceWidth = source.geometry.bounds_width
        local sourceHeight = source.geometry.bounds_height
        local destinationWidth = destination.geometry.bounds_width
        local destinationHeight = destination.geometry.bounds_height
        local emHeight = ctx.font.em_size
        local emWidth = emHeight * ctx.canvas.height / ctx.canvas.width
        if math.abs(sourceWidth) <= kBoundsEpsilon then
            local horizontalAdvance = source.geometry.advance_x
            if not sourceIsPart and not ctx.global.vertical
                and math.abs(horizontalAdvance) > kBoundsEpsilon then
                sourceWidth = math.abs(horizontalAdvance)
            else
                sourceWidth = emWidth
            end
        end
        if math.abs(sourceHeight) <= kBoundsEpsilon then
            local verticalAdvance = source.geometry.advance_y
            if not sourceIsPart and ctx.global.vertical
                and math.abs(verticalAdvance) > kBoundsEpsilon then
                sourceHeight = math.abs(verticalAdvance)
            else
                sourceHeight = emHeight
            end
        end
        local destinationScale = destination.scale
        local destinationStretchX = destination.stretch_x
        local destinationStretchY = destination.stretch_y
        destination.scale = source.scale
        if math.abs(destinationWidth) > kBoundsEpsilon then
            destination.stretch_x = source.stretch_x * sourceWidth / destinationWidth * sizeScaleX
        elseif math.abs(destination.scale) > kBoundsEpsilon then
            destination.stretch_x = destinationScale * destinationStretchX / destination.scale
        else
            destination.stretch_x = destinationStretchX
        end
        if math.abs(destinationHeight) > kBoundsEpsilon then
            destination.stretch_y = source.stretch_y * sourceHeight / destinationHeight * sizeScaleY
        elseif math.abs(destination.scale) > kBoundsEpsilon then
            destination.stretch_y = destinationScale * destinationStretchY / destination.scale
        else
            destination.stretch_y = destinationStretchY
        end
    end
    if copyRotation then
        destination.rotation = source.rotation + rotationOffset
    end
    if copyDepth then
        destination.z = source.z + zOffset
        destination.yaw = source.yaw + yawOffset
        destination.pitch = source.pitch + pitchOffset
    end
    if copyOpacity then
        destination.opacity = mt.clamp(source.opacity * opacityScale, 0.0, 1.0)
    end
    if copyPosition then
        if sourceIsPart then
            assert(layoutPartOwner(ctx, source))
        end
        -- The parent maps the destination's offset as it maps the source's point, so the destination is moved in the
        -- parent's own space and the parent is never undone.
        local sourceMatrix, sourcePointX, sourcePointY = layoutOwnMatrixOf(ctx, source)
        local destinationMatrix, destinationPointX, destinationPointY = layoutOwnMatrixOf(ctx, destination)
        local emSizePixels = ctx.font.em_size * ctx.canvas.height
        local targetX, targetY = layoutMapPoint(sourceMatrix, sourcePointX, sourcePointY)
        local deltaPixelX, deltaPixelY = layoutMapVector(
            sourceMatrix,
            positionDeltaX * emSizePixels,
            -positionDeltaY * emSizePixels)
        local currentX, currentY = layoutMapPoint(destinationMatrix, destinationPointX, destinationPointY)
        destination.offset_x = destination.offset_x + (targetX + deltaPixelX - currentX) / ctx.canvas.width
        destination.offset_y = destination.offset_y - (targetY + deltaPixelY - currentY) / ctx.canvas.height
    end
end

---------------------------------------------------------------------------
-- Camera helpers: where an element of the canvas lands on the screen
---------------------------------------------------------------------------

-- A 3D affine matrix is a row-major list of 12 numbers: (x, y, z) maps to
-- (m[1]x + m[2]y + m[3]z + m[4], m[5]x + m[6]y + m[7]z + m[8], m[9]x + m[10]y + m[11]z + m[12]).
-- Space is canvas pixels with Y down and Z away from the viewer, as the host projects in.

---@param left number[]
---@param right number[]
---@return number[]
local function spaceMultiply(left, right)
    local result = {}
    for row = 0, 2 do
        local first = left[row * 4 + 1]
        local second = left[row * 4 + 2]
        local third = left[row * 4 + 3]
        result[row * 4 + 1] = first * right[1] + second * right[5] + third * right[9]
        result[row * 4 + 2] = first * right[2] + second * right[6] + third * right[10]
        result[row * 4 + 3] = first * right[3] + second * right[7] + third * right[11]
        result[row * 4 + 4] = first * right[4] + second * right[8] + third * right[12] + left[row * 4 + 4]
    end
    return result
end

---@return number[]
local function spaceTranslation(x, y, z)
    return { 1.0, 0.0, 0.0, x, 0.0, 1.0, 0.0, y, 0.0, 0.0, 1.0, z }
end

---The turn of a pose, in the order the host poses an element: in the plane (clockwise), then yaw, then pitch.
---@param rotationDegrees number
---@param yawDegrees number
---@param pitchDegrees number
---@return number[]
local function spacePoseRotation(rotationDegrees, yawDegrees, pitchDegrees)
    local turn = math.rad(rotationDegrees)
    local yaw = math.rad(yawDegrees)
    local pitch = math.rad(pitchDegrees)
    local turnCos, turnSin = math.cos(turn), math.sin(turn)
    local yawCos, yawSin = math.cos(yaw), math.sin(yaw)
    local pitchCos, pitchSin = math.cos(pitch), math.sin(pitch)
    local inPlane = { turnCos, -turnSin, 0.0, 0.0, turnSin, turnCos, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0 }
    local aroundY = { yawCos, 0.0, yawSin, 0.0, 0.0, 1.0, 0.0, 0.0, -yawSin, 0.0, yawCos, 0.0 }
    local aroundX = { 1.0, 0.0, 0.0, 0.0, 0.0, pitchCos, -pitchSin, 0.0, 0.0, pitchSin, pitchCos, 0.0 }
    return spaceMultiply(spaceMultiply(inPlane, aroundY), aroundX)
end

---The scale of a pose: the uniform scale reaches depth as it does the plane; the stretch stays in the plane.
---@return number[]
local function spacePoseScale(scale, stretchX, stretchY)
    return { scale * stretchX, 0.0, 0.0, 0.0, 0.0, scale * stretchY, 0.0, 0.0, 0.0, 0.0, scale, 0.0 }
end

---A pose as the host builds it: moved by `move`, turned and scaled about the pivot measured from `center`.
---@return number[]
local function spacePose(moveX, moveY, moveZ, centerX, centerY, pivotX, pivotY, rotationDegrees, yawDegrees,
                         pitchDegrees, scale, stretchX, stretchY)
    local turned = spaceMultiply(
        spacePoseRotation(rotationDegrees, yawDegrees, pitchDegrees),
        spacePoseScale(scale, stretchX, stretchY))
    return spaceMultiply(
        spaceMultiply(spaceTranslation(moveX + centerX + pivotX, moveY + centerY + pivotY, moveZ), turned),
        spaceTranslation(-pivotX - centerX, -pivotY - centerY, 0.0))
end

---@return number, number, number
local function spaceMapPoint(matrix, x, y, z)
    return matrix[1] * x + matrix[2] * y + matrix[3] * z + matrix[4],
        matrix[5] * x + matrix[6] * y + matrix[7] * z + matrix[8],
        matrix[9] * x + matrix[10] * y + matrix[11] * z + matrix[12]
end

---@return number, number, number
local function spaceMapVector(matrix, x, y, z)
    return matrix[1] * x + matrix[2] * y + matrix[3] * z,
        matrix[5] * x + matrix[6] * y + matrix[7] * z,
        matrix[9] * x + matrix[10] * y + matrix[11] * z
end

-- Callers check spaceIsCollapsed first, so a singular map reaching here is a bug in the caller.
---@param matrix number[]
---@return number[]
local function spaceInverse(matrix)
    local a, b, c = matrix[1], matrix[2], matrix[3]
    local d, e, f = matrix[5], matrix[6], matrix[7]
    local g, h, i = matrix[9], matrix[10], matrix[11]
    local determinant = a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g)
    assert(math.abs(determinant) > 0.000000000001,
        "2D layout transform is singular; scale and stretch products must be non-zero")
    local inverse = {
        (e * i - f * h) / determinant, (c * h - b * i) / determinant, (b * f - c * e) / determinant, 0.0,
        (f * g - d * i) / determinant, (a * i - c * g) / determinant, (c * d - a * f) / determinant, 0.0,
        (d * h - e * g) / determinant, (b * g - a * h) / determinant, (a * e - b * d) / determinant, 0.0,
    }
    local x, y, z = spaceMapVector(inverse, matrix[4], matrix[8], matrix[12])
    inverse[4], inverse[8], inverse[12] = -x, -y, -z
    return inverse
end

---The cofactors of a 3D map's linear part, row by row, and its determinant.
---@return number[] cofactors
---@return number determinant
local function spaceCofactors(matrix)
    local a, b, c = matrix[1], matrix[2], matrix[3]
    local d, e, f = matrix[5], matrix[6], matrix[7]
    local g, h, i = matrix[9], matrix[10], matrix[11]
    local cofactors = {
        e * i - f * h, f * g - d * i, d * h - e * g,
        c * h - b * i, a * i - c * g, b * g - a * h,
        b * f - c * e, c * d - a * f, a * e - b * d,
    }
    return cofactors, a * cofactors[1] + b * cofactors[2] + c * cofactors[3]
end

---@return number
local function spaceSumOfSquares(values)
    local sum = 0.0
    for _, value in ipairs(values) do
        sum = sum + value * value
    end
    return sum
end

---Whether a 3D map is collapsed, as layoutIsCollapsed for 2D: the smallest singular value of its linear part A is
---below t = kCollapseSingularValue. The squared singular values s^2 are at least t^2 exactly when the roots s^2 - t^2
---are not negative, which by Descartes' rule of signs is when their elementary symmetric sums are: |A|^2 - 3 t^2 and
---|cof|^2 - 2 t^2 |A|^2 + 3 t^4 positive, det^2 - t^2 |cof|^2 + t^4 |A|^2 - t^6 not negative (|cof|^2, the sum of the
---squared cofactors, is the sum of the products of two squared singular values). Every term comes from the entries,
---the cofactors and the determinant of A, never from A A^T - t^2 I, whose determinant would round to more than its
---value on a map with one long axis and one collapsed.
---@param matrix number[]
---@return boolean
local function spaceIsCollapsed(matrix)
    local cofactors, determinant = spaceCofactors(matrix)
    local cofactorSquares = spaceSumOfSquares(cofactors)
    local squares = spaceSumOfSquares({ matrix[1], matrix[2], matrix[3], matrix[5], matrix[6], matrix[7], matrix[9],
        matrix[10], matrix[11] })
    local threshold = kCollapseSingularSquare
    return not (squares - 3.0 * threshold > 0.0
        and cofactorSquares - 2.0 * threshold * squares + 3.0 * threshold * threshold > 0.0
        and determinant * determinant - threshold * cofactorSquares + threshold * threshold * squares
            - threshold * threshold * threshold >= 0.0)
end

---The damped least squares solution v of A v = (x, y, z) for the linear part A of a 3D map: the least squares
---solution of [A; sqrt(mu) I] v = [r; 0], which is (A^T A + mu I)^-1 A^T r. It is solved by a QR of the stacked 6x3
---matrix found by modified Gram-Schmidt, which never forms A^T A, the cofactors or the determinant: on a map of rank 1
---those are only rounding, and on a map with one long axis they grow with its powers. Each column of the stacked matrix
---keeps a part of at least sqrt(mu) that the others cannot take, so no diagonal of R is 0.
---@return number, number, number
local function spaceDampedMapVector(matrix, x, y, z)
    local root = math.sqrt(kCollapseDamping)
    local columns = {
        { matrix[1], matrix[5], matrix[9], root, 0.0, 0.0 },
        { matrix[2], matrix[6], matrix[10], 0.0, root, 0.0 },
        { matrix[3], matrix[7], matrix[11], 0.0, 0.0, root },
    }
    local function dot(left, right)
        local sum = 0.0
        for index = 1, 6 do
            sum = sum + left[index] * right[index]
        end
        return sum
    end
    local right = { x, y, z, 0.0, 0.0, 0.0 }
    local upper = { {}, {}, {} }
    local projected = {}
    for column = 1, 3 do
        local unit = columns[column]
        local length = math.sqrt(dot(unit, unit))
        for index = 1, 6 do
            unit[index] = unit[index] / length
        end
        upper[column][column] = length
        for later = column + 1, 3 do
            local along = dot(unit, columns[later])
            upper[column][later] = along
            for index = 1, 6 do
                columns[later][index] = columns[later][index] - along * unit[index]
            end
        end
        projected[column] = dot(unit, right)
        for index = 1, 6 do
            right[index] = right[index] - projected[column] * unit[index]
        end
    end
    local solved = {}
    for column = 3, 1, -1 do
        local remaining = projected[column]
        for later = column + 1, 3 do
            remaining = remaining - upper[column][later] * solved[later]
        end
        solved[column] = remaining / upper[column][column]
    end
    return solved[1], solved[2], solved[3]
end

---The point a 3D map takes to (x, y, z). For a collapsed map, the damped least squares solution measured from a known
---point near it, as layoutSolvePointNear does in 2D.
---@return number, number, number
local function spaceSolvePointNear(matrix, x, y, z, nearX, nearY, nearZ)
    local solvedX, solvedY, solvedZ
    if spaceIsCollapsed(matrix) then
        local mappedX, mappedY, mappedZ = spaceMapPoint(matrix, nearX, nearY, nearZ)
        local moveX, moveY, moveZ = spaceDampedMapVector(matrix, x - mappedX, y - mappedY, z - mappedZ)
        solvedX, solvedY, solvedZ = nearX + moveX, nearY + moveY, nearZ + moveZ
    else
        solvedX, solvedY, solvedZ = spaceMapPoint(spaceInverse(matrix), x, y, z)
    end
    return solvedX, solvedY, solvedZ
end

---Whether the text's camera is in effect this frame: the preset projects the text and the script has not turned it off.
---While it is not, the text and the shapes under its camera are drawn flat.
---@return boolean
local function textCameraProjects(ctx)
    local capabilities = ctx.meta and ctx.meta.capabilities
    return capabilities ~= nil and capabilities.has_3d == true and not ctx.output.force_disable_3d_projection
end

---The turn of a pose as it is drawn: a flat picture leaves out the yaw and the pitch.
---@return number[]
local function cameraPoseRotation(projects, rotation, yaw, pitch)
    return spacePoseRotation(rotation, projects and yaw or 0.0, projects and pitch or 0.0)
end

---The turn flow_scaled measures a character's bounding box with, in pixels with Y down: the rotation, and for "3d"
---the yaw and the pitch the text is drawn with. Returns the plane part of the turn, which is all a flat box needs.
---@return number, number, number, number
flowScaledTurn = function(ctx, character, rotationMode)
    local projects = rotationMode == "3d" and textCameraProjects(ctx)
    local turn = cameraPoseRotation(projects, character.rotation, character.yaw, character.pitch)
    return turn[1], turn[2], turn[5], turn[6]
end

---The 3D pose of a character, part or shape in the space of what it hangs from, about its own center. A flat picture
---leaves out its yaw and pitch.
---@return number[]
local function cameraItemPose(ctx, item, moveX, moveY, centerX, centerY, projects)
    local width = ctx.canvas.width
    local height = ctx.canvas.height
    return spacePose(moveX, moveY, item.z * height, centerX, centerY,
        (item.pivot_x - 0.5) * width, -(item.pivot_y - 0.5) * height,
        item.rotation, projects and item.yaw or 0.0, projects and item.pitch or 0.0,
        item.scale, item.stretch_x, item.stretch_y)
end

---@return number[]
local function cameraGlobalSpace(ctx, projects)
    local global = ctx.global
    local width = ctx.canvas.width
    local height = ctx.canvas.height
    return spacePose(global.position_x * width, (1.0 - global.position_y) * height, 0.0, 0.0, 0.0,
        (global.pivot_x - 0.5) * width, -(global.pivot_y - 0.5) * height,
        global.rotation, projects and global.yaw or 0.0, projects and global.pitch or 0.0,
        global.scale, global.stretch_x, global.stretch_y)
end

---The stage an element hangs from directly: a pose moved by `move`, then turned and scaled about a point. Its stretch
---scales a point into the element's space and back out of it, so the camera helpers find a point through it without
---undoing it, and a stage collapsed to nothing still answers.
---@class MtCameraStage
---@field pointX number the point the stage turns about, in the space outside it: its move plus its center and pivot
---@field pointY number
---@field pointZ number its move in depth
---@field rotation number its turn in the plane, degrees
---@field turn number[] its whole turn: in the plane, then yaw and pitch (none while the picture is flat)
---@field scale number its uniform scale, which reaches depth
---@field flat table its own pre-3D 2D matrix
---@field pose number[] its own 3D matrix

---@return MtCameraStage
local function cameraStageOf(ctx, item, moveX, moveY, centerX, centerY, projects)
    local width = ctx.canvas.width
    local height = ctx.canvas.height
    return {
        pointX = moveX + centerX + (item.pivot_x - 0.5) * width,
        pointY = moveY + centerY - (item.pivot_y - 0.5) * height,
        pointZ = item.z * height,
        rotation = item.rotation,
        turn = cameraPoseRotation(projects, item.rotation, item.yaw, item.pitch),
        scale = item.scale,
        flat = layoutCharacterMatrixAbout(ctx, item, centerX, centerY),
        pose = cameraItemPose(ctx, item, moveX, moveY, centerX, centerY, projects),
    }
end

---@return MtCameraStage
local function cameraGlobalStageOf(ctx, projects)
    local global = ctx.global
    local width = ctx.canvas.width
    local height = ctx.canvas.height
    return {
        pointX = global.position_x * width + (global.pivot_x - 0.5) * width,
        pointY = (1.0 - global.position_y) * height - (global.pivot_y - 0.5) * height,
        pointZ = 0.0,
        rotation = global.rotation,
        turn = cameraPoseRotation(projects, global.rotation, global.yaw, global.pitch),
        scale = global.scale,
        flat = layoutGlobalMatrix(ctx),
        pose = cameraGlobalSpace(ctx, projects),
    }
end

---@return MtCameraStage
local function cameraStillStage()
    return { pointX = 0.0, pointY = 0.0, pointZ = 0.0, rotation = 0.0, turn = spaceTranslation(0.0, 0.0, 0.0),
        scale = 1.0, flat = layoutTranslation(0.0, 0.0), pose = spaceTranslation(0.0, 0.0, 0.0) }
end

---Where an element sits: the space of what it hangs from (3D, and its pre-3D 2D map), the turn of that space alone,
---and the point of its own space that it is placed by. The space is split into the stage the element hangs from
---directly and what lies outside that stage.
---@class MtCameraSpace
---@field space number[] 3D matrix of the space the element is placed in
---@field turn number[] the turns of that space, without its scales
---@field flat table pre-3D 2D matrix of that space, as mt.layout.place_2d reads it
---@field stage MtCameraStage the stage the element hangs from directly
---@field outerSpace number[] 3D matrix of what lies outside that stage
---@field outerFlat table pre-3D 2D matrix of what lies outside that stage
---@field fixedX number where the element's own space starts in that space, before its offset
---@field fixedY number
---@field centerX number the element's center in its own space, which its pivot is measured from
---@field centerY number
---@field camera table the camera that views the element
---@field cameraKey string|integer "text", or the number of a shared camera
---@field projects boolean whether the camera is in effect; the text's camera is not while the text is drawn flat

---@param ctx table
---@param item table
---@return MtCameraSpace
local function cameraSpaceOf(ctx, item)
    local isShape = layoutIsShape(ctx, item)
    assert(isShape or (type(item) == "table" and item.geometry),
        "camera helpers require a character, part or shape")
    local width = ctx.canvas.width
    local height = ctx.canvas.height
    local result
    if isShape then
        local cameraKey = item.camera
        assert(cameraKey == "text" or (type(cameraKey) == "number" and cameraKey > 0),
            "camera helpers require a shape under a camera (camera = \"text\" or a number from ctx.cameras:declare)")
        local camera = cameraKey == "text" and ctx.camera or ctx.cameras[cameraKey]
        local projects = cameraKey ~= "text" or textCameraProjects(ctx)
        local outerSpace = spaceTranslation(0.5 * width, 0.5 * height, 0.0)
        local outerFlat = layoutRestingGlobalMatrix(ctx)
        local turn = spaceTranslation(0.0, 0.0, 0.0)
        local ancestors = {}
        local parent = item.parent
        while parent ~= nil and parent > 0 do
            local ancestor = ctx.shapes[parent]
            table.insert(ancestors, 1, ancestor)
            parent = ancestor.parent
        end
        local stage = cameraStillStage()
        local space = outerSpace
        local flat = outerFlat
        for index, ancestor in ipairs(ancestors) do
            if index > 1 then
                outerSpace = space
                outerFlat = flat
            end
            stage = cameraStageOf(ctx, ancestor, (ancestor.offset_x - 0.5) * width,
                -(ancestor.offset_y - 0.5) * height, 0.0, 0.0, projects)
            space = spaceMultiply(outerSpace, stage.pose)
            flat = layoutMatrixMultiply(outerFlat, stage.flat)
            turn = spaceMultiply(turn, stage.turn)
        end
        result = { space = space, turn = turn, flat = flat, stage = stage, outerSpace = outerSpace,
            outerFlat = outerFlat, fixedX = 0.0, fixedY = 0.0, centerX = 0.0, centerY = 0.0, camera = camera,
            cameraKey = cameraKey, projects = projects }
    elseif item.character_index ~= nil then
        local character = layoutPartOwner(ctx, item)
        local centerX, centerY = layoutNormalizedPoint(ctx, character.geometry.bounds_center_x,
            character.geometry.bounds_center_y)
        local naturalX, naturalY = layoutNormalizedPoint(ctx, item.geometry.canvas_center_x,
            item.geometry.canvas_center_y)
        local projects = textCameraProjects(ctx)
        local global = cameraGlobalStageOf(ctx, projects)
        local stage = cameraStageOf(ctx, character, (character.offset_x - 0.5) * width,
            -(character.offset_y - 0.5) * height, centerX, centerY, projects)
        result = { space = spaceMultiply(global.pose, stage.pose), turn = spaceMultiply(global.turn, stage.turn),
            flat = layoutMatrixMultiply(global.flat, stage.flat), stage = stage, outerSpace = global.pose,
            outerFlat = global.flat, fixedX = naturalX, fixedY = naturalY, centerX = 0.0, centerY = 0.0,
            camera = ctx.camera, cameraKey = "text", projects = projects }
    else
        local centerX, centerY = layoutNormalizedPoint(ctx, item.geometry.bounds_center_x,
            item.geometry.bounds_center_y)
        local projects = textCameraProjects(ctx)
        local global = cameraGlobalStageOf(ctx, projects)
        result = { space = global.pose, turn = global.turn, flat = global.flat, stage = global,
            outerSpace = spaceTranslation(0.0, 0.0, 0.0), outerFlat = layoutTranslation(0.0, 0.0), fixedX = 0.0,
            fixedY = 0.0, centerX = centerX, centerY = centerY, camera = ctx.camera, cameraKey = "text",
            projects = projects }
    end
    return result
end

---The camera's view as the host builds it: its axes on the canvas (right, down, forward), where it stands, its
---focal length and the projection center, all in canvas pixels.
---@class MtCameraView
---@field right number[]
---@field down number[]
---@field forward number[]
---@field position number[]
---@field focal number
---@field centerX number
---@field centerY number
---@field nearDepth number
---@field flat boolean|nil the flat picture: points stay where they are, at their own size

---@param ctx table
---@param camera table
---@return MtCameraView
local function cameraViewOf(ctx, camera)
    local width = ctx.canvas.width
    local height = ctx.canvas.height
    local perspective = camera.perspective
    local inverseDistance
    if perspective <= 0.5 then
        inverseDistance = 0.1 + 0.8 * perspective
    else
        inverseDistance = 0.5 + 9.0 * (perspective - 0.5)
    end
    local distanceFactor = 1.0 / inverseDistance
    local distance = distanceFactor * camera.distance_scale * height
    -- The orbit turns +X away from the viewer for a positive orbit_x and -Y away for a positive orbit_y, the opposite
    -- of an element's yaw and pitch; the roll then leans the camera clockwise about its own view.
    local yaw = math.rad(camera.orbit_x)
    local pitch = math.rad(camera.orbit_y)
    local roll = math.rad(camera.roll)
    local yawCos, yawSin = math.cos(yaw), math.sin(yaw)
    local pitchCos, pitchSin = math.cos(pitch), math.sin(pitch)
    local orbit = {
        yawCos, yawSin * pitchSin, -yawSin * pitchCos, 0.0,
        0.0, pitchCos, pitchSin, 0.0,
        yawSin, -yawCos * pitchSin, yawCos * pitchCos, 0.0,
    }
    local rollCos, rollSin = math.cos(roll), math.sin(roll)
    local basis = spaceMultiply(orbit, { rollCos, -rollSin, 0.0, 0.0, rollSin, rollCos, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0 })
    local forward = { basis[3], basis[7], basis[11] }
    local targetX = width * camera.target_x
    local targetY = height * (1.0 - camera.target_y)
    local targetZ = height * camera.target_z
    return {
        right = { basis[1], basis[5], basis[9] },
        down = { basis[2], basis[6], basis[10] },
        forward = forward,
        position = { targetX - distance * forward[1], targetY - distance * forward[2], targetZ - distance * forward[3] },
        focal = distanceFactor * camera.zoom * height,
        centerX = width * (0.5 + camera.lens_shift_x),
        centerY = height * (0.5 - camera.lens_shift_y),
        nearDepth = 0.001 * height,
    }
end

---The view an element is seen through: its camera's, or, while that camera is not in effect, the flat picture, whose
---screen is the canvas itself.
---@param ctx table
---@param space MtCameraSpace
---@return MtCameraView
local function spaceViewOf(ctx, space)
    local view
    if space.projects then
        view = cameraViewOf(ctx, space.camera)
    else
        view = { right = { 1.0, 0.0, 0.0 }, down = { 0.0, 1.0, 0.0 }, forward = { 0.0, 0.0, 1.0 },
            position = { 0.0, 0.0, 0.0 }, flat = true }
    end
    return view
end

---@return number viewX, number viewY, number viewDepth
local function cameraViewPoint(view, x, y, z)
    local relativeX = x - view.position[1]
    local relativeY = y - view.position[2]
    local relativeZ = z - view.position[3]
    local right, down, forward = view.right, view.down, view.forward
    return right[1] * relativeX + right[2] * relativeY + right[3] * relativeZ,
        down[1] * relativeX + down[2] * relativeY + down[3] * relativeZ,
        forward[1] * relativeX + forward[2] * relativeY + forward[3] * relativeZ
end

---The point an element is placed by, in the space it hangs from, for its pose as it stands.
---@return number, number, number
local function cameraAnchorOf(ctx, space, item)
    local width = ctx.canvas.width
    local height = ctx.canvas.height
    local pose = cameraItemPose(ctx, item, space.fixedX + (item.offset_x - 0.5) * width,
        space.fixedY - (item.offset_y - 0.5) * height, space.centerX, space.centerY, space.projects)
    return spaceMapPoint(pose, space.centerX, space.centerY, 0.0)
end

---The point an element is placed by before 3D, in the space it hangs from: the point mt.layout.get_canvas_position_2d
---reports, before that space maps it to the canvas.
---@return number, number
local function cameraFlatAnchorOf(ctx, space, item)
    local x, y = layoutMapPoint(layoutCharacterMatrixAbout(ctx, item, space.centerX, space.centerY), space.centerX,
        space.centerY)
    return space.fixedX + x, space.fixedY + y
end

---A point of an element's space, given as a pre-3D canvas position and a depth: on the canvas in 3D, and in the space
---outside the stage the element hangs from. The stage's stretch is not undone: the point is taken back through the
---outside, then the stage's move and turn alone. Once the outside is collapsed, the point is found from where the
---element itself stands.
---@return number x, number y, number z, number outerX, number outerY, number outerZ
local function cameraPointOnCanvas(ctx, space, item, canvasX, canvasY, z)
    local stage = space.stage
    local anchorX, anchorY = cameraFlatAnchorOf(ctx, space, item)
    local nearX, nearY = layoutMapPoint(stage.flat, anchorX, anchorY)
    local x, y = layoutSolvePointNear(space.outerFlat, canvasX * ctx.canvas.width,
        (1.0 - canvasY) * ctx.canvas.height, nearX, nearY)
    local radians = math.rad(stage.rotation)
    local cosine, sine = math.cos(radians), math.sin(radians)
    local fromX, fromY = x - stage.pointX, y - stage.pointY
    local turnedX, turnedY, turnedZ = spaceMapVector(stage.turn, cosine * fromX + sine * fromY,
        -sine * fromX + cosine * fromY, stage.scale * z * ctx.canvas.height)
    local outerX, outerY, outerZ = stage.pointX + turnedX, stage.pointY + turnedY, stage.pointZ + turnedZ
    local pointX, pointY, pointZ = spaceMapPoint(space.outerSpace, outerX, outerY, outerZ)
    return pointX, pointY, pointZ, outerX, outerY, outerZ
end

local function isFiniteNumber(value)
    return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
end

local function assertCameraArguments(ctx, name, canvasX, canvasY, z)
    assert(ctx and ctx.canvas and ctx.global and ctx.camera, name .. " requires an OnLayout context")
    assert(isFiniteNumber(canvasX) and isFiniteNumber(canvasY) and isFiniteNumber(z),
        name .. " canvasX, canvasY and z must be finite numbers")
end

---Where a point of an element's space lands on the screen, through the element's camera. The point is a pre-3D
---canvas position (as `mt.layout.place_2d` takes) and a depth (as `item.z`); the result is a canvas position.
---A point nearer than the camera's near limit, which is not drawn, is taken at the limit, so the result is a number.
---@param ctx table OnLayout context
---@param item table character, part, or shape under a camera
---@param canvasX number
---@param canvasY number
---@param z number|nil depth in canvas heights, positive away from the camera; 0 when nil
---@return number screenX
---@return number screenY
function mt.layout.canvas_to_screen(ctx, item, canvasX, canvasY, z)
    local depth = z or 0.0
    assertCameraArguments(ctx, "canvas_to_screen", canvasX, canvasY, depth)
    local space = cameraSpaceOf(ctx, item)
    local view = spaceViewOf(ctx, space)
    local screenX, screenY
    local x, y, pointZ = cameraPointOnCanvas(ctx, space, item, canvasX, canvasY, depth)
    if view.flat then
        screenX, screenY = x, y
    else
        local viewX, viewY, viewDepth = cameraViewPoint(view, x, y, pointZ)
        local safeDepth = math.max(viewDepth, view.nearDepth)
        screenX = view.centerX + view.focal * viewX / safeDepth
        screenY = view.centerY + view.focal * viewY / safeDepth
    end
    return screenX / ctx.canvas.width, 1.0 - screenY / ctx.canvas.height
end

---How many times its size something facing the camera appears at a point of an element's space: the focal length
---over the depth from the camera. 1 for a point on the canvas plane under the default camera.
---@param ctx table OnLayout context
---@param item table character, part, or shape under a camera
---@param canvasX number
---@param canvasY number
---@param z number|nil depth in canvas heights, positive away from the camera; 0 when nil
---@return number scale
function mt.layout.screen_scale(ctx, item, canvasX, canvasY, z)
    local depth = z or 0.0
    assertCameraArguments(ctx, "screen_scale", canvasX, canvasY, depth)
    local space = cameraSpaceOf(ctx, item)
    local view = spaceViewOf(ctx, space)
    local scale = 1.0
    if not view.flat then
        local x, y, pointZ = cameraPointOnCanvas(ctx, space, item, canvasX, canvasY, depth)
        local _, _, viewDepth = cameraViewPoint(view, x, y, pointZ)
        scale = view.focal / math.max(viewDepth, view.nearDepth)
    end
    return scale
end

---The point `rise` canvas heights above a foot point toward the top of the screen, at the foot's distance from the
---camera, in the element's space: a canvas position for `mt.layout.place_2d` and a depth for `item.z`.
---@param ctx table OnLayout context
---@param item table character, part, or shape under a camera
---@param canvasX number foot, pre-3D canvas position
---@param canvasY number
---@param rise number canvas heights toward the top of the screen
---@param z number|nil foot depth in canvas heights; 0 when nil
---@return number canvasX
---@return number canvasY
---@return number z
function mt.layout.above_on_screen(ctx, item, canvasX, canvasY, rise, z)
    local depth = z or 0.0
    assertCameraArguments(ctx, "above_on_screen", canvasX, canvasY, depth)
    assert(isFiniteNumber(rise), "above_on_screen rise must be a finite number")
    local height = ctx.canvas.height
    local space = cameraSpaceOf(ctx, item)
    local view = spaceViewOf(ctx, space)
    local footX, footY, footZ, outerFootX, outerFootY, outerFootZ =
        cameraPointOnCanvas(ctx, space, item, canvasX, canvasY, depth)
    local lift = rise * height
    -- Back through the outside (from the foot, once it is collapsed), then the stage's move and turn alone.
    local outerX, outerY, outerZ = spaceSolvePointNear(space.outerSpace,
        footX - view.down[1] * lift, footY - view.down[2] * lift, footZ - view.down[3] * lift,
        outerFootX, outerFootY, outerFootZ)
    local stage = space.stage
    local turn = stage.turn
    local fromX, fromY, fromZ = outerX - stage.pointX, outerY - stage.pointY, outerZ - stage.pointZ
    local alongX = turn[1] * fromX + turn[5] * fromY + turn[9] * fromZ
    local alongY = turn[2] * fromX + turn[6] * fromY + turn[10] * fromZ
    local alongZ = turn[3] * fromX + turn[7] * fromY + turn[11] * fromZ
    local radians = math.rad(stage.rotation)
    local cosine, sine = math.cos(radians), math.sin(radians)
    local flatX, flatY = layoutMapPoint(space.outerFlat, stage.pointX + cosine * alongX - sine * alongY,
        stage.pointY + sine * alongX + cosine * alongY)
    return flatX / ctx.canvas.width, 1.0 - flatY / height, layoutDampedQuotient(alongZ, stage.scale) / height
end

---@class (exact) MtFaceCameraOptions
---@field rotation? number degrees, clockwise on the screen
---@field rise? number canvas heights the board stands above its foot, toward the top of the screen
---@field foot_x? number foot of the board, pre-3D canvas position; with foot_y
---@field foot_y? number

-- The turn of a pose split into the host's order: in the plane, yaw, pitch. Where yaw is a quarter turn the split is
-- not unique, and the turn in the plane is taken as 0.
---@return number rotationDegrees, number yawDegrees, number pitchDegrees
local function spaceSplitPoseRotation(matrix)
    local yawSin = math.max(-1.0, math.min(1.0, -matrix[9]))
    local yaw = math.asin(yawSin)
    local rotation
    local pitch
    if math.abs(math.cos(yaw)) > 0.000001 then
        rotation = math.atan(matrix[5], matrix[1])
        pitch = math.atan(matrix[10], matrix[11])
    else
        rotation = 0.0
        pitch = math.atan(-matrix[7], matrix[6])
    end
    return math.deg(rotation), math.deg(yaw), math.deg(pitch)
end

---Turns elements to face the camera (a billboard). One element turns about where it is placed; a list turns as one
---board, standing on a foot and keeping how the elements lay before it was raised.
---@param ctx table OnLayout context
---@param itemOrItems table a character, part or shape under a camera, or a list of them under one camera
---@param options MtFaceCameraOptions|nil
function mt.layout.face_camera(ctx, itemOrItems, options)
    assert(ctx and ctx.canvas and ctx.global and ctx.camera, "face_camera requires an OnLayout context")
    assert(type(itemOrItems) == "table", "face_camera requires an element or a list of elements")
    local currentOptions = options or {}
    assert(type(currentOptions) == "table", "face_camera options must be a table or nil")
    local allowedOptions = { rotation = true, rise = true, foot_x = true, foot_y = true }
    for optionName, value in pairs(currentOptions) do
        assert(allowedOptions[optionName], "face_camera unknown option '" .. tostring(optionName) .. "'")
        assert(isFiniteNumber(value), "face_camera " .. tostring(optionName) .. " must be a finite number")
    end
    assert((currentOptions.foot_x == nil) == (currentOptions.foot_y == nil),
        "face_camera foot_x and foot_y must be given together")
    local items = itemOrItems
    if itemOrItems.geometry ~= nil or layoutIsShape(ctx, itemOrItems) then
        items = { itemOrItems }
    end
    assert(#items > 0, "face_camera requires at least one element")

    local width = ctx.canvas.width
    local height = ctx.canvas.height
    local spaces = {}
    local anchors = {}
    local depthScales = {}
    local placedX, placedY = {}, {}
    local leftmost, rightmost, topmost, bottommost = math.huge, -math.huge, math.huge, -math.huge
    for index, item in ipairs(items) do
        local space = cameraSpaceOf(ctx, item)
        assert(index == 1 or space.cameraKey == spaces[1].cameraKey,
            "face_camera elements of one list must be under one camera")
        spaces[index] = space
        local anchorX, anchorY, anchorZ = cameraAnchorOf(ctx, space, item)
        anchors[index] = { anchorX, anchorY, anchorZ }
        -- How far one unit of the space's z reaches on the canvas: the ancestors' scales reach depth.
        local depthX, depthY, depthZ = spaceMapVector(space.space, 0.0, 0.0, 1.0)
        depthScales[index] = math.sqrt(depthX * depthX + depthY * depthY + depthZ * depthZ)
        placedX[index], placedY[index] = layoutMapPoint(space.flat, anchorX, anchorY)
        leftmost, rightmost = math.min(leftmost, placedX[index]), math.max(rightmost, placedX[index])
        topmost, bottommost = math.min(topmost, placedY[index]), math.max(bottommost, placedY[index])
    end

    local first = spaces[1]
    local view = spaceViewOf(ctx, first)
    local footCanvasX, footCanvasY, footX, footY, footZ
    if currentOptions.foot_x ~= nil then
        footCanvasX, footCanvasY = currentOptions.foot_x * width, (1.0 - currentOptions.foot_y) * height
    elseif #items == 1 then
        footCanvasX, footCanvasY = placedX[1], placedY[1]
    else
        footCanvasX, footCanvasY = (leftmost + rightmost) * 0.5, (topmost + bottommost) * 0.5
    end
    if currentOptions.foot_x == nil and #items == 1 then
        footX, footY, footZ = spaceMapPoint(first.space, anchors[1][1], anchors[1][2], anchors[1][3])
    else
        -- Found from the first element's own point: below a collapsed parent, the nearest point its space reaches.
        local localX, localY = layoutSolvePointNear(first.flat, footCanvasX, footCanvasY, anchors[1][1], anchors[1][2])
        footX, footY, footZ = spaceMapPoint(first.space, localX, localY, anchors[1][3])
    end
    local lift = (currentOptions.rise or 0.0) * height
    -- One element turning where it stands keeps its own point, and needs nothing taken back through its space.
    local staysAtAnchor = currentOptions.foot_x == nil and #items == 1 and lift == 0.0
    local right, down, forward = view.right, view.down, view.forward

    -- The element's axes on the canvas: the camera's, turned on the screen by the rotation option.
    local turn = math.rad(currentOptions.rotation or 0.0)
    local turnCos, turnSin = math.cos(turn), math.sin(turn)
    local facing = {}
    for axis = 1, 3 do
        facing[(axis - 1) * 4 + 1] = right[axis] * turnCos + down[axis] * turnSin
        facing[(axis - 1) * 4 + 2] = -right[axis] * turnSin + down[axis] * turnCos
        facing[(axis - 1) * 4 + 3] = forward[axis]
        facing[(axis - 1) * 4 + 4] = 0.0
    end

    for index, item in ipairs(items) do
        local space = spaces[index]
        local anchor = anchors[index]
        local targetX, targetY, targetZ = anchor[1], anchor[2], anchor[3]
        if not staysAtAnchor then
            local alongX = placedX[index] - footCanvasX
            local alongY = placedY[index] - footCanvasY
            local behind = anchor[3] * depthScales[index] - anchors[1][3] * depthScales[1]
            local worldX = footX - down[1] * lift + right[1] * alongX + down[1] * alongY + forward[1] * behind
            local worldY = footY - down[2] * lift + right[2] * alongX + down[2] * alongY + forward[2] * behind
            local worldZ = footZ - down[3] * lift + right[3] * alongX + down[3] * alongY + forward[3] * behind
            targetX, targetY, targetZ = spaceSolvePointNear(space.space, worldX, worldY, worldZ, anchor[1], anchor[2],
                anchor[3])
        end

        -- The space's own turn is undone, so the element faces the camera on the canvas whatever it hangs from.
        local spaceTurn = space.turn
        local transposed = {
            spaceTurn[1], spaceTurn[5], spaceTurn[9], 0.0,
            spaceTurn[2], spaceTurn[6], spaceTurn[10], 0.0,
            spaceTurn[3], spaceTurn[7], spaceTurn[11], 0.0,
        }
        local rotation, yaw, pitch = spaceSplitPoseRotation(spaceMultiply(transposed, facing))
        item.rotation, item.yaw, item.pitch = rotation, yaw, pitch

        -- The offset and depth that put the element's own point at the target with its new turn.
        local pivotX = (item.pivot_x - 0.5) * width
        local pivotY = -(item.pivot_y - 0.5) * height
        local turned = spaceMultiply(spacePoseRotation(rotation, yaw, pitch),
            spacePoseScale(item.scale, item.stretch_x, item.stretch_y))
        local swingX, swingY, swingZ = spaceMapVector(turned, -pivotX, -pivotY, 0.0)
        local moveX = targetX - space.fixedX - space.centerX - pivotX - swingX
        local moveY = targetY - space.fixedY - space.centerY - pivotY - swingY
        item.offset_x = 0.5 + moveX / width
        item.offset_y = 0.5 - moveY / height
        item.z = (targetZ - swingZ) / height
    end
end

local function layoutExtendBounds(bounds, matrix, centerX, centerY, width, height)
    local halfWidth = width * 0.5
    local halfHeight = height * 0.5
    local corners = {
        { centerX - halfWidth, centerY - halfHeight },
        { centerX + halfWidth, centerY - halfHeight },
        { centerX + halfWidth, centerY + halfHeight },
        { centerX - halfWidth, centerY + halfHeight },
    }
    for _, corner in ipairs(corners) do
        local x, y = layoutMapPoint(matrix, corner[1], corner[2])
        bounds.left = math.min(bounds.left, x)
        bounds.right = math.max(bounds.right, x)
        bounds.top = math.min(bounds.top, y)
        bounds.bottom = math.max(bounds.bottom, y)
        bounds.count = bounds.count + 1
    end
end

---The matrix that takes a character or part's natural pixel points to frame pixels.
---"absolute" goes through the complete 2D hierarchy, so the result is where the item is on the canvas. "relative"
---applies only the item's own transform and leaves its parent (the Global for a character, the character and the Global
---for a part) at rest, so the result is where the item is in its parent: a parent at rest maps that space onto the
---canvas unchanged, and a moved, turned or scaled parent carries the item, the ground and the wall along alike.
---@param ctx table
---@param item table character or part
---@param space string "absolute" or "relative"
---@return table matrix
local function bounceItemMatrix(ctx, item, space)
    local isPart = item.character_index ~= nil
    local matrix
    if space == "absolute" then
        matrix = isPart and layoutFullPartMatrix(ctx, item) or layoutFullCharacterMatrix(ctx, item)
    elseif isPart then
        matrix = layoutPartMatrixUnder(ctx, item, layoutRestingGlobalMatrix(ctx))
    else
        matrix = layoutMatrixMultiply(layoutRestingGlobalMatrix(ctx), layoutCharacterMatrix(ctx, item))
    end
    return matrix
end

---Measures a character or part's natural ink box as the given space draws it, in canvas-normalized Y-up coordinates.
---Its own rotation, scale and stretch are included, so the edges are those of the box actually drawn.
---@param ctx table
---@param item table character or part
---@param space string "absolute" or "relative"
---@return table box { left, right, bottom, top, baseline? }; baseline is the height of a character's baseline point, nil for a part, whose geometry has none
local function bounceMeasureItem(ctx, item, space)
    local canvas = ctx.canvas
    local geometry = item.geometry
    local matrix = bounceItemMatrix(ctx, item, space)
    local centerX, centerY, width, height = layoutItemNaturalBox(ctx, item)

    local bounds = {
        left = math.huge,
        right = -math.huge,
        top = math.huge,
        bottom = -math.huge,
        count = 0,
    }
    layoutExtendBounds(bounds, matrix, centerX, centerY, width, height)
    local box = {
        left = bounds.left / canvas.width,
        right = bounds.right / canvas.width,
        bottom = 1.0 - bounds.bottom / canvas.height,
        top = 1.0 - bounds.top / canvas.height,
    }
    if item.character_index == nil and geometry.canvas_origin_y ~= nil then
        local _, baselineY = layoutNormalizedPoint(ctx, geometry.bounds_center_x, geometry.canvas_origin_y)
        local _, baselinePixelY = layoutMapPoint(matrix, centerX, baselineY)
        box.baseline = 1.0 - baselinePixelY / canvas.height
    end
    return box
end

---Moves a character or part by a canvas-normalized distance in the given space. "relative" moves it in its parent,
---which is its offset itself. "absolute" moves it on the canvas: once a parent turns, a canvas move takes both offsets.
---@param ctx table
---@param item table character or part
---@param space string "absolute" or "relative"
---@param moveX number
---@param moveY number Y up
local function bounceMoveItem(ctx, item, space, moveX, moveY)
    if space == "absolute" then
        local canvasX, canvasY = mt.layout.get_canvas_position_2d(ctx, item)
        item.offset_x, item.offset_y = mt.layout.canvas_to_offset_2d(ctx, item, canvasX + moveX, canvasY + moveY)
    else
        item.offset_x = item.offset_x + moveX
        item.offset_y = item.offset_y + moveY
    end
end

-- The settings of the bounce helpers. The simulator refuses a key or an align_to value they do not read; the plugin
-- does not look for one, and takes an align_to it does not know as "bottom" for the ground and "center" for the wall.
---@class (exact) MtBounceGroundOptions
---@field t? number seconds into the bounce; ctx.time when omitted
---@field start_y? number
---@field drop_height? number
---@field start_mode? "absolute"|"relative"
---@field ground_mode? "absolute"|"relative"
---@field delay? number
---@field gravity? number
---@field restitution? number
---@field start_velocity? number
---@field squash? number
---@field stretch? number
---@field flexibility? number
---@field damping? number
---@field align_to? "bottom"|"bounds_bottom"|"baseline"|"center"

---@class (exact) MtBounceWallOptions
---@field t? number seconds into the bounce; ctx.time when omitted
---@field start_x? number
---@field travel_distance? number
---@field start_mode? "absolute"|"relative"
---@field wall_mode? "absolute"|"relative"
---@field delay? number
---@field accel? number
---@field acceleration? number
---@field restitution? number
---@field start_velocity? number
---@field squash? number
---@field stretch? number
---@field flexibility? number
---@field damping? number
---@field align_to? "right"|"bounds_right"|"left"|"bounds_left"|"center"

---Convenience API: Bounces a character or part item against a ground line, squashing and stretching it on top of
---the stretch it already has and moving it with offset_x/offset_y.
---"absolute" ground_mode puts the ground on the canvas at height groundY; "relative" puts it at height groundY in the
---item's parent, so the parent's position, rotation and scale reach the ground as they reach the item. The squash
---keeps the item's lower edge where the trajectory puts it, so a settled item stands on the ground whatever its own
---scale, stretch and rotation.
---@param ctx table OnLayout context
---@param item table character (ctx.chars[i]) or part (ctx.parts[j])
---@param groundY number height of the ground line in canvas-normalized Y-up coordinates (e.g. 0.1)
---@param config MtBounceGroundOptions|nil
---@return table result bounce object
function mt.bounce_ground(ctx, item, groundY, config)
    assert(ctx and ctx.canvas and ctx.global, "bounce_ground requires an OnLayout context")
    assert(item and item.geometry, "bounce_ground requires a character or part")
    local cfg = config or {}
    local delay = cfg.delay or 0.0
    local currentTime = cfg.t or ctx.time or 0.0
    local elapsed = math.max(currentTime - delay, 0.0)

    -- "absolute" drops every item from one shared height (start_y); "relative" lifts each item by drop_height from
    -- where it is. Passing start_y without start_mode selects "absolute" so pre-existing scripts keep their behaviour.
    local startMode = cfg.start_mode or (cfg.start_y and "absolute" or "relative")
    assert(startMode == "absolute" or startMode == "relative",
        "bounce_ground: start_mode must be \"absolute\" or \"relative\"")
    local groundMode = cfg.ground_mode or startMode
    assert(groundMode == "absolute" or groundMode == "relative",
        "bounce_ground: ground_mode must be \"absolute\" or \"relative\"")

    -- align_to names the point the trajectory carries and lands on the ground:
    --   "bottom" / "bounds_bottom" (default): the lower edge of the item's box
    --   "baseline": the character's baseline (the lower edge for an item without one)
    --   "center": the middle of the box
    local alignMode = cfg.align_to or "bottom"
    local before = bounceMeasureItem(ctx, item, groundMode)
    local alignY = before.bottom
    if alignMode == "baseline" and before.baseline ~= nil then
        alignY = before.baseline
    elseif alignMode == "center" then
        alignY = 0.5 * (before.bottom + before.top)
    end

    local startY = alignY + (cfg.drop_height or kDefaultBounceTravelDistance)
    if startMode == "absolute" and cfg.start_y then
        startY = cfg.start_y
    end

    local b = mt.bounce_y({
        t = elapsed,
        ground_y = groundY,
        start_y = startY,
        gravity = cfg.gravity or 4.0,
        restitution = cfg.restitution or 0.45,
        start_velocity = cfg.start_velocity or 0.0,
        squash = cfg.squash or 0.15,
        stretch = cfg.stretch or 0.02,
        flexibility = cfg.flexibility or 16.0,
        damping = cfg.damping or 7.0,
    })

    item.stretch_x = item.stretch_x * b.stretch_x
    item.stretch_y = item.stretch_y * b.stretch_y

    -- The trajectory carries the aligned point as the unsquashed item holds it; the squash then keeps the lower edge,
    -- the side that meets the ground, in place.
    local targetBottom = b.y - (alignY - before.bottom)
    local after = bounceMeasureItem(ctx, item, groundMode)
    bounceMoveItem(ctx, item, groundMode, 0.0, targetBottom - after.bottom)

    return b
end

---Convenience API: Bounces a character or part item against a wall line, squashing and stretching it on top of the
---stretch it already has and moving it with offset_x/offset_y.
---"absolute" wall_mode puts the wall on the canvas at horizontal position wallX; "relative" puts it at wallX in the
---item's parent, so the parent's position, rotation and scale reach the wall as they reach the item. The squash keeps
---the side facing the wall where the trajectory puts it, so a settled item touches the wall whatever its own scale,
---stretch and rotation.
---@param ctx table OnLayout context
---@param item table character (ctx.chars[i]) or part (ctx.parts[j])
---@param wallX number horizontal position of the wall line in canvas-normalized coordinates (e.g. 0.9)
---@param config MtBounceWallOptions|nil
---@return table result bounce object
function mt.bounce_wall(ctx, item, wallX, config)
    assert(ctx and ctx.canvas and ctx.global, "bounce_wall requires an OnLayout context")
    assert(item and item.geometry, "bounce_wall requires a character or part")
    local cfg = config or {}
    local delay = cfg.delay or 0.0
    local currentTime = cfg.t or ctx.time or 0.0
    local elapsed = math.max(currentTime - delay, 0.0)

    -- "absolute" starts every item from one shared position (start_x); "relative" pulls each item back by
    -- travel_distance from where it is, away from the wall. Passing start_x without start_mode selects "absolute" so
    -- pre-existing scripts keep their behaviour.
    local startMode = cfg.start_mode or (cfg.start_x and "absolute" or "relative")
    assert(startMode == "absolute" or startMode == "relative",
        "bounce_wall: start_mode must be \"absolute\" or \"relative\"")
    local wallMode = cfg.wall_mode or startMode
    assert(wallMode == "absolute" or wallMode == "relative",
        "bounce_wall: wall_mode must be \"absolute\" or \"relative\"")

    local before = bounceMeasureItem(ctx, item, wallMode)
    local centerX = 0.5 * (before.left + before.right)
    local approachesFromLeft = centerX <= wallX
    if startMode == "absolute" and cfg.start_x then
        approachesFromLeft = cfg.start_x <= wallX
    end

    -- align_to names the point the trajectory carries and lands on the wall:
    --   "right" / "bounds_right" (default when coming from the left): the right edge of the item's box
    --   "left" / "bounds_left" (default when coming from the right): the left edge
    --   "center": the middle of the box
    local alignMode = cfg.align_to or (approachesFromLeft and "right" or "left")
    local alignX = centerX
    if alignMode == "right" or alignMode == "bounds_right" then
        alignX = before.right
    elseif alignMode == "left" or alignMode == "bounds_left" then
        alignX = before.left
    end

    local travelDistance = cfg.travel_distance or kDefaultBounceTravelDistance
    local startX = approachesFromLeft and (alignX - travelDistance) or (alignX + travelDistance)
    if startMode == "absolute" and cfg.start_x then
        startX = cfg.start_x
    end

    local b = mt.bounce_x({
        t = elapsed,
        wall_x = wallX,
        start_x = startX,
        acceleration = cfg.accel or cfg.acceleration or 4.0,
        restitution = cfg.restitution or 0.45,
        start_velocity = cfg.start_velocity or 0.0,
        squash = cfg.squash or 0.15,
        stretch = cfg.stretch or 0.02,
        flexibility = cfg.flexibility or 16.0,
        damping = cfg.damping or 7.0,
    })

    item.stretch_x = item.stretch_x * b.stretch_x
    item.stretch_y = item.stretch_y * b.stretch_y

    -- The trajectory carries the aligned point as the unsquashed item holds it; the squash then keeps the side facing
    -- the wall in place.
    local contactBefore = approachesFromLeft and before.right or before.left
    local targetContact = b.x - (alignX - contactBefore)
    local after = bounceMeasureItem(ctx, item, wallMode)
    local contactAfter = approachesFromLeft and after.right or after.left
    bounceMoveItem(ctx, item, wallMode, targetContact - contactAfter, 0.0)

    return b
end

-- Visits the targets that name an element, or every element without targets. An index that names none is skipped.
local function layoutEachTarget(targets, count, visit)
    if targets == nil then
        for index = 1, count do
            visit(index)
        end
    else
        for _, target in ipairs(targets) do
            local index = type(target) == "number" and math.tointeger(target)
            if index and index >= 1 and index <= count then
                visit(index)
            end
        end
    end
end

---Measures transformed natural part boxes through the complete 2D hierarchy.
---The result is in canvas-normalized Y-up coordinates before 3D, projection,
---and deformation. Stroke and shadow extents are not geometry bounds.
---@param ctx table
---@param targets table|nil array of 1-based indices, or nil for every target
---@param targetType "character"|"part"|nil "character" when omitted
---@param space "canvas"|"before_global_rotation"|nil "canvas" when omitted
---@return table|nil bounds
function mt.layout.measure_bounds_2d(ctx, targets, targetType, space)
    assert(ctx and ctx.canvas and ctx.global, "measure_bounds_2d requires an OnLayout context")
    assert(targets == nil or type(targets) == "table",
        "measure_bounds_2d targets must be a table or nil")
    local currentTargetType = targetType or "character"
    assert(currentTargetType == "character" or currentTargetType == "part",
        "measure_bounds_2d targetType must be 'character' or 'part'")
    local currentSpace = space or "canvas"
    assert(currentSpace == "canvas" or currentSpace == "before_global_rotation",
        "measure_bounds_2d space must be 'canvas' or 'before_global_rotation'")
    local measurementTransform = layoutTranslation(0.0, 0.0)
    if currentSpace == "before_global_rotation" then
        local centerX = (ctx.global.position_x + ctx.global.pivot_x - 0.5) * ctx.canvas.width
        local centerY = (1.5 - ctx.global.position_y - ctx.global.pivot_y) * ctx.canvas.height
        measurementTransform = layoutMatrixMultiply(layoutTranslation(centerX, centerY),
            layoutMatrixMultiply(layoutRotation(-ctx.global.rotation), layoutTranslation(-centerX, -centerY)))
    end
    local bounds = {
        left = math.huge,
        right = -math.huge,
        top = math.huge,
        bottom = -math.huge,
        count = 0,
    }
    local globalMatrix = layoutGlobalMatrix(ctx)
    local function extendByItem(item, matrix)
        local centerX, centerY, width, height = layoutItemNaturalBox(ctx, item)
        layoutExtendBounds(bounds, layoutMatrixMultiply(measurementTransform, matrix), centerX, centerY, width, height)
    end
    if currentTargetType == "character" then
        layoutEachTarget(targets, ctx.char_count, function(characterIndex)
            local character = ctx.chars[characterIndex]
            local characterMatrix = layoutMatrixMultiply(globalMatrix, layoutCharacterMatrix(ctx, character))
            for partIndex = character.part_start, character.part_start + character.part_count - 1 do
                local part = ctx.parts[partIndex]
                extendByItem(part, layoutPartMatrixUnder(ctx, part, characterMatrix))
            end
            if character.part_count == 0 then
                extendByItem(character, characterMatrix)
            end
        end)
    else
        -- The full matrix of each character a measured part belongs to, by character index: its parts share it.
        local characterMatrices = {}
        layoutEachTarget(targets, ctx.part_count, function(partIndex)
            local part = ctx.parts[partIndex]
            local characterMatrix = characterMatrices[part.character_index]
            if characterMatrix == nil then
                characterMatrix =
                    layoutMatrixMultiply(globalMatrix, layoutCharacterMatrix(ctx, layoutPartOwner(ctx, part)))
                characterMatrices[part.character_index] = characterMatrix
            end
            extendByItem(part, layoutPartMatrixUnder(ctx, part, characterMatrix))
        end)
    end

    local result = nil
    if bounds.count > 0 then
        local left = bounds.left / ctx.canvas.width
        local right = bounds.right / ctx.canvas.width
        local top = 1.0 - bounds.top / ctx.canvas.height
        local bottom = 1.0 - bounds.bottom / ctx.canvas.height
        result = {
            left = left,
            right = right,
            bottom = bottom,
            top = top,
            center_x = (left + right) * 0.5,
            center_y = (bottom + top) * 0.5,
            width = right - left,
            height = top - bottom,
        }
    end
    return result
end

---Converts a CANVAS target (0.5 = canvas center, Y-up, same
---convention as ctx.global.position_x/y) into the offset_x/offset_y
---displacement that places a natural center at that position after the 2D
---global position/rotation/scale/stretch/pivot. It does not invert item,
---hierarchy, 3D, camera, projection, or deformation transforms. Without
---this, assigning canvas coordinates straight to offset_x/offset_y only
---produces the intended screen position when ctx.global is left at its
---identity values (position 0.5,0.5, rotation 0, scale/stretch 1, pivot
---0.5,0.5) -- any global transform then also moves/rotates/scales wherever
---the offset placed the character, same as it would for the rest of the
---text.
---
---The math runs in PIXELS (matching the host's TransformHelper::getGlobalMatrix,
---src/TransformHelper.cc), not in canvas-normalized units directly: with a
---non-square canvas, doing this rotation/scale math directly in normalized
---(0..1) fractions distorts angles and distances differently on X and Y,
---giving wrong results. canvas.width/height convert to and from pixels.
---@param resolvedGlobal table ctx.global, already confirmed by OnPreLayout
---@param canvasWidth number ctx.canvas.width
---@param canvasHeight number ctx.canvas.height
---@param naturalCenterX number the target's own natural center, canvas-normalized (character/part geometry.bounds_center_x, or geometry.canvas_center_x for a part)
---@param naturalCenterY number see naturalCenterX
---@param canvasX number desired 2D canvas position, canvas-normalized (0.5 = canvas center)
---@param canvasY number see canvasX
---@return number offsetX
---@return number offsetY
---@deprecated Use mt.layout.place_2d.
function mt.layout.canvas_to_offset(resolvedGlobal, canvasWidth, canvasHeight, naturalCenterX, naturalCenterY, canvasX, canvasY)
    -- Forward transform being inverted here (getGlobalMatrix's point flow,
    -- applied to a point p in the character's own local space -- pixels,
    -- Y-down, CANVAS-CENTER origin, matching natural.centerX/Y):
    --   screen = T(position) . T(pivot) . Rotate(rotation) . Scale(stretch * scale) . T(-pivot) . p
    -- (all in top-left-origin pixels except p itself). The inverse undoes
    -- these left-to-right (outermost first):
    --   p = T(pivot) . Scale(1/scale) . Rotate(-rotation) . T(-pivot) . T(-position) . screen
    --
    -- Undoing T(position) alone (screen - position, both top-left-origin)
    -- already lands back in canvas-CENTER-origin pixels: position_x/y = 0.5
    -- maps to canvasWidth/2, canvasHeight/2, i.e. exactly the top-left pixel
    -- coordinate of the canvas center, so subtracting it re-centers the
    -- result at the canvas center. Every following step therefore works in
    -- this same center-origin pixel space, matching pivot/rotate/scale's own
    -- inputs, until the final conversion back to canvas-normalized, Y-up.
    local pivotX = (resolvedGlobal.pivot_x - 0.5) * canvasWidth
    local pivotY = -(resolvedGlobal.pivot_y - 0.5) * canvasHeight
    local positionX = resolvedGlobal.position_x * canvasWidth
    local positionY = (1.0 - resolvedGlobal.position_y) * canvasHeight

    -- canvasX/canvasY are canvas-normalized, Y-up (0.5 = center); convert to
    -- top-left-origin pixels, Y-down (the space position/pivot above use).
    local screenPxX = canvasX * canvasWidth
    local screenPxY = (1.0 - canvasY) * canvasHeight

    -- Undo T(position) -- result is canvas-CENTER-origin pixels, Y-down.
    local afterPosition = { x = screenPxX - positionX, y = screenPxY - positionY }

    -- Undo T(pivot).
    local afterPivot = { x = afterPosition.x - pivotX, y = afterPosition.y - pivotY }

    -- Undo Rotate(rotation). rotation is in degrees, positive = clockwise on
    -- screen (section 7.2); undoing a clockwise rotation by `rotation`
    -- degrees is a rotation by `-rotation` in the same (Y-down pixel,
    -- clockwise-positive) convention, which is what this matrix applies.
    local rotationRadians = resolvedGlobal.rotation * (math.pi / 180.0)
    local cosine = math.cos(rotationRadians)
    local sine = math.sin(rotationRadians)
    local afterRotation = {
        x = afterPivot.x * cosine + afterPivot.y * sine,
        y = -afterPivot.x * sine + afterPivot.y * cosine,
    }

    -- Undo Scale(stretch * scale). An axis scaled below 1/1000 is undone damped, so a Global collapsed to 0 on it
    -- leaves that axis at the pivot, which the collapse maps every point of the axis onto, rather than at infinity.
    local scaleX = resolvedGlobal.stretch_x * resolvedGlobal.scale
    local scaleY = resolvedGlobal.stretch_y * resolvedGlobal.scale
    local afterScale = { x = layoutDampedQuotient(afterRotation.x, scaleX),
        y = layoutDampedQuotient(afterRotation.y, scaleY) }

    -- Redo T(pivot) -- this is now the target position in canvas-CENTER-origin
    -- pixels, Y-down, the same space natural.centerX/Y (and thus
    -- geometry.bounds_center_x/y before normalization) occupy.
    local localCenterPxX = afterScale.x + pivotX
    local localCenterPxY = afterScale.y + pivotY

    -- Convert from canvas-center-origin pixels, Y-down, to canvas-normalized,
    -- Y-up (the geometry.bounds_center_x/y and offset_x/offset_y convention).
    local localTargetX = 0.5 + localCenterPxX / canvasWidth
    local localTargetY = 0.5 - localCenterPxY / canvasHeight

    -- Convert the local target position into a displacement from this
    -- target's own natural center (0.5 = no displacement), same pattern as
    -- the scale-aware alignment formula in appendix A.
    local offsetX = 0.5 + localTargetX - naturalCenterX
    local offsetY = 0.5 + localTargetY - naturalCenterY
    return offsetX, offsetY
end

---Sets a character or part's offset_x and offset_y toward a target canvas position.
---For parts, canvas_center_x/y is the natural center. This helper only inverts
---the optional 2D global transform; it does not invert an owning character
---transform, 3D transforms, camera settings, projection, or deformation.
---@param item table a character (ctx.chars[i]) or part (ctx.parts[i]) object
---@param canvasX number target canvas X coordinate (0.5 = center)
---@param canvasY number target canvas Y coordinate (0.5 = center, Y grows upward)
---@param ctx table|nil optional context table; if provided, inverts the 2D global transform
---@return number offsetX
---@return number offsetY
---@deprecated Use mt.layout.place_2d.
function mt.layout.set_canvas_position(item, canvasX, canvasY, ctx)
    if not item or not item.geometry then
        return 0.5, 0.5
    end

    local geom = item.geometry
    local isPart = item.character_index ~= nil
    local naturalCenterX = isPart and geom.canvas_center_x or geom.bounds_center_x
    local naturalCenterY = isPart and geom.canvas_center_y or geom.bounds_center_y
    naturalCenterX = naturalCenterX or geom.bounds_center_x or geom.canvas_center_x or 0.5
    naturalCenterY = naturalCenterY or geom.bounds_center_y or geom.canvas_center_y or 0.5

    local offsetX, offsetY
    if ctx and ctx.global and ctx.canvas then
        offsetX, offsetY = mt.layout.canvas_to_offset(
            ctx.global,
            ctx.canvas.width,
            ctx.canvas.height,
            naturalCenterX,
            naturalCenterY,
            canvasX,
            canvasY
        )
    else
        offsetX = 0.5 + (canvasX - naturalCenterX)
        offsetY = 0.5 + (canvasY - naturalCenterY)
    end

    item.offset_x = offsetX
    item.offset_y = offsetY
    return offsetX, offsetY
end

---Calculates an approximate axis-aligned bound before global, hierarchical,
---rotational, 3D, projection, and deformation transforms.
---@param ctx table
---@param targets table array of 1-based indices (characters or parts)
---@param targetType "character"|"part"|nil "character" when omitted
---@return table|nil bounds table with { left, right, bottom, top, center_x, center_y, width, height }
---@deprecated Use mt.layout.measure_bounds_2d.
function mt.layout.group_bounds(ctx, targets, targetType)
    if not ctx or not targets or #targets == 0 then
        return nil
    end

    local isPart = (targetType == "part")
    local container = isPart and ctx.parts or ctx.chars
    local containerCount = isPart and ctx.part_count or ctx.char_count

    if not container or containerCount == 0 then
        return nil
    end

    local minX, maxX, minY, maxY = math.huge, -math.huge, math.huge, -math.huge
    local validCount = 0

    for _, idx in ipairs(targets) do
        if idx >= 1 and idx <= containerCount then
            local elem = container[idx]
            local geom = elem and elem.geometry

            if geom then
                local centerX, centerY, elemW, elemH

                if isPart then
                    local natX = geom.canvas_center_x or geom.bounds_center_x or 0.5
                    local natY = geom.canvas_center_y or geom.bounds_center_y or 0.5
                    local shiftX = (elem.offset_x or 0.5) - 0.5
                    local shiftY = (elem.offset_y or 0.5) - 0.5
                    centerX = natX + shiftX
                    centerY = natY + shiftY

                    local scaleX = math.abs((elem.scale or 1.0) * (elem.stretch_x or 1.0))
                    local scaleY = math.abs((elem.scale or 1.0) * (elem.stretch_y or 1.0))
                    elemW = (geom.local_width or geom.bounds_width or 0.0) * scaleX
                    elemH = (geom.local_height or geom.bounds_height or 0.0) * scaleY
                else
                    local natX = geom.bounds_center_x or 0.5
                    local natY = geom.bounds_center_y or 0.5
                    local shiftX = (elem.offset_x or 0.5) - 0.5
                    local shiftY = (elem.offset_y or 0.5) - 0.5
                    centerX = natX + shiftX
                    centerY = natY + shiftY

                    local scaleX = math.abs((elem.scale or 1.0) * (elem.stretch_x or 1.0))
                    local scaleY = math.abs((elem.scale or 1.0) * (elem.stretch_y or 1.0))
                    elemW = (geom.bounds_width or 0.0) * scaleX
                    elemH = (geom.bounds_height or 0.0) * scaleY
                end

                local halfW = elemW * 0.5
                local halfH = elemH * 0.5

                local left = centerX - halfW
                local right = centerX + halfW
                local bottom = centerY - halfH
                local top = centerY + halfH

                if left < minX then minX = left end
                if right > maxX then maxX = right end
                if bottom < minY then minY = bottom end
                if top > maxY then maxY = top end

                validCount = validCount + 1
            end
        end
    end

    if validCount == 0 then
        return nil
    end

    return {
        left = minX,
        right = maxX,
        bottom = minY,
        top = maxY,
        center_x = (minX + maxX) * 0.5,
        center_y = (minY + maxY) * 0.5,
        width = maxX - minX,
        height = maxY - minY,
    }
end

---Position a queued item is measured from along the writing axis. Characters
---expose the origin the host laid them out at, which is what carries tracking
---and per-character margins; parts have no origin of their own, so their own
---centre stands in.
---@param item table
---@param isVertical boolean
---@return number
local function queueItemOrigin(item, isVertical)
    local geometry = item.geometry
    local result = 0.0
    if geometry == nil then
        result = 0.0
    elseif isVertical then
        result = geometry.vertical_origin_y
            or geometry.canvas_center_y
            or geometry.bounds_center_y
            or 0.0
    else
        result = geometry.canvas_origin_x
            or geometry.canvas_center_x
            or geometry.bounds_center_x
            or 0.0
    end
    return result
end

---@class (exact) MtQueueOnPathOptions
---@field align "end"|"start"|"center"|nil where the run sits on the path; "end" when omitted
---@field gap number|nil extra spacing in canvas widths
---@field mode "horizontal"|"vertical"|nil the axis the host laid the text out on; "horizontal" when omitted
---@field target_type "character"|"part"|nil "character" when omitted
---@field targets integer[]|nil indices in reading order

---Distributes characters (or parts) along an arc-length path so that they
---read correctly, and returns the normalized distance ratio each one occupies.
---
---This exists because hand-rolling the same logic means guaranteeing two
---things yourself, each of which fails silently -- a plausible-looking but
---wrong result rather than an error:
---
---  * Spacing by item INDEX (for example `mt.distribute`) ignores glyph
---    widths, so proportional text loses its letter spacing.
---  * Accumulating widths in index order while measuring back from the path
---    END reverses the reading order, because the accumulation direction and
---    the travel direction disagree.
---
---Both are avoided here by walking the targets in the order given and spacing
---them by each item's own natural advance.
---
---Spacing is measured from the ACTUAL laid-out origins (the same approach
---`mt.layout.reflow` takes), not from the bare glyph advance, so tracking,
---per-character margins and kerning that the host parameters contribute are
---all carried onto the path. `options.gap` is an extra offset on top of that,
---so a gap of 0 reproduces the host's own letter spacing along the curve.
---
---Slots ascend with distance along the TRAVEL direction, which is not the same
---as screen order: on a path travelling right to left, ascending distance means
---decreasing x, so ascending index order lays the text out mirrored on screen.
---Pass `options.targets` in reverse reading order to keep such a run readable
---(at the cost of the last item leading the queue instead of the first).
---
---The return value is a `slots` list indexed the same way as `ctx.chars` (or
---`ctx.parts`), where `slots[index]` is the distance ratio in 0-1 at which
---that item sits. It is a position, not an animation: feed it to
---`path:at_distance` directly to lay the text out along the path, or clamp a
---shared progress value with `math.min(progress, slots[index])` to make the
---items drive up the path and queue at their own slots.
---
---`options.align` places the assembled run on the path:
---  * `"end"` (default) puts the LAST reading position at the path end, so a
---    convoy arrives with its leader at the finish.
---  * `"start"` puts the first reading position at the path start.
---  * `"center"` centers the run on the path.
---`options.gap` adds extra spacing between items in canvas-width units, on top
---of the host's own letter spacing.
---`options.targets` restricts the layout to the listed indices (in reading
---order); other indices are left absent from the result.
---`options.mode` selects the axis the host laid the text out on:
---`"horizontal"` (default) or `"vertical"`.
---@param ctx table
---@param path MtArcLengthPath result of mt.path.arc_length
---@param options MtQueueOnPathOptions|nil
---@return number[] slots distance ratio per item index
function mt.layout.queue_on_path(ctx, path, options)
    assert(ctx and ctx.canvas, "queue_on_path requires an OnLayout context")
    assert(path and path.length, "queue_on_path requires an mt.path.arc_length path")

    local kZeroLengthEpsilon = 1e-9
    local currentOptions = options or {}
    local alignment = currentOptions.align or "end"
    local extraGap = currentOptions.gap or 0.0
    local isPart = (currentOptions.target_type == "part")
    local isVertical = (currentOptions.mode == "vertical")
    local container = isPart and ctx.parts or ctx.chars
    local containerCount = isPart and ctx.part_count or ctx.char_count
    local aspectRatio = ctx.canvas.aspect_ratio
    local totalLength = path:length()

    local slots = {}
    if containerCount ~= nil and containerCount > 0 and totalLength > kZeroLengthEpsilon then
        -- Reading order: ascending index is the shaped reading order for both
        -- containers, so the run is built in that direction and only the
        -- ANCHORING is chosen by options.align. Measuring back from the path
        -- end must not also reverse the walk.
        local orderedIndices = currentOptions.targets
        if orderedIndices == nil then
            orderedIndices = {}
            for index = 1, containerCount do
                orderedIndices[index] = index
            end
        end

        -- Step from each item to the next by the distance the HOST actually laid
        -- them out with, so tracking / margins / kerning survive the transfer
        -- onto the path. The bare glyph advance would drop all of them, and
        -- reading host parameters directly would miss shaper-applied kerning.
        local steps = {}
        local runLength = 0.0
        for order = 1, #orderedIndices - 1 do
            local current = container[orderedIndices[order]]
            local following = container[orderedIndices[order + 1]]
            local step = 0.0
            if current ~= nil and following ~= nil then
                local currentOrigin = queueItemOrigin(current, isVertical)
                local followingOrigin = queueItemOrigin(following, isVertical)
                -- The magnitude of the gap the host left between the two, not
                -- its sign: `targets` may walk the text backwards (that is how
                -- a reversed path keeps its reading order), and a signed step
                -- would collapse every item in such a run onto one slot.
                local originGap = math.abs(followingOrigin - currentOrigin)
                if isVertical then
                    step = originGap + extraGap
                else
                    step = (originGap + extraGap) * aspectRatio
                end
            end
            steps[order] = step
            runLength = runLength + step
        end

        local runStart = totalLength - runLength
        if alignment == "start" then
            runStart = 0.0
        elseif alignment == "center" then
            runStart = (totalLength - runLength) * 0.5
        end

        -- Each item sits ON its own slot (the origin-to-origin step already
        -- carries the clearance between neighbours), so the cursor advances by
        -- the step to the next item rather than by this item's own width.
        local cursor = runStart
        for order, index in ipairs(orderedIndices) do
            slots[index] = mt.saturate(cursor / totalLength)
            cursor = cursor + (steps[order] or 0.0)
        end
    end

    return slots
end

---@class (exact) MtRetypesetOptions
---@field align "baseline"|"top"|"center"|"bottom"|nil cross-axis alignment in horizontal text; "baseline" when omitted
---@field mode "horizontal"|"vertical"|nil "horizontal" when omitted
---@field baseline "anchor"|"natural"|nil where the reference line comes from; "anchor" when omitted
---@field targets integer[]|nil character indices to realign
---@field anchor integer|nil character index that stays in place

---Performs approximate advance-based re-typesetting after scale/stretch changes.
---@param ctx table
---@param gap number|nil
---@param config MtRetypesetOptions|nil
---@deprecated Use mt.layout.flow_scaled.
function mt.layout.retypeset(ctx, gap, config)
    local extraGap = gap or 0.0
    local currentConfig = config or {}
    local alignment = currentConfig.align or "baseline"
    local writingMode = currentConfig.mode or "horizontal"
    local baselineMode = currentConfig.baseline or "anchor"

    if ctx.char_count <= 0 then
        return
    end

    -- 1. Parse targets and prepare lookup table
    local targets = currentConfig.targets
    local isTarget = {}
    if targets and #targets > 0 then
        for _, val in ipairs(targets) do
            if val >= 1 and val <= ctx.char_count then
                isTarget[val] = true
            end
        end
    else
        for i = 1, ctx.char_count do
            isTarget[i] = true
        end
    end

    -- 2. Determine anchor character index
    local anchor = currentConfig.anchor
    if not anchor or anchor < 1 or anchor > ctx.char_count then
        -- Fallback to the first target index in order
        for i = 1, ctx.char_count do
            if isTarget[i] then
                anchor = i
                break
            end
        end
    end
    -- If no targets are active or valid, do nothing
    if not anchor then
        return
    end

    local anchorChar = ctx.chars[anchor]
    local anchorScaleX = math.abs(anchorChar.scale * anchorChar.stretch_x)
    local anchorScaleY = math.abs(anchorChar.scale * anchorChar.stretch_y)
    local anchorGeom = anchorChar.geometry

    if writingMode == "horizontal" then
        -- 3. Calculate the reference line from the anchor character.
        -- baselineMode "anchor" reads the anchor's CURRENT pose (scale and
        -- offset applied), so the line follows the anchor wherever its own
        -- animation takes it. "natural" reads the anchor's Base-layout pose
        -- (scale 1, no offset) on the cross axis only, so the line's height
        -- stays fixed no matter how the anchor is scaled per frame.
        local referenceScaleY = anchorScaleY
        local referenceOffsetY = anchorChar.offset_y - 0.5
        if baselineMode == "natural" then
            referenceScaleY = 1.0
            referenceOffsetY = 0.0
        end

        local baselineY = anchorGeom.bounds_center_y
            + referenceScaleY * (anchorGeom.canvas_origin_y - anchorGeom.bounds_center_y)
            + referenceOffsetY

        if alignment == "center" then
            baselineY = anchorGeom.bounds_center_y + referenceOffsetY
        elseif alignment == "top" then
            baselineY = anchorGeom.bounds_center_y + anchorGeom.bounds_height * 0.5
                - referenceScaleY * (anchorGeom.bounds_height * 0.5 - (anchorGeom.canvas_origin_y - anchorGeom.bounds_center_y))
                + referenceOffsetY
        elseif alignment == "bottom" then
            baselineY = anchorGeom.bounds_center_y - anchorGeom.bounds_height * 0.5
                + referenceScaleY * (anchorGeom.bounds_height * 0.5 + (anchorGeom.canvas_origin_y - anchorGeom.bounds_center_y))
                + referenceOffsetY
        end

        local anchorPenX = anchorGeom.bounds_center_x
            + anchorScaleX * (anchorGeom.canvas_origin_x - anchorGeom.bounds_center_x)
            + (anchorChar.offset_x - 0.5)

        -- Align anchor itself vertically if it is a target
        if isTarget[anchor] then
            if alignment == "center" then
                anchorChar.offset_y = 0.5 + baselineY - anchorGeom.bounds_center_y
            elseif alignment == "top" then
                anchorChar.offset_y = 0.5 + baselineY - anchorGeom.bounds_center_y
                    - (anchorScaleY - 1.0) * (anchorGeom.bounds_height * 0.5)
            elseif alignment == "bottom" then
                anchorChar.offset_y = 0.5 + baselineY - anchorGeom.bounds_center_y
                    + (anchorScaleY - 1.0) * (anchorGeom.bounds_height * 0.5)
            else
                anchorChar.offset_y = 0.5 + baselineY - anchorGeom.bounds_center_y
                    - anchorScaleY * (anchorGeom.canvas_origin_y - anchorGeom.bounds_center_y)
            end
        end

        -- 4. Align characters to the right of the anchor (bi-directional layout)
        local penX = anchorPenX + anchorScaleX * anchorGeom.advance_x + extraGap
        for index = anchor + 1, ctx.char_count do
            local character = ctx.chars[index]
            local scaleX = math.abs(character.scale * character.stretch_x)
            local scaleY = math.abs(character.scale * character.stretch_y)
            local geometry = character.geometry

            if isTarget[index] then
                character.offset_x = 0.5 + penX - geometry.bounds_center_x
                    - scaleX * (geometry.canvas_origin_x - geometry.bounds_center_x)

                if alignment == "center" then
                    character.offset_y = 0.5 + baselineY - geometry.bounds_center_y
                elseif alignment == "top" then
                    character.offset_y = 0.5 + baselineY - geometry.bounds_center_y
                        - (scaleY - 1.0) * (geometry.bounds_height * 0.5)
                elseif alignment == "bottom" then
                    character.offset_y = 0.5 + baselineY - geometry.bounds_center_y
                        + (scaleY - 1.0) * (geometry.bounds_height * 0.5)
                else
                    character.offset_y = 0.5 + baselineY - geometry.bounds_center_y
                        - scaleY * (geometry.canvas_origin_y - geometry.bounds_center_y)
                end
            end
            penX = penX + scaleX * geometry.advance_x + extraGap
        end

        -- 5. Align characters to the left of the anchor
        penX = anchorPenX
        for index = anchor - 1, 1, -1 do
            local character = ctx.chars[index]
            local scaleX = math.abs(character.scale * character.stretch_x)
            local scaleY = math.abs(character.scale * character.stretch_y)
            local geometry = character.geometry

            penX = penX - scaleX * geometry.advance_x - extraGap

            if isTarget[index] then
                character.offset_x = 0.5 + penX - geometry.bounds_center_x
                    - scaleX * (geometry.canvas_origin_x - geometry.bounds_center_x)

                if alignment == "center" then
                    character.offset_y = 0.5 + baselineY - geometry.bounds_center_y
                elseif alignment == "top" then
                    character.offset_y = 0.5 + baselineY - geometry.bounds_center_y
                        - (scaleY - 1.0) * (geometry.bounds_height * 0.5)
                elseif alignment == "bottom" then
                    character.offset_y = 0.5 + baselineY - geometry.bounds_center_y
                        + (scaleY - 1.0) * (geometry.bounds_height * 0.5)
                else
                    character.offset_y = 0.5 + baselineY - geometry.bounds_center_y
                        - scaleY * (geometry.canvas_origin_y - geometry.bounds_center_y)
                end
            end
        end

    elseif writingMode == "vertical" then
        -- 3. Calculate column axis relative to the anchor character.
        -- baselineMode "natural" pins the column's cross axis (X) to the
        -- anchor's Base-layout column axis, mirroring the horizontal case.
        local centerLineX = anchorGeom.bounds_center_x
            + anchorScaleX * (anchorGeom.vertical_origin_x - anchorGeom.bounds_center_x)
            + (anchorChar.offset_x - 0.5)
        if baselineMode == "natural" then
            centerLineX = anchorGeom.vertical_origin_x
        end
        -- The pen runs from the top of each character's cell, which advance_y is measured from.
        local anchorPenY = anchorGeom.bounds_center_y
            + anchorScaleY * (anchorGeom.vertical_origin_y - anchorGeom.bounds_center_y)
            + (anchorChar.offset_y - 0.5)

        -- Align anchor itself horizontally if it is a target
        if isTarget[anchor] then
            anchorChar.offset_x = 0.5 + centerLineX - anchorGeom.bounds_center_x
                - anchorScaleX * (anchorGeom.vertical_origin_x - anchorGeom.bounds_center_x)
        end

        -- 4. Align characters below the anchor (vertical bi-directional layout)
        local penY = anchorPenY + anchorScaleY * anchorGeom.advance_y - extraGap
        for index = anchor + 1, ctx.char_count do
            local character = ctx.chars[index]
            local scaleY = math.abs(character.scale * character.stretch_y)
            local geometry = character.geometry

            if isTarget[index] then
                local scaleX = math.abs(character.scale * character.stretch_x)
                character.offset_x = 0.5 + centerLineX - geometry.bounds_center_x
                    - scaleX * (geometry.vertical_origin_x - geometry.bounds_center_x)
                character.offset_y = 0.5 + penY - geometry.bounds_center_y
                    - scaleY * (geometry.vertical_origin_y - geometry.bounds_center_y)
            end
            penY = penY + scaleY * geometry.advance_y - extraGap
        end

        -- 5. Align characters above the anchor
        penY = anchorPenY
        for index = anchor - 1, 1, -1 do
            local character = ctx.chars[index]
            local scaleY = math.abs(character.scale * character.stretch_y)
            local geometry = character.geometry

            penY = penY - scaleY * geometry.advance_y + extraGap

            if isTarget[index] then
                local scaleX = math.abs(character.scale * character.stretch_x)
                character.offset_x = 0.5 + centerLineX - geometry.bounds_center_x
                    - scaleX * (geometry.vertical_origin_x - geometry.bounds_center_x)
                character.offset_y = 0.5 + penY - geometry.bounds_center_y
                    - scaleY * (geometry.vertical_origin_y - geometry.bounds_center_y)
            end
        end
    end
end

---------------------------------------------------------------------------
-- Motion path helpers (mt.path.*)
--
-- Both functions are closed-form: the same t always yields the same point,
-- so they compose with mt.stagger / mt.timeline.progress / mt.ease without
-- any per-frame state. Each returns (x, y, tangentX, tangentY); the tangent
-- is the raw derivative (not normalized), so a heading angle is
-- math.atan(tangentY, tangentX) and callers that need a unit vector divide
-- by math.sqrt(tangentX^2 + tangentY^2) themselves (kept out of the hot path
-- for callers that only need position, e.g. mt.path.bezier for a fixed
-- endpoint hop).
---------------------------------------------------------------------------

---@class MtPathPoint
---@field x number
---@field y number

---Evaluates one segment of a cubic Bezier curve (De Casteljau's algorithm)
---and its derivative with respect to t.
---@param p0 MtPathPoint
---@param p1 MtPathPoint
---@param p2 MtPathPoint
---@param p3 MtPathPoint
---@param t number
---@return number x, number y, number tangentX, number tangentY
function mt.path.bezier(p0, p1, p2, p3, t)
    local inverseT = 1.0 - t
    local weight0 = inverseT * inverseT * inverseT
    local weight1 = 3.0 * inverseT * inverseT * t
    local weight2 = 3.0 * inverseT * t * t
    local weight3 = t * t * t
    local x = weight0 * p0.x + weight1 * p1.x + weight2 * p2.x + weight3 * p3.x
    local y = weight0 * p0.y + weight1 * p1.y + weight2 * p2.y + weight3 * p3.y

    local tangentWeight0 = 3.0 * inverseT * inverseT
    local tangentWeight1 = 6.0 * inverseT * t
    local tangentWeight2 = 3.0 * t * t
    local tangentX = tangentWeight0 * (p1.x - p0.x) + tangentWeight1 * (p2.x - p1.x) + tangentWeight2 * (p3.x - p2.x)
    local tangentY = tangentWeight0 * (p1.y - p0.y) + tangentWeight1 * (p2.y - p1.y) + tangentWeight2 * (p3.y - p2.y)
    return x, y, tangentX, tangentY
end

---Evaluates a point and its derivative on the given Catmull-Rom segment
---(uniform parameterization, t in [0, 1] across this segment only).
---@param p0 MtPathPoint
---@param p1 MtPathPoint
---@param p2 MtPathPoint
---@param p3 MtPathPoint
---@param t number
---@return number x, number y, number tangentX, number tangentY
local function catmullRomSegment(p0, p1, p2, p3, t)
    local t2 = t * t
    local t3 = t2 * t
    local weight0 = -0.5 * t3 + t2 - 0.5 * t
    local weight1 = 1.5 * t3 - 2.5 * t2 + 1.0
    local weight2 = -1.5 * t3 + 2.0 * t2 + 0.5 * t
    local weight3 = 0.5 * t3 - 0.5 * t2
    local x = weight0 * p0.x + weight1 * p1.x + weight2 * p2.x + weight3 * p3.x
    local y = weight0 * p0.y + weight1 * p1.y + weight2 * p2.y + weight3 * p3.y

    local tangentWeight0 = -1.5 * t2 + 2.0 * t - 0.5
    local tangentWeight1 = 4.5 * t2 - 5.0 * t
    local tangentWeight2 = -4.5 * t2 + 4.0 * t + 0.5
    local tangentWeight3 = 1.5 * t2 - t
    local tangentX = tangentWeight0 * p0.x + tangentWeight1 * p1.x + tangentWeight2 * p2.x + tangentWeight3 * p3.x
    local tangentY = tangentWeight0 * p0.y + tangentWeight1 * p1.y + tangentWeight2 * p2.y + tangentWeight3 * p3.y
    return x, y, tangentX, tangentY
end

---Evaluates a point and its derivative along a Catmull-Rom spline through
---`points` (uniform parameterization; each consecutive pair of points spans
---an equal share of t regardless of their spacing). `t` is normalized over
---the whole path: 0 at the first point, 1 at the last. The first and last
---points are echoed as their own neighbor (clamped-end convention), so the
---curve passes exactly through every listed point without needing padding
---control points from the caller. Requires at least 2 points.
---@param points MtPathPoint[]
---@param t number
---@return number x, number y, number tangentX, number tangentY
function mt.path.catmull_rom(points, t)
    local pointCount = #points
    if pointCount < 2 then
        error("mt.path.catmull_rom: points must contain at least 2 points", 2)
    end

    local segmentCount = pointCount - 1
    local clampedT = mt.saturate(t)
    local scaledT = clampedT * segmentCount
    local segmentIndex = math.min(math.floor(scaledT), segmentCount - 1)
    local segmentT = scaledT - segmentIndex

    local index0 = math.max(segmentIndex, 1)
    local index1 = segmentIndex + 1
    local index2 = segmentIndex + 2
    local index3 = math.min(segmentIndex + 3, pointCount)

    local x, y, tangentX, tangentY =
        catmullRomSegment(points[index0], points[index1], points[index2], points[index3], segmentT)
    -- The clamped-end convention duplicates the first/last point as its own
    -- neighbor; the tangent formula above already divides by the uniform
    -- segment spacing, so it does not need a separate rescale here.
    return x, y, tangentX, tangentY
end

---------------------------------------------------------------------------
-- Arc-length parameterized paths (mt.path.arc_length)
--
-- mt.path.bezier / catmull_rom are parameterized by the curve parameter t,
-- and equal steps in t are NOT equal distances along a curve: samples bunch
-- up wherever the curve bends. Anything that spaces items BY DISTANCE (a
-- convoy along a route, letters queued on a path, a constant-speed traversal)
-- therefore needs a cumulative length table. This builds that table once and
-- exposes distance-based lookup, so callers stop reimplementing it.
--
-- Distances are aspect-corrected at build time: x deltas are multiplied by
-- the canvas aspect ratio so that a distance means the same thing
-- horizontally and vertically on a non-square canvas. Ratios handed to
-- at_distance are therefore in canvas-height units internally, but callers
-- only ever see normalized 0-1 ratios.
---------------------------------------------------------------------------

-- Captured before the sandbox strips the global.
local setPathMetatable = setmetatable

local kArcSampleCount = 64
local kArcEpsilon = 1e-9

---An arc-length parameterized path returned by mt.path.arc_length. The
---trailing-underscore fields are internal state; call the methods instead.
---@class MtArcLengthPath
---@field cumulativeLengths_ number[]
---@field totalLength_ number
---@field sample_ fun(t: number): number, number, number, number
---@field aspectRatio_ number
local ArcLengthPath = {}
ArcLengthPath.__index = ArcLengthPath

---Total path length in aspect-corrected canvas units.
---@return number
function ArcLengthPath:length()
    return self.totalLength_
end

---Position and heading at a normalized distance along the path.
---`distanceRatio` 0 is the path start and 1 is the path end, measured by
---distance rather than by curve parameter, so equal ratio steps are equal
---distances on screen. Out-of-range ratios clamp to the endpoints.
---
---The third return value is a heading in DEGREES, already converted to the
---screen convention used by `rotation` fields: canvas Y grows downward, so
---the raw tangent Y is negated here. Callers assigning to `rotation` can use
---it directly instead of rederiving the sign.
---@param distanceRatio number
---@return number x, number y, number headingDegrees
function ArcLengthPath:at_distance(distanceRatio)
    local targetDistance = mt.saturate(distanceRatio) * self.totalLength_
    local cumulativeLengths = self.cumulativeLengths_
    local curveT = 1.0
    local resolved = false

    for step = 1, kArcSampleCount do
        local segmentEnd = cumulativeLengths[step + 1]
        if not resolved and segmentEnd >= targetDistance then
            local segmentStart = cumulativeLengths[step]
            local segmentLength = segmentEnd - segmentStart
            local withinSegment = 0.0
            if segmentLength > kArcEpsilon then
                withinSegment = (targetDistance - segmentStart) / segmentLength
            end
            curveT = (step - 1 + withinSegment) / kArcSampleCount
            resolved = true
        end
    end

    local x, y, tangentX, tangentY = self.sample_(curveT)
    local headingDegrees = math.deg(math.atan(-tangentY, tangentX))
    return x, y, headingDegrees
end

---@class (exact) MtArcLengthOptions
---@field kind? "catmull_rom"|"bezier"

---Builds an arc-length parameterized path from control points.
---
---`points` is a list of `{ x, y }` in whatever coordinate system the caller
---uses; canvas-normalized points are the common case and are what
---`mt.layout.queue_on_path` and `mt.layout.place_2d` expect. With 2 or more
---points the curve is the Catmull-Rom spline through all of them (it passes
---exactly through every point); pass exactly 4 points with
---`kind = "bezier"` to treat them as cubic Bezier control points instead.
---
---`aspectRatio` is `ctx.canvas.aspect_ratio`. It makes a distance mean the
---same thing on both axes; omitting it (or passing nil) measures in raw
---normalized units, which stretches spacing on a non-square canvas.
---@param points MtPathPoint[]
---@param aspectRatio number|nil
---@param options MtArcLengthOptions|nil
---@return MtArcLengthPath
function mt.path.arc_length(points, aspectRatio, options)
    local pointCount = #points
    local kind = "catmull_rom"
    if options ~= nil and options.kind ~= nil then
        kind = options.kind
    end
    if kind ~= "catmull_rom" and kind ~= "bezier" then
        error('mt.path.arc_length: kind must be "catmull_rom" or "bezier"', 2)
    end
    if kind == "bezier" and pointCount ~= 4 then
        error("mt.path.arc_length: argument 1 'points': options.kind = 'bezier' requires exactly 4 points; received " ..
            pointCount .. "; add or remove control points to supply exactly 4", 2)
    elseif pointCount < 2 then
        error("mt.path.arc_length: argument 1 'points': Catmull-Rom requires at least 2 points; received " ..
            pointCount .. "; add control points to supply at least 2", 2)
    end

    local sample
    if kind == "bezier" then
        sample = function(t)
            return mt.path.bezier(points[1], points[2], points[3], points[4], t)
        end
    else
        sample = function(t)
            return mt.path.catmull_rom(points, t)
        end
    end

    local correctedAspect = aspectRatio or 1.0
    local cumulativeLengths = { 0.0 }
    local previousX, previousY = sample(0.0)
    local totalLength = 0.0

    for step = 1, kArcSampleCount do
        local sampleX, sampleY = sample(step / kArcSampleCount)
        local deltaX = (sampleX - previousX) * correctedAspect
        local deltaY = sampleY - previousY
        totalLength = totalLength + math.sqrt(deltaX * deltaX + deltaY * deltaY)
        cumulativeLengths[step + 1] = totalLength
        previousX, previousY = sampleX, sampleY
    end

    return setPathMetatable({
        cumulativeLengths_ = cumulativeLengths,
        totalLength_ = totalLength,
        sample_ = sample,
        aspectRatio_ = correctedAspect,
    }, ArcLengthPath)
end

---------------------------------------------------------------------------
-- Text processing helpers
---------------------------------------------------------------------------

---Slice a UTF-8 string by code-point indices (1-based, inclusive).
---This does not preserve grapheme clusters.
---@param text string
---@param startChar integer
---@param endChar integer|nil
---@return string
function mt.text.slice(text, startChar, endChar)
    local result = ""
    if not text or text == "" then
        return result
    end
    local length = utf8.len(text)
    if not length or length == 0 then
        return result
    end

    local startIndex = math.max(1, startChar)
    local endIndex = endChar and math.min(length, endChar) or length

    if startIndex > endIndex then
        return result
    end

    local byteStart = utf8.offset(text, startIndex)
    local byteEnd = utf8.offset(text, endIndex + 1)

    if not byteStart then
        return result
    end

    if byteEnd then
        result = string.sub(text, byteStart, byteEnd - 1)
    else
        result = string.sub(text, byteStart)
    end
    return result
end

---@param value integer
---@param low integer
---@param high integer
---@return boolean
local function textCodepointInRange(value, low, high)
    return value >= low and value <= high
end

---Classifies the first Unicode code point of a text cluster for script-aware animation.
---@param text string
---@return "kanji"|"hiragana"|"katakana"|"punctuation"|"latin"|"digit"|"space"|"other"
function mt.text.classify(text)
    assert(type(text) == "string", "mt.text.classify: text must be a string")

    local codepoint
    if #text > 0 then
        codepoint = utf8.codepoint(text, 1, 1)
    end
    local result = "other"
    if codepoint ~= nil then
        if codepoint == 0x20
            or codepoint == 0x09
            or codepoint == 0x0a
            or codepoint == 0x0d
            or codepoint == 0xa0
            or codepoint == 0x3000 then
            result = "space"
        elseif textCodepointInRange(codepoint, 0x30, 0x39)
            or textCodepointInRange(codepoint, 0xff10, 0xff19) then
            result = "digit"
        elseif textCodepointInRange(codepoint, 0x41, 0x5a)
            or textCodepointInRange(codepoint, 0x61, 0x7a)
            or textCodepointInRange(codepoint, 0xc0, 0x24f)
            or textCodepointInRange(codepoint, 0x1e00, 0x1eff)
            or textCodepointInRange(codepoint, 0xff21, 0xff3a)
            or textCodepointInRange(codepoint, 0xff41, 0xff5a) then
            result = "latin"
        elseif textCodepointInRange(codepoint, 0x3040, 0x309f) then
            result = "hiragana"
        elseif codepoint == 0x30fb
            or textCodepointInRange(codepoint, 0x21, 0x2f)
            or textCodepointInRange(codepoint, 0x3a, 0x40)
            or textCodepointInRange(codepoint, 0x5b, 0x60)
            or textCodepointInRange(codepoint, 0x7b, 0x7e)
            or textCodepointInRange(codepoint, 0x3001, 0x303f)
            or textCodepointInRange(codepoint, 0xff01, 0xff0f)
            or textCodepointInRange(codepoint, 0xff1a, 0xff20)
            or textCodepointInRange(codepoint, 0xff3b, 0xff40)
            or textCodepointInRange(codepoint, 0xff5b, 0xff65) then
            result = "punctuation"
        elseif textCodepointInRange(codepoint, 0x30a0, 0x30ff)
            or textCodepointInRange(codepoint, 0x31f0, 0x31ff)
            or textCodepointInRange(codepoint, 0xff66, 0xff9f) then
            result = "katakana"
        elseif textCodepointInRange(codepoint, 0x3400, 0x4dbf)
            or textCodepointInRange(codepoint, 0x4e00, 0x9fff)
            or textCodepointInRange(codepoint, 0xf900, 0xfaff)
            or textCodepointInRange(codepoint, 0x20000, 0x323af) then
            result = "kanji"
        end
    end
    return result
end

---------------------------------------------------------------------------
-- Timeline progress helpers
---------------------------------------------------------------------------

---Returns the host timeline progress, falling back to a looping progress if unavailable.
---@param ctx table
---@param fallbackDuration number|nil
---@return number
function mt.timeline.progress(ctx, fallbackDuration)
    local duration = fallbackDuration or 4.0
    local result = 0.0
    if ctx.timeline and ctx.timeline.available then
        result = ctx.timeline.progress
    else
        result = (ctx.time % duration) / duration
    end
    return result
end

---Resolves the clip duration and the clip-local elapsed seconds, substituting a
---virtual looping duration when the host timeline is unavailable.
---@param ctx table
---@param fallbackDuration number|nil
---@return number, number
local function resolveTimelineSpan(ctx, fallbackDuration)
    local duration = fallbackDuration or 4.0
    local elapsed = 0.0
    if ctx.timeline and ctx.timeline.available then
        duration = ctx.timeline.duration_seconds
        elapsed = math.min(math.max(ctx.time, 0.0), duration)
    elseif duration > 0.0 then
        elapsed = ctx.time % duration
    end
    return duration, elapsed
end

---Returns the host clip duration, or a fallback duration when unavailable.
---@param ctx table
---@param fallbackDuration number|nil defaults to 4 seconds
---@return number
function mt.timeline.duration(ctx, fallbackDuration)
    if type(ctx) ~= "table" or type(ctx.time) ~= "number" then
        error("mt.timeline.duration: ctx must contain a numeric time", 2)
    end
    if fallbackDuration ~= nil
        and (type(fallbackDuration) ~= "number"
            or fallbackDuration ~= fallbackDuration
            or fallbackDuration == math.huge
            or fallbackDuration == -math.huge
            or fallbackDuration <= 0.0) then
        error("mt.timeline.duration: fallbackDuration must be a finite positive number", 2)
    end
    local duration = fallbackDuration or 4.0
    if ctx.timeline and ctx.timeline.available then
        local hostDuration = ctx.timeline.duration_seconds
        if type(hostDuration) == "number"
            and hostDuration == hostDuration
            and hostDuration ~= math.huge
            and hostDuration ~= -math.huge
            and hostDuration > 0.0 then
            duration = hostDuration
        end
    end
    return duration
end

---Returns the remaining seconds until the clip end.
---@param ctx table
---@param fallbackDuration number|nil
---@return number
function mt.timeline.remaining(ctx, fallbackDuration)
    local duration, elapsed = resolveTimelineSpan(ctx, fallbackDuration)
    return duration - elapsed
end

---Real-time intro / outro progress in [0, 1], anchored to the clip head and tail.
---Both segments advance at a fixed speed regardless of the clip length; when the
---clip is shorter than introSeconds + outroSeconds, both are compressed
---proportionally so they still complete within the clip.
---@param ctx table
---@param introSeconds number
---@param outroSeconds number
---@param fallbackDuration number|nil
---@return number, number
function mt.timeline.intro_outro_seconds(ctx, introSeconds, outroSeconds, fallbackDuration)
    local duration, elapsed = resolveTimelineSpan(ctx, fallbackDuration)
    local introDuration = math.max(introSeconds, 0.0)
    local outroDuration = math.max(outroSeconds, 0.0)
    local totalDuration = introDuration + outroDuration
    if totalDuration > duration and totalDuration > 0.0 then
        local compression = duration / totalDuration
        introDuration = introDuration * compression
        outroDuration = outroDuration * compression
    end

    local introValue = 1.0
    if introDuration > 0.0 then
        introValue = mt.saturate(elapsed / introDuration)
    end

    local outroValue = 0.0
    if outroDuration > 0.0 then
        -- Measured back from the clip end so the last frame lands on exactly 1: subtracting the
        -- outro start from the elapsed time leaves round-off that keeps "fully out" slightly visible.
        outroValue = mt.saturate((outroDuration - (duration - elapsed)) / outroDuration)
    end

    return introValue, outroValue
end

---@class (exact) MtTimelineChainOptions
---@field fallback_duration? number virtual clip duration when the host timeline is unavailable

---@class (exact) MtTimelineChainSegment
---@field duration? number|"remaining" animated segment duration in seconds, or the remaining clip span
---@field hold? number|"remaining" hold segment duration in seconds, or the remaining clip span
---@field evaluate? fun(segmentCtx: table, previousValue: any): any pure evaluator for an animated segment

local setTimelineContextMetatable = setmetatable

---@param apiName string
---@param ctx table
---@param start number
---@param duration number
local function validateTimelineWindow(apiName, ctx, start, duration)
    if type(ctx) ~= "table" or type(ctx.time) ~= "number" then
        error(apiName .. ": ctx must contain a numeric time", 3)
    end
    if type(start) ~= "number"
        or start ~= start
        or start == math.huge
        or start == -math.huge then
        error(apiName .. ": start must be a finite number", 3)
    end
    if type(duration) ~= "number"
        or duration ~= duration
        or duration == math.huge
        or duration == -math.huge
        or duration <= 0.0 then
        error(apiName .. ": duration must be a finite positive number", 3)
    end
end

---Returns clamped linear progress through a time window in the source context.
---@param ctx table
---@param start number window start in source-context seconds
---@param duration number positive window duration in seconds
---@return number
function mt.timeline.window_progress(ctx, start, duration)
    validateTimelineWindow("mt.timeline.window_progress", ctx, start, duration)
    return mt.saturate((ctx.time - start) / duration)
end

---@param ctx table
---@param localTime number
---@param duration number
---@return table
local function makeTimelineChainContext(ctx, localTime, duration)
    local segmentCtx = {}
    for key, value in pairs(ctx) do
        segmentCtx[key] = value
    end

    local framesPerSecond = type(ctx.fps) == "number" and ctx.fps or 0.0
    local durationFrames = duration * framesPerSecond
    local progress = 1.0
    if duration > 0.0 then
        progress = mt.saturate(localTime / duration)
    end

    segmentCtx.time = localTime
    segmentCtx.frame = localTime * framesPerSecond
    segmentCtx.timeline = {
        available = true,
        start_frame = 0.0,
        end_frame = durationFrames,
        duration_frames = durationFrames,
        duration_seconds = duration,
        progress = progress,
    }
    setTimelineContextMetatable(segmentCtx, {
        __index = ctx,
        __mt_derived_context = true,
    })
    return segmentCtx
end

---Creates a derived context whose time, frame, and timeline describe a
---clamped local window within the source context.
---@param ctx table
---@param start number window start in source-context seconds
---@param duration number positive window duration in seconds
---@return table
function mt.timeline.window_ctx(ctx, start, duration)
    validateTimelineWindow("mt.timeline.window_ctx", ctx, start, duration)
    local localTime = mt.clamp(ctx.time - start, 0.0, duration)
    return makeTimelineChainContext(ctx, localTime, duration)
end

---Evaluates a duration-based chain of pure functions at the current clip time.
---Each completed evaluator is sampled at its logical end time, and its return
---value is passed to the next evaluator as `previousValue`. A hold segment
---preserves the previous value without calling a function. Exactly one segment
---may use "remaining"; it absorbs the clip span left after fixed segments so
---later segments, such as an outro, stay anchored to the clip end.
---@param ctx table
---@param initialValue any
---@param segments MtTimelineChainSegment[]
---@param options MtTimelineChainOptions|nil
---@return any
function mt.timeline.chain(ctx, initialValue, segments, options)
    if type(ctx) ~= "table" or type(ctx.time) ~= "number" then
        error("mt.timeline.chain: ctx must contain a numeric time", 2)
    end
    if type(segments) ~= "table" then
        error("mt.timeline.chain: segments must be a table array", 2)
    end
    if options ~= nil and type(options) ~= "table" then
        error("mt.timeline.chain: options must be a table", 2)
    end

    local fallbackDuration = options and options.fallback_duration or nil
    if fallbackDuration ~= nil
        and (type(fallbackDuration) ~= "number"
            or fallbackDuration ~= fallbackDuration
            or fallbackDuration == math.huge
            or fallbackDuration == -math.huge
            or fallbackDuration <= 0.0) then
        error("mt.timeline.chain: fallback_duration must be a finite positive number", 2)
    end

    local clipDuration, elapsed = resolveTimelineSpan(ctx, fallbackDuration)
    clipDuration = math.max(clipDuration, 0.0)

    local normalizedSegments = {}
    local fixedDuration = 0.0
    local remainingSegmentFound = false
    for index, segment in ipairs(segments) do
        if type(segment) ~= "table" then
            error("mt.timeline.chain: segment " .. index .. " must be a table", 2)
        end

        local durationSpecified = segment.duration ~= nil
        local holdSpecified = segment.hold ~= nil
        if durationSpecified == holdSpecified then
            error("mt.timeline.chain: segment " .. index .. " must specify exactly one of duration or hold", 2)
        end

        local isHold = holdSpecified
        local span = isHold and segment.hold or segment.duration
        if isHold then
            if segment.evaluate ~= nil then
                error("mt.timeline.chain: hold segment " .. index .. " cannot specify evaluate", 2)
            end
        elseif type(segment.evaluate) ~= "function" then
            error("mt.timeline.chain: duration segment " .. index .. " requires an evaluate function", 2)
        end

        local usesRemaining = span == "remaining"
        if usesRemaining then
            if remainingSegmentFound then
                error("mt.timeline.chain: only one remaining segment is allowed", 2)
            end
            remainingSegmentFound = true
        elseif type(span) ~= "number"
            or span ~= span
            or span == math.huge
            or span == -math.huge
            or span < 0.0 then
            error("mt.timeline.chain: segment " .. index .. " span must be a finite non-negative number or 'remaining'", 2)
        else
            fixedDuration = fixedDuration + span
        end

        normalizedSegments[index] = {
            is_hold = isHold,
            uses_remaining = usesRemaining,
            logical_duration = usesRemaining and 0.0 or span,
            evaluate = segment.evaluate,
        }
    end

    local fixedDurationScale = 1.0
    if fixedDuration > clipDuration and fixedDuration > 0.0 then
        fixedDurationScale = clipDuration / fixedDuration
    end
    local remainingDuration = math.max(clipDuration - fixedDuration, 0.0)

    local currentValue = initialValue
    local cursor = 0.0
    local currentSegmentEvaluated = false
    for _, segment in ipairs(normalizedSegments) do
        if not currentSegmentEvaluated then
            local allocatedDuration = remainingDuration
            if not segment.uses_remaining then
                allocatedDuration = segment.logical_duration * fixedDurationScale
            end
            local segmentEnd = cursor + allocatedDuration

            if elapsed < segmentEnd then
                if not segment.is_hold then
                    local localTime = elapsed - cursor
                    local logicalDuration = allocatedDuration
                    if not segment.uses_remaining and allocatedDuration > 0.0 then
                        localTime = segment.logical_duration * localTime / allocatedDuration
                        logicalDuration = segment.logical_duration
                    end
                    local segmentCtx = makeTimelineChainContext(ctx, localTime, logicalDuration)
                    currentValue = segment.evaluate(segmentCtx, currentValue)
                end
                currentSegmentEvaluated = true
            elseif not segment.is_hold then
                local endTime = segment.uses_remaining and allocatedDuration or segment.logical_duration
                local segmentCtx = makeTimelineChainContext(ctx, endTime, endTime)
                currentValue = segment.evaluate(segmentCtx, currentValue)
            end
            cursor = segmentEnd
        end
    end

    return currentValue
end

---Calculates the relative progress of intro and outro segments in [0, 1].
---@deprecated Fraction-based transitions stretch with the clip length; use mt.timeline.intro_outro_seconds.
---@param progress number
---@param introFraction number
---@param outroFraction number
---@return number, number
function mt.timeline.intro_outro(progress, introFraction, outroFraction)
    local introValue = 0.0
    if introFraction > 0.0 then
        introValue = mt.saturate(progress / introFraction)
    else
        introValue = 1.0
    end

    local outroValue = 0.0
    if outroFraction > 0.0 then
        outroValue = mt.saturate((progress - (1.0 - outroFraction)) / outroFraction)
    else
        outroValue = 0.0
    end

    return introValue, outroValue
end

---------------------------------------------------------------------------
-- Easing (Penner set, in_ / out_ / in_out_ variants + cubic_bezier)
--
-- Base curves are defined once in their "in" form; the out / in_out variants
-- are the standard reflections. Every public mt.ease key is assigned
-- explicitly below (no generated keys).
---------------------------------------------------------------------------

mt.ease = {}

---@param t number
---@return number
function mt.ease.linear(t)
    return t
end

local kBackOvershoot = 1.70158
local kElasticPeriod = 2.0 * math.pi / 3.0
local kBounceAmplitude = 7.5625
local kBounceInterval = 2.75

---@param t number
---@return number
local function easeInQuad(t)
    return t * t
end

---@param t number
---@return number
local function easeInCubic(t)
    return t * t * t
end

---@param t number
---@return number
local function easeInQuart(t)
    return t * t * t * t
end

---@param t number
---@return number
local function easeInSine(t)
    return 1.0 - math.cos(t * math.pi * 0.5)
end

---@param t number
---@return number
local function easeInCirc(t)
    return 1.0 - math.sqrt(1.0 - t * t)
end

---@param t number
---@return number
local function easeInExpo(t)
    local result = 0.0
    if t > 0.0 then
        result = 2.0 ^ (10.0 * t - 10.0)
    end
    return result
end

---@param t number
---@return number
local function easeInBack(t)
    return (kBackOvershoot + 1.0) * t * t * t - kBackOvershoot * t * t
end

---@param t number
---@return number
local function easeInElastic(t)
    local result = t
    if t > 0.0 and t < 1.0 then
        result = -(2.0 ^ (10.0 * t - 10.0)) * math.sin((t * 10.0 - 10.75) * kElasticPeriod)
    end
    return result
end

-- Bounce is canonically defined in its "out" form and reflected to "in".
---@param t number
---@return number
local function easeOutBounce(t)
    local result
    if t < 1.0 / kBounceInterval then
        result = kBounceAmplitude * t * t
    elseif t < 2.0 / kBounceInterval then
        local u = t - 1.5 / kBounceInterval
        result = kBounceAmplitude * u * u + 0.75
    elseif t < 2.5 / kBounceInterval then
        local u = t - 2.25 / kBounceInterval
        result = kBounceAmplitude * u * u + 0.9375
    else
        local u = t - 2.625 / kBounceInterval
        result = kBounceAmplitude * u * u + 0.984375
    end
    return result
end

---@param t number
---@return number
local function easeInBounce(t)
    return 1.0 - easeOutBounce(1.0 - t)
end

---Reflect an "in" curve into its "out" form.
---@param easeIn fun(t: number): number
---@return fun(t: number): number
local function reflected(easeIn)
    return function(t)
        return 1.0 - easeIn(1.0 - t)
    end
end

---Combine an "in" curve into its symmetric "in_out" form.
---@param easeIn fun(t: number): number
---@return fun(t: number): number
local function symmetric(easeIn)
    return function(t)
        local result
        if t < 0.5 then
            result = easeIn(t * 2.0) * 0.5
        else
            result = 1.0 - easeIn(2.0 - t * 2.0) * 0.5
        end
        return result
    end
end

mt.ease.in_quad = easeInQuad
mt.ease.out_quad = reflected(easeInQuad)
mt.ease.in_out_quad = symmetric(easeInQuad)
mt.ease.in_cubic = easeInCubic
mt.ease.out_cubic = reflected(easeInCubic)
mt.ease.in_out_cubic = symmetric(easeInCubic)
mt.ease.in_quart = easeInQuart
mt.ease.out_quart = reflected(easeInQuart)
mt.ease.in_out_quart = symmetric(easeInQuart)
mt.ease.in_sine = easeInSine
mt.ease.out_sine = reflected(easeInSine)
mt.ease.in_out_sine = symmetric(easeInSine)
mt.ease.in_circ = easeInCirc
mt.ease.out_circ = reflected(easeInCirc)
mt.ease.in_out_circ = symmetric(easeInCirc)
mt.ease.in_expo = easeInExpo
mt.ease.out_expo = reflected(easeInExpo)
mt.ease.in_out_expo = symmetric(easeInExpo)
mt.ease.in_back = easeInBack
mt.ease.out_back = reflected(easeInBack)
mt.ease.in_out_back = symmetric(easeInBack)
mt.ease.in_elastic = easeInElastic
mt.ease.out_elastic = reflected(easeInElastic)
mt.ease.in_out_elastic = symmetric(easeInElastic)
mt.ease.in_bounce = easeInBounce
mt.ease.out_bounce = easeOutBounce
mt.ease.in_out_bounce = symmetric(easeInBounce)

---CSS timing-function compatible cubic bezier: control points (x1, y1) and
---(x2, y2), endpoints fixed at (0, 0) / (1, 1). Solves x(s) = t by bisection
---and returns y(s).
---@param x1 number
---@param y1 number
---@param x2 number
---@param y2 number
---@param t number
---@return number
function mt.ease.cubic_bezier(x1, y1, x2, y2, t)
    local kBisectionSteps = 24
    -- Cubic bezier for a single component with p0 = 0, p3 = 1.
    local function sample(a, b, s)
        local invS = 1.0 - s
        return 3.0 * invS * invS * s * a + 3.0 * invS * s * s * b + s * s * s
    end
    local result
    if t <= 0.0 then
        result = 0.0
    elseif t >= 1.0 then
        result = 1.0
    else
        local low = 0.0
        local high = 1.0
        local s = t
        for _ = 1, kBisectionSteps do
            if sample(x1, x2, s) < t then
                low = s
            else
                high = s
            end
            s = (low + high) * 0.5
        end
        result = sample(y1, y2, s)
    end
    return result
end

---------------------------------------------------------------------------
-- Basic shape paths
--
-- Built on the path primitives (move_to, line_to, cubic_to, close), which the host provides, so the
-- plugin and the simulator run this one implementation. mt.drawing_path is installed by the host after
-- this file runs, so it is looked up when a shape is made.
---------------------------------------------------------------------------

---Corner radii of mt.rect_path / path:add_rect, in path units. A corner left out is square.
---@class (exact) MtRectCornerRadii
---@field top_left? number
---@field top_right? number
---@field bottom_right? number
---@field bottom_left? number

---Options of mt.rect_path / path:add_rect. Sizes and the center are path units (1000 = 1 em).
---@class (exact) MtRectPathOptions
---@field width number
---@field height number
---@field radius? number|MtRectCornerRadii
---@field x? number
---@field y? number
---@field hole? boolean

---Options of mt.circle_path / path:add_circle. Sizes and the center are path units (1000 = 1 em).
---@class (exact) MtCirclePathOptions
---@field radius number
---@field x? number
---@field y? number
---@field hole? boolean

---Options of mt.ring_path / path:add_ring. Sizes and the center are path units (1000 = 1 em).
---@class (exact) MtRingPathOptions
---@field radius number
---@field inner_radius number
---@field x? number
---@field y? number
---@field hole? boolean

---Options of mt.sector_path / path:add_sector. Sizes and the center are path units (1000 = 1 em);
---angles are degrees, 0 = right, positive = clockwise.
---@class (exact) MtSectorPathOptions
---@field radius number
---@field sweep_angle number
---@field start_angle? number
---@field inner_radius? number
---@field x? number
---@field y? number
---@field hole? boolean

-- One table holds every helper, so the file adds a single local at the top level.
local mtShapePaths = (function()
    -- The standard functions are captured here because a script can rebind the globals.
    local pi, cos, sin, tan = math.pi, math.cos, math.sin, math.tan
    local ceil, abs, max, min = math.ceil, math.abs, math.max, math.min
    local huge = math.huge
    local luaType, luaToNumber, luaError = type, tonumber, error

    local kCoordinateLimit = 10000000
    local kMaximumArcSegmentSweep = pi / 2.0
    local kArcSegmentCountTolerance = 1e-9
    local kLine, kCubic = 2, 3

    -- A contour is { sx, sy, kinds, vals }: from (sx, sy), segment i is a line (two values) or a cubic (six values)
    -- of kinds[i], its values following those of the segments before it in the flat array vals. It is closed back
    -- to its start. Outer contours run clockwise on the y-down plane and inner ones counterclockwise, so nonzero
    -- filling leaves the inner ones as holes. The shapes are Lua code on the plugin too, so they count toward the
    -- script's instruction limit: the contours use flat arrays, and nothing is created per segment or per call
    -- beyond the contours themselves.
    local function newContour(startX, startY)
        return { sx = startX, sy = startY, kinds = {}, vals = {} }
    end

    local function contourEnd(contour)
        local vals = contour.vals
        local count = #vals
        if count == 0 then
            return contour.sx, contour.sy
        end
        return vals[count - 1], vals[count]
    end

    local function appendContourLine(contour, endX, endY)
        local currentX, currentY = contourEnd(contour)
        if currentX ~= endX or currentY ~= endY then
            local vals = contour.vals
            local count = #vals
            contour.kinds[#contour.kinds + 1] = kLine
            vals[count + 1], vals[count + 2] = endX, endY
        end
    end

    local function circlePoint(centerX, centerY, radius, angle)
        local cosine, sine = cos(angle), sin(angle)
        return centerX + (radius * cosine * 1.0) - (radius * sine * 0.0),
            centerY + (radius * cosine * 0.0) + (radius * sine * 1.0)
    end

    -- Equal pieces of at most 90 degrees, one cubic each, its control points on the tangents of the piece's ends at
    -- 4/3 * tan(piece sweep / 4) radius. The last piece ends exactly on the given point.
    local function appendCircularArc(contour, centerX, centerY, radius, startAngle, sweepAngle, exactEndX, exactEndY)
        local count = max(ceil((abs(sweepAngle) / kMaximumArcSegmentSweep) - kArcSegmentCountTolerance), 1)
        local pieceSweep = sweepAngle / count
        local controlLength = (4.0 / 3.0) * tan(pieceSweep / 4.0)
        local kinds, vals = contour.kinds, contour.vals
        local kindCount, valCount = #kinds, #vals
        local fromAngle = startAngle + (pieceSweep * 0)
        local fromSine, fromCosine = sin(fromAngle), cos(fromAngle)
        local fromX = centerX + (radius * fromCosine * 1.0) - (radius * fromSine * 0.0)
        local fromY = centerY + (radius * fromCosine * 0.0) + (radius * fromSine * 1.0)
        for index = 1, count do
            local toAngle = startAngle + (pieceSweep * index)
            local toSine, toCosine = sin(toAngle), cos(toAngle)
            local toX = centerX + (radius * toCosine * 1.0) - (radius * toSine * 0.0)
            local toY = centerY + (radius * toCosine * 0.0) + (radius * toSine * 1.0)
            kindCount = kindCount + 1
            kinds[kindCount] = kCubic
            vals[valCount + 1] = fromX + (controlLength * ((-radius * fromSine * 1.0) - (radius * fromCosine * 0.0)))
            vals[valCount + 2] = fromY + (controlLength * ((-radius * fromSine * 0.0) + (radius * fromCosine * 1.0)))
            vals[valCount + 3] = toX - (controlLength * ((-radius * toSine * 1.0) - (radius * toCosine * 0.0)))
            vals[valCount + 4] = toY - (controlLength * ((-radius * toSine * 0.0) + (radius * toCosine * 1.0)))
            vals[valCount + 5], vals[valCount + 6] = toX, toY
            valCount = valCount + 6
            fromSine, fromCosine, fromX, fromY = toSine, toCosine, toX, toY
        end
        vals[valCount - 1], vals[valCount] = exactEndX, exactEndY
    end

    local function fullCircleContour(centerX, centerY, radius, startAngle, sweepAngle)
        local startX, startY = circlePoint(centerX, centerY, radius, startAngle)
        local contour = newContour(startX, startY)
        appendCircularArc(contour, centerX, centerY, radius, startAngle, sweepAngle, startX, startY)
        return contour
    end

    local function dropClosingLine(contour)
        local kinds, vals = contour.kinds, contour.vals
        local count = #kinds
        if count > 0 and kinds[count] == kLine then
            local valCount = #vals
            if vals[valCount - 1] == contour.sx and vals[valCount] == contour.sy then
                kinds[count], vals[valCount], vals[valCount - 1] = nil, nil, nil
            end
        end
    end

    local function reversedContour(contour)
        local reversed = newContour(contour.sx, contour.sy)
        appendContourLine(reversed, contourEnd(contour))
        local kinds, vals = contour.kinds, contour.vals
        local reversedKinds, reversedVals = reversed.kinds, reversed.vals
        local position = #vals
        for index = #kinds, 1, -1 do
            local kind = kinds[index]
            local width = kind == kCubic and 6 or 2
            local startX, startY = contour.sx, contour.sy
            if index > 1 then
                startX, startY = vals[position - width - 1], vals[position - width]
            end
            if kind == kCubic then
                local base = position - 5
                local reversedCount = #reversedVals
                reversedKinds[#reversedKinds + 1] = kCubic
                reversedVals[reversedCount + 1], reversedVals[reversedCount + 2] = vals[base + 2], vals[base + 3]
                reversedVals[reversedCount + 3], reversedVals[reversedCount + 4] = vals[base], vals[base + 1]
                reversedVals[reversedCount + 5], reversedVals[reversedCount + 6] = startX, startY
            else
                appendContourLine(reversed, startX, startY)
            end
            position = position - width
        end
        dropClosingLine(reversed)
        return reversed
    end

    local function withHole(contours, hole)
        if hole then
            for index = 1, #contours do
                contours[index] = reversedContour(contours[index])
            end
        end
        return contours
    end

    -- CSS rule: when two radii on a side add up to more than the side, every radius shrinks by the same factor.
    local function sideFactor(side, first, second)
        local sum = first + second
        return sum > side and side / sum or 1.0
    end

    local function rectContours(shape)
        local contours = {}
        local width, height = shape.width, shape.height
        if width > 0.0 and height > 0.0 then
            local topLeft, topRight = max(shape.top_left, 0.0), max(shape.top_right, 0.0)
            local bottomRight, bottomLeft = max(shape.bottom_right, 0.0), max(shape.bottom_left, 0.0)
            local factor = min(
                sideFactor(width, topLeft, topRight), sideFactor(width, bottomLeft, bottomRight),
                sideFactor(height, topLeft, bottomLeft), sideFactor(height, topRight, bottomRight))
            if factor < 1.0 then
                topLeft, topRight = topLeft * factor, topRight * factor
                bottomRight, bottomLeft = bottomRight * factor, bottomLeft * factor
            end
            local left = shape.x - (width / 2.0)
            local right = shape.x + (width / 2.0)
            local top = shape.y - (height / 2.0)
            local bottom = shape.y + (height / 2.0)
            local quarterTurn = pi / 2.0
            local contour = newContour(left + topLeft, top)
            appendContourLine(contour, right - topRight, top)
            if topRight > 0.0 then
                appendCircularArc(contour, right - topRight, top + topRight, topRight, -quarterTurn, quarterTurn,
                    right, top + topRight)
            end
            appendContourLine(contour, right, bottom - bottomRight)
            if bottomRight > 0.0 then
                appendCircularArc(contour, right - bottomRight, bottom - bottomRight, bottomRight, 0.0, quarterTurn,
                    right - bottomRight, bottom)
            end
            appendContourLine(contour, left + bottomLeft, bottom)
            if bottomLeft > 0.0 then
                appendCircularArc(contour, left + bottomLeft, bottom - bottomLeft, bottomLeft, quarterTurn, quarterTurn,
                    left, bottom - bottomLeft)
            end
            appendContourLine(contour, left, top + topLeft)
            if topLeft > 0.0 then
                appendCircularArc(contour, left + topLeft, top + topLeft, topLeft, pi, quarterTurn,
                    contour.sx, contour.sy)
            end
            dropClosingLine(contour)
            contours[1] = contour
        end
        return withHole(contours, shape.hole)
    end

    local function circleContours(shape)
        local contours = {}
        if shape.radius > 0.0 then
            contours[1] = fullCircleContour(shape.x, shape.y, shape.radius, 0.0, 2.0 * pi)
        end
        return withHole(contours, shape.hole)
    end

    local function ringContours(shape)
        local contours = {}
        local innerRadius = max(shape.inner_radius, 0.0)
        if shape.radius > 0.0 and innerRadius < shape.radius then
            contours[1] = fullCircleContour(shape.x, shape.y, shape.radius, 0.0, 2.0 * pi)
            if innerRadius > 0.0 then
                contours[2] = fullCircleContour(shape.x, shape.y, innerRadius, 0.0, -2.0 * pi)
            end
        end
        return withHole(contours, shape.hole)
    end

    local function sectorContours(shape)
        local contours = {}
        local innerRadius = max(shape.inner_radius, 0.0)
        if shape.radius > 0.0 and innerRadius < shape.radius and shape.sweep_angle ~= 0.0 then
            local fullTurn = 2.0 * pi
            if abs(shape.sweep_angle) >= 360.0 then
                local startAngle = shape.start_angle * pi / 180.0
                contours[1] = fullCircleContour(shape.x, shape.y, shape.radius, startAngle, fullTurn)
                if innerRadius > 0.0 then
                    contours[2] = fullCircleContour(shape.x, shape.y, innerRadius, startAngle, -fullTurn)
                end
            else
                local clockwiseStartDegrees = shape.start_angle
                if shape.sweep_angle < 0.0 then
                    clockwiseStartDegrees = shape.start_angle + shape.sweep_angle
                end
                local startAngle = clockwiseStartDegrees * pi / 180.0
                local sweepAngle = abs(shape.sweep_angle) * pi / 180.0
                local endAngle = startAngle + sweepAngle
                local outerEndX, outerEndY = circlePoint(shape.x, shape.y, shape.radius, endAngle)
                local contour
                if innerRadius > 0.0 then
                    local startX, startY = circlePoint(shape.x, shape.y, shape.radius, startAngle)
                    contour = newContour(startX, startY)
                    appendCircularArc(contour, shape.x, shape.y, shape.radius, startAngle, sweepAngle, outerEndX, outerEndY)
                    appendContourLine(contour, circlePoint(shape.x, shape.y, innerRadius, endAngle))
                    local innerStartX, innerStartY = circlePoint(shape.x, shape.y, innerRadius, startAngle)
                    appendCircularArc(contour, shape.x, shape.y, innerRadius, endAngle, -sweepAngle, innerStartX, innerStartY)
                else
                    contour = newContour(shape.x, shape.y)
                    appendContourLine(contour, circlePoint(shape.x, shape.y, shape.radius, startAngle))
                    appendCircularArc(contour, shape.x, shape.y, shape.radius, startAngle, sweepAngle, outerEndX, outerEndY)
                end
                contours[1] = contour
            end
        end
        return withHole(contours, shape.hole)
    end

    -- Option reading. Only the known keys are read, so any other key is ignored, in the order x, y, the sizes, the
    -- radii or angles, hole. A number may be a number or a numeric string (tonumber converts as the plugin's Lua
    -- does) and is a float from there on, as in the plugin's C++, so an integer past 2^53 rounds the same way. A
    -- missing required key, or a value that is not a finite number, fails. The readers return the value and the
    -- failure instead of raising, so the one caller raises at the level of the script's call.
    local function readNumber(source, key, fallback)
        local value = source[key]
        local failure
        if value == nil then
            if fallback == nil then
                failure = "options." .. key .. " is required"
            end
            value = fallback
        else
            value = luaToNumber(value)
            if value == nil or value ~= value or value == huge or value == -huge then
                failure = "options." .. key .. " must be a finite number"
                value = nil
            else
                value = value * 1.0
            end
        end
        return value, failure
    end

    local function readCenter(options, shape)
        local failure
        shape.x, failure = readNumber(options, "x", 0.0)
        if failure == nil then
            shape.y, failure = readNumber(options, "y", 0.0)
        end
        return failure
    end

    local function readRectCorners(options, shape)
        local failure
        local radius = options.radius
        if luaType(radius) == "table" then
            shape.top_left, failure = readNumber(radius, "top_left", 0.0)
            if failure == nil then
                shape.top_right, failure = readNumber(radius, "top_right", 0.0)
            end
            if failure == nil then
                shape.bottom_right, failure = readNumber(radius, "bottom_right", 0.0)
            end
            if failure == nil then
                shape.bottom_left, failure = readNumber(radius, "bottom_left", 0.0)
            end
        else
            local value
            value, failure = readNumber(options, "radius", 0.0)
            shape.top_left, shape.top_right, shape.bottom_right, shape.bottom_left = value, value, value, value
        end
        return failure
    end

    local function readRect(options)
        local shape = {}
        local failure = readCenter(options, shape)
        if failure == nil then
            shape.width, failure = readNumber(options, "width", nil)
        end
        if failure == nil then
            shape.height, failure = readNumber(options, "height", nil)
        end
        if failure == nil then
            failure = readRectCorners(options, shape)
        end
        return shape, failure
    end

    local function readCircle(options)
        local shape = {}
        local failure = readCenter(options, shape)
        if failure == nil then
            shape.radius, failure = readNumber(options, "radius", nil)
        end
        return shape, failure
    end

    local function readRing(options)
        local shape = {}
        local failure = readCenter(options, shape)
        if failure == nil then
            shape.radius, failure = readNumber(options, "radius", nil)
        end
        if failure == nil then
            shape.inner_radius, failure = readNumber(options, "inner_radius", nil)
        end
        return shape, failure
    end

    local function readSector(options)
        local shape = {}
        local failure = readCenter(options, shape)
        if failure == nil then
            shape.radius, failure = readNumber(options, "radius", nil)
        end
        if failure == nil then
            shape.inner_radius, failure = readNumber(options, "inner_radius", 0.0)
        end
        if failure == nil then
            shape.start_angle, failure = readNumber(options, "start_angle", 0.0)
        end
        if failure == nil then
            shape.sweep_angle, failure = readNumber(options, "sweep_angle", nil)
        end
        return shape, failure
    end

    local function withinCoordinateLimit(contours)
        local within = true
        for index = 1, #contours do
            local contour = contours[index]
            local vals = contour.vals
            within = within and contour.sx >= -kCoordinateLimit and contour.sx <= kCoordinateLimit and
                contour.sy >= -kCoordinateLimit and contour.sy <= kCoordinateLimit
            for valIndex = 1, #vals do
                local value = vals[valIndex]
                within = within and value >= -kCoordinateLimit and value <= kCoordinateLimit
            end
        end
        return within
    end

    local function emitContours(path, contours)
        for index = 1, #contours do
            local contour = contours[index]
            local kinds, vals = contour.kinds, contour.vals
            path:move_to(contour.sx, contour.sy)
            local position = 1
            for segment = 1, #kinds do
                if kinds[segment] == kCubic then
                    path:cubic_to(vals[position], vals[position + 1], vals[position + 2], vals[position + 3],
                        vals[position + 4], vals[position + 5])
                    position = position + 6
                else
                    path:line_to(vals[position], vals[position + 1])
                    position = position + 2
                end
            end
            path:close()
        end
    end

    -- Every contour is built and every point checked before the path is touched, so a bad option or a
    -- coordinate out of range leaves the path as it was. The primitives enforce the vertex and memory limits
    -- while emitting, so a call that reaches them can leave part of the shape. Called through build, a shape
    -- function and a public function, so level 5 is the script's call.
    local function submit(path, apiName, contours, failure)
        if failure == nil and not withinCoordinateLimit(contours) then
            failure = "the shape reaches past the path coordinate limit of +/-10000000"
        end
        if failure ~= nil then
            luaError(apiName .. ": " .. failure, 5)
        end
        emitContours(path, contours)
    end

    -- The reader checks the options table first; hole is read last, as truthiness.
    local function build(path, apiName, options, read, contoursOf)
        local shape, failure
        if luaType(options) ~= "table" then
            failure = "expected an options table; received " .. luaType(options)
        else
            shape, failure = read(options)
            if failure == nil then
                shape.hole = options.hole and true or false
            end
        end
        local contours
        if failure == nil then
            contours = contoursOf(shape)
        end
        submit(path, apiName, contours, failure)
    end

    return {
        rect = function(path, apiName, options)
            build(path, apiName, options, readRect, rectContours)
        end,
        circle = function(path, apiName, options)
            build(path, apiName, options, readCircle, circleContours)
        end,
        ring = function(path, apiName, options)
            build(path, apiName, options, readRing, ringContours)
        end,
        sector = function(path, apiName, options)
            build(path, apiName, options, readSector, sectorContours)
        end,
    }
end)()

---Creates a path holding a rectangle, optionally with rounded corners. Size, radii and the center are path units.
---@param options MtRectPathOptions
---@return MtDrawingPath
function mt.rect_path(options)
    local path = mt.drawing_path()
    mtShapePaths.rect(path, "mt.rect_path", options)
    return path
end

---Creates a path holding a circle.
---@param options MtCirclePathOptions
---@return MtDrawingPath
function mt.circle_path(options)
    local path = mt.drawing_path()
    mtShapePaths.circle(path, "mt.circle_path", options)
    return path
end

---Creates a path holding a ring: a circle with a circular hole.
---@param options MtRingPathOptions
---@return MtDrawingPath
function mt.ring_path(options)
    local path = mt.drawing_path()
    mtShapePaths.ring(path, "mt.ring_path", options)
    return path
end

---Creates a path holding a sector (pie slice), or an annular sector when inner_radius is set.
---@param options MtSectorPathOptions
---@return MtDrawingPath
function mt.sector_path(options)
    local path = mt.drawing_path()
    mtShapePaths.sector(path, "mt.sector_path", options)
    return path
end

-- Handed to the host, which installs these as the path methods add_rect, add_circle, add_ring and
-- add_sector and then removes the global.
__mtPathShapeMethods = {
    add_rect = function(path, options)
        mtShapePaths.rect(path, "path:add_rect", options)
    end,
    add_circle = function(path, options)
        mtShapePaths.circle(path, "path:add_circle", options)
    end,
    add_ring = function(path, options)
        mtShapePaths.ring(path, "path:add_ring", options)
    end,
    add_sector = function(path, options)
        mtShapePaths.sector(path, "path:add_sector", options)
    end,
}

---------------------------------------------------------------------------
-- Removed APIs
--
-- This is the one deliberate metatable construct in the prelude: it exists to
-- ENFORCE a documented removal, not to build API surface. A script written for
-- the old API gets an error that names the replacement instead of indexing nil.
---------------------------------------------------------------------------

local setRemovedApiMetatable = setmetatable

---@param name string
---@param replacement string
---@return table
local function removedApi(name, replacement)
    local function raise()
        error(name .. " was removed at API level 16; " .. replacement, 2)
    end
    return setRemovedApiMetatable({}, { __index = raise, __newindex = raise, __len = raise })
end

---Removed at API level 16. Every use raises; keep values in top-level variables instead.
---@type table
mt.storage = removedApi("mt.storage", "keep values in top-level variables instead")

---------------------------------------------------------------------------
-- Read-only API tables
--
-- Every table under mt is an API surface, never script state, so the host
-- seals mt once its own functions are installed. A sealed table is an empty
-- proxy that reads through __index. Writes raise even for existing keys,
-- which __newindex alone could not catch on the real table. pairs and next
-- iterate through a closure so neither returns the hidden table itself.
-- Every lookup pays one extra __index step: about 19 ns, or 23% on a loop that
-- only calls mt functions. Caching a function in a local avoids it.
---------------------------------------------------------------------------

local setSealedMetatable = setmetatable
local getSealedMetatable = getmetatable
local rawNextEntry = next

---@param contents table
---@param path string
---@return table
local function sealApiTable(contents, path)
    for key, entry in rawNextEntry, contents do
        -- Tables with a metatable already enforce their own contract (mt.storage).
        if type(entry) == "table" and getSealedMetatable(entry) == nil then
            contents[key] = sealApiTable(entry, path .. "." .. tostring(key))
        end
    end
    local function iterate(_, key)
        return rawNextEntry(contents, key)
    end
    return setSealedMetatable({}, {
        __index = contents,
        __newindex = function(_, key)
            error(path .. "." .. tostring(key) .. " is read-only", 2)
        end,
        __pairs = function()
            return iterate, nil, nil
        end,
        __len = function()
            return #contents
        end,
    })
end

---Host-only: seals mt after the host has installed its own functions, then removes itself.
-- The seal adds a table lookup to every mt access, about 19 ns, or 0-5% of a whole hook. It stays, because without it
-- a script can overwrite the host functions in mt.
function __mtSealApi()
    mt = sealApiTable(mt, "mt")
    __mtSealApi = nil
end
